import AVFoundation
import Foundation
import Testing

@testable import AudioCore

private let perSecond = Double(AudioFixtures.toneBytesPerSecond)

/// The judge of the whole player while its network misbehaves: a real AVPlayer (volume 0), a real controller, fetcher and
/// files. Who makes the trouble, and with which transport, is the caller's business (`LiftTests`, `HostileServerTests`).
///
/// The test looks at the player and at the file by itself and never asks the controller how things are. After `open` it calls
/// nothing that could help. What the controller says is only printed. Whether a second sounded is judged by `SoundProbe`, by what
/// was decoded: the clock of AVPlayer also runs through audio that never comes out.
@MainActor final class Lift {
  struct Failure: Error {}

  /// What the test saw at one moment.
  private struct Look {
    var at: ContinuousClock.Instant
    /// The place the engine reports.
    var time: TimeInterval
    /// Where the bytes end that begin at or before this place.
    var edge: TimeInterval
    var status: EngineStatus
    var onDisk: TimeInterval { max(0, edge - time) }
  }

  private let seed: UInt64
  private let folder = FileManager.default.temporaryDirectory.appending(path: "LiftTests-\(UUID().uuidString)")
  private let id = EpisodeID(rawValue: "lift")
  private let engine = AVPlayerEngine()
  private let probe = SoundProbe()
  private let file: EpisodeFile
  private let store: FileListeningStore
  private let controller: PlayerController
  private var last: Look
  /// Up to here every second was judged by the probe.
  private var judged: TimeInterval = 0
  private var number = 0
  /// Of the whole run, the time between two outages included.
  private var total = (rebuilds: 0, unheard: 0.0, unjudged: 0.0, repeated: 0.0, late: 0.0, jumps: [String]())

  /// `url` serves `AudioFixtures.longTone` of `length` seconds.
  init(url: URL, length: Double, seed: UInt64, transport: any Transport, network: any NetworkStatus) async throws {
    self.seed = seed
    let library = EpisodeFiles(directory: folder)
    file = try await library.file(for: id)
    store = FileListeningStore(directory: folder.appending(path: "listening"))
    let policy = HostPolicyStore()
    controller = PlayerController(
      engine: engine, library: library,
      makeFetcher: {
        Fetcher(
          file: $0, source: $1, transport: transport, policy: policy, network: network, clock: ContinuousClock())
      }, listening: store, clock: ContinuousClock(), policy: policy)
    last = Look(at: .now, time: 0, edge: 0, status: .idle)
    engine.volume = 0  // a muted player stops decoding
    probe.listen(to: engine)

    await controller.open(FeedAudioSource(id: id, url: url), durationHint: nil, play: true)
    try #require(await watch(for: 20) { $0.time > 1 })
    // The probe comes in after the start: with many players AVFoundation is slow to name the track.
    #expect(await watch(for: 15) { _ in !probe.heard.isEmpty })
    // AVPlayer works the length out from the first few frames, whose sizes differ by a byte.
    let duration = try #require(engine.snapshot.duration)
    #expect(abs(duration - length) < length * 0.005)
  }

  deinit { try? FileManager.default.removeItem(at: folder) }

  private func look() -> Look {
    let now = engine.snapshot
    let time = now.time
    let edge = file.ranges.ranges.last { Double($0.lowerBound) <= time * perSecond }?.upperBound ?? 0
    return Look(at: .now, time: time, edge: Double(edge) / perSecond, status: now.status)
  }

  /// Lets it play without judging, for a test that is not about the start: the probe comes in while it sounds, and on a
  /// loaded Mac up to 0.34 s of the first seconds were missing from it.
  func settle(for seconds: Double) async throws {
    let from = last.time
    try #require(await watch(for: seconds + 30) { $0.time >= from + seconds })
    judged = last.time
  }

  /// Looks every 10 ms until `done`; `false` when the time is over first.
  private func watch(for seconds: Double, _ done: (Look) -> Bool) async -> Bool {
    let end = ContinuousClock.now + .seconds(seconds)
    while true {
      last = look()
      if done(last) { return true }
      if last.at >= end { return false }
      try? await Task.sleep(for: .milliseconds(10))
    }
  }

