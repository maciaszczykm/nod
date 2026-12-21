import Foundation
import Testing
@testable import NodCore

private struct Fixture {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  var spool: URL { dir.appendingPathComponent("inbox") }
  var repository: URL { dir.appendingPathComponent("checkout") }
  var remote: URL { dir.appendingPathComponent("remote.git") }
  init() throws {
    try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
  }
  func cleanup() { try? FileManager.default.removeItem(at: dir) }

  func file(_ id: UUID, _ suffix: String) -> URL {
    spool.appendingPathComponent(id.uuidString.lowercased() + "." + suffix)
  }

  @discardableResult
  func submit(_ id: UUID) throws -> URL {
    let folder = file(id, "request")
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    let request = PushRequest(repository: "example/nod", branch: "main", head: String(repeating: "a", count: 40))
    let data = try JSONEncoder().encode(request)
    for (name, bytes) in [("request.json", data), ("bundle.git", Data("test".utf8))] {
      let path = folder.appendingPathComponent(name).path
      let created = FileManager.default.createFile(
        atPath: path, contents: bytes, attributes: [.posixPermissions: 0o600])
      try #require(created)
    }
    return folder
  }

  func command(_ program: String, _ arguments: [String]) throws -> Process {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: program)
    task.currentDirectoryURL = repository
    task.environment = [
      "HOME": dir.path, "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1",
      "GIT_AUTHOR_NAME": "Example", "GIT_AUTHOR_EMAIL": "test@example.com",
      "GIT_COMMITTER_NAME": "Example", "GIT_COMMITTER_EMAIL": "test@example.com",
      "GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "commit.gpgSign", "GIT_CONFIG_VALUE_0": "false",
    ]
    task.arguments = arguments
    task.standardInput = FileHandle.nullDevice
    task.standardOutput = Pipe()
    try task.run()
    return task
  }

  @discardableResult
  func git(_ args: String...) throws -> String {
    let task = try command("/usr/bin/git", args)
    let pipe = try #require(task.standardOutput as? Pipe)
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    try #require(task.terminationStatus == 0)
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
  }
}

struct InboxTests {
  @Test func extraEntriesAreQuarantinedAndNeverReplayed() async throws {
    let f = try Fixture()
    defer { f.cleanup() }
    let inbox = try Inbox(directory: f.spool)
    try await inbox.start()
    let id = UUID()
    let folder = try f.submit(id)
    let marker = Data("preserve".utf8)
    try marker.write(to: folder.appendingPathComponent(".DS_Store"))
    #expect(try await inbox.next() == nil)
    #expect(!FileManager.default.fileExists(atPath: folder.path))
    let response = try Data(contentsOf: f.file(id, "result"))
    #expect(try JSONDecoder().decode([String: String].self, from: response)["status"] == "failed")
    let files = try FileManager.default.contentsOfDirectory(at: f.spool, includingPropertiesForKeys: nil)
    let quarantine = try #require(files.first { $0.lastPathComponent.hasSuffix(".quarantine") })
    #expect(try Data(contentsOf: quarantine.appendingPathComponent(".DS_Store")) == marker)
    try FileManager.default.removeItem(at: f.file(id, "result"))
    #expect(try await inbox.next() == nil)
    #expect(!FileManager.default.fileExists(atPath: f.file(id, "result").path))
  }

  @Test func blockedResultAndDuplicateTicketDoNotAffectOtherRequests() async throws {
    let f = try Fixture()
    defer { f.cleanup() }
    let inbox = try Inbox(directory: f.spool)
    try await inbox.start()
    let blocked = UUID(), valid = UUID()
    try FileManager.default.createDirectory(at: f.file(blocked, "result"), withIntermediateDirectories: false)
    try f.submit(blocked)
    #expect(try await inbox.next() == nil)
    try f.submit(valid)
    let received = try await inbox.next()
    let ticket = try #require(received)
    defer { ticket.cleanup() }
    #expect(ticket.id == valid)
    try f.submit(valid)
    #expect(try await inbox.next() == nil)
    try await inbox.reply(valid, .pushed)
    let saved = try Data(contentsOf: f.file(valid, "result"))
    try f.submit(valid)
    #expect(try await inbox.next() == nil)
    #expect(try Data(contentsOf: f.file(valid, "result")) == saved)
    #expect(!FileManager.default.fileExists(atPath: f.file(valid, "request").path))
  }

