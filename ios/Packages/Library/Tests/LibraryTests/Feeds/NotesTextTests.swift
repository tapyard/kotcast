import Foundation
import Testing

@testable import Library

struct NotesTextTests {
  @Test func paragraphsListsAndBreaks() {
    let html = """
      <p>Раз   и
      два</p><p>Три<br>четыре<br/><br />пять</p>
      <ul><li>а</li><li><p>б</p></li></ul><ol><li>в</li><li>г</li></ol>
      """
    #expect(NotesText.plain(html) == "Раз и два\n\nТри\nчетыре\n\nпять\n\n• а\n• б\n\n1. в\n2. г")
  }

  @Test func plainTextKeepsItsLines() {
    #expect(NotesText.plain("Раз\nДва  три\n\n\n\nЧетыре &amp; пять") == "Раз\nДва три\n\nЧетыре & пять")
  }

  @Test func boldItalicsAndLinks() throws {
    let text = NotesText.attributed(
      "a <b>b</b> <em>c</em> <a href=\"https://example.com/?x=1&amp;y=2\">d</a> <h3>e</h3>")
    let runs = text.runs.map { (String(text[$0.range].characters), $0) }
    let bold = try #require(runs.first { $0.0 == "b" })
    #expect(bold.1.inlinePresentationIntent == .stronglyEmphasized)
    let italic = try #require(runs.first { $0.0 == "c" })
    #expect(italic.1.inlinePresentationIntent == .emphasized)
    let linked = try #require(runs.first { $0.0 == "d" })
    #expect(linked.1.link == link("https://example.com/?x=1&y=2"))
    #expect(String(text.characters) == "a b c d\n\ne")
  }

  @Test(arguments: [
    "javascript:alert(1)", "JaVaScRiPt:alert(1)", "file:///etc/passwd", "tel:+1", "/relative", "data:text/html,x",
    "&#106;avascript:x",
  ])
  func unsafeLinksAreOnlyText(href: String) {
    let text = NotesText.attributed("<a href=\"\(href)\">x</a>")
    #expect(text.runs.allSatisfy { $0.link == nil })
    #expect(String(text.characters) == "x")
  }

  @Test func mailIsALink() {
    #expect(NotesText.attributed("<a href='mailto:a@example.com'>x</a>").runs.first?.link != nil)
  }

  @Test func scriptsStylesAndCommentsAreNotText() {
    let html = "a<script>var x = '<p>no</p>';</script><style>p{}</style><!-- no <b> -->b<img src=x onerror=y>"
    #expect(NotesText.plain(html) == "ab")
  }

  @Test(arguments: [
    "<", "a < b", "<<<>>>", "<p", "<a href=\"x", "</", "<!--", "<![CDATA[x", "<script>never closed", "&#x110000; &#55296;",
    String(repeating: "<ul><li>", count: 20_000), String(repeating: "&", count: 100_000),
    String(repeating: "<b><i><a href='https://e.com'>", count: 10_000) + "x",
  ])
  func nothingBreaksIt(html: String) {
    _ = NotesText.plain(html)
  }

  private func links(_ html: String) -> [String] {
    let text = NotesText.attributed(html)
    return text.runs.compactMap { run in run.link.map { "\(String(text[run.range].characters))|\($0.absoluteString)" } }
  }

  @Test(arguments: [
    ("Telegram-чат: https://t.me/podlodka", "https://t.me/podlodka"),
    ("<p>(см. https://e.com/a).</p>", "https://e.com/a"),
    ("https://en.wikipedia.org/wiki/X_(y), и", "https://en.wikipedia.org/wiki/X_(y)"),
    ("«HTTP://e.com/?a=1&amp;b=2»!", "HTTP://e.com/?a=1&b=2"),
  ])
  func addressesInPlainTextAreLinks(html: String, address: String) {
    #expect(links(html) == ["\(address)|\(address)"])
  }

  /// Minutes without a limit for the length of an address.
  @Test(.timeLimit(.minutes(1))) func anAddressFullOfBracketsDoesNotFreezeTheApp() {
    let hostile = "https://a.com/" + String(repeating: ")", count: 60_000)
    #expect(NotesText.plain(hostile) == hostile)
    #expect(links(hostile) == ["https://a.com/|https://a.com/"])
  }

  @Test func nothingElseBecomesALink() {
    #expect(links("fxfortrader.ru, ftp://e.com, https:// и <a href=\"javascript:x\">https://e.com</a>") == [])
    #expect(links("<a href=\"https://a.com\">see https://b.com</a>") == ["see https://b.com|https://a.com"])
  }

  @Test func aLinkWithoutASchemeIsHttps() {
    #expect(links("<a href=\"//aws.amazon.com/ecs/\">ECS</a>") == ["ECS|https://aws.amazon.com/ecs/"])
  }

  @Test func wordPressEmojiSurvive() {
    #expect(NotesText.plain("<p><img class=\"wp-smiley\" alt=\"🙏\"> да</p>") == "🙏 да")
  }
}
