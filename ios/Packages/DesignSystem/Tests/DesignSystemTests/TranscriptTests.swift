import Foundation
import Testing

@testable import DesignSystem

struct TranscriptTests {
  private func places(_ from: (Int, Int), _ to: (Int, Int)) -> Range<TranscriptPlace> {
    TranscriptPlace(phrase: from.0, offset: from.1)..<TranscriptPlace(phrase: to.0, offset: to.1)
  }

  @Test func aSavedFragmentIsCutIntoItsPhrases() {
    let saved = places((1, 4), (3, 2))
    #expect(saved.part(ofPhrase: 0, length: 9) == nil && saved.part(ofPhrase: 4, length: 9) == nil)
    #expect(saved.part(ofPhrase: 1, length: 9) == NSRange(location: 4, length: 5))
    #expect(saved.part(ofPhrase: 2, length: 7) == NSRange(location: 0, length: 7))
    #expect(saved.part(ofPhrase: 3, length: 9) == NSRange(location: 0, length: 2))
    // The text is shorter than when it was saved.
    #expect(places((0, 5), (0, 90)).part(ofPhrase: 0, length: 6) == NSRange(location: 5, length: 1))
    #expect(places((0, 8), (0, 90)).part(ofPhrase: 0, length: 6) == nil)
  }

  @Test func phrasesArePickedUpToTheTappedOne() {
    #expect(TranscriptPick.after(tap: 7, picked: 4...4) == 4...7)
    #expect(TranscriptPick.after(tap: 2, picked: 4...7) == 2...7)
    #expect(TranscriptPick.after(tap: 5, picked: 4...7) == 4...5)
    #expect(TranscriptPick.after(tap: 4, picked: 4...4) == nil)
  }

  @Test func namesOfChaptersStandBeforeTheirPhrases() {
    let chapters = [TranscriptChapter(title: "а", phrase: 1), TranscriptChapter(title: "б", phrase: 3)]
    let rows = TranscriptRows(phrases: 5, chapters: chapters)
    #expect(rows.all == [.phrase(0), .chapter(0), .phrase(1), .phrase(2), .chapter(1), .phrase(3), .phrase(4)])
    #expect((0..<6).map(rows.row) == [0, 2, 3, 5, 6, nil])
    #expect((0..<8).map(rows.phrase) == [0, nil, 1, 2, nil, 3, 4, nil])
    #expect((0..<8).map(rows.isChapter) == [false, true, false, false, true, false, false, false])
    // More text goes to the end.
    #expect(rows.all.starts(with: TranscriptRows(phrases: 3, chapters: chapters).all))
    #expect(TranscriptRows(phrases: 2, chapters: []).all == [.phrase(0), .phrase(1)])
  }

  @Test func aPhraseStaysOneParagraph() {
    #expect(TranscriptPhrase(start: 0, text: "а\r\nб\u{2028}в").line == "а  б в")
  }
}
