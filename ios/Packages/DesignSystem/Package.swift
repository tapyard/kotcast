// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "DesignSystem",
  defaultLocalization: "en",
  platforms: [.iOS(.v18), .macOS(.v15)],
  products: [.library(name: "DesignSystem", targets: ["DesignSystem"])],
  dependencies: [.package(url: "https://github.com/ekazaev/ChatLayout", exact: "2.5.2")],
  targets: [
    .target(
      name: "DesignSystem",
      // The list of a transcript; the package knows only iOS, and the tests run on the Mac.
      dependencies: [.product(name: "ChatLayout", package: "ChatLayout", condition: .when(platforms: [.iOS]))], resources: [.process("Resources")]),
    .testTarget(name: "DesignSystemTests", dependencies: ["DesignSystem"]),
  ],
  swiftLanguageModes: [.v6]
)
