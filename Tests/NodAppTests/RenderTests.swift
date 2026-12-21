import AppKit
import SwiftUI
import Testing
@testable import NodApp

@MainActor
struct RenderTests {
  @Test func emptyStateTextStaysAligned() throws {
    let model = AppModel(demo: false)
    func textRows(_ tab: PopoverTab) throws -> [Int] {
      let view = NodPopover(model: model, initialTab: tab)
      let renderer = ImageRenderer(content: view)
      renderer.scale = 2
      let image = try #require(renderer.cgImage)
      let width = image.width
      let height = image.height
      let context = try #require(
        CGContext(
          data: nil, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue))
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
      // Find the two lines of text below the seal and above the footer.
      var lines = [Int]()
      var previous = false
      for y in (height / 2)..<(height - 100) {
        let row = UnsafeBufferPointer(start: pixels + y * width, count: width)
        let painted = row.contains { $0 > 64 }
        if painted && !previous { lines.append(y) }
        previous = painted
      }
      return lines
    }
    let queue = try textRows(.queue)
    let history = try textRows(.history)
    try #require(queue.count == 2 && history.count == 2)
    // Different glyphs can extend one Retina pixel above the same baseline.
    for (left, right) in zip(queue, history) {
      #expect(abs(left - right) <= 1)
    }
  }

  @Test func tabSizeStaysStable() async throws {
    func check(_ model: AppModel, _ name: String, sharedRow: Bool = false) throws {
      func render(_ tab: PopoverTab) throws -> CGImage {
        let view = NodPopover(model: model, initialTab: tab)
        return try #require(ImageRenderer(content: view).cgImage)
      }
      func region(_ image: CGImage, _ rect: CGRect) throws -> Data {
        let crop = try #require(image.cropping(to: rect))
        return try #require(NSBitmapImageRep(cgImage: crop).representation(using: .png, properties: [:]))
      }
      let queue = try render(.queue)
      let history = try render(.history)
      #expect(queue.width == 418 && history.width == 418)
      #expect(queue.height == history.height && queue.height <= 640, "Tab heights differ for \(name)")
      // A stable outer size alone would miss content overflowing into the footer.
      let footer = CGRect(x: 0, y: queue.height - 36, width: queue.width, height: 36)
      let queueFooter = try region(queue, footer)
      let historyFooter = try region(history, footer)
      #expect(queueFooter == historyFooter, "Footer moved or was obscured for \(name)")
      if sharedRow {
        // With the status banner present, both tabs show the same latest decision here.
        let row = CGRect(x: 24, y: 145, width: 370, height: 76)
        let latest = try region(queue, row)
        let first = try region(history, row)
        #expect(latest == first)
      }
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

    model.toggleAll()
    try await denySelection(model)
    try check(model, "recent", sharedRow: true)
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
