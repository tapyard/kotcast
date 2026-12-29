import AudioCore
import Foundation
import Testing

@testable import Library

struct ManyEpisodesTests {
  private let show = ShowID(rawValue: "show")
  private var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
  }

  private func row(_ number: Int, bytes: Int64? = 10, finished: Bool = false) -> EpisodeRow {
    var row = EpisodeRow(id: EpisodeID(rawValue: "\(number)"), showID: show, title: "\(number)", showTitle: "")
    row.publishedAt = date(number)
    row.byteCount = bytes
    row.isFinished = finished
    return row
  }

  /// At 18:00 of that day.
  private func date(_ day: Int) -> Date { Date(timeIntervalSinceReferenceDate: Double(day) * 86400 + 64800) }

  private var all: [EpisodeRow] { [row(5), row(4, finished: true), row(3, bytes: nil), row(2, bytes: 30), row(1)] }

  private func titles(_ part: ManyEpisodes.Part, withFinished: Bool = true) -> String {
    ManyEpisodes(all, part: part, withFinished: withFinished, calendar: calendar).episodes.map(\.title).joined()
  }

  @Test func parts() {
    #expect(titles(.all) == "54321" && titles(.all, withFinished: false) == "5321")
    // Whole days, whatever the hour, in any order.
    #expect(titles(.days(date(2) + 3600, date(4) - 64800)) == "432" && titles(.days(date(4), date(2))) == "432")
    #expect(titles(.days(date(9), date(8))) == "")
    #expect(titles(.between(all[1].id, all[3].id)) == "432" && titles(.between(all[3].id, all[1].id)) == "432")
    #expect(titles(.between(all[0].id, all[0].id)) == "5" && titles(.between(all[0].id, EpisodeID(rawValue: "none"))) == "")
  }

  @Test func bytes() {
    let stored: [EpisodeID: (bytes: Int64, isComplete: Bool)] = [all[0].id: (10, true), all[3].id: (12, false)]
    let many = ManyEpisodes(all, part: .all, withFinished: true, stored: stored, calendar: calendar)
    // 4: 10, 3: as usual 10, 2: 30 without 12, 1: 10.
    #expect(many.episodes.count == 4 && many.bytes == 48 && many.isGuess)
    let rest = ManyEpisodes(all, part: .all, withFinished: true, asked: [all[1].id, all[2].id], calendar: calendar)
    #expect(rest.episodes.map(\.title) == ["5", "2", "1"] && rest.bytes == 50 && !rest.isGuess)
    #expect(!ManyEpisodes([all[0]], part: .all, withFinished: true, calendar: calendar).isGuess)
  }
}