  /// "The jump at the stall is under 0.1 s", of the plan.
  static let planJumpLimit = 0.1
  /// AVPlayer never sounds the last unfinished 2 s before a hole, so after a stall the engine goes back to 2.2 s before it, and
  /// it may notice up to 0.8 s late. This is the only step back allowed, and only where the player has to stall.
  static let wayBackLimit = 3.1
  /// For each outage. Nothing at all in 136 of 136 alone (measured), 0.11 s once with the whole suite around it.
  static let unheardLimit = 0.2
  /// Heard twice, for each return of the engine, by what was decoded.
  static let repeatLimit = 2.5
  /// Before the tap of a new player came in. Not judged, but printed.
  static let unjudgedLimit = 3.0

  enum Length {
    /// What is on disk and this much more: the player must run dry.
    case beyond(TimeInterval)
    /// A part of what is on disk, and at least 3 s stay: nobody may notice.
    case share(Double)
    /// So long, whether the player runs dry or not.
    case lasting(TimeInterval)
  }

  /// What the place did over a time.
  private struct Course {
    var previous: Look
    var movedAt: ContinuousClock.Instant
    var isStanding = false
    var stall: TimeInterval?, back: TimeInterval?
    // On a slow line one outage may bring several stops; the limit is for each.
    var stops = 0, jump = 0.0, longestJump = 0.0, allJumps = 0.0, wentBack = 0.0, past = 0.0, longestStop = 0.0
    /// Since when it has sounded without a stop.
    var soundSince: ContinuousClock.Instant?
    /// The listener asked for sound all along, so the player is never paused and never fails.
    var gaveUp: EngineStatus?

    init(_ start: Look) {
      previous = start
      movedAt = start.at
    }

    mutating func follow(_ now: Look) {
      if now.status == .paused || now.status == .broken { gaveUp = now.status }
      let step = now.time - previous.time
      wentBack = max(wentBack, -step)
      past = max(past, now.time - now.edge)
      // Faster than the clock on the wall: sound that nobody heard. A look takes a moment, hence the few milliseconds.
      let excess = step - (now.at - previous.at) / .seconds(1)
      if excess > 0.005 {
        jump += excess
        allJumps += excess
        longestJump = max(longestJump, jump)
      }
      if step > 0 {
        if isStanding, back == nil { back = now.time }
        if isStanding || soundSince == nil { soundSince = now.at }
        isStanding = false
        movedAt = now.at
      } else {
        longestStop = max(longestStop, (now.at - movedAt) / .seconds(1))
        if now.at - movedAt > .milliseconds(200), !isStanding {
          isStanding = true
          stops += 1
          jump = 0
          soundSince = nil
          stall = stall ?? now.time
        }
      }
      previous = now
    }
  }

  private struct Verdict {
    var unheard: [ClosedRange<TimeInterval>] = []
    var unjudged: [ClosedRange<TimeInterval>] = []
    /// Heard twice.
    var repeated: TimeInterval = 0
    var silent: TimeInterval { unheard.reduce(0) { $0 + $1.upperBound - $1.lowerBound } }
    var blind: TimeInterval { unjudged.reduce(0) { $0 + $1.upperBound - $1.lowerBound } }
  }

  /// Of the sound since the last call, and since `moment` for the repeats. The tap hears a little ahead of the clock.
  private func judge(since moment: ContinuousClock.Instant) -> Verdict {
    var verdict = Verdict(repeated: probe.repeated(since: moment))
    guard last.time > judged else { return verdict }
    verdict.unheard = probe.unheard(in: judged...last.time)
    verdict.unjudged = probe.unjudged(in: judged...last.time)
    judged = last.time
    return verdict
  }

  private func text(_ ranges: [ClosedRange<TimeInterval>]) -> String {
    ranges.map { "\(text($0.lowerBound))-\(text($0.upperBound))" }.joined(separator: ", ")
  }

  private func text(_ value: TimeInterval?) -> String { value.map { String(format: "%.2f", $0) } ?? "-" }

  /// From the end of one outage to the next. Nobody may notice anything here.
  private func play(for playing: TimeInterval, with onDisk: TimeInterval) async throws {
    var course = Course(last)
    let from = last
    let before = controller.diagnostics.rebuilds
    let ready = await watch(for: playing + 60) {
      course.follow($0)
      return $0.time >= from.time + playing && $0.onDisk >= onDisk
    }
    let verdict = judge(since: from.at)
    let rebuilds = controller.diagnostics.rebuilds - before
    let excess = (last.at - from.at) / .seconds(1) - (last.time - from.time)
    addToTotal(verdict, rebuilds: rebuilds)
    let isSmooth =
      excess <= 0.3 && course.longestJump < Self.planJumpLimit && course.wentBack <= 0.02 && verdict.silent < 0.05
      && verdict.repeated < 0.05 && verdict.blind <= Self.unjudgedLimit && course.gaveUp == nil
    let line = """
      before outage \(number) seed \(seed), from \(text(from.time)): \(text(excess)) s too long, jump \(text(course.longestJump)), \
      back \(text(course.wentBack)), rebuilds \(rebuilds), unheard \(text(verdict.silent)) (\(text(verdict.unheard))), \
      not judged \(text(verdict.blind)) (\(text(verdict.unjudged))), heard twice \(text(verdict.repeated)), \
      \(course.gaveUp.map { "\($0)" } ?? "never gave up")\(isSmooth ? "" : " | FAILED")\n
      """
    if rebuilds > 0 || !verdict.unjudged.isEmpty || !isSmooth { FileHandle.standardOutput.write(Data(line.utf8)) }
    #expect(isSmooth, "\(line)")
    try #require(ready)
  }

