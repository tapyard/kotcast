// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "Library",
  defaultLocalization: "en",
  platforms: [.iOS(.v18), .macOS(.v15)],
  products: [.library(name: "Library", targets: ["Library"])],
  dependencies: [
    .package(path: "../AudioCore"),
    .package(url: "https://github.com/groue/GRDB.swift", exact: "7.12.1"),
  ],
  targets: [
    .target(name: "Library", dependencies: ["AudioCore", .product(name: "GRDB", package: "GRDB.swift")]),
    .testTarget(name: "LibraryTests", dependencies: ["Library"], resources: [.copy("Fixtures")]),
  ],
  swiftLanguageModes: [.v6]
)
