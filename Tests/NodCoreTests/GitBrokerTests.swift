import Foundation
import Testing
@testable import NodCore

private final class LocalGit {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  var remote: URL { root.appendingPathComponent("remote.git") }
  var bundle: URL { root.appendingPathComponent("snapshot.bundle") }
  init() throws {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    try git("init", "--quiet", "--template=", "-b", "main")
    try git("init", "--quiet", "--template=", "--bare", remote.path)
    try commit("Initial")
  }
  deinit { try? FileManager.default.removeItem(at: root) }

  @discardableResult func git(_ args: String...) throws -> String {
    let git = Process(), pipe = Pipe()
    git.currentDirectoryURL = root
    git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    git.environment = [
      "PATH": "/usr/bin:/bin", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
      "HOME": root.path, "GIT_ALLOW_PROTOCOL": "file",
      "GIT_AUTHOR_NAME": "Fixture", "GIT_COMMITTER_NAME": "Fixture",
      "GIT_AUTHOR_EMAIL": "test@example.com", "GIT_COMMITTER_EMAIL": "test@example.com",
    ]
    git.arguments = args
    git.standardOutput = pipe
    try git.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    git.waitUntilExit()
    guard git.terminationStatus == 0 else { throw BrokerError("Fixture Git failed") }
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
  }
  func commit(_ subject: String) throws { try git("commit", "-q", "--allow-empty", "-m", subject) }
  func snapshot(_ branch: String = "main") throws -> PushRequest {
    try git("bundle", "create", bundle.path, "HEAD")
    return try PushRequest(repository: "example/project", branch: branch, head: git("rev-parse", "HEAD"))
  }
  func send() throws { try git("push", "--quiet", remote.path, "HEAD:refs/heads/main") }
  func remoteHead() throws -> String { try git("--git-dir=" + remote.path, "rev-parse", "refs/heads/main") }
}

struct GitBrokerTests {
  @Test func clientCancellationStopsDispatch() async throws {
    let repo = try LocalGit()
    let broker = GitBroker(fixture: repo.remote) { "example" }
    let request = try repo.snapshot()
    let review = try await broker.prepare(request, bundle: repo.bundle)
    await #expect(throws: BrokerError.self) { try await broker.push(review, cancelled: { true }) }
    #expect(try repo.git("ls-remote", repo.remote.path).isEmpty)
  }

  @Test func importsPinnedHeadAndPushesOnce() async throws {
    let repo = try LocalGit()
    let broker = GitBroker(fixture: repo.remote) { "example" }
    let first = try repo.snapshot()
    let created = try await broker.prepare(first, bundle: repo.bundle)
    #expect(created.base == nil)
    #expect(created.commits == [Commit(id: first.head, subject: "Initial")])
    try await broker.push(created)
    try repo.commit("Second")
    try repo.commit("Third")
    let requested = try repo.snapshot()
    let ready = try await broker.prepare(requested, bundle: repo.bundle)
    #expect(ready.base == first.head)
    #expect(ready.commits.map(\.subject) == ["Third", "Second"])
    try FileManager.default.removeItem(at: repo.bundle)
    try repo.commit("Later edit")
    try await broker.push(ready)
    #expect(try repo.remoteHead() == requested.head)
    await #expect(throws: BrokerError.self) { try await broker.push(ready) }
  }

  @Test func newBranchExcludesPublishedAncestorsAndCannotBeForged() async throws {
    let repo = try LocalGit()
    let broker = GitBroker(fixture: repo.remote) { "example" }
    try repo.send()
    try repo.commit("Feature")
    let request = try repo.snapshot("feature/item")
    let ready = try await broker.prepare(request, bundle: repo.bundle)
    #expect(ready.commits.map(\.subject) == ["Feature"])
    let fake = Review(id: ready.id, request: request, account: "changed", base: nil, commits: ready.commits)
    await #expect(throws: BrokerError.self) { try await broker.push(fake) }
    let other = try await broker.prepare(request, bundle: repo.bundle)
    await broker.discard(other)
    await #expect(throws: BrokerError.self) { try await broker.push(other) }
    #expect(try repo.git("ls-remote", repo.remote.path, "refs/heads/feature/item").isEmpty)
  }

