import AudioCore
import Foundation
import Synchronization
import Testing

@testable import Library

private func rss(audio: String, count: Int = 1) -> Data {
  let items = (1...count).map {
    "<item><title>Выпуск \($0)</title><guid>guid-\($0)</guid><enclosure url=\"\(audio)\" type=\"audio/mpeg\"/></item>"
  }
  return Data("<rss version=\"2.0\"><channel><title>Подкаст</title>\(items.joined())</channel></rss>".utf8)
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct FeedUpdatesTests {
  private let base: TestLibrary
  private var library: Library { base.library }

  init() throws { base = try TestLibrary() }

  private func updates(_ bodies: FakeBodies) -> FeedUpdates {
    FeedUpdates(library: library, refresher: FeedRefresher(library: library, bodies: bodies))
  }

  private func follow(_ address: URL = mainURL) async throws -> ShowID {
    let show = try await library.merge(feed([item(1)]), from: address)
    try await library.subscribe(show)
    return show
  }

  @Test func twoRefreshesAreOne() async throws {
    let show = try await follow()
    let bodies = FakeBodies(delay: .milliseconds(100)) { _ in .body(rss(audio: "https://a.example.com/1.mp3")) }
    let feeds = updates(bodies)
    async let first = feeds.refreshAll()
    async let second = feeds.refreshAll()
    #expect(await eventually { feeds.isRefreshing })
    #expect(await [first, second] == [.updated, .updated])
    #expect(bodies.calls.count == 1 && !feeds.isRefreshing)
    async let third = feeds.refresh(show)
    async let fourth = feeds.refresh(show)
    #expect(await [third, fourth] == [.updated, .updated])
    #expect(bodies.calls.count == 2)
  }

  @Test func onlyAnOldRefreshIsRepeated() async throws {
    _ = try await follow()
    let isOffline = Mutex(true)
    let bodies = FakeBodies { _ in
      isOffline.withLock { $0 } ? .error(.offline) : .body(rss(audio: "https://a.example.com/1.mp3"))
    }
    let feeds = updates(bodies)
    #expect(await feeds.refreshAll() == .offline)
    #expect(try library.currentSettings().lastRefresh == nil)
    // Without a network nothing was refreshed: again at the next chance.
    isOffline.withLock { $0 = false }
    await feeds.refreshIfStale()
    #expect(bodies.calls.count == 2)
    #expect(try library.currentSettings().lastRefresh != nil)
    await feeds.refreshIfStale(now: .now + 29 * 60)
    #expect(bodies.calls.count == 2)
    await feeds.refreshIfStale(now: .now + 31 * 60)
    #expect(bodies.calls.count == 3)
  }

  /// The fetcher gives up after 15 s; a large feed on a slow line would never arrive.
  @Test func aRefreshOutlivesTheOneWhoAsked() async throws {
    let show = try await follow()
    let bodies = FakeBodies(delay: .milliseconds(300)) { _ in .body(rss(audio: "https://b.example.com/1.mp3")) }
    let source = LibraryAudioSource(id: episodeID(1), library: library, refresher: updates(bodies))
    #expect(try await source.url(refresh: false) == url("https://cdn.example.com/1.mp3"))
    let asking = Task { try await source.url(refresh: true) }
    #expect(await eventually { bodies.calls.count == 1 })
    asking.cancel()
    #expect(await eventually { (try? await source.url(refresh: false)) == url("https://b.example.com/1.mp3") })
    #expect(bodies.calls.count == 1 && show == ShowID(feedURL: mainURL))
  }

  @Test func aMovedAddressIsFoundByARefresh() async throws {
    _ = try await follow()
    let bodies = FakeBodies([mainURL.absoluteString: .body(rss(audio: "https://b.example.com/1.mp3"))])
    let source = LibraryAudioSource(id: episodeID(1), library: library, refresher: updates(bodies))
    #expect(try await source.url(refresh: true) == url("https://b.example.com/1.mp3"))
    // The feed is gone too: the old address is still an answer.
    let gone = LibraryAudioSource(id: episodeID(1), library: library, refresher: updates(FakeBodies([:])))
    #expect(try await gone.url(refresh: true) == url("https://b.example.com/1.mp3"))
    await #expect(throws: LibraryAudioSource.Unknown.self) {
      try await LibraryAudioSource(id: EpisodeID(rawValue: "x"), library: library, refresher: updates(bodies)).url(refresh: false)
    }
  }

  @Test func theOldEpisodesFollowTheShow() async throws {
    let bodies = FakeBodies([
      "https://radio-t.com/podcast.rss": .body(fixture("radio-t.xml")),
      "https://radio-t.com/podcast-archives.rss": .body(fixture("radio-t-archive.xml")),
    ])
    let show = try await updates(bodies).add("https://radio-t.com/podcast.rss")
    let first = await library.episodes(of: show).current.count
    #expect(first > 0)
    #expect(await eventually { await library.episodes(of: show).current.count > first })
    #expect(await library.show(show).current?.archiveLoadedAt != nil)
  }

  @Test func anArchiveThatFailedIsAskedForAgain() async throws {
    let isBroken = Mutex(true)
    let archive = "https://radio-t.com/podcast-archives.rss"
    let bodies = FakeBodies { address in
      if address.absoluteString != archive { return .body(fixture("radio-t.xml")) }
      return isBroken.withLock { $0 } ? .error(.timedOut) : .body(fixture("radio-t-archive.xml"))
    }
    func asked() -> Int { bodies.calls.count { $0.url.absoluteString == archive } }
    let feeds = updates(bodies)
    let show = try await feeds.add("https://radio-t.com/podcast.rss")
    try await library.subscribe(show)
    #expect(await eventually { asked() == 1 })
    isBroken.withLock { $0 = false }
    await feeds.refreshAll()
    #expect(await eventually { await library.show(show).current?.archiveLoadedAt != nil })
    #expect(asked() == 2)
    // Not again for a week.
    await feeds.refreshAll()
    await feeds.refreshAll()
    try await Task.sleep(for: .milliseconds(200))
    #expect(asked() == 2)
  }

  /// The server has deleted the audio: the fetcher asks for a new address every 30 s, all night.
  @Test func anEpisodeThatIsGoneDoesNotLoadItsFeedAgainAndAgain() async throws {
    let show = try await follow()
    let bodies = FakeBodies([mainURL.absoluteString: .body(rss(audio: "https://b.example.com/1.mp3"))])
    let feeds = updates(bodies)
    let source = LibraryAudioSource(id: episodeID(1), library: library, refresher: feeds)
    for _ in 0..<5 { _ = try await source.url(refresh: true) }
    #expect(bodies.calls.count == 1)
    // The listener pulls.
    await feeds.refresh(show)
    #expect(bodies.calls.count == 2)
  }
}
