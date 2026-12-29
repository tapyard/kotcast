import AudioCore
import Foundation
import Testing

@testable import Library

/// Written as `r3`: published on day 3. `!` finished, `+` on disk, `?` without a date.
private func episode(_ text: String) -> NextEpisodePicker.Candidate {
  let name = text.filter { !"!+?".contains($0) }
  let day = text.contains("?") ? nil : Double(name.filter(\.isNumber))
  return .init(
    id: EpisodeID(rawValue: name), publishedAt: day.map { Date(timeIntervalSince1970: $0 * 86_400) },
    isFinished: text.contains("!"), isOnDisk: text.contains("+"))
}

private func episodes(_ text: String) -> [NextEpisodePicker.Candidate] { text.split(separator: " ").map { episode(String($0)) } }

struct NextEpisodePickerTests {
  struct Case: Sendable, CustomTestStringConvertible {
    var testDescription: String
    var current: String? = "r3"
    var rule: EndRule
    var queue = ""
    var show = ""
    var subscribed = ""
    var online = true
    var next: String?
  }

  static let cases: [Case] = [
    Case(testDescription: "stop", rule: .stop, queue: "z1", show: "r4", subscribed: "z9", next: nil),
    Case(testDescription: "queue: its first", rule: .queue, queue: "z1 z2", show: "r4", next: "z1"),
    Case(testDescription: "queue: a finished one was put there on purpose", rule: .queue, queue: "z1! z2", next: "z1"),
    Case(testDescription: "queue: not the current one again", rule: .queue, queue: "r3 z2", next: "z2"),
    Case(testDescription: "queue empty: the show goes on", rule: .queue, show: "r5 r3 r4 r2", next: "r4"),
    Case(testDescription: "queue empty, show heard: nothing", rule: .queue, show: "r3 r4! r2!", subscribed: "z9", next: nil),
    Case(testDescription: "queue offline: skips what is not on disk", rule: .queue, queue: "z1 z2+", show: "r4+", online: false, next: "z2"),
    Case(testDescription: "queue offline, none on disk: the show", rule: .queue, queue: "z1 z2", show: "r4 r5+", online: false, next: "r5"),
    Case(testDescription: "show: the next newer, not the newest", rule: .nextInShow, queue: "z1", show: "r9 r2 r5 r4", next: "r4"),
    Case(testDescription: "show: finished ones are skipped", rule: .nextInShow, show: "r4! r5", next: "r5"),
    Case(testDescription: "show: nothing newer, the newest of the rest", rule: .nextInShow, show: "r1 r2", next: "r2"),
    Case(testDescription: "show: two episodes given are enough", rule: .nextInShow, show: "r4 r9", next: "r4"),
    Case(testDescription: "show offline", rule: .nextInShow, show: "r4 r5 r1+", online: false, next: "r1"),
    Case(testDescription: "show offline, nothing on disk", rule: .nextInShow, show: "r4 r5", online: false, next: nil),
    Case(testDescription: "show: current without a date", current: "r3?", rule: .nextInShow, show: "r1 r5 r4", next: "r5"),
    Case(testDescription: "show: an episode without a date comes last", rule: .nextInShow, show: "r8? r1", next: "r1"),
    Case(testDescription: "newest of all", rule: .newest, queue: "z1", show: "r4", subscribed: "r4 z9 z7", next: "z9"),
    Case(testDescription: "newest: neither finished nor current", rule: .newest, subscribed: "z9! r3 z2", next: "z2"),
    Case(testDescription: "newest offline", rule: .newest, subscribed: "z9 z7+", online: false, next: "z7"),
    Case(testDescription: "nothing open: the queue", current: nil, rule: .stop, queue: "z1", show: "r4", next: "z1"),
    Case(testDescription: "nothing open, nothing queued", current: nil, rule: .newest, subscribed: "z9", next: nil),
  ]

  @Test(arguments: cases) func picks(_ test: Case) {
    let next = NextEpisodePicker.next(
      after: test.current.map(episode), rule: test.rule, queue: episodes(test.queue), sameShow: episodes(test.show),
      subscribed: episodes(test.subscribed), isOnline: test.online)
    #expect(next?.rawValue == test.next)
  }

  @Test func narrowestRuleWins() {
    #expect(NextEpisodePicker.rule(once: .stop, show: .newest, common: .queue) == .stop)
    #expect(NextEpisodePicker.rule(once: nil, show: .newest, common: .queue) == .newest)
    #expect(NextEpisodePicker.rule(once: nil, show: nil, common: .queue) == .queue)
  }
}
