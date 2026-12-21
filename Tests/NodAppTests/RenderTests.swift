import AppKit
import SwiftUI
import Testing
@testable import NodApp

@MainActor
struct RenderTests {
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
