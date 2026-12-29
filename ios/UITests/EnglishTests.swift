import XCTest

/// The app in English over the demo library, whose podcasts are Russian: on every screen no text of the interface may be Russian.
@MainActor final class EnglishTests: XCTestCase {
  func testNothingIsLeftInRussian() throws {
    continueAfterFailure = true
    let russian = try Self.interface()
    for shot in ScreenshotTests.shots {
      let demo = try DemoApp(shot.places, arguments: shot.arguments + ["-demo-slow"], language: "en")
      let folder = try DemoApp.folder("KOTCAST_SHOTS")
      try demo.stillPicture()?.pngRepresentation.write(to: folder.appending(path: "english-x-x-\(shot.name).png"))
      var texts: Set<String> = []
      func collect(_ element: XCUIElementSnapshot) {
        texts.formUnion([element.label, element.value as? String, element.placeholderValue].compactMap(\.self))
        element.children.forEach(collect)
      }
      collect(try demo.app.snapshot())
      XCTAssertGreaterThan(texts.count, 3, shot.name)
      for text in texts where russian.contains(where: { text.wholeMatch(of: $0) != nil }) {
        XCTFail("\(shot.name): «\(text)»")
      }
    }
  }

  func testTheLanguageOfAnUnknownOneIsEnglish() throws {
    let app = try DemoApp(language: "de").app
    XCTAssertTrue(app.buttons["Library"].firstMatch.waitForExistence(timeout: 20))
  }

  /// The keys of both catalogs that have Russian letters; what is put into them may be anything.
  private static func interface() throws -> [Regex<Substring>] {
    // The demo library is `<repository>/tmp/demo`.
    let root = try DemoApp.folder("KOTCAST_DEMO_FOLDER").deletingLastPathComponent().deletingLastPathComponent()
    struct Catalog: Decodable {
      struct Text: Decodable {}
      var strings: [String: Text]
    }
    return try ["ios/App/Resources", "ios/Packages/DesignSystem/Sources/DesignSystem/Resources"].flatMap { place in
      let data = try Data(contentsOf: root.appending(path: "\(place)/Localizable.xcstrings"))
      return try JSONDecoder().decode(Catalog.self, from: data).strings.keys
        .filter { $0.contains(/[А-Яа-яЁё]{2}/) }
        .map { key in
          let pattern = NSRegularExpression.escapedPattern(for: key).replacing("%@", with: ".+").replacing("%lld", with: "\\d+")
          return try Regex(pattern, as: Substring.self)
        }
    }
  }
}
