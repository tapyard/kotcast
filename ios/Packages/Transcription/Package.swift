// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "Transcription",
  defaultLocalization: "en",
  platforms: [.iOS(.v18), .macOS(.v15)],
  products: [.library(name: "Transcription", targets: ["Transcription"])],
  dependencies: [
    .package(path: "../AudioCore"),
    .package(path: "../Library"),
    .package(url: "https://github.com/argmaxinc/argmax-oss-swift", exact: "1.2.0"),
  ],
  targets: [
    .target(
      name: "Transcription",
      dependencies: [
        "AudioCore", "Library", .product(name: "WhisperKit", package: "argmax-oss-swift"),
        .product(name: "SpeakerKit", package: "argmax-oss-swift"),
      ],
      resources: [.copy("Resources/models.json")]),
    .testTarget(name: "TranscriptionTests", dependencies: ["Transcription"]),
  ],
  swiftLanguageModes: [.v6]
)
