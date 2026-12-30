import AudioCore
import Foundation
import GRDB
import Testing

@testable import Library

@Suite struct LibraryTests {
  let test: TestLibrary
  var library: Library { test.library }

  init() throws { test = try TestLibrary() }

  @Test func makesTheDatabaseAndOpensItAgain() async throws {
    let show = try await library.merge(feed([item(1)]), from: mainURL)
    let again = try Library(directory: test.directory)
    #expect(await again.show(show).current?.title == "Подкаст")
    let tables = try await library.pool.read { db in
      try ["show", "feedAddress", "episode", "listening", "segment", "queueItem", "setting"].filter { try !db.tableExists($0) }
    }
    #expect(tables.isEmpty)
    #expect(try test.directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup != true)
  }

  /// The first launch is for those who have nothing here, not after an update.
  @Test func itIsNewUntilAPodcastComes() async throws {
    #expect(try library.isNew())
    _ = try await library.merge(feed([item(1)]), from: mainURL)
    #expect(try !library.isNew())
  }

  @Test func commitsAreSynced() throws {
    let modes = try library.pool.writeWithoutTransaction { db in
      try ["synchronous", "fullfsync"].map { try Int.fetchOne(db, sql: "PRAGMA \($0)") }
    }
    #expect(modes == [2, 1])
  }