  @Test func startupRecoversBlockedHeartbeatAndPreservesResults() async throws {
    let f = try Fixture()
    defer { f.cleanup() }
    let inbox = try Inbox(directory: f.spool)
    let ready = f.spool.appendingPathComponent("ready")
    try FileManager.default.createDirectory(at: ready, withIntermediateDirectories: false)
    try Data("marker".utf8).write(to: ready.appendingPathComponent("preserve"))
    let blocked = UUID(), prior = UUID(), orphan = UUID()
    try FileManager.default.createDirectory(at: f.file(blocked, "result"), withIntermediateDirectories: false)
    let saved = Data("previous success".utf8)
    try saved.write(to: f.file(prior, "result"))
    for id in [blocked, prior, orphan] { try f.submit(id) }
    try await inbox.start()
    #expect(try Data(contentsOf: ready) == Data("Nod 1\n".utf8))
    #expect(try Data(contentsOf: f.file(prior, "result")) == saved)
    let unknown = try Data(contentsOf: f.file(orphan, "result"))
    #expect(try JSONDecoder().decode([String: String].self, from: unknown)["status"] == "unknown")
    #expect(try await inbox.next() == nil)
    let fresh = UUID()
    try f.submit(fresh)
    let received = try await inbox.next()
    let ticket = try #require(received)
    defer { ticket.cleanup() }
    #expect(ticket.id == fresh)
    try FileManager.default.removeItem(at: ready)
    try FileManager.default.createDirectory(at: ready, withIntermediateDirectories: false)
    try await inbox.heartbeat()
    #expect(try Data(contentsOf: ready) == Data("Nod 1\n".utf8))
    inbox.stop()
    try await inbox.heartbeat()
    #expect(!FileManager.default.fileExists(atPath: ready.path))
  }

  @Test func cliThroughLocalRemote() async throws {
    let f = try Fixture()
    defer { f.cleanup() }
    try f.git("init", "--template=", "-b", "main")
    try f.git("init", "--template=", "--bare", f.remote.path)
    try f.git(
      "config", "--file", f.dir.appendingPathComponent(".gitconfig").path,
      "url.git@github.com:.pushInsteadOf", "https://github.com/")
    try f.git("remote", "add", "origin", "https://github.com/example/nod.git")
    try f.git("commit", "--allow-empty", "-m", "Test the complete pipeline")
    let sha = try f.git("rev-parse", "HEAD")
    let inbox = try Inbox(directory: f.spool)
    try await inbox.start()
    let client = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("bin/nod")
    let process = try f.command(
      "/usr/bin/python3",
      [
        "-I", "-c", "import sys,runpy;print(runpy.run_path(sys.argv[1])['push'](15,sys.argv[2]))", client.path,
        f.spool.path,
      ])
    defer { if process.isRunning { process.terminate() } }
    var result: Ticket?
    for _ in 0..<120 {
      result = try await inbox.next()
      if result != nil || !process.isRunning { break }
      try await Task.sleep(for: .milliseconds(50))
    }
    let ticket = try #require(result)
    defer { ticket.cleanup() }
    #expect(ticket.request == PushRequest(repository: "example/nod", branch: "main", head: sha))
    let broker = GitBroker(fixture: f.remote) { "example" }
    let review = try await broker.prepare(ticket.request, bundle: ticket.bundle)
    var queue = ReviewQueue()
    queue.enqueue(review)
    try #require(queue.begin() == [review])
    #expect(try f.git("--git-dir=" + f.remote.path, "for-each-ref").isEmpty)
    // Explicit test-only approval, local bare destination only.
    try await broker.push(review)
    queue.finish(review.id, outcome: .pushed)
    try await inbox.reply(ticket.id, .pushed)
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)
    let output = try #require(process.standardOutput as? Pipe).fileHandleForReading.readDataToEndOfFile()
    #expect(String(decoding: output, as: UTF8.self).contains("'pushed'"))
    #expect(try f.git("--git-dir=" + f.remote.path, "rev-parse", "refs/heads/main") == sha)
  }

  @Test func noReplayOrSymlinks() async throws {
    let f = try Fixture()
    defer { f.cleanup() }
    let inbox = try Inbox(directory: f.spool)
    #expect(throws: Inbox.Failure.self) { try Inbox(directory: f.spool) }
    let id = UUID().uuidString.lowercased()
    let request = f.spool.appendingPathComponent(id + ".request")
    try FileManager.default.createSymbolicLink(at: request, withDestinationURL: f.repository)
    let marker = f.repository.appendingPathComponent("request.json")
    try Data().write(to: marker)
    try await inbox.start()
    #expect(FileManager.default.fileExists(atPath: marker.path))
    let result = try Data(contentsOf: f.spool.appendingPathComponent(id + ".result"))
    #expect(try JSONDecoder().decode([String: String].self, from: result)["status"] == "unknown")
    let second = UUID()
    try Data().write(to: f.spool.appendingPathComponent(second.uuidString.lowercased() + ".cancel"))
    #expect(inbox.cancelled(second))
    #expect(try await inbox.next() == nil)
  }
}
