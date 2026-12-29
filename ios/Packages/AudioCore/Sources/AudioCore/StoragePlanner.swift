import Foundation

/// What the library knows of an episode with audio on disk, for the decision which audio goes first.
public struct AudioFacts: Equatable, Sendable {
  public var isFinished: Bool
  /// «Сохранить»
  public var isSaved: Bool
  /// It was asked for with many others and must stay until it is heard: one that comes later may not push it out.
  public var isKept: Bool
  /// It was loaded by itself, and nobody has played it.
  public var isAutomatic: Bool
  /// When it was last played, or came.
  public var lastUsed: Date
  /// Of the whole file, as the feed says it.
  public var expectedBytes: Int64?

  public init(
    isFinished: Bool = false, isSaved: Bool = false, isKept: Bool = false, isAutomatic: Bool = false, lastUsed: Date = .distantPast,
    expectedBytes: Int64? = nil
  ) {
    self.isFinished = isFinished
    self.isSaved = isSaved
    self.isKept = isKept
    self.isAutomatic = isAutomatic
    self.lastUsed = lastUsed
    self.expectedBytes = expectedBytes
  }
}

/// Which audio makes room under the limit. Pure.
public enum StoragePlanner {
  public struct Item: Equatable, Sendable {
    public var id: EpisodeID
    /// On disk, or what it will be when its load is done.
    public var bytes: Int64
    public var facts: AudioFacts

    public init(id: EpisodeID, bytes: Int64, facts: AudioFacts = AudioFacts()) {
      self.id = id
      self.bytes = bytes
      self.facts = facts
    }
  }

  public struct Plan: Equatable, Sendable {
    /// In the order they go.
    public var removed: [EpisodeID] = []
    public var freed: Int64 = 0
    /// With these gone everything is within the limit.
    public var fits = true

    public init(removed: [EpisodeID] = [], freed: Int64 = 0, fits: Bool = true) {
      self.removed = removed
      self.freed = freed
      self.fits = fits
    }
  }

  /// Finished ones first, then those that came by themselves, the oldest first, then those not played for the longest time, and the one
  /// that plays next last. Saved and kept ones and `spared` never go.
  ///
  /// `room`: bytes that are to come on top of `items`. `limit`: `nil` is none.
  public static func plan(
    _ items: [Item], limit: Int64?, room: Int64 = 0, next: EpisodeID? = nil, spared: Set<EpisodeID> = []
  ) -> Plan {
    guard let limit else { return Plan() }
    var excess = items.reduce(room) { $0 + $1.bytes } - limit
    func order(_ item: Item) -> Int {
      item.id == next ? 3 : item.facts.isFinished ? 0 : item.facts.isAutomatic ? 1 : 2
    }
    let mayGo = items.filter { $0.bytes > 0 && !$0.facts.isSaved && !$0.facts.isKept && !spared.contains($0.id) }
      .sorted { (order($0), $0.facts.lastUsed, $0.id.rawValue) < (order($1), $1.facts.lastUsed, $1.id.rawValue) }
    var plan = Plan()
    for item in mayGo where excess > 0 {
      plan.removed.append(item.id)
      plan.freed += item.bytes
      excess -= item.bytes
    }
    plan.fits = excess <= 0
    return plan
  }
}
