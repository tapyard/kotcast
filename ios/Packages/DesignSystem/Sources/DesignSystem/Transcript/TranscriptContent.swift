import Foundation

/// A phrase of a transcript as `TranscriptText` shows it. It is known by its place in the array.
public struct TranscriptPhrase: Equatable, Sendable {
  var start: TimeInterval
  var text: String
  var voice: Int?

  /// - Parameter voice: 1, 2…; `nil` while the voices are not told apart.
  public init(start: TimeInterval, text: String, voice: Int? = nil) {
    self.start = start
    self.text = text
    self.voice = voice
  }
}

/// The name of a chapter in a transcript, above its first phrase.
public struct TranscriptChapter: Equatable, Sendable {
  var title: String
  var phrase: Int

  public init(title: String, phrase: Int) {
    self.title = title
    self.phrase = phrase
  }
}

/// The rows of the list: the phrases, and before some of them the name of the chapter that begins there.
struct TranscriptRows: Equatable {
  enum Row: Equatable {
    case chapter(Int)
    case phrase(Int)
  }

  private(set) var all: [Row] = []
  private var ofPhrases: [Int] = []

  init() {}

  /// - Parameter chapters: in the order of their phrases, at most one for each.
  init(phrases: Int, chapters: [TranscriptChapter]) {
    var next = 0
    all.reserveCapacity(phrases + chapters.count)
    ofPhrases.reserveCapacity(phrases)
    for phrase in 0..<phrases {
      if next < chapters.count, chapters[next].phrase == phrase {
        all.append(.chapter(next))
        next += 1
      }
      ofPhrases.append(all.count)
      all.append(.phrase(phrase))
    }
  }

  func row(ofPhrase phrase: Int) -> Int? { ofPhrases.indices.contains(phrase) ? ofPhrases[phrase] : nil }

  func phrase(at row: Int) -> Int? {
    guard all.indices.contains(row), case .phrase(let phrase) = all[row] else { return nil }
    return phrase
  }

  func isChapter(_ row: Int) -> Bool { all.indices.contains(row) && phrase(at: row) == nil }
}

/// A place in the text: a phrase and an offset in it, in UTF-16.
public struct TranscriptPlace: Hashable, Comparable, Sendable {
  public var phrase: Int
  public var offset: Int

  public init(phrase: Int, offset: Int) {
    self.phrase = phrase
    self.offset = offset
  }

  public static func < (left: TranscriptPlace, right: TranscriptPlace) -> Bool {
    (left.phrase, left.offset) < (right.phrase, right.offset)
  }
}

/// What is marked in the text.
public struct TranscriptMarks: Equatable, Sendable {
  public struct Flag: Equatable, Sendable {
    var phrase: Int
    var time: TimeInterval

    public init(phrase: Int, time: TimeInterval) {
      self.phrase = phrase
      self.time = time
    }
  }

  /// The phrase that sounds.
  public var current: Int?
  /// Phrases that were heard, sorted and apart.
  public var heard: [Range<Int>] = []
  /// «Вы были на …»
  public var flag: Flag?
  /// Fragments in the note of the episode.
  public var saved: [Range<TranscriptPlace>] = []
  /// Found words by phrase, in UTF-16.
  public var hits: [Int: [Range<Int>]] = [:]
  public var chosenHit: Range<TranscriptPlace>?

  public init() {}

  func isHeard(_ phrase: Int) -> Bool { heard.contains { $0.contains(phrase) } }

  func savedCount(_ phrase: Int) -> Int {
    saved.count { $0.lowerBound.phrase <= phrase && phrase <= $0.upperBound.phrase }
  }
}

extension TranscriptPhrase {
  /// A line break inside a phrase would make two paragraphs of it. Every one is a single UTF-16 unit, so the offsets stay.
  var line: String {
    guard text.unicodeScalars.contains(where: CharacterSet.newlines.contains) else { return text }
    return String(String.UnicodeScalarView(text.unicodeScalars.map { CharacterSet.newlines.contains($0) ? " " : $0 }))
  }
}

extension Range<TranscriptPlace> {
  /// The part of it in one phrase, in UTF-16; `nil` when there is none.
  func part(ofPhrase phrase: Int, length: Int) -> NSRange? {
    guard lowerBound.phrase <= phrase, phrase <= upperBound.phrase else { return nil }
    let start = lowerBound.phrase == phrase ? Swift.min(Swift.max(lowerBound.offset, 0), length) : 0
    let end = upperBound.phrase == phrase ? Swift.min(Swift.max(upperBound.offset, 0), length) : length
    return start < end ? NSRange(location: start, length: end - start) : nil
  }
}

enum TranscriptPick {
  /// What is picked after a tap: up to the tapped phrase, on either side. The only one, tapped again, lets everything go.
  static func after(tap phrase: Int, picked: ClosedRange<Int>) -> ClosedRange<Int>? {
    if picked == phrase...phrase { return nil }
    return phrase < picked.lowerBound ? phrase...picked.upperBound : picked.lowerBound...phrase
  }
}
