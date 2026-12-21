import Foundation
import SwiftUI
import Testing
@testable import NodApp

@MainActor
struct AppTests {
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

  @Test func nativeLayout() throws {
    let model = AppModel(demo: true)
    for scheme in [ColorScheme.light, .dark] {
      let view = NodPopover(model: model).environment(\.colorScheme, scheme)
      let renderer = ImageRenderer(content: view)
      let image = try #require(renderer.cgImage)
      #expect(image.width == 418)
      #expect(image.height >= 320 && image.height <= 640)
    }
  }
}
