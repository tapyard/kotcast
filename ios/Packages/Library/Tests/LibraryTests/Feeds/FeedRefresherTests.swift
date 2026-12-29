import AudioCore
import Foundation
import Synchronization
import Testing

@testable import Library

private let podcast = "https://radio-t.com/podcast.rss"
private let burner = "https://feeds.feedburner.com/Radio-t"
private let archive = "https://radio-t.com/podcast-archives.rss"
private let mirror = "https://feeds.podcastmirror.com/zavtracast"
private let site = "https://zavtracast.ru/feed/podcast"

private func simple(_ title: String, _ guids: [String], new: String? = nil) -> Data {
  let items = guids.map {
    "<item><title>\($0)</title><guid>\($0)</guid><enclosure url=\"https://e.com/\($0).mp3\"/></item>"
  }
  let moved = new.map { "<itunes:new-feed-url>\($0)</itunes:new-feed-url>" } ?? ""
  return Data("<rss><channel><title>\(title)</title>\(moved)\(items.joined())</channel></rss>".utf8)
}

/// Answers that a test can change between two calls.
private final class Server: Sendable {
  private let table: Mutex<[String: FakeBodies.Answer]>

  init(_ answers: [String: FakeBodies.Answer]) { table = Mutex(answers) }

  func set(_ url: String, _ answer: FakeBodies.Answer) { table.withLock { $0[url] = answer } }

  func answer(_ url: URL) -> FakeBodies.Answer { table.withLock { $0[url.absoluteString] ?? .error(.status(404)) } }
}

private struct Setup {
  let test: TestLibrary
  let server: Server
  let bodies: FakeBodies
  let refresher: FeedRefresher
  var library: Library { test.library }

  init(_ answers: [String: FakeBodies.Answer]) throws {
    test = try TestLibrary()
    let server = Server(answers)
    self.server = server
    bodies = FakeBodies { server.answer($0) }
    refresher = FeedRefresher(library: test.library, bodies: bodies)
  }

  func titles(_ id: ShowID) async -> [String] { await library.episodes(of: id).current.map(\.title) }
  func show(_ id: ShowID) async -> Show { await library.show(id).current! }
}

private let radioT: [String: FakeBodies.Answer] = [
  podcast: .body(fixture("radio-t.xml"), etag: "v1"),
  burner: .body(fixture("radio-t.xml")),
  archive: .body(fixture("radio-t-archive.xml")),
]

struct FeedRefresherTests {
  @Test func radioTWithItsArchiveIsOneShow() async throws {
    let setup = try Setup(radioT)
    let id = try await setup.refresher.add(podcast)
    #expect(await setup.titles(id).count == 3)
    // The archive is not part of adding, and comes when asked for.
    #expect(setup.bodies.calls.map(\.url.absoluteString) == [podcast])
    #expect(try await setup.refresher.refreshArchive(id) == .updated)
    #expect(setup.bodies.calls.last?.kind == .archive)
    #expect(await setup.titles(id).count == 5)
    let show = await setup.show(id)
    #expect(show.title == "Радио-Т")
    #expect(show.artworkURL == link("https://radio-t.com/images/cover.jpg"))
    #expect(show.archiveURL == link(archive))
    // By the other addresses it is the same show, and nothing is loaded for it.
    #expect(try await setup.refresher.add(burner) == id)
    #expect(try await setup.refresher.add(archive) == id)
    #expect(setup.bodies.calls.count == 2)
  }

  @Test func theArchiveFirstStillGivesTheShow() async throws {
    let setup = try Setup(radioT)
    let id = try await setup.refresher.add(archive)
    let show = await setup.show(id)
    #expect(show.title == "Радио-Т")
    #expect(show.firstFeedURL == link(podcast))
    #expect(await setup.titles(id).count == 5)
    #expect(try await setup.refresher.add(podcast) == id)
  }

  @Test func theArchiveIsLoadedOnceAWeek() async throws {
    let setup = try Setup(radioT)
    let id = try await setup.refresher.add(podcast)
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    #expect(try await setup.refresher.refreshArchive(id, now: start) == .updated)
    #expect(try await setup.refresher.refreshArchive(id, now: start + 6 * 86400) == nil)
    #expect(try await setup.refresher.refreshArchive(id, now: start + 7 * 86400) == .updated)
    try await setup.library.subscribe(id)
    for await _ in setup.refresher.refreshAll() {}
    #expect(setup.bodies.calls.filter { $0.url.absoluteString == archive }.count == 2)
  }

