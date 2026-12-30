import XCTest

/// Every screen and sheet as a PNG: `<theme>-<light|dark>-<normal|largest>-<number>-<name>.png`. One test for each look, so that they
/// can run and fail apart. The largest text only in light: the colors do not depend on it. The script sets light or dark before the tests:
/// `XCUIDevice.appearance` changed nothing here.
@MainActor final class ScreenshotTests: XCTestCase {
  struct Shot {
    var name: String
    var places: [String]
    var arguments = ["-demo"]
  }

  private static let empty = ["-demo-empty"]
  private static let welcome = ["-demo-welcome"]
  static let shots = [
    Shot(name: "first-launch", places: [], arguments: empty),
    Shot(name: "first-launch-podcasts", places: ["podcasts"], arguments: empty),
    Shot(name: "new", places: []),
    Shot(name: "transfer", places: ["library", "settings", "transfer"]),
    Shot(name: "podcasts", places: ["podcasts"]),
    Shot(name: "calendar", places: ["calendar"]),
    Shot(name: "library-empty", places: ["library"], arguments: empty),
    Shot(name: "library", places: ["save", "library"]),
    Shot(name: "saved", places: ["save", "library", "saved"]),
    Shot(name: "recent", places: ["library", "recent"]),
    Shot(name: "downloaded", places: ["library", "downloaded"]),
    Shot(name: "search-new", places: ["search"]),
    Shot(name: "search-show", places: ["podcasts", "show", "search", "search-words"]),
    Shot(name: "search-nothing", places: ["library", "search", "search-junk"]),
    Shot(name: "search-popular", places: ["podcasts", "search"]),
    Shot(name: "search-words", places: ["podcasts", "search", "search-words"]),
    Shot(name: "sheet-genres", places: ["podcasts", "search", "genres"]),
    Shot(name: "sheet-countries", places: ["podcasts", "search", "countries"]),
    Shot(name: "found-show", places: ["podcasts", "found"]),
    Shot(name: "show", places: ["podcasts", "show"]),
    Shot(name: "archive", places: ["podcasts", "show", "archive"]),
    Shot(name: "episode-begun", places: ["episode"]),
    Shot(name: "episode-next", places: ["next-episode"]),
    Shot(name: "player", places: ["player"]),
    Shot(name: "player-no-network", places: ["player"], arguments: ["-demo", "-demo-net", "none"]),
    Shot(name: "player-mobile-data-off", places: ["mobile-off", "player"], arguments: ["-demo", "-demo-net", "cellular"]),
    Shot(name: "player-timer-on", places: ["timer-on", "player"]),
    Shot(name: "queue", places: ["player", "queue"]),
    Shot(name: "pick", places: ["player", "queue", "pick"]),
    Shot(name: "settings", places: ["settings"]),
    Shot(name: "equalizer", places: ["loudness", "settings", "equalizer"]),
    Shot(name: "proxy", places: ["settings", "proxy"]),
    Shot(name: "storage", places: ["settings", "storage"]),
    Shot(name: "sheet-limit", places: ["settings", "storage", "limit-own"]),
    Shot(name: "journal", places: ["settings", "journal"]),
    Shot(name: "automatic", places: ["settings", "speech-model"]),
    Shot(name: "many", places: ["podcasts", "show", "many"]),
    Shot(name: "stored-show", places: ["settings", "storage", "stored-show"]),
    Shot(name: "sheet-chapters", places: ["player", "chapters"]),
    Shot(name: "sheet-speed", places: ["player", "speed"]),
    Shot(name: "sheet-timer", places: ["player", "timer"]),
    Shot(name: "sheet-timer-on", places: ["player", "timer-on", "timer"]),
    Shot(name: "sheet-minutes", places: ["player", "minutes"]),
    Shot(name: "sheet-loaded", places: ["player", "loaded"]),
    Shot(name: "sheet-rule-once", places: ["player", "rule-once"]),
    Shot(name: "sheet-episode-actions", places: ["episode-actions"]),
    Shot(name: "sheet-history", places: ["episode", "history"]),
    Shot(name: "sheet-show-actions", places: ["podcasts", "show", "show-actions"]),
    Shot(name: "sheet-rule-show", places: ["podcasts", "show", "rule-show"]),
    Shot(name: "sheet-rule", places: ["settings", "rule"]),
    Shot(name: "sheet-add", places: ["podcasts", "add"]),
    Shot(name: "sheet-link-found", places: ["podcasts", "link-found"]),
    Shot(name: "sheet-no-space", places: ["no-space"]),
    Shot(name: "sheet-auto-download", places: ["podcasts", "show", "auto"]),
    Shot(name: "sheet-stored-actions", places: ["settings", "storage", "stored-show", "stored-actions"]),
    Shot(name: "server-login", places: ["library", "server-login"]),
    Shot(name: "server-expired", places: ["server-expired", "server-login"]),
    Shot(name: "server", places: ["library", "server"]),
    Shot(name: "server-leave", places: ["library", "server", "server-leave"]),
    Shot(name: "server-shelves", places: ["library"], arguments: ["-demo", "-demo-server"]),
    Shot(name: "server-libraries", places: ["library", "server-libraries"]),
    Shot(name: "server-library", places: ["library", "server-library"]),
    Shot(name: "sheet-server-order", places: ["library", "server-library", "server-order"]),
    Shot(name: "server-podcasts", places: ["library", "server-podcasts"]),
    Shot(name: "server-begun", places: ["library", "server-begun"]),
    Shot(name: "book", places: ["library", "book"]),
    Shot(name: "book-loading", places: ["library", "book", "book-load"]),
    Shot(name: "book-long", places: ["library", "book-long"]),
    Shot(name: "book-one", places: ["library", "book-one"]),
    Shot(name: "sheet-book-actions", places: ["library", "book", "book-actions"]),
    Shot(name: "book-player", places: ["library", "book-player", "player"]),
    Shot(name: "sheet-book-parts", places: ["library", "book-far", "player", "book-parts"]),
    Shot(name: "book-queue", places: ["library", "queue"], arguments: ["-demo", "-demo-server"]),
    // The first page and the slides never come to rest.
    Shot(name: "welcome-move", places: ["welcome-move"], arguments: welcome),
    Shot(name: "welcome-list", places: ["welcome-list"], arguments: welcome),
    Shot(name: "welcome-pick", places: ["welcome-pick"], arguments: welcome),
    Shot(name: "welcome-loads", places: ["welcome-loads"], arguments: welcome + ["-demo-net", "cellular"]),
  ]

