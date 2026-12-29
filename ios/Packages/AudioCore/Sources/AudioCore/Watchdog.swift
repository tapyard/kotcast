import Foundation

/// Decides when a player that should be sounding needs a push or a rebuild. Call `step` every 0.5 s.
public struct Watchdog: Sendable {
  public struct Input: Sendable {
    public var wantsPlay: Bool
    public var status: EngineStatus
    public var time: TimeInterval
    public var secondsOnDisk: TimeInterval
    public var loadedAhead: TimeInterval
    /// The bytes from here to the end of the file are on disk.
    public var reachesEnd: Bool
    public var now: TimeInterval

    public init(
      wantsPlay: Bool, status: EngineStatus, time: TimeInterval, secondsOnDisk: TimeInterval,
      loadedAhead: TimeInterval, reachesEnd: Bool, now: TimeInterval
    ) {
      self.wantsPlay = wantsPlay
      self.status = status
      self.time = time
      self.secondsOnDisk = secondsOnDisk
      self.loadedAhead = loadedAhead
      self.reachesEnd = reachesEnd
      self.now = now
    }
  }

  public enum Action: Equatable, Sendable { case none, playNow, rebuild }

  private var lastStep: TimeInterval?
  /// The place the player stands at, and since when.
  private var still: (time: TimeInterval, since: TimeInterval)?
  private var lastPlayNow: TimeInterval?
  private var lastRebuild: TimeInterval?
  /// Since when it has stood on `paused` without a break.
  private var pausedSince: TimeInterval?
  private var breaks = 0
  private var hadEnough = false

  public init() {}

  public mutating func step(_ input: Input) -> Action {
    let now = input.now
    // The app slept: everything measured before is meaningless.
    if let lastStep, now - lastStep > 5 { self = Watchdog() }
    // A late step is a first look again: what happened meanwhile may not have been told yet.
    if let lastStep, now - lastStep > 1 {
      pausedSince = nil
      if input.status == .paused { still = nil }
    }
    lastStep = now
    guard input.wantsPlay, input.status != .idle, input.status != .ended else {
      self = Watchdog()
      return .none
    }

    pausedSince = input.status == .paused ? pausedSince ?? now : nil

    let enough = input.secondsOnDisk >= 4 || input.reachesEnd
    // A rebuild made while there was no data must not delay the first one after the data came back.
    if enough, !hadEnough {
      lastRebuild = nil
      breaks = 0
      still = nil
    }
    hadEnough = enough

    let sinceRebuild = lastRebuild.map { now - $0 } ?? .infinity
    if input.status == .broken {
      let pauses: [TimeInterval] = [0, 2, 4, 8, 10]
      guard sinceRebuild >= pauses[min(breaks, pauses.count - 1)] else { return .none }
      breaks += 1
      return rebuild(input)
    }
    if sinceRebuild >= 10 { breaks = 0 }

    guard enough else {
      still = nil
      return .none
    }
    // A step back (rebuild, seek) is movement too.
    // A stored NaN compares false with everything and would hide all movement after it.
    if still.map({ abs(input.time - $0.time) > 0.05 || !$0.time.isFinite && input.time.isFinite }) ?? true {
      still = (input.time, now)
    }
    if let still, now - still.since >= 3, sinceRebuild >= 10 { return rebuild(input) }

    // Never with an empty buffer: the clock would run through silence.
    let buffered = input.loadedAhead >= 1 || (input.reachesEnd && input.loadedAhead > 0)
    // `paused` while the listener wants sound: the system paused the player. Normally it says why, but a moment later (a call,
    // pulled headphones), and a push before that would send the sound to the speaker. Hence not at the first sight.
    let isPausedForLong = pausedSince.map { now - $0 >= 0.45 } ?? false
    guard input.status == .waiting || isPausedForLong, buffered,
      lastPlayNow.map({ now - $0 >= 2 }) ?? true
    else { return .none }
    lastPlayNow = now
    return .playNow
  }

  private mutating func rebuild(_ input: Input) -> Action {
    lastRebuild = input.now
    still = (input.time, input.now)
    return .rebuild
  }
}
