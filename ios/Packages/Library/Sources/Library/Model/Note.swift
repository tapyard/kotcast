import AudioCore
import Foundation

/// A place in the text: a phrase and an offset in it, in UTF-16.
public struct TextPlace: Hashable, Codable, Comparable, Sendable {
  public var phrase: Int
  public var offset: Int

  public init(phrase: Int, offset: Int) {
    self.phrase = phrase
    self.offset = offset
  }

  public static func < (left: TextPlace, right: TextPlace) -> Bool {
    (left.phrase, left.offset) < (right.phrase, right.offset)
  }
}

/// A fragment the listener saved from a transcript. It outlives the transcript, the audio and the subscription.
public struct Clip: Identifiable, Equatable, Sendable {
  public struct ID: Hashable, Sendable {
    public var rawValue: Int64
    public init(rawValue: Int64) { self.rawValue = rawValue }
  }
  public var id: ID
  public var episode: EpisodeID
  /// Phrases are joined with a line break where the voice changes, else with a space.
  public var text: String
  /// «Мой текст»; `nil` when there is none.
  public var comment: String?
  /// Of the first phrase in it: here a press plays from.
  public var start: TimeInterval
  public var end: TimeInterval
  /// The voices as they were called then: «Умпутун, Голос 2»; `nil` without voices.
  public var voices: String?
  public var createdAt: Date
  /// In the transcript that is there now; `nil` when there is none, or no place for it was found in a new one.
  public var marked: Range<TextPlace>?

  public init(
    id: ID, episode: EpisodeID, text: String, comment: String? = nil, start: TimeInterval, end: TimeInterval,
    voices: String? = nil, createdAt: Date = .now, marked: Range<TextPlace>? = nil
  ) {
    self.id = id
    self.episode = episode
    self.text = text
    self.comment = comment
    self.start = start
    self.end = end
    self.voices = voices
    self.createdAt = createdAt
    self.marked = marked
  }
}

/// The note of one episode: all that was saved from it, the latest first.
public struct EpisodeNote: Identifiable, Equatable, Sendable {
  public var id: EpisodeID
  public var title: String
  public var showTitle: String
  public var publishedAt: Date?
  public var artworkURL: URL?
  /// The whole text is there, so «В расшифровке» has a place to go to.
  public var hasTranscript: Bool
  public var clips: [Clip]

  public init(
    id: EpisodeID, title: String, showTitle: String, publishedAt: Date? = nil, artworkURL: URL? = nil,
    hasTranscript: Bool = false, clips: [Clip]
  ) {
    self.id = id
    self.title = title
    self.showTitle = showTitle
    self.publishedAt = publishedAt
    self.artworkURL = artworkURL
    self.hasTranscript = hasTranscript
    self.clips = clips
  }
}
