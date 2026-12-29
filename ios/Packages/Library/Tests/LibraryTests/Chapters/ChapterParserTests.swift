import AudioCore
import Foundation
import Testing

@testable import Library

struct ChapterParserTests {
  @Test func radioT1043And1042() throws {
    let episodes = try FeedParser.parse(fixture("radio-t.xml")).episodes
    let first = ChapterParser.chapters(in: episodes[0].notes)
    #expect(first.count == 11)
    #expect(first[0] == Chapter(start: 0, title: "Вступление"))
    #expect(first[1] == Chapter(start: 323, title: "О циклах и заводах"))
    #expect(first[10] == Chapter(start: 8573, title: "Темы слушателей"))
    let second = ChapterParser.chapters(in: episodes[1].notes)
    #expect(second.count == 7)
    #expect(second[1] == Chapter(start: 2183, title: "Радостный выход GPT‑6.3 Astra"))
    #expect(second.last == Chapter(start: 7471, title: "Темы слушателей"))
  }

  @Test(arguments: [
    "00:00 Раз<br>05:23 Два", "0:00:00 - Раз<br/>0:05:23 - Два", "<p>(00:00) Раз</p><p>(05:23) Два</p>",
    "[00:00] – Раз\n[05:23] — Два", "<ul><li>00:00 Раз</li><li><a href=\"https://e.com\">05:23</a> Два</li></ul>",
    "<ol><li>00:00: Раз</li><li>05:23 | Два</li></ol>", "• 00:00 Раз\n- 05:23–Два",
    "0:00:00 — 0:05:23: Раз<br>0:05:23 — 0:09:25: Два", "00:00 - 02:38 - Раз\n[05:23–09:00] Два",
  ])
  func forms(html: String) {
    #expect(ChapterParser.chapters(in: html) == [Chapter(start: 0, title: "Раз"), Chapter(start: 323, title: "Два")])
  }

  @Test(arguments: [
    "Встречаемся в 11:30 у метро", "11:30 утра — начало стрима", "13:00 обед\n11:30 завтрак",
    "00:05 один раз\n00:05 тот же", "05:23\n06:00", "12:99 нет\n13:99 нет", "00:00 Раз\nсчёт 3:2",
    "http://example.com:8080 порт", "",
  ])
  func strayTimesAreNoChapters(html: String) {
    #expect(ChapterParser.chapters(in: html) == [])
  }

  @Test func aStrayTimeOrATypoDoesNotSpoilTheList() {
    let chapters = ChapterParser.chapters(
      in: "21:30 по Москве начинаем<br>00:00 Раз<br>05:00 Два<br>00:00 опечатка<br>09:00 Три")
    #expect(chapters.map(\.title) == ["Раз", "Два", "Три"])
  }

  @Test func timesPastTheEndAreLeftOut() {
    #expect(ChapterParser.chapters(in: "00:00 Раз\n01:00 Два\n59:00 Три", duration: 600).count == 2)
  }

  @Test func json() {
    let data = Data(
      """
      {"version":"1.2.0","chapters":[{"startTime":60.5,"title":"Два"},{"startTime":"0","title":" Раз "},
      {"startTime":30,"title":"картинка","toc":false},{"startTime":-1,"title":"x"},{"title":"y"},5]}
      """.utf8)
    #expect(ChapterJSON.chapters(from: data) == [Chapter(start: 0, title: "Раз"), Chapter(start: 60.5, title: "Два")])
    for bad in ["", "[]", "{\"chapters\":1}", "<html>"] { #expect(ChapterJSON.chapters(from: Data(bad.utf8)) == []) }
  }

  @Test func theFileOfPodcastChapters() async throws {
    let url = "https://e.com/c.json"
    let bodies = FakeBodies([url: .body(Data("{\"chapters\":[{\"startTime\":1,\"title\":\"Раз\"}]}".utf8))])
    #expect(try await ChapterJSON.load(link(url), bodies: bodies) == [Chapter(start: 1, title: "Раз")])
    #expect(bodies.calls.map(\.kind) == [.chapters])
    await #expect(throws: BodyError.status(404)) {
      try await ChapterJSON.load(link("https://e.com/none"), bodies: bodies)
    }
  }

  @Test func fileOverFeedOverDescription() {
    let file = [Chapter(start: 0, title: "f1"), Chapter(start: 1, title: "f2")]
    let feed = [Chapter(start: 0, title: "r1"), Chapter(start: 1, title: "r2")]
    let notes = "00:00 n1<br>01:00 n2"
    #expect(ChapterResolver.resolve(file: file, feed: feed, notes: notes) == file)
    #expect(ChapterResolver.resolve(file: [file[0]], feed: feed, notes: notes) == feed)
    #expect(ChapterResolver.resolve(file: [], feed: [], notes: notes).map(\.title) == ["n1", "n2"])
    #expect(ChapterResolver.resolve(file: [], feed: [], notes: "нет") == [])
  }
}
