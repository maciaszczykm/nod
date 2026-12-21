import Foundation
import SwiftUI
import Testing
@testable import NodApp

@MainActor
struct AppTests {
  @Test func newReviewsOpenOnlyAClosedPopover() throws {
    let model = AppModel(demo: false, defaults: nil)
    let reviews = AppModel(demo: true).queue.pending
    var openings = [Int]()
    model.onReviewReady = { [weak model] in
      guard let model else { return }
      openings.append(model.queue.pending.count)
      model.visible = true
    }

    try #require(model.enqueuePrepared(reviews[0], ticketID: UUID()))
    try #require(model.enqueuePrepared(reviews[1], ticketID: UUID()))
    #expect(openings == [1])
    #expect(model.queue.selected == [reviews[0].id])
    model.toggleAll()
    model.visible = false
    #expect(!model.enqueuePrepared(reviews[0], ticketID: UUID()))
    #expect(openings == [1])
    try #require(model.enqueuePrepared(reviews[2], ticketID: UUID()))
    #expect(openings == [1, 3])
    #expect(model.queue.selected == [reviews[0].id, reviews[1].id])
    #expect(model.queue.active.isEmpty)
  }

  @Test func arrivalDuringApprovalLeavesBatchAlone() throws {
    let model = AppModel(demo: true)
    let samples = AppModel(demo: true)
    samples.addDemo()
    let next = try #require(samples.queue.pending.last)
    model.onReviewReady = { Issue.record("Opened during approval") }
    let original = model.queue.pending
    model.approve()
    defer { model.cancel() }
    try #require(model.enqueuePrepared(next, ticketID: UUID()))
    #expect(model.queue.active == original)
    #expect(!model.queue.selected.contains(next.id))
  }

  @Test func cancelThenApproveOnlyOriginalSelection() async throws {
    let model = AppModel(demo: true)
    model.visible = true
    #expect(model.queue.pending.count == 3)
    model.approve()
    model.cancel()
    model.toggle(model.queue.pending[0].id)
    model.approve()
    model.addDemo()
    #expect(model.queue.active.count == 2)
    try await Task.sleep(for: .milliseconds(2300))
    #expect(model.queue.history.count == 2)
    #expect(model.queue.pending.count == 2)
    #expect(model.queue.selected.isEmpty)
    #expect(model.nodCount == 1)
    #expect(model.statusTone == .success)
    #expect(!model.busy)
  }

  @Test func denyDoesNotAuthenticate() async throws {
    let model = AppModel(demo: true)
    model.toggleAll()
    model.approve()
    #expect(!model.busy)
    model.toggleAll()
    model.deny()
    try await Task.sleep(for: .milliseconds(100))
    #expect(model.queue.pending.isEmpty)
    #expect(model.queue.history.allSatisfy { $0.outcome == .denied })
    #expect(model.nodCount == 0)
  }

  @Test func shutdownCannotRaceApproval() async {
    let model = AppModel(demo: true)
    model.approve()
    #expect(!model.beginShutdown())
    model.cancel()
    #expect(model.statusTone == .warning)
    #expect(model.beginShutdown())
    model.approve()
    #expect(!model.busy)
    await model.finishShutdown()
    #expect(model.queue.history.isEmpty)
  }

  @Test func preferencesAreIsolatedAndAutoOpenIsOptional() throws {
    let name = "NodTests-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let live = AppModel(demo: false, defaults: defaults)
    live.preferences.autoOpen = false
    live.preferences.showHashes = false
    let restored = AppModel(demo: false, defaults: defaults)
    #expect(!restored.preferences.showHashes)
    restored.onReviewReady = { Issue.record("Opened with automatic opening disabled") }
    let demo = AppModel(demo: true, defaults: defaults)
    #expect(demo.preferences.autoOpen && demo.preferences.showHashes)
    demo.preferences.fullHashes = true
    #expect(!Preferences(defaults: defaults).fullHashes)
    #expect(restored.enqueuePrepared(demo.queue.pending[0], ticketID: UUID()))
    #expect(restored.queue.pending.count == 1)
    #expect(restored.hasNewReviewsWhileClosed)
    restored.visible = true
    #expect(!restored.hasNewReviewsWhileClosed)
    restored.visible = false
    #expect(!restored.hasNewReviewsWhileClosed)
    #expect(restored.enqueuePrepared(demo.queue.pending[1], ticketID: UUID()))
    #expect(restored.hasNewReviewsWhileClosed)
    #expect(restored.queue.selected == [demo.queue.pending[0].id])
  }

  @Test func nativeLayout() throws {
    let model = AppModel(demo: true)
    for scheme in [ColorScheme.light, .dark] {
      let view = NodPopover(model: model).environment(\.colorScheme, scheme)
      let renderer = ImageRenderer(content: view)
      let image = try #require(renderer.cgImage)
      #expect(image.width == 600)
      #expect(image.height >= 320 && image.height <= 640)
    }
  }
}
