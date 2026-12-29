import AudioCore
import Foundation
import Testing

@testable import Library

private func feed(episodes: Int) -> Data {
  let items = (0..<episodes).map { "<item><title>\($0)</title><enclosure url=\"https://e.com/\($0).mp3\"/></item>" }
  return Data("<rss><channel><title>\(episodes)</title>\(items.joined())</channel></rss>".utf8)
}

private func page(_ head: String) -> Data { Data("<!doctype html><html><head>\(head)</head></html>".utf8) }

private func alternate(_ href: String) -> String {
  "<link rel=\"alternate\" type=\"application/rss+xml\" href=\"\(href)\">"
}

struct LinkResolverTests {
  @Test func thePageOfAnAuthorWhoIsPaid() async throws {
    let personal = "https://api.boosty.to/v1/blog/a/rss/feed/secret"
    let resolver = LinkResolver(bodies: FakeBodies([personal: .body(feed(episodes: 2))]))
    await #expect(throws: LinkError.boosty) { try await resolver.resolve("boosty.to/zavtracast") }
    await #expect(throws: LinkError.patreon) { try await resolver.resolve("https://www.patreon.com/zavtracast") }
    #expect(try await resolver.resolve(personal).feed.episodes.count == 2)
  }

  @Test(arguments: ["https://e.com/feed", "e.com/feed", "  e.com/feed\n", "feed://e.com/feed", "feed:https://e.com/feed"])
  func aFeed(text: String) async throws {
    let bodies = FakeBodies(["https://e.com/feed": .body(feed(episodes: 2), etag: "v", finalURL: link("https://cdn.e.com/x"))])
    let found = try await LinkResolver(bodies: bodies).resolve(text)
    #expect(found.url == link("https://e.com/feed"))
    #expect(found.feed.episodes.count == 2)
    #expect(found.validator == BodyValidator(etag: "v"))
    #expect(bodies.calls.map(\.kind) == [.feed])
  }

  @Test func radioTBySiteName() async throws {
    let bodies = FakeBodies([
      "https://radio-t.com": .body(fixture("radio-t-page.html"), finalURL: link("https://radio-t.com/")),
      "https://radio-t.com/podcast.rss": .body(fixture("radio-t.xml")),
    ])
    let found = try await LinkResolver(bodies: bodies).resolve("radio-t.com")
    #expect(found.url == link("https://radio-t.com/podcast.rss"))
    #expect(found.feed.title == "Радио-Т")
  }

  /// `zavtracast.ru` names the feed of the whole site first, then the podcast, then the comments.
  @Test func theFeedWithTheMostEpisodes() async throws {
    let bodies = FakeBodies([
      "https://z.ru": .body(
        page(alternate("/feed/") + alternate("/feed/podcast") + alternate("/comments/feed/") + alternate("/gone"))),
      "https://z.ru/feed/": .body(feed(episodes: 0)),
      "https://z.ru/feed/podcast": .body(feed(episodes: 3)),
      "https://z.ru/comments/feed/": .body(feed(episodes: 1)),
    ])
    let found = try await LinkResolver(bodies: bodies).resolve("z.ru")
    #expect(found.url == link("https://z.ru/feed/podcast"))
    #expect(bodies.calls.count == 5)
  }

  /// `podcast.ru` links to its feed in an `<a>`.
  @Test(arguments: ["/1/rss", "https://p.ru/show.rss", "/feed/"])
  func aFeedAPageOnlyLinksTo(href: String) async throws {
    let address = URL(string: href, relativeTo: link("https://p.ru/1"))!.absoluteString
    let bodies = FakeBodies([
      "https://p.ru/1": .body(
        page(alternate("/comments") + "<a href=\"/about\">a</a><a href=\"\(href)\">RSS</a>")),
      "https://p.ru/comments": .body(feed(episodes: 0)),
      address: .body(feed(episodes: 2)),
    ])
    let found = try await LinkResolver(bodies: bodies).resolve("p.ru/1")
    #expect(found.url.absoluteString == address)
    #expect(bodies.calls.count == 3)
  }

  /// `podlodka.io` names no feed at all, only Apple Podcasts; its link to an app is not one.
  @Test func theApplePodcastsLinkOfAPage() async throws {
    let answer = Data("{\"results\":[{\"collectionName\":\"R\",\"feedUrl\":\"https://e.com/feed\"}]}".utf8)
    let bodies = FakeBodies { url in
      switch url.host() {
      case "p.io":
        .body(
          page(
            "<a href=\"https://itunes.apple.com/ru/app/x/id1\">app</a>"
              + "<a href=\"https://podcasts.apple.com/ru/podcast/x/id42\">Apple</a>"))
      case "itunes.apple.com": .body(answer)
      default: .body(feed(episodes: 1))
      }
    }
    let found = try await LinkResolver(bodies: bodies).resolve("p.io")
    #expect(found.url == link("https://e.com/feed"))
    #expect(bodies.calls[1].url.absoluteString.hasPrefix("https://itunes.apple.com/lookup?id=42&"))
    #expect(bodies.calls.count == 3)
  }