  @Test func incompleteBundleRejectedEvenIfMissingAncestorIsRemoteTag() async throws {
    let repo = try LocalGit()
    let broker = GitBroker(fixture: repo.remote) { "example" }
    try repo.git("push", "-q", repo.remote.path, "HEAD:refs/tags/previous")
    try Data("new content".utf8).write(to: repo.root.appendingPathComponent("file"))
    try repo.git("add", "file")
    try repo.commit("Child")
    let requested = try repo.snapshot("topic")
    try repo.git("bundle", "create", repo.bundle.path, "HEAD", "^HEAD^")
    let partial = try Data(contentsOf: repo.bundle)
    let pack = try #require(partial.range(of: Data("\n\nPACK".utf8)))
    // Remove the declared prerequisite, keeping the partial payload unchanged.
    let header = Data("# v2 git bundle\n\(requested.head) HEAD\n\n".utf8)
    try (header + partial[(pack.lowerBound + 2)...]).write(to: repo.bundle)
    await #expect(throws: BrokerError.self) {
      try await broker.prepare(requested, bundle: repo.bundle)
    }
    #expect(try repo.git("ls-remote", "--heads", repo.remote.path).isEmpty)
  }

  @Test func unrelatedRemoteBranchOutsideBundleIsNotARequiredAncestor() async throws {
    let repo = try LocalGit()
    let broker = GitBroker(fixture: repo.remote) { "example" }
    try repo.send()
    try repo.git("switch", "-q", "-c", "sibling")
    try repo.commit("Remote-only change")
    try repo.git("push", "-q", repo.remote.path, "HEAD:refs/heads/sibling")
    try repo.git("switch", "-q", "main")
    try repo.commit("Feature")
    let requested = try repo.snapshot("topic")
    let review = try await broker.prepare(requested, bundle: repo.bundle)
    #expect(review.commits == [Commit(id: requested.head, subject: "Feature")])
    try await broker.push(review)
    #expect(try repo.git("--git-dir=" + repo.remote.path, "rev-parse", "refs/heads/topic") == requested.head)
  }

  @Test func rejectsRemoteAndAccountDrift() async throws {
    let repo = try LocalGit()
    let broker = GitBroker(fixture: repo.remote) { "example" }
    let original = try repo.git("rev-parse", "HEAD")
    try repo.send()
    try repo.commit("Future base")
    let middle = try repo.git("rev-parse", "HEAD")
    try repo.commit("Approved head")
    let request = try repo.snapshot()
    let review = try await broker.prepare(request, bundle: repo.bundle)
    #expect(review.base == original)
    try repo.git("push", "-q", repo.remote.path, middle + ":refs/heads/main")
    await #expect(throws: BrokerError.self) { try await broker.push(review) }
    #expect(try repo.remoteHead() == middle)
    let signal = repo.root.appendingPathComponent("changed")
    let switched = GitBroker(fixture: repo.remote) {
      FileManager.default.fileExists(atPath: signal.path) ? "other" : "example"
    }
    let second = try await switched.prepare(request, bundle: repo.bundle)
    try Data().write(to: signal)
    await #expect(throws: BrokerError.self) { try await switched.push(second) }
    #expect(try repo.remoteHead() == middle)
  }

  @Test func rejectsRewindUntrustedBundleAndMalformedRefs() async throws {
    let repo = try LocalGit()
    let broker = GitBroker(fixture: repo.remote) { "example" }
    let old = try repo.snapshot()
    try repo.commit("Newer")
    try repo.send()
    await #expect(throws: BrokerError.self) { try await broker.prepare(old, bundle: repo.bundle) }
    let current = try repo.remoteHead()
    let wrongHead = PushRequest(repository: old.repository, branch: "new", head: current)
    await #expect(throws: BrokerError.self) { try await broker.prepare(wrongHead, bundle: repo.bundle) }
    try Data("invalid".utf8).write(to: repo.bundle)
    await #expect(throws: BrokerError.self) { try await broker.prepare(old, bundle: repo.bundle) }
    for name in ["-user/x", "org/name.git", "org/../name", "org/repo\n", "user@host:red"] {
      #expect(throws: BrokerError.self) {
        try GitBroker.validate(PushRequest(repository: name, branch: "main", head: old.head))
      }
    }
    for branch in ["-f", "main:other", "x\ny", "refs/../heads", "name.lock"] {
      let item = PushRequest(repository: old.repository, branch: branch, head: old.head)
      await #expect(throws: BrokerError.self) { try await broker.prepare(item, bundle: repo.bundle) }
    }
  }

  @Test func snapshotCannotBeAlteredWhileAwaitingApproval() async throws {
    let repo = try LocalGit()
    let broker = GitBroker(fixture: repo.remote) { "example" }
    let request = try repo.snapshot()
    try repo.git("bundle", "create", "--version=3", repo.bundle.path, "HEAD")
    let ready = try await broker.prepare(request, bundle: repo.bundle)
    let file = try FileHandle(forWritingTo: repo.bundle)
    try file.truncate(atOffset: 80)
    try file.close()
    await #expect(throws: BrokerError.self) { try await broker.push(ready) }
    #expect(try repo.git("ls-remote", repo.remote.path).isEmpty)
  }

  @Test func unconfirmedUpdateIsNotRetried() async throws {
    let repo = try LocalGit()
    // Git refuses updates to a checked-out branch in a non-bare repository.
    let remote = repo.root.appendingPathComponent("checked-out")
    try repo.git("init", "--quiet", "--template=", "-b", "main", remote.path)
    let broker = GitBroker(fixture: remote) { "example" }
    let review = try await broker.prepare(repo.snapshot(), bundle: repo.bundle)
    do {
      try await broker.push(review)
      Issue.record("Expected an unconfirmed update")
    } catch let failure as BrokerError {
      #expect(failure.outcomeUnknown)
    }
    await #expect(throws: BrokerError.self) { try await broker.push(review) }
  }

  @Test func identityAndCommitParsingFailClosed() throws {
    let suffix = "! You've successfully authenticated, but GitHub does not provide shell access.\n"
    #expect(try GitCommand.parseGreeting("Hi alice" + suffix) == "alice")
    #expect(throws: BrokerError.self) { try GitCommand.parseGreeting("Hi alice/deploy" + suffix) }
    #expect(throws: BrokerError.self) { try GitCommand.parseGreeting("Permission denied") }
    let oid = String(repeating: "a", count: 40)
    #expect(throws: BrokerError.self) { try GitBroker.parseCommits(oid + "\0spoof\u{202e}!\0") }
    #expect(throws: BrokerError.self) {
      try GitBroker.parseCommits(String(repeating: oid + "\0test\0", count: 101))
    }
  }
}