  private func addToTotal(_ verdict: Verdict, rebuilds: Int) {
    total.rebuilds += rebuilds
    total.unheard += verdict.silent
    total.unjudged += verdict.blind
    total.repeated = max(total.repeated, verdict.repeated)
  }

  /// One line for the whole run.
  func sayTotal() {
    let line = """
      total seed \(seed): \(number) outages, rebuilds \(total.rebuilds), unheard \(text(total.unheard)) s, \
      not judged \(text(total.unjudged)) s, heard twice at most \(text(total.repeated)) s, \
      sound at most \(text(total.late)) s after 4 s on disk, \
      jumps over 0.10: \(total.jumps.isEmpty ? "none" : total.jumps.joined(separator: ", "))\n
      """
    FileHandle.standardOutput.write(Data(line.utf8))
  }

  /// What goes wrong and how it ends.
  struct Fault {
    /// For the line of the report.
    var name: String
    var begin: @MainActor () -> Void
    /// Further trouble without a recovery in between, each lasting so many seconds.
    var then: [(lasting: TimeInterval, begin: @MainActor () -> Void)] = []
    var end: @MainActor () -> Void
  }

  struct Outcome {
    /// From the end of the fault to the sound that stayed.
    var recovery: TimeInterval?
    /// From 4 s on disk past the hole to that sound.
    var late: TimeInterval?
    var stops: Int
    var longestStop: TimeInterval
    var faults: [String]
  }

