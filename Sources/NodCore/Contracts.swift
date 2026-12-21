import Foundation

public struct PushRequest: Codable, Equatable, Sendable {
  public let repository: String  // owner/repo
  public let branch: String  // short local and destination name, always identical
  public let head: String  // full SHA-1
  public init(repository: String, branch: String, head: String) {
    self.repository = repository
    self.branch = branch
    self.head = head
  }
}

public struct Commit: Equatable, Sendable {
  public let id: String
  public let subject: String
  public init(id: String, subject: String) { self.id = id; self.subject = subject }
}

public struct Review: Identifiable, Equatable, Sendable {
  public let id: UUID
  public let request: PushRequest
  public let account: String
  public let base: String?  // nil means new branch
  public let commits: [Commit]  // newest first, includes head
  public init(id: UUID = UUID(), request: PushRequest, account: String, base: String?, commits: [Commit]) {
    self.id = id
    self.request = request
    self.account = account
    self.base = base
    self.commits = commits
  }
}
