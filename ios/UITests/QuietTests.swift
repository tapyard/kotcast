import XCTest

/// Walks through every kind of page: scroll, bring a row back as VoiceOver does, open a sheet, close it. `scripts/quiet.sh` runs it
/// and fails when the app is still busy at rest: a layout that never ends is not seen by a finger, only by the battery.
@MainActor final class QuietTests: XCTestCase {
  private let app = XCUIApplication()

  func testNew() throws { try walk("new", open: "") }
  func testPodcasts() throws { try walk("podcasts", open: "podcasts") }
  func testCalendar() throws { try walk("calendar", open: "calendar") }
  func testLibrary() throws { try walk("library", open: "library") }
  func testSearch() throws { try walk("search", open: "podcasts,search") }
  func testShow() throws { try walk("show", open: "show") }
  func testArchive() throws { try walk("archive", open: "archive") }
  /// With sound: the page of the open episode has the most kinds of blocks.
  func testEpisode() throws { try walk("episode", open: "play,episode") }
  func testQueue() throws { try walk("queue", open: "queue") }
  func testPick() throws { try walk("pick", open: "pick") }
  func testSettings() throws { try walk("settings", open: "settings") }
  func testProxy() throws { try walk("proxy", open: "proxy") }
  func testPlayer() throws { try walk("player", open: "play,player") }

  private func walk(_ page: String, open places: String) throws {
    guard let folder = ProcessInfo.processInfo.environment["DEMO"] else { throw XCTSkip("run by scripts/quiet.sh") }
    app.launchArguments = ["-demo", "-demo-folder", folder, "-AppleLanguages", "(ru)"] + (places.isEmpty ? [] : ["-demo-open", places])
    app.launch()
    sleep(5)
    rest(page, "opened")
    for _ in 0..<2 {
      app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).press(
        forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)), withVelocity: .slow,
        thenHoldForDuration: 0.3)
    }
    rest(page, "scrolled")
    // A row above the screen: the press makes the system scroll it into sight.
    let above = app.buttons.allElementsBoundByIndex.last { $0.frame.height > 40 && $0.frame.maxY < 90 && !$0.isHittable }
    if let above {
      above.tap()
      rest(page, "row brought back")
      leave()
    }
    let actions = app.buttons["Действия"].firstMatch
    if actions.exists, actions.isHittable {
      actions.tap()
      rest(page, "sheet open")
      leave()
    }
    rest(page, "closed")
  }

  private func leave() {
    let close = app.buttons["Закрыть"].firstMatch
    let back = app.buttons["Назад"].firstMatch
    if close.exists { close.tap() } else if back.exists, back.isHittable { back.tap() }
  }

  /// The script reads these lines and measures between them.
  private func rest(_ page: String, _ step: String) {
    sleep(1)
    print("QUIET \(Date().timeIntervalSince1970) \(page): \(step)")
    sleep(4)
    print("QUIET \(Date().timeIntervalSince1970) -")
  }
}
