import Foundation

public struct EngineSnapshot: Equatable, Sendable {
  public var status: EngineStatus
  /// The place that sounds; from the call of `load` or `seek` until it is reached, the place asked for. After a failure it stays
  /// at the last good place.
  public var time: TimeInterval
  /// `nil` until known.
  public var duration: TimeInterval?
  /// Seconds the player holds in its own buffer from `time` on.
  public var loadedAhead: TimeInterval
  /// A `load` or `seek` has not arrived at its place yet: nothing that `time` says now was heard. Not when the engine itself
  /// goes back.
  public var isSeeking: Bool
  /// The byte the player waits for: where its newest open read stood when the time stopped, or, if that was opened later, the
  /// first hole it came to. While the time moves, where it stands now. `nil` when no read is open, and when the buffer holds 4 s:
  /// then nothing is waited for, and the newest read says only what comes after the buffer.
  public var needFrom: Int64?

  public init(
    status: EngineStatus = .idle, time: TimeInterval = 0, duration: TimeInterval? = nil,
    loadedAhead: TimeInterval = 0, isSeeking: Bool = false, needFrom: Int64? = nil
  ) {
    self.status = status
    self.time = time
    self.duration = duration
    self.loadedAhead = loadedAhead
    self.isSeeking = isSeeking
    self.needFrom = needFrom
  }
}

/// Plays an `EpisodeFile` that may still be filling up. Missing bytes are `waiting`, never an error.
///
/// When the bytes run out the engine goes back by itself, by at most about 2.7 s: the last seconds before a hole do not sound,
/// though the clock runs through them. `time` then steps back without a `seek`, to a place that has sounded, and stays there
/// until `playNow()` says that enough is on disk.
@MainActor public protocol PlaybackEngine: AnyObject {
  /// Drops what was loaded and starts anew, also for the same file. With `playing: false` it gets ready without a sound.
  func load(_ file: EpisodeFile, id: EpisodeID, at time: TimeInterval, playing: Bool, rate: Float)
  func play()
  /// Enough is on disk: ends a wait for bytes, else plays what is in the buffer without waiting for more. With less than 1 s in
  /// it, unless that is the end, it is `play()`.
  func playNow()
  func pause()
  /// Exact. The newest call wins; the sound goes on by itself once the bytes are there.
  func seek(to time: TimeInterval)
  /// Never starts the sound.
  var rate: Float { get set }
  var volume: Float { get set }
  var snapshot: EngineSnapshot { get }
  /// After a change of `status`, `duration` or `isSeeking`. The rest of the snapshot is to be polled.
  var onChange: (@MainActor () -> Void)? { get set }
  /// Called on the main thread, in the order of `Demands.seq`, never for a load that is no longer current.
  var onDemands: (@Sendable (Demands) -> Void)? { get set }
  func unload()
}
