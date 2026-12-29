// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "AudioCore",
  platforms: [.iOS(.v18), .macOS(.v15)],
  products: [.library(name: "AudioCore", targets: ["AudioCore"])],
  targets: [
    .target(name: "AudioCore"),
    .testTarget(name: "AudioCoreTests", dependencies: ["AudioCore"], resources: [.copy("Fixtures")]),
  ],
  swiftLanguageModes: [.v6]
)
