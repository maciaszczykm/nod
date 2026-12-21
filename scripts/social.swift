// Draws the picture GitHub shows when the repository is shared, 1280×640, and writes assets/social.png.
// It is made from the icon and the screenshot there, so redo that first if the panel changed.
// Usage: swift scripts/social.swift

import AppKit

let assets = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .appendingPathComponent("assets")
let panel = NSImage(contentsOf: assets.appendingPathComponent("screenshot.png"))!
let icon = NSImage(contentsOf: assets.appendingPathComponent("AppIcon.icns"))!
let bitmap = NSBitmapImageRep(
  bitmapDataPlanes: nil, pixelsWide: 1280, pixelsHigh: 640, bitsPerSample: 8, samplesPerPixel: 4,
  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
NSGraphicsContext.current!.imageInterpolation = .high
NSGradient(
  starting: NSColor(srgbRed: 0.17, green: 0.21, blue: 0.28, alpha: 1),
  ending: NSColor(srgbRed: 0.08, green: 0.09, blue: 0.13, alpha: 1))!
  .draw(in: NSRect(x: 0, y: 0, width: 1280, height: 640), angle: -70)

func text(_ string: String, _ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor, x: CGFloat, y: CGFloat) {
  string.draw(
    at: NSPoint(x: x, y: y),
    withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color])
}
let honey = NSColor(srgbRed: 1, green: 0.71, blue: 0.33, alpha: 1)
let soft = NSColor(white: 1, alpha: 0.72)

icon.draw(in: NSRect(x: 62, y: 428, width: 150, height: 150))
text("Nod", 96, .bold, .white, x: 76, y: 308)
text("Review GitHub pushes", 42, .semibold, .white, x: 80, y: 238)
text("from your Mac’s menu bar", 42, .semibold, .white, x: 80, y: 186)
text("Approve one or several with Touch ID", 28, .regular, honey, x: 80, y: 128)
text("macOS 14+    /    Open source", 19, .regular, soft, x: 80, y: 52)

let width = min(600, 560 * panel.size.width / panel.size.height)
let height = width * panel.size.height / panel.size.width
panel.draw(in: NSRect(x: 1280 - width - 40, y: (640 - height) / 2, width: width, height: height))
NSGraphicsContext.current!.flushGraphics()
try bitmap.representation(using: .png, properties: [:])!.write(to: assets.appendingPathComponent("social.png"))