  func testGlassLight() throws { try take("glass", isDark: false) }
  func testGlassDark() throws { try take("glass", isDark: true) }
  func testGlassLargest() throws { try take("glass", isDark: false, isLargest: true) }
  func testClassicLight() throws { try take("classic", isDark: false) }
  func testClassicDark() throws { try take("classic", isDark: true) }
  func testTerminalLight() throws { try take("terminal", isDark: false) }
  func testTerminalDark() throws { try take("terminal", isDark: true) }
  func testTerminalLargest() throws { try take("terminal", isDark: false, isLargest: true) }
  func testPixelLight() throws { try take("pixel", isDark: false) }
  func testPixelDark() throws { try take("pixel", isDark: true) }
  func testPixelLargest() throws { try take("pixel", isDark: false, isLargest: true) }
  func testClassicLargest() throws { try take("classic", isDark: false, isLargest: true) }

  private func take(_ theme: String, isDark: Bool, isLargest: Bool = false) throws {
    if theme == "glass", ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 26 { throw XCTSkip("no Liquid Glass here") }
    let folder = try DemoApp.folder("KOTCAST_SHOTS")
    continueAfterFailure = true
    // Else the status bar offers the way back to whatever was in front.
    XCUIDevice.shared.press(.home)
    let look = "\(theme)-\(isDark ? "dark" : "light")-\(isLargest ? "largest" : "normal")"
    for (index, shot) in Self.shots.enumerated() {
      let size = isLargest ? ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] : []
      let demo = try DemoApp([theme] + shot.places, arguments: shot.arguments + ["-demo-slow"] + size)
      let name = String(format: "%@-%02d-%@.png", look, index + 1, shot.name)
      guard let picture = demo.stillPicture() else {
        XCTFail("\(name): the screen does not come to rest")
        continue
      }
      XCTAssertEqual(DemoApp.isDark(picture), isDark, "\(name): the wrong appearance")
      try picture.pngRepresentation.write(to: folder.appending(path: name))
    }
  }
}
