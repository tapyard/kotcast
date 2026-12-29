import Foundation

@testable import AudioCore

/// An engine that does what a test says. While it "plays", its time runs with the clock; everything else stands still until
/// the test changes it. A command does only the least a real player would do at once.
@MainActor final class ScriptedEngine: PlaybackEngine {
  enum Call: Equatable {
    case load(at: TimeInterval, playing: Bool, rate: Float)
    case play, playNow, pause, unload
    case seek(TimeInterval)
  }

  private(set) var calls: [Call] = []
  /// Of the last `load`.
  private(set) var file: EpisodeFile?
  private(set) var id: EpisodeID?
  private(set) var loads = 0
  var onChange: (@MainActor () -> Void)?
  var onDemands: (@Sendable (Demands) -> Void)?
  var volume: Float = 1
  var rate: Float = 1 {
    willSet { base = snapshot; since = clock.time }
  }

  private let clock: ManualClock
  private var base = EngineSnapshot()
  private var since = Duration.zero
  private var reports = 0

  init(_ clock: ManualClock) {
    self.clock = clock
  }

  var snapshot: EngineSnapshot {
    var now = base
    if now.status == .playing, !now.isSeeking { now.time += (clock.time - since) / .seconds(1) * Double(rate) }
    return now
  }

  /// Changes the state in one step and tells the listener, as a real engine does on a later turn.
  func become(_ change: (inout EngineSnapshot) -> Void) {
    base = snapshot
    since = clock.time
    change(&base)
    onChange?()
  }

  /// It arrives where it was asked to go, and sounds.
  func sound(ahead: TimeInterval = 30, duration: TimeInterval? = 600) {
    become {
      $0.status = .playing
      $0.isSeeking = false
      $0.loadedAhead = ahead
      $0.duration = duration
      $0.needFrom = nil
    }
  }

  /// The buffer has run dry at `byte`.
  func stall(needFrom byte: Int64) {
    become {
      $0.status = .waiting
      $0.loadedAhead = 0
      $0.needFrom = byte
    }
  }

  func demand(_ offsets: [Int64]) {
    reports += 1
    onDemands?(Demands(id: id!, load: loads, seq: reports, offsets: offsets))
  }

  func forgetCalls() { calls = [] }

  func load(_ file: EpisodeFile, id: EpisodeID, at time: TimeInterval, playing: Bool, rate: Float) {
    calls.append(.load(at: time, playing: playing, rate: rate))
    self.file = file
    self.id = id
    loads += 1
    reports = 0
    self.rate = rate
    base = EngineSnapshot(status: playing ? .waiting : .paused, time: time, isSeeking: true)
  }

  func play() {
    calls.append(.play)
    if snapshot.status == .paused { become { $0.status = .waiting } }
  }

  func playNow() { calls.append(.playNow) }

  func pause() {
    calls.append(.pause)
    become { $0.status = .paused }
  }

  func seek(to time: TimeInterval) {
    calls.append(.seek(time))
    become {
      if $0.status != .paused { $0.status = $0.status == .ended ? .paused : .waiting }
      $0.time = time
      $0.isSeeking = true
      $0.loadedAhead = 0
      $0.needFrom = nil
    }
  }

  func unload() {
    calls.append(.unload)
    base = EngineSnapshot()
    onChange?()
  }
}

/// Makes a `ScriptedEngine` behave as a player over the real file would: it sounds while there are bytes, waits at a hole and asks
/// for it, ends at the end. Call `step` after every tick.
@MainActor final class FilePlayer {
  private let engine: ScriptedEngine
  private let bytesPerSecond: Double
  private let duration: TimeInterval
  private var loads = 0
  private var calls = 0
  private var version = 0
  private var lastDemand: Int64 = -1
  /// How far it goes back by itself when it runs dry, and where the bytes ended: it goes on once there are more.
  private let stepBack: TimeInterval
  private var edge: Int64?
  /// Dead until the next `load`.
  private(set) var isStuck = false

  init(_ engine: ScriptedEngine, bytesPerSecond: Double, duration: TimeInterval, stepBack: TimeInterval = 0) {
    self.stepBack = stepBack
    self.engine = engine
    self.bytesPerSecond = bytesPerSecond
    self.duration = duration
  }

  func getStuck(ahead: TimeInterval) {
    isStuck = true
    engine.become {
      guard $0.status == .playing else { return }
      $0.status = .waiting
      $0.loadedAhead = ahead
    }
  }

  func step() {
    if engine.loads != loads {
      loads = engine.loads
      isStuck = false
      edge = nil
      version = engine.file?.version ?? 0
      lastDemand = -1
    }
    let isNudged = engine.calls.dropFirst(calls).contains(.playNow)
    calls = engine.calls.count
    let now = engine.snapshot
    guard let file = engine.file, !isStuck, ![.idle, .broken, .ended].contains(now.status) else { return }
    let ranges = file.version == version ? file.ranges : ByteRanges()
    if now.isSeeking || edge.map(ranges.contains) ?? false { edge = nil }
    let byte = edge ?? Int64(min(now.time, duration - 0.001) * bytesPerSecond)
    let ahead = Double(ranges.contiguous(from: byte)) / bytesPerSecond
    if ahead == 0, byte != lastDemand {
      lastDemand = byte
      engine.demand([byte])
    }
    switch now.status {
    case .paused where isNudged:
      engine.become { $0.status = .waiting }
    case .paused where now.isSeeking && ahead > 0:
      engine.become {
        $0.isSeeking = false
        $0.loadedAhead = ahead
        $0.duration = duration
      }
    case .waiting where ahead >= 1 || ahead > 0 && now.time + ahead >= duration - 0.1:
      engine.sound(ahead: ahead, duration: duration)
    case .waiting:
      engine.become {
        $0.needFrom = byte
        $0.loadedAhead = 0
      }
    case .playing where now.time >= duration:
      engine.become {
        $0.time = duration
        $0.status = .ended
      }
    case .playing where ahead == 0:
      if stepBack > 0 { edge = byte }
      engine.stall(needFrom: byte)
      if stepBack > 0 { engine.become { $0.time = max(0, $0.time - stepBack) } }
    case .playing:
      engine.become { $0.loadedAhead = ahead }
    default: break
    }
  }
}
