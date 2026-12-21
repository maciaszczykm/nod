import AppKit
import SwiftUI

/// The publishing path never starts the live model or reads an inbox.
@MainActor
enum Snapshots {
  static func write(_ args: [String]) throws {
    let options = Set(args.dropFirst(2))
    guard args.count >= 2, !args[1].hasPrefix("--"),
      options.isSubset(of: ["--sample", "--dark", "--light", "--partial", "--waiting"])
    else {
      throw CocoaError(.fileWriteInvalidFileName)
    }
    let url = URL(fileURLWithPath: args[1])
    if args[0] == "--snapshot-label" {
      let menu = HStack(spacing: 0) {
        ForEach([false, true], id: \.self) { dark in
          HStack(spacing: 24) {
            RiseMark(nodCount: 0).frame(width: 20, height: 15)
            HStack(spacing: 4) {
              RiseMark(nodCount: 0).frame(width: 20, height: 15)
              Text("3").font(.system(size: 13, weight: .medium))
            }
          }
          .frame(width: 120, height: 36)
          .foregroundStyle(dark ? Color.white : Color.black)
          .background(dark ? Color(white: 0.16) : Color(white: 0.92))
        }
      }
      try render(menu, to: url)
      return
    }
    let model = AppModel(demo: true)
    if options.contains("--partial") { model.toggle(model.queue.pending[1].id) }
    if options.contains("--waiting") { model.approve() }
    defer { model.cancel() }
    let light = options.contains("--light")
    let view = NodPopover(model: model)
      .environment(\.colorScheme, light ? .light : .dark)
      .background(light ? Color(white: 0.97) : Color(red: 0.14, green: 0.16, blue: 0.20))
      .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    try render(view, to: url)
  }

  private static func render(_ view: some View, to url: URL) throws {
    let renderer = ImageRenderer(content: view)
    renderer.scale = 2
    guard let image = renderer.cgImage,
      let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    else {
      throw CocoaError(.fileWriteUnknown)
    }
    try png.write(to: url, options: .atomic)
  }
}
