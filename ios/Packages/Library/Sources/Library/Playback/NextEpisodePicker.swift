import AudioCore
import Foundation

/// What plays when an episode is over. Knows neither the database nor the network: the caller gathers what one rule needs.
public enum NextEpisodePicker {
  public struct Candidate: Equatable, Sendable {
    public var id: EpisodeID
    public var publishedAt: Date?
    public var isFinished: Bool
    /// The bytes at its place are on disk, or at its start when it was never played or is finished. Read only without a network.
    public var isOnDisk: Bool

    public init(id: EpisodeID, publishedAt: Date?, isFinished: Bool = false, isOnDisk: Bool = false) {
      self.id = id
      self.publishedAt = publishedAt
      self.isFinished = isFinished
      self.isOnDisk = isOnDisk
    }
  }

  /// The narrowest one that is set.
  public static func rule(once: EndRule?, show: EndRule?, common: EndRule) -> EndRule {
    once ?? show ?? common
  }

  /// `nil`: the sound stops.
  ///
  /// Of the lists only these are read, and an episode left out by the caller is simply not chosen:
  /// - `queue`, in its order: for the rule `queue`, and when nothing is `current`.
  /// - `sameShow`, in any order: for `queue` and `nextInShow`. The whole show is never needed. Online two episodes are enough, the
  ///   oldest unheard one newer than `current` and the newest unheard one, both other than `current`; offline the unheard ones among
  ///   `EpisodeFiles.stored()`.
  /// - `subscribed`, in any order: for `newest`. Online the newest unheard episode of the subscriptions other than `current` is enough;
  ///   offline the unheard ones among the stored.
  ///
  /// - Parameter isOnline: whether an episode may be loaded now: `false` also while mobile data is off and there is no Wi-Fi.
  public static func next(
    after current: Candidate?, rule: EndRule, queue: [Candidate], sameShow: [Candidate], subscribed: [Candidate], isOnline: Bool
  ) -> EpisodeID? {
    func canPlay(_ episode: Candidate) -> Bool { episode.id != current?.id && (isOnline || episode.isOnDisk) }
    // Somebody put it there on purpose, so a finished one is played again.
    let queued = queue.first(where: canPlay)?.id
    guard let current else { return queued }

    func newest(_ episodes: [Candidate]) -> Candidate? { episodes.max { date($0) < date($1) } }
    func date(_ episode: Candidate) -> Date { episode.publishedAt ?? .distantPast }
    func unheard(_ episodes: [Candidate]) -> [Candidate] { episodes.filter { !$0.isFinished && canPlay($0) } }

    switch rule {
    case .stop: return nil
    case .newest: return newest(unheard(subscribed))?.id
    case .queue where queued != nil: return queued
    case .queue, .nextInShow:
      let rest = unheard(sameShow)
      // Without a date of its own nothing is known to come after it.
      let later = current.publishedAt.map { now in rest.filter { date($0) > now } } ?? []
      return (later.min { date($0) < date($1) } ?? newest(rest))?.id
    }
  }
}
