import AppKit
import NodCore
import ServiceManagement
import SwiftUI
import Testing
@testable import NodApp

/// Counts visible differences. Antialiasing can vary slightly with the panel height and display.
func changedPixels(_ left: CGImage, _ right: CGImage) throws -> Int {
  func bytes(_ image: CGImage) throws -> [UInt8] {
    var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
    try data.withUnsafeMutableBytes { buffer in
      let context = try #require(
        CGContext(
          data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
          bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return data
  }
  try #require(left.width == right.width && left.height == right.height)
  let (first, second) = (try bytes(left), try bytes(right))
  return stride(from: 0, to: first.count, by: 4).count { pixel in
    (pixel..<(pixel + 4)).contains { abs(Int(first[$0]) - Int(second[$0])) > 16 }
  }
}

@MainActor
struct RenderTests {
  @Test func emptyStateTextStaysAligned() throws {
    let model = AppModel(demo: false, defaults: nil)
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
          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
      // Find the two lines of text below the seal, excluding the sidebar.
      var lines = [Int]()
      var previous = false
      for y in (height / 2)..<height {
        let row = UnsafeBufferPointer(start: pixels + y * width + 140, count: width - 140)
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

  @Test func tabHeightFollowsVisibleContent() async throws {
    @discardableResult
    func check(_ model: AppModel, _ name: String, sharedRow: Bool = false) throws -> Int {
      func render(_ tab: PopoverTab) throws -> CGImage {
        let view = NodPopover(model: model, initialTab: tab)
        return try #require(ImageRenderer(content: view).cgImage)
      }
      let queue = try render(.queue)
      let history = try render(.history)
      #expect(queue.width == 600 && history.width == 600)
      #expect(queue.height <= 640 && history.height <= 640, "Popover too tall for \(name)")
      // Quit stays pinned at the bottom of the rail across tabs.
      func quitIcon(_ image: CGImage) throws -> CGImage {
        try #require(image.cropping(to: CGRect(x: 8, y: image.height - 42, width: 35, height: 34)))
      }
      let moved = try changedPixels(quitIcon(queue), quitIcon(history))
      #expect(moved < 20, "Quit obscured for \(name), \(moved) pixels differ")
      if sharedRow {
        // A few antialiased pixels can differ when rendering at different heights.
        let row = CGRect(x: 66, y: 45, width: 510, height: 72)
        let latest = NSBitmapImageRep(cgImage: try #require(queue.cropping(to: row)))
        let first = NSBitmapImageRep(cgImage: try #require(history.cropping(to: row)))
        var differences = 0
        for y in 0..<latest.pixelsHigh {
          for x in 0..<latest.pixelsWide where latest.colorAt(x: x, y: y) != first.colorAt(x: x, y: y) {
            differences += 1
          }
        }
        #expect(differences < 20)
      }
      return queue.height - history.height
    }
    func denySelection(_ model: AppModel) async throws {
      model.deny()
      for _ in 0..<100 where model.busy { try await Task.sleep(for: .milliseconds(10)) }
      try #require(!model.busy)
    }

    let empty = try check(AppModel(demo: false, defaults: nil), "empty")
    #expect(empty == 0)
    for demo in [false, true] {
      let model = AppModel(demo: demo, defaults: nil)
      if demo {
        try await denySelection(model)
        model.clearHistory()
      }
      try #require(model.queue.pending.isEmpty && model.queue.history.isEmpty)
      for tab in [PopoverTab.queue, .history, .settings] {
        let image = try #require(ImageRenderer(content: NodPopover(model: model, initialTab: tab)).cgImage)
        #expect(image.height == 304, "Empty panel resizes on \(tab)")
      }
    }

    let model = AppModel(demo: true)
    let pending = try check(model, "pending only")
    #expect(pending > 0)
    model.toggle(model.queue.pending[0].id)
    try await denySelection(model)
    try #require(model.queue.history.count == 2)
    try check(model, "mixed")

    model.toggleAll()
    try await denySelection(model)
    let recent = try check(model, "recent", sharedRow: true)
    #expect(recent < 0)
    for _ in 0..<7 { model.addDemo() }
    if model.queue.selected.count != model.queue.pending.count { model.toggleAll() }
    try await denySelection(model)
    try #require(model.queue.history.count == 10)
    try check(model, "scrolling history")
    model.clearHistory()
    let cleared = try check(model, "cleared")
    #expect(cleared == 0)
  }

  @Test func twoCompletedPushesFitWithLongerHistory() async throws {
    let model = AppModel(demo: true)
    model.addDemo()
    for review in model.queue.pending.suffix(2) { model.toggle(review.id) }
    model.deny()
    for _ in 0..<100 where model.busy { try await Task.sleep(for: .milliseconds(10)) }
    try #require(!model.busy)
    model.toggleAll()
    model.approve()
    for _ in 0..<300 where model.busy { try await Task.sleep(for: .milliseconds(10)) }
    try #require(model.queue.pending.isEmpty && model.queue.history.count == 4)
    for scheme in [ColorScheme.light, .dark] {
      let panel = NodPopover(model: model).environment(\.colorScheme, scheme)
      let image = try #require(ImageRenderer(content: panel).cgImage)
      #expect(image.height == 304)
    }
  }

  // Check flat runs rather than comparing glyph rasterization across macOS versions.
  @Test func ayuPanelEdgesAndScrollingFooter() throws {
    let model = AppModel(demo: true)
    func render() throws -> NSBitmapImageRep {
      let renderer = ImageRenderer(content: NodPopover(model: model))
      renderer.scale = 2
      // Normalize native channel order through the same PNG path as the public snapshots.
      let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
      let data = try #require(bitmap.representation(using: .png, properties: [:]))
      return try #require(NSBitmapImageRep(data: data))
    }
    func rgb(_ image: NSBitmapImageRep, _ x: Int, _ y: Int) -> Int {
      var pixel = [Int](repeating: 0, count: 4)
      image.getPixel(&pixel, atX: x, y: y)
      return pixel[0] << 16 | pixel[1] << 8 | pixel[2]
    }
    let panel = try render()
    try #require(panel.pixelsWide == 1200 && panel.pixelsHigh == 720)
    let divider = 0x262C37
    for y in [232, 233, 418, 419] {
      #expect(rgb(panel, 145, y) == 0x0D1017)
      #expect((146..<1160).allSatisfy { rgb(panel, $0, y) == divider })
      #expect(rgb(panel, 1160, y) == 0x0D1017)
    }
    model.toggle(model.queue.pending[1].id)
    model.approve()
    let waiting = try render()
    model.cancel()
    // The fingerprint animation must not tint the rule above it.
    #expect((106..<1198).allSatisfy { rgb(waiting, $0, 419) == divider })
    for _ in 0..<5 { model.addDemo() }
    if model.queue.selected.count != model.queue.pending.count { model.toggleAll() }
    model.preferences.fullHashes = true
    let scrolling = try render()
    #expect(scrolling.pixelsHigh > panel.pixelsHigh && scrolling.pixelsHigh <= 1280)
    for image in [panel, scrolling] {
      let h = image.pixelsHigh
      #expect((2..<(h - 2)).allSatisfy { rgb(image, 106, $0) == divider && rgb(image, 107, $0) == divider })
      for y in [h - 116, h - 115] {
        #expect((106..<1198).allSatisfy { rgb(image, $0, y) == divider })
        #expect(rgb(image, 1198, y) == 0x2F3137)
      }
      #expect(rgb(image, 600, h - 1) == 0x2F3137)
      // The amber primary action stays visible even when the list scrolls.
      #expect(rgb(image, 1146, h - 44) == 0xFFB454)
    }
  }

  @Test func singleRequestKeepsActionsVisible() async throws {
    let model = AppModel(demo: true)
    model.visible = true
    model.toggle(model.queue.pending[2].id)
    model.deny()
    for _ in 0..<100 where model.busy { try await Task.sleep(for: .milliseconds(10)) }
    try #require(model.queue.pending.count == 1)
    model.toggleAll()
    func footer(_ source: AppModel, denying: Bool = false) throws -> NSBitmapImageRep {
      let view = NodPopover(model: source, confirmingDeny: denying)
      let image = try #require(ImageRenderer(content: view).cgImage)
      let bitmap = NSBitmapImageRep(cgImage: image)
      let data = try #require(bitmap.representation(using: .png, properties: [:]))
      return try #require(NSBitmapImageRep(data: data))
    }
    func contains(_ panel: NSBitmapImageRep, _ color: Int, x: Range<Int>) -> Bool {
      var pixel = [Int](repeating: 0, count: 4)
      for y in (panel.pixelsHigh - 46)..<(panel.pixelsHigh - 12) {
        for column in x {
          panel.getPixel(&pixel, atX: column, y: y)
          if (pixel[0] << 16 | pixel[1] << 8 | pixel[2]) == color { return true }
        }
      }
      return false
    }
    let single = AppModel(demo: false, defaults: nil)
    try #require(single.enqueuePrepared(model.queue.pending[0], ticketID: UUID()))
    let initial = try footer(single)
    #expect(contains(initial, 0xFFB454, x: 470..<580))
    let pending = try footer(model)
    #expect(contains(pending, 0xFFB454, x: 470..<580))
    let denying = try footer(model, denying: true)
    #expect(contains(denying, 0xF07178, x: 470..<580))
    #expect(contains(denying, 0x232A34, x: 350..<470))
    model.approve()
    defer { model.cancel() }
    let waiting = try footer(model)
    #expect(contains(waiting, 0x262C37, x: 70..<140))
  }

  @Test func singleRequestHasEvenPadding() throws {
    for count in [1, 3] {
      let model = AppModel(demo: false, defaults: nil)
      let commits = (0..<count).map { Commit(id: String(format: "%040x", $0 + 1), subject: "Update entry \($0)") }
      let request = PushRequest(repository: "example/garden", branch: "main", head: commits[0].id)
      let review = Review(request: request, account: "example", base: nil, commits: commits)
      try #require(model.enqueuePrepared(review, ticketID: UUID()))
      let image = NSBitmapImageRep(cgImage: try #require(ImageRenderer(content: NodPopover(model: model)).cgImage))
      // Look for text between the outline and the footer rule.
      let end = image.pixelsHigh - 58
      let rows = (1..<end).filter { y in
        (66..<580).contains { (image.colorAt(x: $0, y: y)?.brightnessComponent ?? 0) > 0.4 }
      }
      let top = try #require(rows.first) - 1
      let bottom = end - (try #require(rows.last)) - 1
      #expect(abs(top - bottom) <= 6, "Uneven padding with \(count) commits, \(top) above and \(bottom) below")
    }
  }

  @Test func largeRequestsLeaveRoomForOtherDestinations() throws {
    func height(_ count: Int) throws -> Int {
      let model = AppModel(demo: false, defaults: nil)
      let commits = (0..<count).map { Commit(id: String(format: "%040x", $0 + 1), subject: "Update entry \($0)") }
      let request = PushRequest(repository: "example/garden", branch: "main", head: commits[0].id)
      let review = Review(request: request, account: "example", base: nil, commits: commits)
      try #require(model.enqueuePrepared(review, ticketID: UUID()))
      let next = AppModel(demo: true).queue.pending[1]
      try #require(model.enqueuePrepared(next, ticketID: UUID()))
      #expect(model.queue.selected.count == 2)
      return try #require(ImageRenderer(content: NodPopover(model: model)).cgImage).height
    }
    let five = try height(5)
    let six = try height(6)
    #expect(six > five)
    #expect(try height(100) == six)
  }

  @Test func longBranchUsesMoreLinesWithoutWideningPopover() throws {
    func render(_ branch: String) throws -> CGImage {
      let model = AppModel(demo: false, defaults: nil)
      for (index, sample) in AppModel(demo: true).queue.pending.prefix(2).enumerated() {
        let request = PushRequest(repository: sample.request.repository, branch: branch, head: sample.request.head)
        let review = Review(request: request, account: "example-\(index)", base: sample.base, commits: sample.commits)
        try #require(model.enqueuePrepared(review, ticketID: UUID()))
      }
      return try #require(ImageRenderer(content: NodPopover(model: model)).cgImage)
    }
    let short = try render("main")
    let long = try render("feature/" + String(repeating: "long-branch-", count: 8) + "export")
    #expect(long.width == short.width)
    #expect(long.height > short.height)
    #expect(long.height <= 640)
  }

  @Test func loginStatusShowsApprovalAndErrorGuidance() throws {
    func height(_ status: SMAppService.Status, error: String? = nil) throws -> Int {
      let row = LoginStatusRow(status: status, error: error) { _ in
        Issue.record("Rendering should never change login items")
      }.frame(width: 507)
      return try #require(ImageRenderer(content: row).cgImage).height
    }
    let normal = try height(.enabled)
    #expect(try height(.notRegistered) == normal)
    #expect(try height(.requiresApproval) > normal)
    #expect(try height(.notRegistered, error: "Could not change launch at login.") > normal)
  }

  @Test func settingsSwitchesKeepTheirRightEdge() throws {
    let model = AppModel(demo: true)
    for showHashes in [true, false] {
      model.preferences.showHashes = showHashes
      let panel = NodPopover(model: model, initialTab: .settings)
      let image = try #require(ImageRenderer(content: panel).cgImage)
      #expect(image.width == 600 && image.height == 304)
      let bitmap = NSBitmapImageRep(cgImage: image)
      for y in [77, 140, 203, 266] {
        let surface = try #require(bitmap.colorAt(x: 530, y: y))
        #expect(bitmap.colorAt(x: 547, y: y) != surface)
        #expect(bitmap.colorAt(x: 578, y: y) != surface)
        #expect(bitmap.colorAt(x: 581, y: y) == surface)
      }
    }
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
      #expect(review.commits.first?.id == review.request.head)
    }
  }

  @Test func samplePanelAndMenu() throws {
    for option in ["--snapshot", "--snapshot-label"] {
      let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
      defer { try? FileManager.default.removeItem(at: path) }
      try Snapshots.write([option, path.path, "--sample"])
      let image = try #require(NSBitmapImageRep(data: Data(contentsOf: path)))
      #expect(image.pixelsWide == (option == "--snapshot" ? 1200 : 480))
    }
  }
}