  @Test(arguments: [[mirror, site], [site, mirror]])
  func theTwoFeedsOfZavtracastAreOneShow(addresses: [String]) async throws {
    let setup = try Setup([
      mirror: .body(fixture("zavtracast-mirror.xml")), site: .body(fixture("zavtracast-site.xml")),
    ])
    let first = try await setup.refresher.add(addresses[0])
    let before = await setup.library.episodes(of: first).current.map(\.id)
    let second = try await setup.refresher.add(addresses[1])
    #expect(first == second)
    #expect(await setup.library.episodes(of: first).current.map(\.id) == before)
    #expect(before.count == 3)
    #expect(try await setup.refresher.refreshArchive(first) == nil)
  }

  @Test func refreshTellsWhatHappened() async throws {
    let setup = try Setup(radioT)
    let id = try await setup.refresher.add(podcast)
    setup.server.set(podcast, .notModified)
    let before = await setup.show(id).refreshedAt!
    #expect(try await setup.refresher.refresh(id) == .unchanged)
    #expect(await setup.show(id).refreshedAt! > before)
    #expect(setup.bodies.calls.last?.validator == BodyValidator(etag: "v1"))
    for (answer, result) in [
      (FakeBodies.Answer.error(.offline), RefreshResult.offline), (.error(.timedOut), .failed),
      (.body(Data("<html>".utf8)), .failed), (.body(fixture("radio-t.xml")), .updated),
    ] {
      setup.server.set(podcast, answer)
      #expect(try await setup.refresher.refresh(id) == result)
    }
    #expect(try await setup.refresher.refresh(ShowID(feedURL: link("https://e.com/none"))) == .failed)
  }

  @Test func aNewAddressThatDoesNotLoadLeavesTheFirst() async throws {
    let setup = try Setup([
      "https://old.com/feed": .body(simple("A", ["1"], new: "https://new.com/feed"), etag: "old")
    ])
    let id = try await setup.refresher.add("https://old.com/feed")
    #expect(await setup.show(id).feedURL == link("https://new.com/feed"))
    setup.server.set("https://old.com/feed", .body(simple("A", ["2", "1"], new: "https://new.com/feed")))
    #expect(try await setup.refresher.refresh(id) == .updated)
    let urls = setup.bodies.calls.suffix(2).map(\.url.absoluteString)
    #expect(urls == ["https://new.com/feed", "https://old.com/feed"])
    #expect(setup.bodies.calls.last?.validator == nil)
    #expect(await setup.titles(id).count == 2)
  }

  @Test func refreshAllAsksFollowedShowsThreeAtATime() async throws {
    let addresses = (0..<8).map { "https://e.com/\($0)" }
    let test = try TestLibrary()
    let bodies = FakeBodies(delay: .milliseconds(20)) { url in
      .body(simple(url.lastPathComponent, ["g\(url.lastPathComponent)"]))
    }
    let refresher = FeedRefresher(library: test.library, bodies: bodies)
    var followed: Set<ShowID> = []
    for address in addresses {
      let id = try await refresher.add(address)
      if followed.count < 7 {
        try await test.library.subscribe(id)
        followed.insert(id)
      }
    }
    var results: [ShowRefresh] = []
    for await result in refresher.refreshAll() { results.append(result) }
    #expect(Set(results.map(\.show)) == followed)
    #expect(results.allSatisfy { $0.result == .updated })
    #expect(bodies.peak == 3)
    #expect(bodies.calls.count == 15)
  }

  @Test func aKnownShowThatIsNotFollowedIsRefreshedAfterHalfAnHour() async throws {
    let setup = try Setup(["https://a.com/feed": .body(simple("A", ["1"]))])
    let id = try await setup.refresher.add("a.com/feed")
    setup.server.set("https://a.com/feed", .body(simple("A", ["2", "1"])))
    #expect(try await setup.refresher.add("a.com/feed") == id)
    #expect(setup.bodies.calls.count == 1)

    try await setup.library.markRefreshed(id, at: .now - 31 * 60)
    #expect(try await setup.refresher.add("a.com/feed") == id)
    #expect(await setup.titles(id).count == 2)

    try await setup.library.markRefreshed(id, at: .now - 31 * 60)
    setup.server.set("https://a.com/feed", .error(.timedOut))
    #expect(try await setup.refresher.add("a.com/feed") == id)
    #expect(setup.bodies.calls.count == 3)

    // Followed, it is the business of `refreshAll`.
    try await setup.library.subscribe(id)
    #expect(try await setup.refresher.add("a.com/feed") == id)
    #expect(setup.bodies.calls.count == 3)
  }

