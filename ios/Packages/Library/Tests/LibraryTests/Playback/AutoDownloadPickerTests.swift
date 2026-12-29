import AudioCore
import Foundation
import Testing

@testable import Library

private typealias Candidate = AutoDownloadPicker.Candidate
private typealias Followed = AutoDownloadPicker.Followed

private func id(_ number: Int) -> EpisodeID { EpisodeID(rawValue: "\(number)") }

/// Newest first; `heard`, `cleared`, `waiting`: numbers of episodes.
private func show(
  _ numbers: [Int], _ rule: AutoDownload = .always, heard: Set<Int> = [], cleared: Set<Int> = [], waiting: Set<Int> = [], dated: Bool = true
) -> Followed {
  Followed(
    rule: rule,
    episodes: numbers.map {
      Candidate(
        id: id($0), publishedAt: dated ? Date(timeIntervalSinceReferenceDate: Double($0)) : nil, heard: heard.contains($0) ? 0.5 : 0.49,
        isCleared: cleared.contains($0))
    }, waiting: Set(waiting.map(id)))
}

private func pick(_ shows: Followed...) -> [Int] { AutoDownloadPicker.pick(shows).compactMap { Int($0.rawValue) } }

@Suite struct AutoDownloadPickerTests {
  @Test func byHabit() {
    #expect(pick(show([9, 8, 7, 6, 5], .ifListening, heard: [8, 6])) == [9])
    #expect(pick(show([9, 8, 7, 6, 5], .ifListening, heard: [8, 5])) == [])
    #expect(pick(show([9, 8, 7, 6, 5], .never, heard: [8, 7, 6])) == [])
    #expect(pick(show([9, 8, 7, 6, 5], .always)) == [9, 8])
  }

  @Test func nothingFromBeforeTheLastOneHeard() {
    #expect(pick(show([9, 8, 7, 6], heard: [7])) == [9, 8])
    #expect(pick(show([9, 8, 7, 6], heard: [9])) == [])
  }

  @Test func stopsAtTwoThatWait() {
    #expect(pick(show([9, 8, 7], waiting: [8])) == [9])
    #expect(pick(show([9, 8, 7], waiting: [8, 3])) == [])
    #expect(pick(show(Array((1...50).reversed()))) == [50, 49])
    #expect(pick(show([3, 9, 5], dated: false)) == [3, 9])
  }

  @Test func whatWasDeletedStaysAway() {
    #expect(pick(show([9, 8, 7], cleared: [9])) == [8])
    #expect(pick(show([9, 8, 7, 6], cleared: [9, 8])) == [])
  }

  @Test func theNewestOfAllShowsFirst() {
    #expect(pick(show([9, 4]), show([8, 7])) == [9, 8, 7, 4])
  }
}
