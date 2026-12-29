import AudioCore

/// Says once that the phone is full, and not at every new attempt of the player, which comes twice a minute.
public struct SpaceWarning: Sendable {
  public struct Moment: Equatable, Sendable {
    public var current: EpisodeID?
    public var fetchState: Fetcher.State
    /// `DownloadQueue.isFull`
    public var isQueueFull: Bool
    /// Episodes with audio on disk.
    public var storedCount: Int

    public init(current: EpisodeID?, fetchState: Fetcher.State, isQueueFull: Bool, storedCount: Int) {
      self.current = current
      self.fetchState = fetchState
      self.isQueueFull = isQueueFull
      self.storedCount = storedCount
    }
  }

  private var last: Moment?
  /// Told for the open episode. Forgotten when another one opens, something is deleted, or it is complete.
  private var isTold = false

  public init() {}

  public mutating func isDue(_ now: Moment) -> Bool {
    if now.current != last?.current || now.storedCount < last?.storedCount ?? 0 || now.fetchState == .complete { isTold = false }
    // The queue forgets it only when the listener asks again or deletes something.
    let isQueueDue = now.isQueueFull && last?.isQueueFull != true
    let isPlayerDue = now.fetchState == .noSpace && !isTold
    if now.fetchState == .noSpace { isTold = true }
    last = now
    return isQueueDue || isPlayerDue
  }
}