  @Test func aSilentShowTakesTheAddressItIsAddedBy() async throws {
    let setup = try Setup([
      podcast: .body(fixture("radio-t.xml")), burner: .body(fixture("radio-t.xml")),
    ])
    let id = try await setup.refresher.add(podcast)
    try await setup.library.subscribe(id)
    _ = try await setup.refresher.add(burner)
    #expect(await setup.show(id).feedURL == link(podcast))
    try await setup.library.markRefreshed(id, at: .now - 8 * 86400)

    // The load fails: the show as it is known.
    setup.server.set(podcast, .error(.timedOut))
    #expect(try await setup.refresher.add(podcast) == id)
    #expect(await setup.show(id).feedURL == link(podcast))

    #expect(try await setup.refresher.add(burner) == id)
    #expect(await setup.show(id).feedURL == link(burner))
  }

  /// It calls itself the open one and carries the same episodes. Its audio has a new signature each time.
  @Test func aPaidFeedIsAShowOfItsOwn() async throws {
    func paid(_ guids: [String], signature: String) -> FakeBodies.Answer {
      let items = guids.map { "<item><title>\($0)</title><guid>\($0)</guid><enclosure url=\"https://e.com/\($0).mp3?token-hash=\(signature)\"/></item>" }
      let own = "<atom:link rel=\"self\" href=\"\(site)\"/><itunes:new-feed-url>\(site)</itunes:new-feed-url><podcast:guid>g</podcast:guid>"
      return .body(Data("<rss><channel><title>Лор</title>\(own)\(items.joined())</channel></rss>".utf8))
    }
    let (first, second) = ("https://www.patreon.com/rss/lore?auth=one&show=7", "https://www.patreon.com/rss/lore?auth=two&show=7")
    let setup = try Setup([site: .body(simple("Лор", ["1", "2", "3"])), first: paid(["1", "2", "3"], signature: "a")])
    let open = try await setup.refresher.add(site)
    let own = try await setup.refresher.add(first)
    #expect(own != open)
    let ids = await setup.library.episodes(of: own).current.map(\.id)

    setup.server.set(first, paid(["1", "2", "3", "4"], signature: "b"))
    #expect(try await setup.refresher.refresh(own) == .updated)
    #expect(await setup.titles(own).sorted() == ["1", "2", "3", "4"])
    #expect(await setup.titles(open).count == 3)
    #expect(await setup.library.episode(ids[0]).current?.audioURL.query() == "token-hash=b")

    // The old link was taken back, the listener brings the new one.
    setup.server.set(first, .error(.status(403)))
    setup.server.set(second, paid(["1", "2", "3", "4", "5"], signature: "c"))
    #expect(try await setup.refresher.add(second) == own)
    #expect(await setup.show(own).feedURL == link(second))
    #expect(await setup.titles(own).count == 5)
    #expect(try await setup.refresher.refresh(own) == .updated)
    #expect(await Set(setup.library.episodes(of: own).current.map(\.id)).isSuperset(of: ids))
    // Another show of the same author.
    let other = "https://www.patreon.com/rss/lore?auth=two&show=8"
    setup.server.set(other, paid(["x"], signature: "c"))
    #expect(try await setup.refresher.add(other) != own)
  }

  @Test(arguments: [
    ("https://www.patreon.com/rss/a?auth=x&show=1", "https://www.patreon.com/rss/a?show=1"),
    ("https://www.patreon.com/rss/a?auth=x", "https://www.patreon.com/rss/a"),
    ("https://api.boosty.to/v1/blog/a/rss/feed/9aab24ec-051a", "https://api.boosty.to/v1/blog/a/rss/feed"),
    ("https://e.com/feed?token=x", nil), ("https://api.substack.com/feed/podcast/1/private/x.rss", nil), ("https://u:p@e.com/feed", nil),
  ]) func personalFeeds(address: String, rest: String?) {
    #expect(link(address).isPersonalFeed)
    #expect(link(address).withoutSecret?.absoluteString == rest)
  }

  @Test(arguments: [podcast, burner, mirror, "https://e.com/feed?id=5&token=", "https://www.patreon.com/rss/a"])
  func openFeeds(address: String) { #expect(!link(address).isPersonalFeed) }

  @Test func addFailsWithTheWordsOfTheLink() async throws {
    let setup = try Setup([:])
    await #expect(throws: LinkError.notFound) { try await setup.refresher.add("e.com/none") }
    await #expect(throws: LinkError.badAddress) { try await setup.refresher.add("нет") }
  }
}
