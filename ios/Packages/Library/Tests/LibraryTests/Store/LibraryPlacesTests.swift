import AudioCore
import Foundation
import Testing

@testable import Library

struct LibraryPlacesTests {
  let test: TestLibrary
  var library: Library { test.library }

  init() throws { test = try TestLibrary() }

  private func hear(_ id: EpisodeID, at time: Double, seconds: Double = 60) async throws {
    let segment = ListeningSegment(startedAt: Date(timeIntervalSinceReferenceDate: time), from: 0, to: seconds)
    try await library.listening.save(ListeningState(position: seconds, segments: [segment]), for: id)
  }

  @Test func theLastHeardComeFirst() async throws {
    try await library.merge(feed([item(1), item(2), item(3), item(4)]), from: mainURL)
    try await hear(episodeID(1), at: 100)
    try await hear(episodeID(2), at: 200)
    try await hear(episodeID(3), at: 300, seconds: 3)
    try await library.setFinished(episodeID(4), true)
    #expect(await library.recent().current.map(\.id) == [episodeID(2), episodeID(1)])
  }

  @Test func theRecentOnesAreNotReadAtEveryTick() async throws {
    try await library.merge(feed([item(1)]), from: mainURL)
    try await hear(episodeID(1), at: 100)
    var recent = library.recent().makeAsyncIterator()
    _ = await recent.next()
    try await library.updateListedPosition(of: episodeID(1))
    try await library.setSaved(episodeID(1), true)
    while await recent.next()?.first?.savedAt == nil {}
    test.statements.clear()
    for tick in 61...100 { try await hear(episodeID(1), at: 100, seconds: Double(tick)) }
    #expect(test.statements.containing("ORDER BY h.at").isEmpty)
  }

  @Test func theReleasesOfAMonth() async throws {
    let show = try await library.merge(feed([item(1), item(2), item(3), item(4)]), from: mainURL)
    let days = DateInterval(start: Date(timeIntervalSinceReferenceDate: 2 * 86400), duration: 2 * 86400)
    #expect(await library.releases(in: days).current.isEmpty)
    try await library.subscribe(show)
    #expect(await library.releases(in: days).current.map(\.id) == [episodeID(3), episodeID(2)])
  }

  @Test func theLatestEpisodeOfEachShow() async throws {
    let other = url("https://example.com/other"), third = url("https://example.com/third")
    let first = try await library.merge(feed([item(1), item(3), item(2)]), from: mainURL)
    let second = try await library.merge(feed("Другой", [item(6), item(5)]), from: other)
    _ = try await library.merge(feed("Чужой", [item(9)]), from: third)
    #expect(await library.latestEpisodes().current.isEmpty)
    for show in [first, second] { try await library.subscribe(show) }
    #expect(await library.latestEpisodes().current.mapValues(\.id) == [first: episodeID(3), second: episodeID(6, other)])
    try await library.setFinished(episodeID(3), true)
    #expect(await library.latestEpisodes().current[first]?.isFinished == true)
    // The feed has taken the last one back.
    try await library.merge(feed([item(1), item(2)]), from: mainURL)
    #expect(await library.latestEpisodes().current[first]?.id == episodeID(2))
  }

  @Test func whereAnEpisodeIsFound() async throws {
    let other = url("https://example.com/other")
    let first = try await library.merge(feed("Радио-Т", [item(1), item(2), item(3), item(4), item(5)]), from: mainURL)
    let second = try await library.merge(feed("Другой", [item(6)]), from: other)
    try await library.subscribe(first)
    #expect(await library.find("radio t", in: .followed).current.count == 5)
    #expect(await library.find("выпуск 6", in: .followed).current.isEmpty)
    #expect(await library.find("", in: .followed, limit: 2).current.map(\.id) == [episodeID(5), episodeID(4)])
    // On the page of a show its own name finds nothing.
    #expect(await library.find("радио", in: .show(first)).current.isEmpty)
    #expect(await library.find("выпуск 6", in: .show(second)).current.count == 1)

    try await library.enqueue(episodeID(3))
    try await library.setSaved(episodeID(6, other), true)
    try await library.setSaved(episodeID(3), true)
    try await hear(episodeID(1), at: 100)
    let place = EpisodePlace.library(stored: [episodeID(5)])
    #expect(
      await library.find("", in: place).current.map(\.id) == [episodeID(3), episodeID(6, other), episodeID(1), episodeID(5)])
    #expect(await library.find("другой", in: place).current.map(\.id) == [episodeID(6, other)])
    #expect(await library.episodes(among: [episodeID(1), episodeID(5)]).current.map(\.id) == [episodeID(5), episodeID(1)])
    #expect(await library.shows(matching: "радиот").current.map(\.id) == [first])
    #expect(await library.shows(matching: "другой").current.isEmpty)
  }
}
