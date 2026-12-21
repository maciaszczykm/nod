import Foundation
import Darwin

public struct BrokerError: LocalizedError, Sendable {
  public let errorDescription: String?
  public let outcomeUnknown: Bool

  init(_ message: String, outcomeUnknown: Bool = false) {
    self.errorDescription = message
    self.outcomeUnknown = outcomeUnknown
  }
}

extension String {
  func matches(_ pattern: String) -> Bool {
    range(of: "\\A(?:\(pattern))\\z", options: .regularExpression) != nil
  }
}

/// A request is untrusted. Only the exact Review minted by this broker can be
/// consumed, once, and only after rebuilding it against a fresh remote snapshot.
public actor GitBroker {
  private struct Pending {
    let review: Review
    let bundle: FileHandle
  }

  private var pending: [UUID: Pending] = [:]
  private let fixture: URL?
  private let fixtureAccount: (@Sendable () -> String)?

  public init() {
    fixture = nil
    fixtureAccount = nil
  }

  // Internal test seam. The public API cannot choose a URL, executable or transport.
  init(fixture: URL, account: @escaping @Sendable () -> String) {
    self.fixture = fixture
    self.fixtureAccount = account
  }

  public func prepare(_ request: PushRequest, bundle: URL) async throws -> Review {
    try Self.validate(request)
    guard pending.count < 8 else { throw BrokerError("The review queue is full.") }
    let fd = open(bundle.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { throw BrokerError("Cannot open the local Git bundle.") }
    let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var info = stat()
    guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
      info.st_size > 0, info.st_size <= 128 * 1024 * 1024
    else {
      throw BrokerError("Expected a regular Git bundle up to 128 MiB.")
    }
    let review = try withRepository(for: request, input: input) { command, remote in
      try snapshot(request, using: command, remote: remote, id: UUID())
    }
    // The transfer owner unlinks its temporary file after prepare. Do not
    // retain a file name or any writable Git directory while awaiting approval.
    pending[review.id] = Pending(review: review, bundle: input)
    return review
  }

  public func discard(_ review: Review) async {
    pending.removeValue(forKey: review.id)
  }

  public func push(_ review: Review, cancelled: @Sendable () -> Bool = { false }) async throws {
    guard let item = pending.removeValue(forKey: review.id), item.review == review else {
      throw BrokerError("Review was changed, dismissed or already used.")
    }
    let request = review.request
    try withRepository(for: request, input: item.bundle) { command, remote in
      let current = try snapshot(request, using: command, remote: remote, id: review.id)
      guard review == current else {
        throw BrokerError("The account, branch or outgoing commits changed. Submit a new request.")
      }
      // snapshot has just proved FF ancestry (or branch absence). The
      // explicit lease only closes the race between that check and receive-pack.
      guard !cancelled() else { throw BrokerError("The client cancelled before dispatch.") }
      let ref = "refs/heads/" + request.branch
      do {
        _ = try command.git(
          [
            "push", "--porcelain", "--no-follow-tags", "--no-recurse-submodules",
            "--force-with-lease=\(ref):\(review.base ?? "")", remote, "\(request.head):\(ref)",
          ], error: "Git push did not confirm the update.")
      } catch {
        throw BrokerError(
          "Push not confirmed. Verify the remote branch and open PRs before any new request.",
          outcomeUnknown: true)
      }
    }
  }

  static func validate(_ request: PushRequest) throws {
    let parts = request.repository.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 2, String(parts[0]).matches("[A-Za-z0-9][A-Za-z0-9-]{0,38}"),
      String(parts[1]).matches("[A-Za-z0-9_.-]{1,100}"),
      parts[1] != ".", parts[1] != "..", !parts[1].lowercased().hasSuffix(".git"),
      request.branch.matches("[A-Za-z0-9][A-Za-z0-9._/-]{0,199}"), request.branch != "HEAD",
      request.head.matches("[a-f0-9]{40}")
    else {
      throw BrokerError("Invalid GitHub repository, branch or commit ID.")
    }
  }

  private func withRepository<T>(
    for request: PushRequest, input: FileHandle,
    _ body: (GitCommand, String) throws -> T
  ) throws -> T {
    let manager = FileManager.default
    let directory = manager.temporaryDirectory.appendingPathComponent("nod-" + UUID().uuidString)
    try manager.createDirectory(
      at: directory, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    defer { try? manager.removeItem(at: directory) }
    let git = GitCommand(directory: directory, localFixture: fixture != nil)
    _ = try git.git(["check-ref-format", "refs/heads/" + request.branch], error: "Invalid branch.")
    _ = try git.git(["init", "--quiet", "--bare", "--template=", "."], error: "Could not initialize the Git snapshot.")
    // Accept only one full HEAD bundle. Never clone the submitted repository
    // or interpret its refs, template, config, replacement objects or hooks.
    try input.seek(toOffset: 0)
    let prefix = try input.read(upToCount: 256) ?? Data()
    let suffix = "\(request.head) HEAD\n\n"
    let headers = ["# v2 git bundle\n", "# v3 git bundle\n@object-format=sha1\n"]
    guard let header = headers.map({ Data(($0 + suffix).utf8) }).first(where: { prefix.starts(with: $0) }) else {
      throw BrokerError("Expected a full HEAD bundle matching the requested commit.")
    }
    try input.seek(toOffset: UInt64(header.count))
    _ = try git.git(
      ["index-pack", "--stdin", "--strict", "--max-input-size=134217728"],
      input: input, error: "The Git pack is invalid or incomplete.")
    guard try git.git(["cat-file", "-t", request.head], error: "Missing commit.") == "commit\n" else {
      throw BrokerError("Expected a commit object.")
    }
    // Prove the graph is self-contained before consulting any remote refs.
    // An omitted ancestor must never disappear from the approval screen.
    _ = try git.git(
      ["fsck", "--connectivity-only", "--no-dangling", request.head],
      error: "The submitted history is incomplete.")
    let remote = fixture?.path ?? "git@github.com:\(request.repository).git"
    return try body(git, remote)
  }

  private func snapshot(_ request: PushRequest, using git: GitCommand, remote: String, id: UUID) throws -> Review {
    let account = try fixtureAccount?() ?? git.account()
    let heads = try git.git(["ls-remote", "--heads", remote], error: "Could not read the GitHub branches.")
    let ref = "refs/heads/" + request.branch
    var base: String?
    var tips = Set<String>()
    for line in heads.split(separator: "\n") {
      let pair = line.split(separator: "\t", maxSplits: 1)
      guard pair.count == 2, String(pair[0]).matches("[a-f0-9]{40}") else {
        throw BrokerError("Malformed remote branch list.")
      }
      let oid = String(pair[0])
      if pair[1] == ref { base = oid }
      tips.insert(oid)
    }
    var range = [request.head]
    if let base {
      _ = try git.git(
        ["merge-base", "--is-ancestor", base, request.head],
        error: "The remote tip is not an ancestor. Only fast-forward pushes are allowed.")
      range.append("^" + base)
    } else {
      // Exclude remote branch tips present in this full HEAD bundle.
      // Unknown tips may overstate the set, never silently hide commits.
      guard tips.count <= 2_000 else { throw BrokerError("Too many remote branches to review.") }
      let known = try localTips(tips.sorted(), using: git)
      if !known.isEmpty { range += ["--not"] + known }
    }
    let log = try git.git(
      [
        "log", "--no-show-signature", "--no-decorate", "--topo-order", "-z",
        "--format=%H%x00%s", "--max-count=101",
      ] + range + ["--"],
      error: "Could not determine outgoing commits.")
    let commits = try Self.parseCommits(log)
    guard commits.first?.id == request.head else { throw BrokerError("No new commits to push.") }
    return Review(id: id, request: request, account: account, base: base, commits: commits)
  }

  // Filter only the exclusion list. A missing object anywhere in the actual
  // history walk is still a hard failure. Batch reads avoid one process per ref.
  private func localTips(_ tips: [String], using git: GitCommand) throws -> [String] {
    guard !tips.isEmpty else { return [] }
    let path = git.directory.appendingPathComponent("remote-tips")
    try Data((tips.joined(separator: "\n") + "\n").utf8).write(to: path, options: .withoutOverwriting)
    let input = try FileHandle(forReadingFrom: path)
    defer { try? input.close() }
    let error = "Could not verify the remote branch tips."
    let types = try git.git(
      ["cat-file", "--batch-check=%(objectname) %(objecttype)"],
      input: input, error: error
    ).split(separator: "\n")
    guard types.count == tips.count else { throw BrokerError(error) }
    var commits: [String] = []
    for (tip, line) in zip(tips, types) {
      if line == tip + " commit" { commits.append(tip) } else if line != tip + " missing" { throw BrokerError(error) }
    }
    return commits
  }

  static func parseCommits(_ log: String) throws -> [Commit] {
    let fields = log.split(separator: "\0", omittingEmptySubsequences: false)
    guard fields.count % 2 == 1, fields.last == "" else { throw BrokerError("Invalid Git log.") }
    guard fields.count <= 201 else { throw BrokerError("Review limited to 100 outgoing commits.") }
    return try stride(from: 0, to: fields.count - 1, by: 2).map { offset in
      let oid = String(fields[offset]), subject = String(fields[offset + 1])
      guard oid.matches("[a-f0-9]{40}"), subject.utf8.count <= 1024,
        subject.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
      else {
        throw BrokerError("Commit subjects must be readable and at most 1024 bytes.")
      }
      return Commit(id: oid, subject: subject.isEmpty ? "(empty subject)" : subject)
    }
  }
}