  @Test(arguments: [BodyError.timedOut, .tooLarge, .failed, .status(500), .status(503)])
  func aLoadThatFailsIsSaidPlainly(error: BodyError) async {
    let bodies = FakeBodies([
      "https://a.com": .error(error), "https://page.com": .body(page(alternate("https://a.com"))),
    ])
    for text in ["a.com", "page.com"] {
      await #expect(throws: LinkError.notLoaded) { try await LinkResolver(bodies: bodies).resolve(text) }
    }
    #expect(LinkError.notLoaded.localizedDescription == "Не удалось загрузить подкаст")
  }

  @Test func alternatesAsPagesWriteThem() {
    let html = """
      <!-- <link rel=alternate type=application/rss+xml href=/comment> --><base href="https://b.com/dir/">
      <link type=application/rss+xml rel=alternate title="Радио-Т Подкаст" href=https://radio-t.com/podcast.rss>
      <LINK REL='alternate nofollow' TYPE='application/RSS+xml' HREF='rss?a=1&amp;b=2'>
      <link rel="alternate" type="application/json+oembed" href="/oembed"><link rel="stylesheet" href="/s.css">
      <link rel="alternate" type="application/rss+xml" href="javascript:x">
      """
    #expect(
      LinkResolver.feeds(of: HTMLScanner.tokens(html), at: link("https://a.com/p"))
        == [link("https://radio-t.com/podcast.rss"), link("https://b.com/dir/rss?a=1&b=2")])
  }

  @Test(arguments: [
    ("https://podcasts.apple.com/ru/podcast/%D1%80/id256504435?i=1000", "ru"),
    ("podcasts.apple.com/us/podcast/x/id256504435", "us"), ("https://itunes.apple.com/podcast/id256504435", "ru"),
  ])
  func anApplePodcastsLink(text: String, country: String) async throws {
    let answer = Data("{\"results\":[{\"collectionName\":\"R\",\"feedUrl\":\"https://e.com/feed\"}]}".utf8)
    let bodies = FakeBodies { url in
      url.host() == "itunes.apple.com" ? .body(answer) : .body(feed(episodes: 1))
    }
    let found = try await LinkResolver(bodies: bodies).resolve(text)
    #expect(found.url == link("https://e.com/feed"))
    let lookup = bodies.calls[0].url.absoluteString
    #expect(lookup.hasPrefix("https://itunes.apple.com/lookup?id=256504435&"))
    #expect(lookup.hasSuffix("&country=\(country)"))
  }

  @Test(arguments: [
    "https://youtu.be/abc", "youtube.com/watch?v=abc", "https://m.youtube.com/@x",
  ])
  func youTubeIsRefusedWithoutLoading(text: String) async {
    let bodies = FakeBodies([:])
    await #expect(throws: LinkError.youtube) { try await LinkResolver(bodies: bodies).resolve(text) }
    #expect(bodies.calls.isEmpty)
    #expect(LinkError.youtube.localizedDescription == "Не нашли подкаст. Попробуйте прямую ссылку на RSS.")
  }

  @Test(arguments: ["", "радио", "два слова.com", "ftp://e.com/x", "mailto:a@e.com", "https://", "javascript:alert(1)"])
  func notAnAddress(text: String) async {
    await #expect(throws: LinkError.badAddress) { try await LinkResolver(bodies: FakeBodies([:])).resolve(text) }
  }

  @Test func pagesWithoutAFeedAndFailures() async {
    let bodies = FakeBodies([
      "https://plain.com": .body(page("<title>x</title>")),
      "https://empty.com": .body(feed(episodes: 0)),
      "https://offline.com": .error(.offline),
      "https://slow.com": .error(.timedOut),
      "https://half.com": .body(page(alternate("https://offline.com"))),
      "https://broken.com": .body(page(alternate("https://slow.com"))),
      "https://podcasts.apple.com/ru/channel/x": .body(feed(episodes: 1)),
      "https://itunes.apple.com/lookup?id=1&entity=podcast&media=podcast&country=ru": .body(Data("{\"results\":[]}".utf8)),
    ])
    let cases: [(String, LinkError)] = [
      ("plain.com", .notFound), ("empty.com", .notFound), ("offline.com", .offline), ("slow.com", .notLoaded),
      ("half.com", .offline), ("broken.com", .notLoaded), ("podcasts.apple.com/ru/channel/x", .notFound),
      ("podcasts.apple.com/ru/podcast/x/id1", .notFound), ("missing.com", .notFound),
    ]
    for (text, error) in cases {
      await #expect(throws: error, "\(text)") { try await LinkResolver(bodies: bodies).resolve(text) }
    }
  }

  @Test func cancellationIsNotAFailure() async {
    let task = Task { try await LinkResolver(bodies: FakeBodies { _ in .hang }).resolve("e.com") }
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
  }
}
