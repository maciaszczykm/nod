// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "Nod",
  platforms: [.macOS(.v14)],
  targets: [
    .target(name: "NodCore"),
    .executableTarget(name: "NodApp", dependencies: ["NodCore"]),
    .testTarget(name: "NodCoreTests", dependencies: ["NodCore"]),
    .testTarget(name: "NodAppTests", dependencies: ["NodApp", "NodCore"]),
  ]
)
