import Foundation
import NodCore
import Testing

struct QueueTests {
  @Test func adjacentBatchesHaveDifferentIDs() {
    var q = ReviewQueue()
    for repo in ["one", "two"] {
      let item = review("example/" + repo)
      q.enqueue(item)
      _ = q.begin()
      q.finish(item.id, outcome: .pushed)
    }
    #expect(q.history.count == 2)
    #expect(Set(q.history.map(\.batchID)).count == 2)
  }

  private func review(
    _ repo: String, branch: String = "main", id: UUID = UUID(),
    head: String = String(repeating: "a", count: 40)
  ) -> Review {
    Review(
      id: id,
      request: PushRequest(repository: repo, branch: branch, head: head),
      account: "example",
      base: nil,
      commits: [Commit(id: head, subject: "Example change")])
  }

  @Test func rejectsCompetingHeadsAndDuplicateIDs() {
    var queue = ReviewQueue()
    let first = review("example/one")
    let replacement = review("Example/One", head: String(repeating: "b", count: 40))
    let otherBranch = review("example/one", branch: "Main")
    #expect(queue.enqueue(first) == true)
    #expect(queue.enqueue(first) == false)
    #expect(queue.enqueue(review("example/two", id: first.id)) == false)
    #expect(queue.enqueue(replacement) == false)
    #expect(queue.enqueue(otherBranch) == true)
    #expect(queue.begin() == [first, otherBranch])
    #expect(queue.enqueue(replacement) == false)
    queue.finish(first.id, outcome: .pushed)
    #expect(queue.enqueue(first) == false)
    #expect(queue.enqueue(replacement) == true)
    #expect(queue.selected == [otherBranch.id])
  }

  @Test func arrivalsCannotChangeFrozenBatch() {
    var queue = ReviewQueue()
    let a = review("example/a"), b = review("example/b"), c = review("example/c")
    queue.enqueue(a)
    queue.enqueue(b)
    let frozen = queue.begin()
    #expect(frozen == [a, b])
    queue.enqueue(c)
    queue.toggleAll()
    queue.toggle(c.id)
    #expect(queue.begin().isEmpty)
    #expect(queue.active == frozen)
    #expect(queue.pending == [a, b, c])
    #expect(queue.selected == [a.id, b.id])
    queue.finish(c.id, outcome: .pushed)
    #expect(queue.history.isEmpty)
    queue.finish(b.id, outcome: .failed("Remote changed"))
    #expect(queue.active == [a])
    queue.finish(a.id, outcome: .pushed)
    queue.finish(a.id, outcome: .unknown("Late response"))
    #expect(queue.history.map(\.review) == [a, b])
    #expect(queue.history.map(\.outcome) == [.pushed, .failed("Remote changed")])
    #expect(queue.pending == [c])
    #expect(queue.begin().isEmpty)
    queue.toggle(c.id)
    #expect(queue.begin() == [c])
  }

  @Test func visibleSelectionDoesNotExpandOnArrival() {
    var queue = ReviewQueue()
    let a = review("example/a"), b = review("example/b")
    queue.enqueue(a)
    queue.sealSelection()
    queue.enqueue(b)
    #expect(queue.selected == [a.id])
    #expect(queue.begin() == [a])
    queue.cancel()
    #expect(queue.selected == [a.id])
  }

  @Test func manualSelectionRemainsExplicitThroughCancellation() {
    var queue = ReviewQueue()
    let a = review("example/a"), b = review("example/b"), c = review("example/c")
    queue.enqueue(a)
    queue.toggle(a.id)
    queue.enqueue(b)
    #expect(queue.selected.isEmpty)
    #expect(queue.begin().isEmpty)
    queue.toggleAll()
    queue.enqueue(c)
    #expect(queue.begin() == [a, b])
    queue.cancel()
    queue.finish(a.id, outcome: .pushed)
    #expect(queue.history.isEmpty)
    #expect(queue.active.isEmpty)
    #expect(queue.selected == [a.id, b.id])
    queue.toggleAll()
    #expect(queue.selected == [a.id, b.id, c.id])
    queue.toggleAll()
    #expect(queue.selected.isEmpty)
  }

  @Test func withdrawalCannotAuthorizeReplacementOrResurrectOldRequest() {
    var queue = ReviewQueue()
    let a = review("example/a"), b = review("example/b"), replacement = review("example/a")
    queue.enqueue(a)
    queue.enqueue(b)
    #expect(queue.begin() == [a, b])
    queue.withdraw(a.id)
    #expect(queue.enqueue(replacement) == true)
    queue.finish(a.id, outcome: .pushed)
    #expect(queue.active == [b])
    #expect(queue.pending == [b, replacement])
    #expect(queue.selected == [b.id])
    queue.finish(b.id, outcome: .unknown("Connection lost"))
    #expect(queue.history.map(\.outcome) == [.unknown("Connection lost")])
    queue.withdraw(replacement.id)
    let fresh = review("example/new")
    queue.enqueue(fresh)
    #expect(queue.selected == [fresh.id])
  }

  @Test func historyIsBoundedAndIndependentOfCurrentBatch() {
    var queue = ReviewQueue()
    for index in 0...100 {
      let item = review("example/repo-\(index)")
      queue.enqueue(item)
      #expect(queue.begin() == [item])
      queue.finish(item.id, outcome: .denied)
    }
    #expect(queue.history.count == 100)
    #expect(queue.history.first?.review.request.repository == "example/repo-100")
    #expect(queue.history.last?.review.request.repository == "example/repo-1")
    let current = review("example/current")
    queue.enqueue(current)
    #expect(queue.begin() == [current])
    queue.clearHistory()
    #expect(queue.history.isEmpty)
    #expect(queue.active == [current])
    #expect(queue.pending == [current])
  }
}
