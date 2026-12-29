import Foundation
import Testing

@testable import Library

private func rss(_ items: String, head: String = "<title>T</title>") -> Data {
  Data(
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"><channel>\(head)\(items)</channel></rss>
    """.utf8)
}

private func item(_ title: String, _ extra: String = "") -> String {
  "<item><title>\(title)</title><guid>\(title)</guid><enclosure url=\"https://example.com/\(title).mp3\" type=\"audio/mpeg\"/>\(extra)</item>"
}

struct FeedParserTests {
  @Test func radioT() throws {
    let feed = try FeedParser.parse(fixture("radio-t.xml"))
    #expect(feed.title == "Радио-Т")
    #expect(feed.summary == "Импровизации на темы высоких технологий")
    #expect(feed.artworkURL == link("https://radio-t.com/images/cover.jpg"))
    #expect(feed.siteURL == link("https://radio-t.com"))
    #expect(feed.episodes.map(\.title) == ["Радио-Т 1043", "Радио-Т 1042", "Радио-Т 1041"])
    let first = feed.episodes[0]
    #expect(first.guid == "https://radio-t.com/p/2026/12/19//podcast-1043/")
    #expect(first.audioURL == link("https://cdn.radio-t.com/rt_podcast1043.mp3"))
    #expect(first.byteCount == 158_875_971)
    #expect(first.mimeType == "audio/mp3")
    #expect(first.publishedAt == Date(timeIntervalSince1970: 1_797_700_638))
    #expect(first.duration == nil)
    #expect(first.artworkURL == link("https://radio-t.com/images/radio-t/rt1043.jpg"))
    #expect(first.notes.contains("00:05:23 <a href="))
  }

  @Test func archiveHasTheSameGuidsAndNoSizes() throws {
    let feed = try FeedParser.parse(fixture("radio-t-archive.xml"))
    #expect(feed.title == "Радио-Т Архивы")
    #expect(feed.episodes.count == 5)
    #expect(feed.episodes[0].guid == "https://radio-t.com/p/2026/12/19//podcast-1043/")
    #expect(feed.episodes[0].byteCount == nil)
    #expect(feed.episodes.allSatisfy { $0.publishedAt != nil })
  }

  @Test func bothZavtracastFeeds() throws {
    let mirror = try FeedParser.parse(fixture("zavtracast-mirror.xml"))
    let site = try FeedParser.parse(fixture("zavtracast-site.xml"))
    #expect(mirror.selfURL == link("https://feeds.podcastmirror.com/zavtracast"))
    #expect(site.selfURL == link("https://zavtracast.ru/feed/podcast"))
    #expect(mirror.podcastGUID == "c866c6d3-1542-5c40-a897-c5f3f9911bb5")
    #expect(mirror.artworkURL == link("https://feeds.podcastmirror.com/~images/2426841797506465.jpeg"))
    #expect(mirror.episodes.map(\.guid) == site.episodes.map(\.guid))
    #expect(mirror.episodes.map(\.audioURL) == site.episodes.map(\.audioURL))
    #expect(mirror.episodes[0].duration == 17303.0)
    // The full text, not the teaser.
    #expect(mirror.episodes[0].notes.contains("Шоуноты"))
  }

  @Test(arguments: [
    ("5423", 5423.0), ("12:34", 754), ("1:02:03", 3723), ("01:02:03.5", 3723.5), ("90:00", 5400),
  ])
  func durations(text: String, seconds: Double) throws {
    let feed = try FeedParser.parse(rss(item("a", "<itunes:duration>\(text)</itunes:duration>")))
    #expect(feed.episodes[0].duration == seconds)
  }

  @Test(arguments: ["", "0", "-5", "about an hour", "1:99", "1:2:3:4", "1e99"])
  func badDurationsAreNoDuration(text: String) throws {
    let feed = try FeedParser.parse(rss(item("a", "<itunes:duration>\(text)</itunes:duration>")))
    #expect(feed.episodes.count == 1)
    #expect(feed.episodes[0].duration == nil)
  }

  @Test(arguments: [
    "Sat, 19 Dec 2026 17:17:18 UTC", "Sat, 19 Dec 2026 17:17:18 GMT", "Sat, 19 Dec 2026 20:17:18 +0300",
    "19 Dec 2026 17:17:18 +0000", "Saturday, 19 December 2026 17:17:18 Z", "Sat, 19 Dec 26 12:17:18 EST",
    "Sat,  19  Dec  2026  17:17:18", "2026-12-19T17:17:18Z", "2026-12-19T20:17:18.123+03:00", "2026-12-19 17:17:18",
    "Mon, 19 Dec 2026 17:17:18 +00:00",
  ])
  func dates(text: String) throws {
    let feed = try FeedParser.parse(rss(item("a", "<pubDate>\(text)</pubDate>")))
    #expect(feed.episodes[0].publishedAt == Date(timeIntervalSince1970: 1_797_700_638))
  }

  @Test(arguments: ["yesterday", "", "32 Dec 2026", "19 Foo 2026 10:00:00", "2026-13-01"])
  func badDateIsNoDate(text: String) throws {
    let feed = try FeedParser.parse(rss(item("a", "<pubDate>\(text)</pubDate>")))
    #expect(feed.episodes.count == 1)
    #expect(feed.episodes[0].publishedAt == nil)
  }

  @Test func itemsThatCannotBePlayedAreSkipped() throws {
    let feed = try FeedParser.parse(
      rss(
        "<item><title>no enclosure</title></item>"
          + "<item><title>no url</title><enclosure type=\"audio/mpeg\"/></item>"
          + "<item><title>not http</title><enclosure url=\"file:///etc/passwd\" type=\"audio/mpeg\"/></item>"
          + "<item><title>picture</title><enclosure url=\"https://example.com/a.jpg\" type=\"image/jpeg\"/></item>"
          + item("good")
          + "<item><enclosure url=\"https://example.com/untitled.mp3\" length=\"oops\"/></item>"))
    #expect(feed.episodes.map(\.title) == ["good", "untitled"])
    #expect(feed.episodes[1].guid == nil)
    #expect(feed.episodes[1].byteCount == nil)
  }

  @Test func aGuidOfTwoFilesNamesNeither() throws {
    func entry(_ guid: String, _ file: String) -> String {
      "<item><guid>\(guid)</guid><enclosure url=\"https://example.com/\(file)\"/></item>"
    }
    let feed = try FeedParser.parse(
      rss(entry("1", "a.mp3") + entry("1", "b.mp3") + entry("2", "c.mp3") + entry("2", "c.mp3")))
    #expect(feed.episodes.map(\.guid) == [nil, nil, "2"])
  }

  @Test func brokenEntitiesAndStrayBytesDoNotStopTheFeed() throws {
    var data = Data("\n\n  ".utf8)
    data.append(
      rss(
        "<item><title>Tom &amp; Jerry &mdash; A&B&nbsp;C &unknown; &#0;&#x1F600; &#60;b&#62;</title>"
          + "<enclosure url=\"https://example.com/a.mp3?x=1&y=2\"/>"
          + "<description><![CDATA[&nbsp; stays & as it is]]></description></item>\u{1}\u{B}"))
    let episode = try FeedParser.parse(data).episodes[0]
    #expect(episode.title == "Tom & Jerry — A&B C &unknown; 😀 <b>")
    #expect(episode.audioURL == link("https://example.com/a.mp3?x=1&y=2"))
    #expect(episode.notes == "&nbsp; stays & as it is")
  }

  @Test func aBrokenItemIsDroppedAndTheOthersLoad() throws {
    let feed = try FeedParser.parse(
      rss(item("one") + item("two", "<description>a <br> b</description>") + item("three", "<x>1 < 2</x>") + item("four")))
    #expect(feed.title == "T")
    #expect(feed.episodes.map(\.title) == ["one", "four"])
  }

  @Test func cutOffAndForeignAnswersAreErrors() {
    let whole = fixture("radio-t.xml")
    #expect(throws: FeedError.damaged) { try FeedParser.parse(whole.prefix(whole.count / 2)) }
    #expect(throws: FeedError.notAFeed) { try FeedParser.parse(fixture("radio-t-page.html")) }
    for text in ["", "<html><body><p>Blocked<br></body></html>", "{\"a\":1}", "<?xml version=\"1.0\"?><feed/>"] {
      #expect(throws: FeedError.notAFeed) { try FeedParser.parse(Data(text.utf8)) }
    }
  }

  @Test func everyCutOfAFeedIsHandled() {
    let whole = Array(fixture("zavtracast-mirror.xml"))
    for length in stride(from: 0, to: whole.count - 200, by: 97) {
      #expect(throws: FeedError.self) { try FeedParser.parse(Data(whole[..<length])) }
    }
  }

  @Test func windows1251AndByteOrderMark() throws {
    let text = "<?xml version=\"1.0\" encoding=\"windows-1251\"?><rss><channel><title>Привет</title></channel></rss>"
    #expect(try FeedParser.parse(text.data(using: .windowsCP1251)!).title == "Привет")
    var marked = Data([0xEF, 0xBB, 0xBF])
    marked.append(rss("", head: "<title>Привет</title>"))
    #expect(try FeedParser.parse(marked).title == "Привет")
  }

  @Test func noEntityIsDeclaredOrFetched() throws {
    let text = """
      <?xml version="1.0"?>
      <!DOCTYPE rss [ <!ENTITY x SYSTEM "file:///etc/hosts"> <!ENTITY a "aaaaaaaaaa"> <!ENTITY b "&a;&a;&a;&a;"> ]>
      <rss><channel><title>&x;&b;</title></channel></rss>
      """
    #expect(try FeedParser.parse(Data(text.utf8)).title == "&x;&b;")
  }

  @Test func channelFieldsAndChapters() throws {
    let head = """
      <title>T</title><itunes:author>A</itunes:author><image><url>https://example.com/i.png</url><title>no</title></image>
      <itunes:new-feed-url>https://example.com/new</itunes:new-feed-url>
      <itunes:owner><itunes:author>no</itunes:author></itunes:owner>
      """
    let feed = try FeedParser.parse(
      rss(
        item(
          "a",
          """
          <podcast:chapters url="https://example.com/c.json" type="application/json+chapters"/>
          <psc:chapters><psc:chapter start="00:01:00.500" title="Два"/><psc:chapter start="0" title="Раз"/>
          <psc:chapter start="nonsense" title="x"/></psc:chapters>
          """), head: head))
    #expect(feed.author == "A")
    #expect(feed.artworkURL == link("https://example.com/i.png"))
    #expect(feed.newFeedURL == link("https://example.com/new"))
    #expect(feed.episodes[0].chaptersURL == link("https://example.com/c.json"))
    #expect(
      feed.episodes[0].chapters == [Chapter(start: 0, title: "Раз"), Chapter(start: 60.5, title: "Два")])
  }

  @Test func relativeAddressesAreResolved() throws {
    let feed = try FeedParser.parse(
      rss("<item><enclosure url=\"/audio/a.mp3\"/></item>"), from: link("https://example.com/feed/rss"))
    #expect(feed.episodes[0].audioURL == link("https://example.com/audio/a.mp3"))
  }

  @Test(arguments: [
    "<rss><item><title>x</title></item></rss>",
    "<rss><channel><item><channel><item/></channel><title>x</title></item></channel></rss>",
    "<rss><channel><item><image><item><guid>1</guid></item></image></item></channel></rss>",
    "<rss><title>x</title><url>y</url></rss>",
  ])
  func itemsInStrangePlacesDoNotCrash(text: String) throws {
    #expect(try FeedParser.parse(Data(text.utf8)).episodes == [])
  }

  @Test func angleBracketsStayInATitle() throws {
    let feed = try FeedParser.parse(rss("", head: "<title>Array&lt;Int&gt; &amp;quot;x&amp;quot;</title>"))
    #expect(feed.title == "Array<Int> \"x\"")
  }

  /// The size of the archive of Радио-Т.
  @Test func aThousandItemsAreQuick() throws {
    let text = String(repeating: "Текст выпуска & ссылки<br>\n", count: 130)
    let items = (0..<1044).map { item("e\($0)", "<description><![CDATA[\(text)]]></description>") }.joined()
    let data = rss(items)
    let clock = ContinuousClock()
    var count = 0
    let spent = try clock.measure { count = try FeedParser.parse(data).episodes.count }
    #expect(count == 1044)
    #expect(spent < .seconds(5), "\(data.count) bytes took \(spent)")
  }
}
