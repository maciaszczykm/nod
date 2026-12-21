import Foundation

public enum Outcome: Equatable, Sendable {
  case pushed
  case denied
  case failed(String)
  case unknown(String)
}

public struct HistoryEntry: Identifiable, Sendable {
  public var id: UUID { review.id }
  public let batchID: UUID
  public let review: Review
  public let outcome: Outcome
  public let date: Date
}

/// Use a fresh, locally generated ID for each review. The coordinator owns
/// authentication and must discard callbacks from cancelled attempts.
public struct ReviewQueue: Sendable {
  public private(set) var pending: [Review] = []
  public private(set) var selected: Set<UUID> = []
  public private(set) var active: [Review] = []
  public private(set) var history: [HistoryEntry] = []

  private var batchID = UUID()
  private var autoSelect = true
  private static let historyLimit = 100

  public init() {}

  /// A target can have only one candidate head, including during a push.
  /// GitHub repository names are case insensitive. Git branch names are not.
  @discardableResult
  public mutating func enqueue(_ review: Review) -> Bool {
    let request = review.request
    guard !history.contains(where: { $0.id == review.id }),
      !pending.contains(where: {
        $0.id == review.id
          || ($0.request.branch == request.branch
            && $0.request.repository.lowercased() == request.repository.lowercased())
      })
    else { return false }

    pending.append(review)
    if autoSelect { selected.insert(review.id) }
    return true
  }

  /// Once the user can see a selection, no arrival may extend it.
  public mutating func sealSelection() {
    autoSelect = false
  }

  public mutating func toggle(_ id: UUID) {
    guard active.isEmpty, pending.contains(where: { $0.id == id }) else { return }
    autoSelect = false
    if selected.remove(id) == nil { selected.insert(id) }
  }

  public mutating func toggleAll() {
    guard active.isEmpty, !pending.isEmpty else { return }
    autoSelect = false
    selected = selected.count == pending.count ? [] : Set(pending.map(\.id))
  }

  /// The returned snapshot is the only set this operation may authorize.
  public mutating func begin() -> [Review] {
    guard active.isEmpty, !selected.isEmpty else { return [] }
    autoSelect = false
    batchID = UUID()
    active = pending.filter { selected.contains($0.id) }
    return active
  }

  public mutating func cancel() {
    active.removeAll()
  }

  public mutating func finish(_ id: UUID, outcome: Outcome) {
    guard let review = active.first(where: { $0.id == id }) else { return }
    withdraw(id)
    history.insert(HistoryEntry(batchID: batchID, review: review, outcome: outcome, date: Date()), at: 0)
    if history.count > Self.historyLimit { history.removeLast() }
  }

  public mutating func withdraw(_ id: UUID) {
    active.removeAll { $0.id == id }
    pending.removeAll { $0.id == id }
    selected.remove(id)
    if pending.isEmpty { autoSelect = true }
  }

  public mutating func clearHistory() {
    history.removeAll()
  }
}
