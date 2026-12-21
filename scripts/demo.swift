// Joins pictures of the panel into the README's animation, an animated PNG that repeats.
// Usage: swift scripts/demo.swift <out.png> <frame.png>... (`just demo` renders the frames)

import AppKit
import ImageIO
import UniformTypeIdentifiers

let hold = 2.5
let paths = Array(CommandLine.arguments.dropFirst())
guard paths.count > 2 else { fatalError("Give the picture to write and at least two frames") }
let frames = paths.dropFirst().map { path in
  NSBitmapImageRep(data: FileManager.default.contents(atPath: path)!)!.cgImage!
}
// The panel's height follows its content, so each frame goes at the top of the tallest one's canvas.
let width = frames.map(\.width).max()! / 2
let height = frames.map(\.height).max()! / 2
let out = URL(fileURLWithPath: paths[0]) as CFURL
let file = CGImageDestinationCreateWithURL(out, UTType.png.identifier as CFString, frames.count, nil)!
CGImageDestinationSetProperties(
  file, [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGLoopCount: 0]] as CFDictionary)
let cycle = frames
for (index, frame) in cycle.enumerated() {
  let secondsPerFrame = (index == 0 || index == frames.count - 1) ? hold : 1.5
  let canvas = CGContext(
    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  // Bilinear sampling halves Retina frames without blurring adjacent divider pixels.
  canvas.interpolationQuality = .low
  canvas.draw(frame, in: CGRect(x: 0, y: height - frame.height / 2, width: frame.width / 2, height: frame.height / 2))
  CGImageDestinationAddImage(
    file, canvas.makeImage()!,
    [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: secondsPerFrame]] as CFDictionary)
}
guard CGImageDestinationFinalize(file) else { fatalError("Could not write \(paths[0])") }
