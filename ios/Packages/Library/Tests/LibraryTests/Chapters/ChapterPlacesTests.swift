import Foundation
import Testing

@testable import Library

struct ChapterPlacesTests {
  private func phrases(_ times: [(TimeInterval, TimeInterval)]) -> [Phrase] {
    times.enumerated().map { Phrase(number: $0, start: $1.0, end: $1.1, text: "") }
  }

  private func places(_ starts: [TimeInterval], in phrases: [Phrase]) -> [String: Int] {
    let places = starts.map { Chapter(start: $0, title: "\(Int($0))") }.places(in: phrases)
    return Dictionary(uniqueKeysWithValues: places.map { ($0.title, $0.phrase) })
  }

  @Test func aChapterBeginsAtThePhraseThatIsMostlyItsOwn() {
    let phrases = phrases([(0.4, 6), (6, 12), (12, 20), (31, 40)])
    #expect(places([0, 7, 17, 25], in: phrases) == ["0": 0, "7": 1, "25": 3])
    #expect(places([0, 15], in: phrases) == ["0": 0, "15": 2])
    #expect(places([0, 17], in: phrases) == ["0": 0, "17": 3])
  }

  @Test func aChapterWithoutWordsIsLeftOut() {
    // Music between 20 and 31.
    #expect(places([0, 21, 30], in: phrases([(0, 9), (10, 20), (31, 40)])) == ["0": 0, "30": 2])
    #expect(places([0, 50], in: phrases([(0, 9), (10, 20)])) == ["0": 0])
    #expect(places([0, 5], in: []).isEmpty)
  }

  @Test func moreTextChangesNothingBeforeIt() {
    let all = phrases((0..<60).map { (Double($0) * 7, Double($0) * 7 + 6.8) })
    let chapters = [0, 95, 101, 230.5, 399].map { Chapter(start: $0, title: "\($0)") }
    let whole = chapters.places(in: all)
    // Six seconds from 95 to 101 have no phrase of their own.
    #expect(whole.map(\.title) == ["0.0", "101.0", "230.5", "399.0"])
    for count in 1..<all.count {
      #expect(chapters.places(in: Array(all.prefix(count))) == whole.filter { $0.phrase < count })
    }
  }
}
