import AudioCore
import Foundation

/// «Загрузить выпуски»: which episodes of a show are meant, and how much that is. Pure.
public struct ManyEpisodes: Equatable, Sendable {
  public enum Part: Equatable, Sendable {
    case all
    /// Whole days, both included, in any order.
    case days(Date, Date)
    /// Both included, in any order.
    case between(EpisodeID, EpisodeID)
  }

  /// The newest first, without those that are complete on the phone or asked for already.
  public private(set) var episodes: [EpisodeRow] = []
  /// Of these episodes, as the feed says it, without what is on the phone already.
  public private(set) var bytes: Int64 = 0
  /// Some lengths are not in the feed; for them the usual one of the others is counted.
  public private(set) var isGuess = false

  /// - Parameters:
  ///   - all: of the show, the newest first.
  ///   - asked: they wait for their load or are being loaded.
  ///   - stored: what is on disk of each, and whether that is all.
  public init(
    _ all: [EpisodeRow], part: Part, withFinished: Bool, asked: Set<EpisodeID> = [],
    stored: [EpisodeID: (bytes: Int64, isComplete: Bool)] = [:], calendar: Calendar = .current
  ) {
    let chosen: [EpisodeRow]
    switch part {
    case .all: chosen = all
    case .days(let one, let other):
      let first = calendar.startOfDay(for: min(one, other))
      let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: max(one, other))) ?? max(one, other)
      chosen = all.filter { $0.publishedAt.map { first <= $0 && $0 < end } ?? false }
    case .between(let one, let other):
      let places = [one, other].compactMap { id in all.firstIndex { $0.id == id } }
      chosen = places.count == 2 ? Array(all[places.min()!...places.max()!]) : []
    }
    episodes = chosen.filter { (withFinished || !$0.isFinished) && stored[$0.id]?.isComplete != true && !asked.contains($0.id) }
    let known = all.compactMap(\.byteCount).filter { $0 > 0 }.sorted()
    let usual = known.isEmpty ? 60_000_000 : known[known.count / 2]
    for episode in episodes {
      let whole = episode.byteCount.flatMap { $0 > 0 ? $0 : nil }
      if whole == nil { isGuess = true }
      bytes += max(0, (whole ?? usual) - (stored[episode.id]?.bytes ?? 0))
    }
  }
}
