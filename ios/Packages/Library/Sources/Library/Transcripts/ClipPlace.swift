import AudioCore
import Foundation
import GRDB

/// Where a saved fragment is in the phrases.
enum ClipPlace {
  /// Clips without a place, once the text has come past them.
  static func findLost(_ db: Database, _ id: EpisodeID, until done: TimeInterval) throws {
    let lost = try Clip.fetch(
      db, "WHERE c.episodeID = ? AND c.firstPhrase IS NULL AND c.stop <= ?", [id.rawValue, min(done, 1e9)])
    for clip in lost {
      let near = try Row.fetchAll(
        db, sql: "SELECT * FROM phrase WHERE episodeID = ? AND stop >= ? AND start <= ? ORDER BY number",
        arguments: [id.rawValue, clip.start - 15, clip.end + 15]
      ).map(Phrase.init)
      if let range = find(clip, in: near) { try save(db, range, clip.id) }
    }
  }

  static func save(_ db: Database, _ range: Range<TextPlace>, _ id: Clip.ID) throws {
    try db.execute(
      sql: "UPDATE clip SET (firstPhrase, firstOffset, lastPhrase, lastOffset) = (?, ?, ?, ?) WHERE id = ?",
      arguments: [range.lowerBound.phrase, range.lowerBound.offset, range.upperBound.phrase, range.upperBound.offset, id.rawValue])
  }

  /// The same words; if they were recognized otherwise, the phrases of the same time that have at least half of them.
  static func find(_ clip: Clip, in phrases: [Phrase]) -> Range<TextPlace>? {
    let wanted = WordForms.words(in: clip.text).map { Library.fold($0.text) }
    guard !wanted.isEmpty else { return nil }
    var words: [(text: String, phrase: Phrase, range: Range<Int>)] = []
    for phrase in phrases {
      words += WordForms.words(in: phrase.text).map { (Library.fold($0.text), phrase, $0.range) }
    }
    let same = (0..<max(0, words.count - wanted.count + 1))
      .filter { start in wanted.indices.allSatisfy { words[start + $0].text == wanted[$0] } }
      .min { abs(words[$0].phrase.start - clip.start) < abs(words[$1].phrase.start - clip.start) }
    if let same {
      let last = words[same + wanted.count - 1]
      return TextPlace(phrase: words[same].phrase.number, offset: words[same].range.lowerBound)..<TextPlace(
        phrase: last.phrase.number, offset: last.range.upperBound)
    }
    let inside = phrases.filter { phrase in
      let common = min(phrase.end, clip.end) - max(phrase.start, clip.start)
      return common > 0 && common * 2 >= min(phrase.end - phrase.start, clip.end - clip.start)
    }
    let there = Set(inside.flatMap { WordForms.words(in: $0.text) }.map { Library.fold($0.text) })
    guard let first = inside.first, let last = inside.last, wanted.count(where: there.contains) * 2 >= wanted.count else { return nil }
    return TextPlace(phrase: first.number, offset: 0)..<TextPlace(phrase: last.number, offset: last.text.utf16.count)
  }

  /// Without the spaces and signs that hang over at its ends, and inside the text. `nil`: no letter in it.
  static func trimmed(_ range: Range<TextPlace>, in phrases: [Phrase]) -> Range<TextPlace>? {
    var first: TextPlace?
    var last: TextPlace?
    for phrase in phrases {
      let text = phrase.text
      let count = text.utf16.count
      let from = phrase.number == range.lowerBound.phrase ? min(max(0, range.lowerBound.offset), count) : 0
      let to = phrase.number == range.upperBound.phrase ? min(max(0, range.upperBound.offset), count) : count
      guard from < to else { continue }
      // A character is never cut.
      var index = text.startIndex
      while index < text.endIndex {
        let next = text.index(after: index)
        let start = index.utf16Offset(in: text)
        let end = next.utf16Offset(in: text)
        if end > from, start < to, !text[index].isWhitespace {
          if first == nil { first = TextPlace(phrase: phrase.number, offset: start) }
          last = TextPlace(phrase: phrase.number, offset: end)
        }
        index = next
      }
    }
    guard let first, let last else { return nil }
    return first..<last
  }

  static func text(_ range: Range<TextPlace>, in phrases: [Phrase]) -> String {
    var text = ""
    var voice: Int??
    for phrase in phrases where (range.lowerBound.phrase...range.upperBound.phrase).contains(phrase.number) {
      let units = Array(phrase.text.utf16)
      let from = phrase.number == range.lowerBound.phrase ? range.lowerBound.offset : 0
      let to = phrase.number == range.upperBound.phrase ? range.upperBound.offset : units.count
      let piece = String(decoding: units[from..<to], as: UTF16.self).trimmingCharacters(in: .whitespacesAndNewlines)
      if !text.isEmpty { text += voice == .some(phrase.voice) ? " " : "\n" }
      text += piece
      voice = .some(phrase.voice)
    }
    return text
  }
}
