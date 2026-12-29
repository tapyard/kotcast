import Foundation

/// Where a chapter begins in a transcript.
public struct ChapterPlace: Equatable, Sendable {
  public var start: TimeInterval
  public var title: String
  /// Its first phrase, by its place in the transcript.
  public var phrase: Int

  public init(start: TimeInterval, title: String, phrase: Int) {
    self.start = start
    self.title = title
    self.phrase = phrase
  }
}

extension [Chapter] {
  /// The recognizer knows nothing of chapters: one may begin inside a phrase, which then belongs to the one that has most of it.
  ///
  /// A chapter without a phrase of its own is left out, and so is one that the text has not reached yet. More phrases at the end change
  /// nothing before them.
  public func places(in phrases: [Phrase]) -> [ChapterPlace] {
    var places: [ChapterPlace] = []
    var next = 0
    for chapter in sorted(by: { $0.start < $1.start }) {
      while next < phrases.count, (phrases[next].start + phrases[next].end) / 2 < chapter.start { next += 1 }
      guard next < phrases.count else { break }
      if places.last?.phrase == next { places.removeLast() }
      places.append(ChapterPlace(start: chapter.start, title: chapter.title, phrase: next))
    }
    return places
  }
}
