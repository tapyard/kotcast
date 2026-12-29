import Foundation
import Testing

@testable import DesignSystem

/// The table of section 9 of the spec.
struct RowTests {
  private let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
  }()

  struct Expected: Sendable {
    var state: DownloadState
    var mark: DownloadState.Mark
    var label: String?
    var text: String?
    var inList: String
  }

  @Test(arguments: [
    Expected(state: .none, mark: .none, label: nil, text: nil, inList: "19 дек. · 2 ч 45 мин"),
    Expected(state: .downloaded, mark: .loaded, label: "Загружено", text: "Загружено", inList: "19 дек. · 2 ч 45 мин"),
    Expected(
      state: .loading(0.61), mark: .ring(0.61), label: "Загрузка 61%", text: "Загрузка · 61%", inList: "19 дек. · 2 ч 45 мин"),
    Expected(
      state: .partial(0.61), mark: .ring(0.61), label: "Загружено 61%", text: "Загружено 61%", inList: "19 дек. · 2 ч 45 мин"),
    Expected(
      state: .waitingForNetwork(0.1), mark: .ring(0.1), label: "Ожидание сети", text: "Ожидание сети", inList: "Ожидание сети"),
    Expected(
      state: .waitingForWiFi(0), mark: .ring(0), label: "Ожидание Wi-Fi", text: "Ожидание Wi-Fi", inList: "Ожидание Wi-Fi"),
  ])
  func marks(expected: Expected) {
    #expect(expected.state.mark == expected.mark)
    #expect(expected.state.label == expected.label)
    #expect(expected.state.text == expected.text)
    #expect(
      plain(row(.fresh(9927), download: expected.state).details(withDate: true, saysWaiting: true, now: now, calendar: utc)) == expected.inList)
  }

  private func plain(_ text: String) -> String { text.replacing("\u{A0}", with: " ") }

  private var now: Date { utc.date(from: DateComponents(year: 2026, month: 12, day: 22))! }

  private func row(_ progress: EpisodeRowData.Progress, download: DownloadState = .none, date: Date? = nil) -> EpisodeRowData {
    EpisodeRowData(
      title: "Радио-Т 1043", cover: nil,
      date: date ?? utc.date(from: DateComponents(year: 2026, month: 12, day: 19))!, progress: progress, download: download)
  }

  @Test func progressInWords() {
    func details(_ progress: EpisodeRowData.Progress) -> String {
      plain(row(progress).details(withDate: false, now: now, calendar: utc))
    }
    #expect(details(.fresh(358)) == "5 мин")
    #expect(details(.left(7929)) == "осталось 2 ч 12 мин")
    #expect(details(.finished) == "прослушано")
  }

  @Test func theUnknownIsLeftOutWithItsDot() {
    var episode = row(.fresh(nil))
    #expect(episode.details(withDate: true, now: now, calendar: utc) == "19 дек.")
    episode.date = nil
    #expect(episode.details(withDate: true) == "")
    episode.progress = .fresh(60)
    #expect(plain(episode.details(withDate: true)) == "1 мин")
  }

  @Test func aPartOfABookHasItsNumberWhereAnEpisodeHasItsDate() {
    var part = row(.fresh(774))
    (part.date, part.label) = (nil, "Часть 5")
    #expect(plain(part.details(withDate: true)) == "Часть 5 · 12 мин" && plain(part.details(withDate: false)) == "Часть 5 · 12 мин")
  }

  @Test func voiceOverSaysTheMarkOnce() {
    var episode = row(.left(600), download: .downloaded)
    #expect(plain(episode.accessibilityLabel(withDate: false)) == "Радио-Т 1043, Загружено, осталось 10 мин")
    episode.download = .waitingForNetwork(0.2)
    #expect(plain(episode.accessibilityLabel(withDate: false)) == "Радио-Т 1043, осталось 10 мин, Ожидание сети")
    (episode.download, episode.hasTranscript, episode.isQueued, episode.isSaved) = (.none, true, true, true)
    episode.work = "Расшифровка · 42%"
    #expect(
      plain(episode.accessibilityLabel(withDate: false))
        == "Радио-Т 1043, Есть расшифровка, В очереди, Сохранено, осталось 10 мин, Расшифровка · 42%")
  }

  @Test(
    arguments: [
      (0, 0, 0), (0, 40, 0), (0, 60, 1), (0, 149, 1), (0, 160, 2), (0, 9999, 3), (2, -60, 1), (3, -9999, 0), (3, 500, 3),
    ] as [(Int, CGFloat, Int)])
  func draggedRowFalls(from: Int, offset: CGFloat, to: Int) {
    #expect(Reorder.target(of: from, movedBy: offset, heights: [100, 100, 100, 100]) == to)
  }

  @Test func pageScrollsOnlyNearItsEdges() {
    let page: ClosedRange<CGFloat> = 100...600
    #expect(Reorder.scrollSpeed(at: 350, in: page) == 0)
    #expect(Reorder.scrollSpeed(at: 110, in: page) < 0)
    #expect(Reorder.scrollSpeed(at: 590, in: page) > 0)
    #expect(Reorder.scrollSpeed(at: 9999, in: page) == 9)
  }

  /// Numbers of a queue page on an iPhone 17e: 844 points high, 105 under the top bar, 154 under the dock.
  @Test func pageScrollsBetweenItsBars() {
    var room = ScrollRoom(
      frame: CGRect(x: 0, y: 0, width: 390, height: 844), top: 105, bottom: 154, content: 910, offset: -105)
    #expect(room.visible == 105...690)
    #expect(room.offset(movedBy: -9) == -105)
    #expect(room.offset(movedBy: 9) == -96)
    #expect(room.offset(movedBy: 9999) == 220)
    room.content = 300
    #expect(room.offset(movedBy: 9) == -105)
  }

  @Test(
    arguments: [
      (34, 142), (336, 0), (69, 107), (0, 142), (176, 0),
    ] as [(CGFloat, CGFloat)])
  func dockAndKeyboardShareTheirRoom(covered: CGFloat, room: CGFloat) {
    #expect(ScrollRoom.dock(142, home: 34, covered: covered) == room)
  }

  @Test func playerPacksItsFirstScreenStepByStep() {
    #expect(PlayerFit.full.next(hasNote: true) == .noteBelow)
    #expect(PlayerFit.full.next(hasNote: false) == .tight)
    #expect(PlayerFit.noteBelow.next(hasNote: true) == .tight)
    #expect(PlayerFit.tight.next(hasNote: true) == nil)
  }

  @Test func aLayerGoesOnAfterAQuarterOrAFastFlick() {
    #expect(DragRule.commits(distance: 210, of: 800, speed: 0))
    #expect(!DragRule.commits(distance: 150, of: 800, speed: 100))
    #expect(DragRule.commits(distance: 20, of: 800, speed: 700))
    #expect(!DragRule.commits(distance: 500, of: 800, speed: -700))
  }
}
