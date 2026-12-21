import Foundation

/// Only fixed, trusted executables run here. In particular, do not inherit GIT_*,
/// any PATH overrides, user config, a shell, askpass helpers or workspace hooks.
struct GitCommand {
  let directory: URL
  let localFixture: Bool

  private static let sshOptions = [
    "-F", "/dev/null", "-oBatchMode=yes", "-oIdentitiesOnly=yes",
    "-oIdentityFile=~/.ssh/id_ed25519", "-oUseKeychain=yes",
    "-oStrictHostKeyChecking=yes", "-oUpdateHostKeys=no", "-oForwardAgent=no",
    "-oConnectTimeout=12", "-oServerAliveInterval=10", "-oServerAliveCountMax=2",
  ]

  func git(_ args: [String], input: FileHandle? = nil, error: String) throws -> String {
    try run(
      "/usr/bin/git",
      [
        "--no-replace-objects", "-c", "core.hooksPath=/dev/null",
        "-c", "gc.auto=0", "-c", "maintenance.auto=false",
      ] + args, input: input, error: error)
  }

  func account() throws -> String {
    let message = "Cannot identify the GitHub account. Check the trusted host key and your SSH identity."
    let greeting = try run(
      "/usr/bin/ssh", Self.sshOptions + ["-T", "git@github.com"],
      sshGreeting: true, error: message)
    return try Self.parseGreeting(greeting)
  }

  static func parseGreeting(_ text: String) throws -> String {
    // GitHub returns status 1 when authentication succeeds without shell access.
    let prefix = "Hi "
    let suffix = "! You've successfully authenticated, but GitHub does not provide shell access."
    let lines = text.split(whereSeparator: \.isNewline).filter { $0.hasPrefix(prefix) && $0.hasSuffix(suffix) }
    guard lines.count == 1 else { throw BrokerError("Unrecognized GitHub SSH account response.") }
    let name = String(lines[0].dropFirst(prefix.count).dropLast(suffix.count))
    guard name.matches("[a-zA-Z0-9][a-zA-Z0-9_-]{0,99}") else {
      throw BrokerError("Expected a GitHub user SSH identity.")
    }
    return name
  }

  private func run(
    _ executable: String, _ arguments: [String], input: FileHandle? = nil,
    sshGreeting: Bool = false, error: String
  ) throws -> String {
    var env = [
      "PATH": "/usr/bin:/bin", "LC_ALL": "C",
      // Production SSH needs the login home for the macOS Keychain. Keep Git
      // configuration isolated, and never expose the login home to fixtures.
      "HOME": localFixture ? directory.path : FileManager.default.homeDirectoryForCurrentUser.path,
      "XDG_CONFIG_HOME": directory.path,
      "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
      "GIT_TERMINAL_PROMPT": "0", "GIT_ALLOW_PROTOCOL": localFixture ? "file" : "ssh",
      "GIT_CEILING_DIRECTORIES": directory.deletingLastPathComponent().path,
    ]
    if !localFixture {
      env["SSH_AUTH_SOCK"] = ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"]
      env["SSH_ASKPASS_REQUIRE"] = "never"
      env["GIT_SSH_VARIANT"] = "ssh"
      // All shell words are literals. No repository, branch or user data here.
      env["GIT_SSH_COMMAND"] = (["/usr/bin/ssh"] + Self.sshOptions).joined(separator: " ")
    }
    let process = Process()
    process.environment = env
    process.currentDirectoryURL = directory
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    let stream = Pipe()
    process.standardInput = input ?? FileHandle.nullDevice
    process.standardOutput = stream
    process.standardError = sshGreeting ? stream : FileHandle.nullDevice
    do { try process.run() } catch { throw BrokerError("Could not start the system Git or SSH executable.") }
    let timeout = DispatchWorkItem { [weak process] in
      if let process, process.isRunning { process.terminate() }
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + 90, execute: timeout)
    defer { timeout.cancel() }
    var output = Data()
    let reader = stream.fileHandleForReading
    do {
      while let chunk = try reader.read(upToCount: 65_536), !chunk.isEmpty {
        guard output.count + chunk.count <= 1_048_576 else { throw BrokerError(error) }
        output.append(chunk)
      }
    } catch {
      if process.isRunning { process.terminate() }
      try? reader.close()
      process.waitUntilExit()
      throw BrokerError("Git output exceeded the review limit or could not be read.")
    }
    process.waitUntilExit()
    guard process.terminationReason == .exit, process.terminationStatus == (sshGreeting ? 1 : 0),
      let text = String(data: output, encoding: .utf8)
    else { throw BrokerError(error) }
    return text
  }
}