  /// One fault, after `playing` seconds of sound. The first part of it lasts what `length` says.
  /// It is over when the sound has come back for good, or, with `soundAfter`, when that much has sounded again.
  @discardableResult func outage(
    after playing: TimeInterval, _ length: Length, _ fault: Fault, soundAfter: TimeInterval? = nil,
    jumpLimit: TimeInterval = planJumpLimit
  ) async throws -> Outcome {
    number += 1
    var share: Double?
    if case .share(let part) = length { share = part }
    try await play(for: playing, with: share.map { 3 / (1 - $0) } ?? 0)

    let start = last
    let before = controller.diagnostics
    var planned: TimeInterval
    /// `nil`: it may.
    let mustStall: Bool?
    switch length {
    case .beyond(let more): (planned, mustStall) = (start.onDisk + more, true)
    case .share(let share): (planned, mustStall) = (start.onDisk * share, false)
    case .lasting(let seconds): (planned, mustStall) = (seconds, nil)
    }

    var course = Course(start)
    fault.begin()
    _ = await watch(for: planned) {
      course.follow($0)
      return false
    }
    for next in fault.then {
      next.begin()
      planned += next.lasting
      _ = await watch(for: next.lasting) {
        course.follow($0)
        return false
      }
    }
    fault.end()
    let endedAt = ContinuousClock.now

    let edge = last.edge
    /// The start of the 5 s: when 4 s were on disk behind the hole, about 6 s from the place where it waits. AVPlayer has got
    /// everything before the hole already.
    var enoughAt: ContinuousClock.Instant?
    let returned = await watch(for: 60) {
      course.follow($0)
      if enoughAt == nil, $0.edge - max(edge, $0.time) >= 4 { enoughAt = $0.at }
      if let soundAfter { return $0.edge > edge && !course.isStanding && $0.time >= (course.stall ?? start.time) + soundAfter }
      if !(mustStall ?? (course.stall != nil)) { return $0.edge > edge }
      guard let enoughAt, let soundSince = course.soundSince else { return false }
      return $0.at - max(enoughAt, soundSince) >= .seconds(1)
    }
    let recovery = returned ? course.soundSince.map { max(0, ($0 - endedAt) / .seconds(1)) } : nil
    let late = enoughAt.map { enough in course.soundSince.map { max(0, ($0 - enough) / .seconds(1)) } ?? .infinity }
    let verdict = judge(since: start.at)

    let after = controller.diagnostics
    let rebuilds = after.rebuilds - before.rebuilds
    // The engine counts anew after a rebuild.
    func count(_ kind: KeyPath<AVPlayerEngine.Repairs, Int>) -> Int {
      after.repairs[keyPath: kind] - (rebuilds == 0 ? before.repairs[keyPath: kind] : 0)
    }

    let stalls = mustStall ?? (course.stall != nil)
    var faults: [String] = []
    if let status = course.gaveUp { faults.append("\(status)") }
    // It reads the file through the loader, never an address.
    if (engine.player?.currentItem?.asset as? AVURLAsset)?.url.scheme != "kotcast-file" {
      faults.append("the player is on the network")
    }
    if !returned { faults.append("no sound for a minute") }
    if (course.stall != nil) != stalls { faults.append(stalls ? "did not stall" : "stalled") }
    if !stalls, course.longestStop > 0.1 { faults.append("stopped for \(text(course.longestStop))") }
    let isJump = course.longestJump >= Self.planJumpLimit
    if isJump { total.jumps.append("\(text(course.longestJump)) at outage \(number)") }
    addToTotal(verdict, rebuilds: rebuilds)
    total.late = max(total.late, late ?? 0)
    // The time may step a little ahead of the sound, but not over sound that is lost.
    if course.longestJump >= jumpLimit || isJump && (rebuilds > 0 || verdict.silent > 0.05) { faults.append("jumped") }
    if course.wentBack > (stalls ? Self.wayBackLimit : 0.02) { faults.append("went back too far") }
    if course.past > 0.1 || count(\.correctiveSeeks) > 0 { faults.append("ran past the data") }
    if let late, late > 5 { faults.append("late") }
    if verdict.silent > (stalls ? Self.unheardLimit : 0.05) { faults.append("never heard: \(text(verdict.unheard))") }
    if verdict.blind > Self.unjudgedLimit { faults.append("not judged: \(text(verdict.unjudged))") }
    let returns = count(\.returnSeeks) + rebuilds
    if verdict.repeated > (stalls ? Self.repeatLimit * Double(max(1, returns)) : 0.05) { faults.append("heard twice") }
    // The engine reports a place of its own while AVPlayer is astray; once there is sound, both are the same.
    let clock = engine.player?.currentTime().seconds ?? .nan
    if returned, !(abs(clock - engine.snapshot.time) < 0.1) { faults.append("the player is at \(text(clock))") }
    let line = """
      outage \(number) seed \(seed): at \(text(start.time)), on disk \(text(start.onDisk)), length \(text(planned))\
      \(fault.name) | \
      \(course.stall == nil ? "no stall" : "stall at \(text(course.stall)), edge \(text(edge)), back at \(text(course.back))"), \
      \(course.stops) stops, unheard \(text(verdict.silent)), not judged \(text(verdict.blind)), \
      heard twice \(text(verdict.repeated)), went back \(text(course.wentBack)), jump \(text(course.longestJump)), \
      all jumps \(text(course.allJumps)), past the data \(text(course.past)) | sound \(text(late)) s after 4 s on disk, \
      \(text(recovery)) s after the end of the fault, \
      nudges \(after.nudges - before.nudges), rebuilds \(rebuilds), \
      seeks of the engine: return \(count(\.returnSeeks)), repeated \(count(\.repeatedSeeks)), corrective \(count(\.correctiveSeeks))\
      \(isJump ? " | jump over 0.10" : "")\
      \(faults.isEmpty ? "" : " | FAILED: " + faults.joined(separator: ", "))\n
      """
    FileHandle.standardOutput.write(Data(line.utf8))
    if !faults.isEmpty { Issue.record("\(line)") }
    if !returned { throw Failure() }
    return Outcome(
      recovery: recovery, late: late, stops: course.stops, longestStop: course.longestStop, faults: faults)
  }

  var hostMode: HostPolicy.Mode { controller.diagnostics.hostMode }

  /// What a kill would leave now.
  func checkSavedPlace() async throws {
    let store = FileListeningStore(directory: folder.appending(path: "listening"))
    // Other tests may hold the main thread for a second right now, and with it the tick that saves.
    #expect(await eventually(within: 2) {
      let saved = try? await store.load(id)
      return abs((saved?.position ?? -1) - engine.snapshot.time) < 1
    })
  }
}
