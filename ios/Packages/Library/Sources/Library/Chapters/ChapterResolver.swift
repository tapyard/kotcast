import Foundation

/// Which chapters an episode shows: those of the file, else those of the feed, else the times in its description.
public enum ChapterResolver {
  /// `feed`: `psc:chapters`, or the file of `podcast:chapters`. Fewer than two chapters divide nothing.
  public static func resolve(file: [Chapter], feed: [Chapter], notes: String, duration: TimeInterval? = nil) -> [Chapter] {
    if file.count >= 2 { return file }
    if feed.count >= 2 { return feed }
    return ChapterParser.chapters(in: notes, duration: duration)
  }

  /// Of an episode in the library, which keeps those of the file instead of those of the feed as soon as it knows them.
  public static func resolve(_ episode: Episode) -> [Chapter] {
    resolve(file: [], feed: episode.chapters, notes: episode.notes, duration: episode.duration)
  }
}
