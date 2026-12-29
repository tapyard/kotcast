import Foundation

/// Chapters a description lists: a line that starts with a time, and its title.
public enum ChapterParser {
  public static func chapters(in html: String, duration: TimeInterval? = nil) -> [Chapter] {
    var found: [Chapter] = []
    let limit = duration ?? .infinity
    for line in NotesText.plain(html).split(whereSeparator: \.isNewline) {
      // Before the time: a bullet, a number of a list, a bracket. After it: a bracket, the end of a range, a dash or the like.
      let pattern = /^\s*(?:[•\-–—*]\s*|\d{1,3}[.)]\s+)?[\(\[]?((?:\d{1,2}:)?\d{1,3}:\d\d)(?!\d)[\)\]]?(?:\s*[\-–—]\s*(?:\d{1,2}:)?\d{1,3}:\d\d(?!\d)[\)\]]?)?\s*(?:[\-–—:|.]\s+|[\-–—|]\s*)?(.+)$/
      guard let match = line.firstMatch(of: pattern), let start = Timecode.seconds(String(match.1)), start < limit
      else { continue }
      let title = String(match.2).trimmed
      if !title.isEmpty { found.append(Chapter(start: start, title: title)) }
      if found.count == 500 { break }
    }
    let rising = longestRising(found)
    return rising.count >= 2 ? rising : []
  }

  /// A time in the prose before the list, or one mistyped line, is left out instead of spoiling the rest.
  private static func longestRising(_ chapters: [Chapter]) -> [Chapter] {
    // `ends[n]`: the chapter that ends the best chain of length n + 1 so far.
    var ends: [Int] = []
    var before: [Int?] = []
    for (index, chapter) in chapters.enumerated() {
      let length = ends.firstIndex { chapters[$0].start >= chapter.start } ?? ends.count
      before.append(length > 0 ? ends[length - 1] : nil)
      if length == ends.count { ends.append(index) } else { ends[length] = index }
    }
    var result: [Chapter] = []
    var next = ends.last
    while let index = next {
      result.append(chapters[index])
      next = before[index]
    }
    return result.reversed()
  }
}
