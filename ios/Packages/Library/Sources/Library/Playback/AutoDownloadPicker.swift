import AudioCore
import Foundation

/// Which new episodes load by themselves. Pure.
public enum AutoDownloadPicker {
  /// So many unheard episodes of a show wait on the phone at most.
  static let mostWaiting = 2
  /// «Если слушаю»: of so many latest episodes so many were heard at least by half.
  static let looksAt = 4, needsHeard = 2, half = 0.5

  public struct Candidate: Equatable, Sendable {
    public var id: EpisodeID
    public var publishedAt: Date?
    public var isFinished: Bool
    /// Share of different places that were heard, 0...1.
    public var heard: Double
    /// Its audio was deleted, or its load stopped by hand.
    public var isCleared: Bool
    /// The feed does not name it any more.
    public var isGone: Bool

    public init(
      id: EpisodeID, publishedAt: Date?, isFinished: Bool = false, heard: Double = 0, isCleared: Bool = false, isGone: Bool = false
    ) {
      self.id = id
      self.publishedAt = publishedAt
      self.isFinished = isFinished
      self.heard = heard
      self.isCleared = isCleared
      self.isGone = isGone
    }

    var isHeard: Bool { isFinished || heard >= AutoDownloadPicker.half }
  }

  public struct Followed: Equatable, Sendable {
    public var rule: AutoDownload
    /// The newest first, at least the latest `looksAt`.
    public var episodes: [Candidate]
    /// Its episodes that are complete on the phone and not finished, also older ones.
    public var waiting: Set<EpisodeID>

    public init(rule: AutoDownload, episodes: [Candidate], waiting: Set<EpisodeID> = []) {
      self.rule = rule
      self.episodes = episodes
      self.waiting = waiting
    }
  }

  /// The newest first. New is what came after the last episode the listener has heard: the ones passed over stay where they are.
  public static func pick(_ shows: [Followed]) -> [EpisodeID] {
    shows.flatMap { show -> [Candidate] in
      let latest = show.episodes.filter { !$0.isGone }
      switch show.rule {
      case .never: return []
      case .always: break
      case .ifListening: guard latest.prefix(looksAt).count(where: \.isHeard) >= needsHeard else { return [] }
      }
      // One that was deleted keeps its place: an older one in its stead would fill the room that was just made.
      return latest.prefix { !$0.isHeard }.filter { !show.waiting.contains($0.id) }
        .prefix(max(0, mostWaiting - show.waiting.count)).filter { !$0.isCleared }
    }
    .sorted { ($0.publishedAt ?? .distantPast) > ($1.publishedAt ?? .distantPast) }
    .map(\.id)
  }
}
