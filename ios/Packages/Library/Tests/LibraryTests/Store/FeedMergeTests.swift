import AudioCore
import Foundation
import GRDB
import Testing

@testable import Library

@Suite struct FeedMergeTests {
  let test: TestLibrary
  var library: Library { test.library }

  init() throws { test = try TestLibrary() }

  private func ids(_ show: ShowID) async -> [EpisodeID] { await library.episodes(of: show).current.map(\.id) }
  private func show(_ id: ShowID) async -> Show? { await library.show(id).current }
  private func showCount() async throws -> Int? { try await library.pool.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM show") } }

  private func episodeRows() throws -> [Row] {
    try library.pool.read { try Row.fetchAll($0, sql: "SELECT * FROM episode ORDER BY id") }
  }

  @Test func aNewShowIsWhole() async throws {
    var whole = feed([item(1)])
    whole.author = "Автор"
    whole.summary = "О чём"
    whole.artworkURL = url("https://example.com/cover.jpg")
    whole.siteURL = url("https://example.com")
    whole.episodes[0].byteCount = 1000
    whole.episodes[0].mimeType = "audio/mpeg"
    whole.episodes[0].duration = 60
    whole.episodes[0].notes = "<p>Текст</p>"
    whole.episodes[0].chapters = [Chapter(start: 1, title: "Глава")]
    whole.episodes[0].chaptersURL = url("https://example.com/chapters.json")
    let validator = BodyValidator(etag: "W/\"1\"", lastModified: "Mon")
    let date = Date(timeIntervalSinceReferenceDate: 800_000_000.5)
    let id = try await library.merge(whole, from: mainURL, validator: validator, at: date)

    var show = Show(feedURL: mainURL, title: "Подкаст")
    show.author = "Автор"
    show.summary = "О чём"
    show.artworkURL = whole.artworkURL
    show.siteURL = whole.siteURL
    show.refreshedAt = date
    show.validator = validator
    #expect(await self.show(id) == show)

    var episode = Episode(
      showID: id, firstFeedURL: mainURL, guid: "guid-1", title: "Выпуск 1", audioURL: whole.episodes[0].audioURL)
    episode.byteCount = 1000
    episode.mimeType = "audio/mpeg"
    episode.publishedAt = whole.episodes[0].publishedAt
    episode.duration = 60
    episode.notes = "<p>Текст</p>"
    episode.chapters = whole.episodes[0].chapters
    episode.chaptersURL = whole.episodes[0].chaptersURL
    #expect(await library.episode(episodeID(1)).current == episode)
  }

  /// Review Focus 1.
  @Test func anotherAddressAndTitleKeepTheHistory() async throws {
    let show = try await library.merge(feed([item(1)]), from: mainURL)
    let state = ListeningState(
      position: 50, segments: [ListeningSegment(startedAt: .distantPast, from: 0, to: 50)], heard: [HeardRange(from: 0, to: 50)])
    try await library.listening.save(state, for: episodeID(1))
    var moved = item(1, audio: "https://new.example.com/a.mp3?token=1")
    moved.title = "Другое имя"
    try await library.merge(feed([moved]), from: mainURL)
    #expect(await ids(show) == [episodeID(1)])
    let episode = try await library.currentEpisode(episodeID(1))
    #expect(episode?.audioURL == moved.audioURL)
    #expect(episode?.title == "Другое имя")
    #expect(try await library.listening.load(episodeID(1)) == state)
  }

  @Test func theSameFeedAgainTouchesNoEpisode() async throws {
    var episodes = [item(1), item(2), item(3)]
    episodes[1].publishedAt = nil
    episodes[2].byteCount = 5
    let show = try await library.merge(feed(episodes), from: mainURL)
    try await library.subscribe(show)
    var timeline = library.timeline(limit: 10).makeAsyncIterator()
    _ = await timeline.next()
    // An observation that has just begun may read twice: count only after it has told of a change.
    try await library.setDuration(5, for: episodeID(1))
    _ = await timeline.next()
    let before = try episodeRows()
    test.statements.clear()
    try await library.merge(feed(episodes), from: mainURL)
    #expect(try episodeRows() == before)
    episodes[0].title = "Новое имя"
    try await library.merge(feed(episodes), from: mainURL)
    #expect(await timeline.next()?.contains { $0.title == "Новое имя" } == true)
    #expect(test.statements.containing("WHERE s.isSubscribed").count == 1)
  }

  @Test func anEpisodeThatLeftTheFeedStays() async throws {
    let show = try await library.merge(feed([item(1), item(2)]), from: mainURL)
    try await library.merge(feed([item(2), item(3)]), from: mainURL)
    #expect(await ids(show) == [3, 2, 1].map { episodeID($0) })
    #expect(try await library.currentEpisode(episodeID(1))?.isGone == true)
    #expect(try await library.currentEpisode(episodeID(2))?.isGone == false)
    // An answer without episodes takes nothing away; one that names it again brings it back.
    try await library.merge(feed([]), from: mainURL)
    #expect(try await library.currentEpisode(episodeID(2))?.isGone == false)
    try await library.merge(feed([item(1), item(2)]), from: mainURL)
    #expect(try await library.currentEpisode(episodeID(1))?.isGone == false)
  }

  @Test func aLearnedDurationStays() async throws {
    try await library.merge(feed([item(1)]), from: mainURL)
    try await library.setDuration(3601, for: episodeID(1))
    try await library.setDuration(.infinity, for: episodeID(1))
    try await library.merge(feed([item(1)]), from: mainURL)
    #expect(try await library.currentEpisode(episodeID(1))?.duration == 3601)
  }

  /// Review Focus 2.
  @Test func nothingInAFeedBreaksIt() async throws {
    var strange = ParsedEpisode(title: "", audioURL: url("https://cdn.example.com/strange.mp3?utm=1#t"))
    strange.guid = " \n"
    strange.byteCount = -1
    strange.duration = .nan
    strange.publishedAt = Date(timeIntervalSinceReferenceDate: .infinity)
    strange.chapters = [Chapter(start: .nan, title: "?"), Chapter(start: 3, title: "'; DROP TABLE show; --")]
    strange.notes = "\u{0}<<<&&\u{FFFF}🐈"
    var twin = item(1)
    twin.title = "Двойник"
    let address = url("feed:relative")
    let show = try await library.merge(feed("", [item(1), strange, twin]), from: address)
    let rows = await library.episodes(of: show).current
    #expect(rows.map(\.title) == ["Выпуск 1", ""])
    #expect(rows.last?.id == EpisodeID(hashing: "feed:relative\nhttps://cdn.example.com/strange.mp3"))
    let episode = try await library.currentEpisode(rows[1].id)
    #expect(episode?.duration == nil && episode?.byteCount == nil && episode?.publishedAt == nil)
    #expect(episode?.chapters.map(\.start) == [3])
    #expect(try await library.merge(feed("", [item(1), strange, twin]), from: address) == show)
    #expect(try await library.merge(feed([]), from: address) == show)
    #expect(await self.show(show)?.feedURL == address)
  }

  // MARK: - The same show, Review Focus 3

  @Test(arguments: ["http://example.com/feed", "https://EXAMPLE.com/feed/", "https://example.com:443/feed"])
  func smallDifferencesOfTheAddressDoNotMatter(address: String) async throws {
    let show = try await library.merge(feed([item(1)]), from: mainURL)
    #expect(try await library.merge(feed([item(1)]), from: url(address)) == show)
    #expect(try await library.showID(at: url(address)) == show)
    #expect(await ids(show) == [episodeID(1)])
  }

  @Test(arguments: ["self", "guid", "group", "episodes"])
  func theSameShowByAnotherAddress(sign: String) async throws {
    let other = url("https://mirror.example.net/show?id=7")
    var known = feed((1...5).map { item($0) })
    known.podcastGUID = "ABC"
    let show = try await library.merge(known, from: mainURL)
    var again = feed("Совсем другое имя", [item(9)])
    var groups: [[URL]] = [[url("https://example.com/unrelated"), url("https://example.com/b")]]
    switch sign {
    case "self": again.selfURL = url("http://example.com/feed/")
    case "guid": again.podcastGUID = "abc"
    case "group": groups.append([mainURL, other])
    default: again.episodes += [2, 3, 4].map { item($0, audio: "http://cdn.example.com/\($0).mp3?from=mirror") }
    }
    #expect(try await library.merge(again, from: other, sameShow: groups) == show)
    #expect(try await showCount() == 1)
    #expect(await ids(show).first == episodeID(9))
    #expect(await ids(show).count == 6)
    // It is a side door: the show keeps its name, its address, and its episodes are not gone.
    #expect(await self.show(show)?.title == "Подкаст")
    #expect(await self.show(show)?.feedURL == mainURL)
    #expect(try await library.currentEpisode(episodeID(1))?.isGone == false)
    // Known from now on, whatever that feed says.
    #expect(try await library.merge(feed([item(77)]), from: other) == show)
  }

  @Test func differentShowsStayDifferent() async throws {
    let first = try await library.merge(feed((1...5).map { item($0) }), from: mainURL)
    // Two episodes of five, and the guids of the others with other audio; the same title.
    let second = try await library.merge(
      feed([item(1), item(2), item(3, audio: "https://else.example.com/3.mp3"), item(4, audio: "https://else.example.com/4.mp3")]),
      from: url("https://example.org/feed"))
    #expect(first != second)
    #expect(try await library.merge(feed([]), from: url("https://example.org/empty")) != first)
    // With fewer than three, all must be the same.
    #expect(try await library.merge(feed([item(1), item(50)]), from: url("https://example.org/two")) != first)
  }

  /// Twenty weekly episodes, and the feed of their network: the last 6 of them among 39 others of the same weeks.
  @Test(arguments: [false, true])
  func aNetworkIsNotOneOfItsShows(networkFirst: Bool) async throws {
    let weekly = feed("Подкаст", (1...20).map { item($0, day: $0 * 7) })
    let others = (0..<39).map { item(100 + $0, day: 105 + $0 % 35) }
    let network = feed("Все подкасты сети", weekly.episodes.suffix(6) + others)
    let networkURL = url("https://example.com/all")
    let first = try await library.merge(networkFirst ? network : weekly, from: networkFirst ? networkURL : mainURL)
    let second = try await library.merge(networkFirst ? weekly : network, from: networkFirst ? mainURL : networkURL)
    #expect(first != second)
    #expect(await ids(first).count == (networkFirst ? 45 : 20))
    #expect(await ids(second).count == (networkFirst ? 20 : 45))
    // A second address of either still finds its own.
    #expect(try await library.merge(weekly, from: url("https://mirror.example.net/1")) == (networkFirst ? second : first))
    #expect(try await library.merge(network, from: url("https://mirror.example.net/2")) == (networkFirst ? first : second))
  }

  /// Only the time that both cover counts: the newest 20 are a fifth of all.
  @Test(arguments: [false, true])
  func aShortFeedIsThatOfTheWholeShow(shortFirst: Bool) async throws {
    let whole = (1...100).map { item($0) }
    let feeds = [feed(whole), feed(whole.suffix(20))]
    let show = try await library.merge(feeds[shortFirst ? 1 : 0], from: mainURL)
    #expect(try await library.merge(feeds[shortFirst ? 0 : 1], from: url("https://example.org/other")) == show)
    #expect(await ids(show).count == 100)
  }

  /// Only by their episodes: whatever else the feeds say of themselves is taken away.
  @Test(arguments: [
    ("radio-t.xml", "radio-t-archive.xml"), ("radio-t-archive.xml", "radio-t.xml"),
    ("zavtracast-mirror.xml", "zavtracast-site.xml"), ("zavtracast-site.xml", "zavtracast-mirror.xml"),
  ])
  func realFeedsOfOneShowStayOne(one: String, other: String) async throws {
    func parsed(_ name: String) throws -> ParsedFeed {
      var feed = try FeedParser.parse(fixture(name))
      feed.selfURL = nil
      feed.newFeedURL = nil
      feed.podcastGUID = nil
      return feed
    }
    let (first, second) = (try parsed(one), try parsed(other))
    let show = try await library.merge(first, from: mainURL)
    #expect(try await library.merge(second, from: url("https://example.org/other")) == show)
    #expect(await ids(show).count == Set((first.episodes + second.episodes).map(\.guid)).count)
  }

  @Test func anotherAddressTakesOverFromOneThatIsSilent() async throws {
    let new = url("https://new.example.com/feed")
    let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    let day: TimeInterval = 24 * 3600
    let episodes = (1...4).map { item($0) }
    let show = try await library.merge(feed(episodes), from: mainURL, at: start)
    // It answered on the third day: nothing new, but alive.
    try await library.markRefreshed(show, at: start + 3 * day)
    try await library.merge(feed("Новый дом", episodes), from: new, at: start + 9 * day)
    #expect(await self.show(show)?.feedURL == mainURL)
    #expect(await self.show(show)?.title == "Подкаст")
    try await library.merge(feed("Архив", episodes), from: url("https://example.com/old"), isArchive: true, at: start + 11 * day)
    #expect(await self.show(show)?.feedURL == mainURL)
    let validator = BodyValidator(etag: "new")
    let later = feed("Новый дом", episodes + [item(5)])
    #expect(try await library.merge(later, from: new, validator: validator, at: start + 11 * day) == show)
    let moved = await self.show(show)
    #expect(moved?.feedURL == new && moved?.firstFeedURL == mainURL && moved?.title == "Новый дом")
    #expect(moved?.validator == validator && moved?.refreshedAt == start + 11 * day)
    #expect(await ids(show) == (1...5).reversed().map { episodeID($0) })
  }

  @Test func whatIsKnownOfAShowStays() async throws {
    var whole = feed([item(1)])
    whole.author = "Автор"
    whole.summary = "О чём"
    let show = try await library.merge(whole, from: mainURL)
    try await library.merge(feed("", []), from: mainURL)
    let after = await self.show(show)
    #expect(after?.title == "Подкаст" && after?.author == "Автор" && after?.summary == "О чём")
  }

  @Test func aMoveKeepsTheIDs() async throws {
    let new = url("https://new.example.com/feed")
    var old = feed([item(1)])
    old.newFeedURL = new
    let validator = BodyValidator(etag: "old")
    let show = try await library.merge(old, from: mainURL, validator: validator)
    #expect(await self.show(show)?.feedURL == new)
    #expect(await self.show(show)?.validator == nil)
    #expect(try await library.merge(feed("Новый дом", [item(1), item(2)]), from: new, validator: validator) == show)
    #expect(await ids(show) == [episodeID(2), episodeID(1)])
    let moved = await self.show(show)
    #expect(moved?.firstFeedURL == mainURL && moved?.feedURL == new && moved?.title == "Новый дом")
    #expect(moved?.validator == validator)
  }

  // MARK: - Archive

  @Test func anArchiveOnlyAdds() async throws {
    let archiveURL = url("https://example.com/archive")
    var known = feed((8...9).map { item($0) })
    known.artworkURL = url("https://example.com/cover.jpg")
    known.episodes[0].byteCount = 100
    known.episodes[0].duration = 60
    let show = try await library.merge(known, from: mainURL)
    var archive = feed("Архивы", (1...8).map { item($0, audio: "https://old.example.com/\($0).mp3") })
    archive.artworkURL = url("https://example.com/other.jpg")
    let groups = [[mainURL, archiveURL]]
    #expect(try await library.merge(archive, from: archiveURL, isArchive: true, sameShow: groups) == show)
    #expect(await ids(show) == (1...9).reversed().map { episodeID($0) })
    let after = await self.show(show)
    #expect(after?.title == "Подкаст" && after?.artworkURL == known.artworkURL && after?.archiveURL == archiveURL)
    #expect(after?.archiveLoadedAt != nil)
    let episode = try await library.currentEpisode(episodeID(8))
    #expect(episode?.byteCount == 100 && episode?.duration == 60 && episode?.audioURL == known.episodes[0].audioURL)
    // Old episodes are not in the main feed, and are not gone.
    try await library.merge(known, from: mainURL)
    #expect(try await library.currentEpisode(episodeID(1))?.isGone == false)
  }

  @Test func theArchiveMayComeFirst() async throws {
    let archiveURL = url("https://example.com/archive")
    let show = try await library.merge(
      feed("Архивы", [item(1), item(2)]), from: archiveURL, isArchive: true, sameShow: [[mainURL, archiveURL]])
    #expect(show == ShowID(feedURL: mainURL))
    #expect(try await library.merge(feed([item(2), item(3)]), from: mainURL) == show)
    #expect(await ids(show) == [3, 2, 1].map { episodeID($0) })
    #expect(await self.show(show)?.title == "Подкаст")
  }
}