  @Test func aFileThatIsNoDatabaseThrows() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "library-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data(repeating: 7, count: 8192).write(to: directory.appending(path: "library.sqlite"))
    #expect(throws: (any Error).self) { try Library(directory: directory) }
  }

  // MARK: - Lists

  @Test func listsByDateAndThenInTheOrderOfTheFeed() async throws {
    var episodes = [item(1, day: 5), item(2), item(3, day: 9), item(4), item(5, day: 7)]
    episodes[1].publishedAt = nil
    episodes[3].publishedAt = nil
    let show = try await library.merge(feed(episodes), from: mainURL)
    #expect(await library.episodes(of: show).current.map(\.id) == [3, 5, 1, 2, 4].map { episodeID($0) })
  }

  @Test func theTimelineHasOnlyFollowedShows() async throws {
    let other = url("https://example.com/other")
    let first = try await library.merge(feed([item(1), item(3)]), from: mainURL)
    let second = try await library.merge(feed("Другой", [item(2), item(4)]), from: other)
    #expect(await library.timeline(limit: 10).current.isEmpty)
    try await library.subscribe(first)
    try await library.subscribe(second)
    #expect(await library.timeline(limit: 3).current.map(\.id) == [episodeID(4, other), episodeID(3), episodeID(2, other)])
    #expect(await library.shows().current.map(\.title) == ["Другой", "Подкаст"])
    try await library.unsubscribe(second)
    #expect(await library.timeline(limit: 3).current.map(\.id) == [episodeID(3), episodeID(1)])
    #expect(await library.shows().current.map(\.id) == [first])
    #expect(await library.episodes(of: second).current.count == 2)
  }

  @Test func aStreamTellsOfAChange() async throws {
    let show = try await library.merge(feed([item(1)]), from: mainURL)
    var values = library.episodes(of: show).makeAsyncIterator()
    #expect(await values.next()?.first?.duration == nil)
    try await library.setDuration(3600, for: episodeID(1))
    #expect(await values.next()?.first?.duration == 3600)
  }

  /// The time of the processor, best of five: other work on the Mac does not count.
  @Test func fiveThousandEpisodesListInUnder50ms() async throws {
    let notes = String(repeating: "<p>Описание выпуска со ссылками</p>", count: 60)
    let show = try await library.merge(
      feed(
        (0..<5000).map {
          var episode = item($0)
          episode.notes = notes
          return episode
        }), from: mainURL)
    try await library.subscribe(show)
    let times = try (0..<5).map { _ in
      try library.pool.read { db in
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let rows = try EpisodeRow.fetch(db, "WHERE e.showID = ? ORDER BY \(EpisodeRow.newestFirst)", [show.rawValue])
        #expect(rows.count == 5000)
        return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1_000_000
      }
    }
    print("5,000 episodes: \(times.map { Int($0) }) ms")
    #expect(times.min()! < 50)
  }

  // MARK: - Picks

  @Test func picksHaveThreeGroups() async throws {
    let show = try await library.merge(feed((1...26).map { item($0) }), from: mainURL)
    let stranger = url("https://example.com/other")
    try await library.merge(feed("Чужой", [item(101), item(102)]), from: stranger)
    try await library.subscribe(show)
    for (number, position) in [(1, 100.0), (2, 20), (3, 200)] {
      try await library.listening.save(ListeningState(position: position), for: episodeID(number))
    }
    try await library.setFinished(episodeID(4), true)
    let stored: Set = [episodeID(3), episodeID(5), episodeID(101, stranger)]
    let picks = await library.picks(stored: stored, except: episodeID(26)).current
    #expect(picks.begun.map(\.id) == [episodeID(3), episodeID(1)])
    #expect(picks.stored.map(\.id) == [episodeID(101, stranger), episodeID(5)])
    #expect(picks.rest.map(\.id) == (6...25).reversed().map { episodeID($0) })
    #expect(picks.found.isEmpty)
  }

  @Test(arguments: ["ЁЖИК", "ежик", "  ёжик ", "РАДИО-т", "100%", "радио т", "радиот", "radio-t", "hflbj-n", "в.тумане"])
  func searchFindsWhatPeopleType(query: String) async throws {
    var hedgehog = item(1)
    hedgehog.title = "Ёжик в тумане, 100%"
    let show = try await library.merge(feed("Радио-Т", [hedgehog]), from: mainURL)
    let other = try await library.merge(feed("Другой", [item(2)]), from: url("https://example.com/other"))
    try await library.subscribe(show)
    try await library.subscribe(other)
    #expect(await library.picks(matching: query, stored: []).current.found.map(\.id) == [episodeID(1)])
  }

  @Test(arguments: ["—", "?!", "радиотехника"]) func searchWithoutAnAnswerIsEmpty(query: String) async throws {
    let show = try await library.merge(feed("Радио-Т", [item(1)]), from: mainURL)
    try await library.subscribe(show)
    #expect(await library.picks(matching: query, stored: []).current == EpisodePicks())
  }

  // MARK: - Queue

  @Test func theQueueKeepsItsOrder() async throws {
    try await library.merge(feed((1...4).map { item($0) }), from: mainURL)
    func queue(_ library: Library) async -> [EpisodeID] { await library.queue().current.map(\.id) }
    for number in [2, 1, 3, 2, 4] { try await library.enqueue(episodeID(number)) }
    #expect(await queue(library) == [2, 1, 3, 4].map { episodeID($0) })
    try await library.move(episodeID(4), to: 0)
    try await library.move(episodeID(2), to: 99)
    try await library.remove(episodeID(1))
    try await library.move(episodeID(1), to: 0)
    #expect(await queue(library) == [4, 3, 2].map { episodeID($0) })
    try await library.enqueue(episodeID(1))
    #expect(await queue(try Library(directory: test.directory)) == [4, 3, 2, 1].map { episodeID($0) })
  }

  // MARK: - Settings and what is learned

  @Test func everySettingIsKept() async throws {
    #expect(try library.currentSettings() == AppSettings())
    var settings = AppSettings()
    settings.theme = "classic"
    settings.appearance = "dark"
    settings.accent = "teal"
    settings.rate = 1.7
    settings.pitch = -0.5
    settings.equalizer = .manual
    settings.equalizerGains = [-12, -3.5, 0, 1, 2, 12]
    settings.deesser = .medium
    settings.skipSteps = SkipSteps(back: 10, forward: 60)
    settings.endRule = .newest
    settings.onceRule = .stop
    settings.usesMobileData = false
    settings.isOffline = true
    settings.loadsNew = false
    settings.loadsNewOverMobileData = true
    settings.audioLimit = .gb15
    settings.transcribesAll = true
    settings.transcribesOnCharger = false
    settings.proxy = ProxySettings(isOn: true, kind: .http, host: "127.0.0.1", port: 8080, login: "user")
    settings.server = ServerSettings(address: URL(string: "https://books.example:8888")!, userName: "user")
    settings.serverOrders = ["library": .title]
    settings.lastEpisode = episodeID(1)
    settings.lastRefresh = Date(timeIntervalSinceReferenceDate: 800_000_000.123)
    settings.sleepBookmark = SleepBookmark(episode: episodeID(2), position: 12.5)
    settings.showsCalendar = true
    settings.country = "KZ"
    settings.recentCountries = ["RU"]
    settings.isWelcomed = true
    let mirror = Mirror(reflecting: settings).children.map { "\($0.value)" }
    #expect(!zip(mirror, Mirror(reflecting: AppSettings()).children.map { "\($0.value)" }).contains { $0 == $1 })
    try await library.updateSettings { [settings] in $0 = settings }
    #expect(try Library(directory: test.directory).currentSettings() == settings)
    try await library.updateSettings { $0.onceRule = nil }
    settings.onceRule = nil
    #expect(await library.settings().current == settings)
    // A value of a later version.
    try await library.pool.write { try $0.execute(sql: "UPDATE setting SET value = '9' WHERE key = 'endRule'") }
    settings.endRule = .queue
    #expect(try library.currentSettings() == settings)
    try await library.pool.write {
      try $0.execute(sql: "UPDATE setting SET value = '\"concertHall\"' WHERE key IN ('equalizer', 'deesser')")
      try $0.execute(sql: "UPDATE setting SET value = '\"loud\"' WHERE key = 'equalizerGains'")
    }
    (settings.equalizer, settings.equalizerGains, settings.deesser) = (.off, [], .off)
    #expect(try library.currentSettings() == settings)
  }

  @Test func theSoundIsThatOfThePresetOrTheListenersOwn() {
    var settings = AppSettings()
    #expect(settings.sound == .flat)
    settings.equalizerGains = [1, 2, 3, 4, 5, 6]
    settings.deesser = .strong
    for preset in Equalizer.allCases where preset != .manual {
      settings.equalizer = preset
      #expect(preset.gains?.count == SoundShape.bands.count)
      // As they are written: a preset has nothing the player would round or cut.
      #expect(settings.sound.gains == preset.gains)
      #expect(settings.sound.deesser == .strong)
    }
    settings.equalizer = .manual
    #expect(settings.sound == SoundShape(gains: [1, 2, 3, 4, 5, 6], deesser: .strong))
    settings.equalizerGains = []
    #expect(settings.sound == SoundShape(deesser: .strong))
  }

  @Test func rulesAndChaptersAreKept() async throws {
    var first = item(1)
    first.chapters = [Chapter(start: 0, title: "Из фида")]
    let show = try await library.merge(feed([first]), from: mainURL)
    try await library.setEndRule(.nextInShow, for: show)
    #expect(await library.show(show).current?.endRule == .nextInShow)
    try await library.setChapters([Chapter(start: 1, title: "Из файла")], for: episodeID(1))
    try await library.merge(feed([first]), from: mainURL)
    #expect(await library.episode(episodeID(1)).current?.chapters == [Chapter(start: 1, title: "Из файла")])
    try await library.setChapters([], for: episodeID(1))
    #expect(try await library.currentEpisode(episodeID(1))?.chapters == first.chapters)
  }
}
