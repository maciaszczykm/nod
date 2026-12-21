import AppKit
import SwiftUI
import Testing
@testable import NodApp

@MainActor
struct RenderTests {
  @Test func tabSizeStaysStable() async throws {
    func check(_ model: AppModel, _ name: String) throws {
      func render(_ tab: PopoverTab) throws -> CGImage {
        let view = NodPopover(model: model, initialTab: tab)
        return try #require(ImageRenderer(content: view).cgImage)
      }
      func footer(_ image: CGImage) throws -> Data {
        let rect = CGRect(x: 0, y: image.height - 36, width: image.width, height: 36)
        let crop = try #require(image.cropping(to: rect))
        return try #require(NSBitmapImageRep(cgImage: crop).representation(using: .png, properties: [:]))
      }
      let queue = try render(.queue)
      let history = try render(.history)
      #expect(queue.width == 418 && history.width == 418)
      #expect(queue.height == history.height && queue.height <= 640, "Tab heights differ for \(name)")
      // A stable outer size alone would miss content overflowing into the footer.
      let queueFooter = try footer(queue)
      let historyFooter = try footer(history)
      #expect(queueFooter == historyFooter, "Footer moved or was obscured for \(name)")
    }
    func denySelection(_ model: AppModel) async throws {
      model.deny()
      for _ in 0..<100 where model.busy { try await Task.sleep(for: .milliseconds(10)) }
      try #require(!model.busy)
    }

    try check(AppModel(demo: false), "empty")

    let model = AppModel(demo: true)
    try check(model, "pending only")
    model.toggle(model.queue.pending[0].id)
    try await denySelection(model)
    try #require(model.queue.history.count == 2)
    try check(model, "mixed")

    for _ in 0..<7 { model.addDemo() }
    if model.queue.selected.count != model.queue.pending.count { model.toggleAll() }
    try await denySelection(model)
    try #require(model.queue.history.count == 10)
    try check(model, "scrolling history")
    model.clearHistory()
    try check(model, "cleared")
  }

  @Test func samplesUseFictionalData() throws {
    let first = AppModel(demo: true)
    let second = AppModel(demo: true)
    for _ in 0..<5 {
      first.addDemo()
      second.addDemo()
    }
    #expect(first.queue.pending.count == 8)
    #expect(first.queue.pending.map(\.request) == second.queue.pending.map(\.request))
    for review in first.queue.pending {
      #expect(review.account == "example")
      #expect(review.request.repository.hasPrefix("example/"))
      #expect(review.request.head.count == 40)
    }
  }

  @Test func samplePanelAndMenu() throws {
    for option in ["--snapshot", "--snapshot-label"] {
      let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
      defer { try? FileManager.default.removeItem(at: path) }
      try Snapshots.write([option, path.path, "--sample"])
      let image = try #require(NSBitmapImageRep(data: Data(contentsOf: path)))
      #expect(image.pixelsWide == (option == "--snapshot" ? 836 : 480))
    }
  }
}
