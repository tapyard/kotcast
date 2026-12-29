#if DEBUG
  import Foundation
  @testable import AudioCore

  private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
      state &+= 0x9E37_79B9_7F4A_7C15
      var z = state
      z = (z ^ z >> 30) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ z >> 27) &* 0x94D0_49BB_1331_11EB
      return z ^ z >> 31
    }
  }

  /// What the run sees at one moment, from the engine and the file, not from the controller.
  private struct Look {
    var at: ContinuousClock.Instant
    var time: Double
    var sounds: Bool
    /// Where the bytes end that begin at or before this place, in seconds, also when that is behind the place; `time` when
    /// the length is not known.
    var edge: Double
    var onDisk: Double { max(0, edge - time) }
  }

  /// Bytes and seconds taken as proportional, as the controller does.
  private struct Scale {
    var start: Int64
    var total: Int64
    var bytesPerSecond: Double
    func byte(_ time: Double) -> Int64 { min(start + Int64(time * bytesPerSecond), total - 1) }
    func time(_ byte: Int64) -> Double { Double(byte - start) / bytesPerSecond }
  }

  /// One judged outage or seek turn.
  private struct Judged {
    /// It was felt: the player stopped, or waited in the hole. One that was not says nothing about recovery.
    var stalled: Bool
    var ok: Bool
    /// The probe had nothing to say about an outage.
    var isUnjudged = false
    /// Seconds that played before the probe's tap came in.
    var blind = 0.0
    /// The sound came back.
    var returned: Bool
  }

  private struct Tally {
    var made = 0
    var stalled = 0
    /// Faults: outages and turns that failed, and sound that did not go on in between.
    var failed = 0
    var unjudged = 0
    var blind = 0.0

    mutating func add(_ judged: Judged) {
      made += 1
      blind += judged.blind
      if judged.isUnjudged { unjudged += 1 }
      if judged.stalled { stalled += 1 }
      if !judged.ok { failed += 1 }
    }
  }

  private let seriesLength = 6
  /// `-beyond` with more than this on disk would cut the network for very long.
  private let mostToOutlast: Double = 120
  /// A look this late means that the app did not run.
  private let longestGapAllowed: Double = 2
  /// The engine goes back to before a hole, where the last portion never sounded. Loses nothing, repeats this much at most.
  private let longestWayBack: Double = 2.5
  /// With less than this left before a hole the engine may go back and wait, also if the data then comes in time.
  private let engineGoesBack: Double = 3
  /// Never decoded, in one outage.
  private let mostUnheard: Double = 0.1
  /// A stall this long gets an `AWAKE` line.
  private let longStall: Double = 60
  /// Between outages the sound may lose this much against the clock on the wall, as in `LiftTests`.
  private let mostStood: Double = 0.3
  /// More than this not judged in one run, and it proves nothing.
  private let mostBlind: Double = 3
  /// Heard twice: so much for each return or rebuild, and so much of the wall for each seek, of which there are two for each
  /// and two more (the reckoning of `Support/Lift.swift` and `AVPlayerEngineTests`).
  private let mostRepeated: Double = 2.5
  private let countedTooMuchPerSeek: Double = 0.3
  /// AVPlayer decodes nothing of the first 0.13 s after a new start (measured with the probe).
  private let neverDecodedAfterStart: Double = 0.2
  /// How long the short form of `-outages` waits for a dark screen.
  private let longestWaitForDark: Double = 300

  /// The scripted runs: `-series`, `-outages`, `-hole-seeks`. Each outage and seek is judged in the log, like in `LiftTests`,
  /// and each run ends in one `RUN` line. A run without that line did not finish.
  extension LabModel {
    func run() async {
      if arguments.series { await series() }
      if let outages = arguments.outages { await randomOutages(outages) }
      if arguments.holeSeeks > 0 { await holeSeeks(arguments.holeSeeks) }
      if isAskedToRun { write("PLAN DONE") }
    }

    private var isAskedToRun: Bool { arguments.series || arguments.outages != nil || arguments.holeSeeks > 0 }

    /// The episode could not be opened: every run that was asked for is incomplete.
    func reportUnrun() {
      if arguments.series { report("series", of: seriesLength, Tally()) }
      if let outages = arguments.outages { report("outages", of: max(1, outages.count), Tally()) }
      if arguments.holeSeeks > 0 { report("seeks", of: arguments.holeSeeks, Tally()) }
    }

    /// `ok` only when everything asked for was made, was felt, was judged and passed.
    private func report(_ name: String, of asked: Int, _ tally: Tally) {
      let isWhole = tally.made >= asked && tally.stalled >= asked && tally.unjudged == 0
      let verdict = tally.failed > 0 ? "FAILED" : !isWhole ? "INCOMPLETE" : tally.blind > mostBlind ? "not proven" : "ok"
      let unjudged = tally.unjudged > 0 ? ", not judged by sound \(tally.unjudged)" : ""
      write(
        "RUN \(name) \(verdict) made \(tally.made) of \(asked), stalled \(tally.stalled)\(unjudged),"
          + " not judged \(Self.seconds(tally.blind)) s")
    }

    private func scale() -> Scale? {
      guard let file, let info = file.info, info.total > 0, let duration = controller.duration, duration > 0 else { return nil }
      var start: Int64 = 0
      if let head = try? file.read(at: 0, count: 10, version: file.version), head.count == 10, head.starts(with: "ID3".utf8) {
        start = head.suffix(4).reduce(0) { $0 << 7 | Int64($1 & 0x7F) } + 10
      }
      return Scale(start: start, total: info.total, bytesPerSecond: Double(info.total - start) / duration)
    }

    private func look(_ scale: Scale?) -> Look {
      let now = engine.snapshot
      var edge = now.time
      if let scale, let file {
        let upper = file.ranges.ranges.last { $0.lowerBound <= scale.byte(now.time) }?.upperBound
        // Not limited to the place: a clock that runs through silence shows as a place past the edge.
        edge = upper.map(scale.time) ?? now.time
      }
      return Look(at: .now, time: now.time, sounds: now.status == .playing && !now.isSeeking, edge: edge)
    }

    /// Looks every 20 ms until `done`; `false` when the time is over first.
    private func watch(_ scale: Scale?, for seconds: Double, _ done: (Look) -> Bool) async -> Bool {
      let end = ContinuousClock.now + .seconds(seconds)
      while true {
        let now = look(scale)
        if done(now) { return true }
        if now.at >= end { return false }
        try? await Task.sleep(for: .milliseconds(20))
      }
    }

    /// `seconds` of sound from now, judged as the time between two outages: the sound may not stand, and the app may not sleep.
    /// `false` when there was no sound for a long time.
    private func play(_ seconds: Double, _ tally: inout Tally) async -> Bool {
      let from = engine.snapshot.time
      let start = ContinuousClock.now
      var previous = start
      var last = from
      var longestGap = 0.0
      let ok = await watch(nil, for: seconds + 120) {
        longestGap = max(longestGap, ($0.at - previous) / .seconds(1))
        previous = $0.at
        last = $0.time
        return $0.sounds && $0.time >= from + seconds
      }
      // Time on the wall that the place did not account for.
      let stood = (previous - start) / .seconds(1) - (last - from) / Double(controller.rate)
      var faults: [String] = []
      if !ok { faults.append("no sound to go on with") }
      if stood > mostStood { faults.append("stood for \(Self.seconds(stood)) s") }
      if longestGap > longestGapAllowed { faults.append("the app stood still for \(Self.seconds(longestGap)) s") }
      if !faults.isEmpty {
        tally.failed += 1
        write("BETWEEN from \(Self.seconds(from)) to \(Self.seconds(last)) | FAILED: \(faults.joined(separator: ", "))")
      }
      return ok
    }

    /// Six outages back to back on a slow line, each begun half a second after the sound came back.
    private func series() async {
      var tally = Tally()
      defer { report("series", of: seriesLength, tally) }
      guard await play(0.5, &tally) else { return }
      await probeReady()
      for number in 1...seriesLength {
        guard let scale = scaleToOutlast() else { break }
        let judged = await outage(
          "series \(number)/\(seriesLength)", scale, length: look(scale).onDisk + 4, soundAfter: 0.5, jumpLimit: 0.25)
        tally.add(judged)
        if !judged.returned { break }
      }
    }

    private func randomOutages(_ plan: LabArguments.Outages) async {
      var random = Seeded(state: plan.seed)
      var tally = Tally()
      let count = max(1, plan.count)
      defer { report("outages", of: count, tally) }
      for number in 1...count {
        guard await play(.random(in: 2...15, using: &random), &tally) else { return }
        await probeReady()
        if plan.waitsForBackground {
          guard await watch(nil, for: 60, { _ in appState == "background" }) else {
            write("the lab is not in the background: an outage now would say nothing about sleep")
            break
          }
          // Better with the screen already dark: then all of the outage counts for it.
          if screen != "?", !(await watch(nil, for: longestWaitForDark, { _ in screen == "dark" })) {
            write("the screen did not go dark in \(Self.seconds(longestWaitForDark)) s: the outage starts lit")
          }
        }
        guard let scale = scaleToOutlast() else { break }
        var length = Double.random(in: plan.lengths, using: &random)
        if arguments.beyond {
          let onDisk = look(scale).onDisk
          // The wait for a dark screen lets the buffer grow.
          guard onDisk <= mostToOutlast + (plan.waitsForBackground ? longestWaitForDark : 0) else {
            write("\(Self.seconds(onDisk)) s on disk are too many to outlast; use -speed")
            break
          }
          length += onDisk
        }
        tally.add(await outage("\(number)/\(count) seed \(plan.seed)", scale, length: length))
      }
    }

    /// `nil`, with the reason in the log, when no outage could be felt now.
    private func scaleToOutlast() -> Scale? {
      guard let scale = scale() else {
        write("the length is not known: no outage")
        return nil
      }
      guard scale.byte(look(scale).edge) < scale.total - 1 else {
        write("everything to the end is on disk: no outage can be felt; clean, and use -speed")
        return nil
      }
      return scale
    }

    /// The tap comes to a player a moment after it: cutting before would leave the start unjudged. In, when it decodes and
    /// nothing from here on is blind; what an older player decoded does not tell.
    private func probeReady() async {
      guard !arguments.noProbe else { return }
      _ = await watch(nil, for: 15) { now in
        guard let last = probe.lastDecoded, now.at - last < .seconds(1) else { return false }
        return probe.unjudged(in: now.time...(now.time + 0.3)).isEmpty
      }
    }

    /// The places between two that were never decoded, without what played before a tap came in: that is `blind`. `nil`: not
    /// judged, because the probe heard nothing from the player since `since`.
    private func unheard(from: Double, to: Double, since: ContinuousClock.Instant) -> [ClosedRange<Double>]? {
      guard !arguments.noProbe, let last = probe.lastDecoded, last > since else { return nil }
      return to > from ? probe.unheard(in: from...to) : []
    }

    private func blind(from: Double, to: Double) -> [ClosedRange<Double>] {
      !arguments.noProbe && to > from ? probe.unjudged(in: from...to) : []
    }

    private func amount(_ parts: [ClosedRange<Double>]) -> Double { parts.reduce(0) { $0 + $1.upperBound - $1.lowerBound } }

    private func places(_ parts: [ClosedRange<Double>]) -> String {
      parts.isEmpty ? "" : " at " + parts.map { "\(Self.seconds($0.lowerBound))-\(Self.seconds($0.upperBound))" }.joined(separator: " ")
    }

    /// The places of `range` that were not decoded after `since`: what was heard of them before does not count. `nil`: the
    /// probe has heard nothing at all since, so nothing is judged.
    private func unheard(in range: ClosedRange<Double>, decodedAfter since: ContinuousClock.Instant) -> [ClosedRange<Double>]? {
      guard !arguments.noProbe else { return nil }
      let pieces = probe.pieces.filter { $0.at > since }
      guard !pieces.isEmpty else { return nil }
      var gaps: [ClosedRange<Double>] = []
      var place = range.lowerBound
      for piece in pieces.filter({ $0.peak > 0 }).sorted(by: { $0.from < $1.from })
      where piece.to > range.lowerBound && piece.from < range.upperBound {
        if piece.from > place { gaps.append(place...piece.from) }
        place = max(place, piece.to)
      }
      if range.upperBound > place { gaps.append(place...range.upperBound) }
      return gaps.filter { $0.upperBound - $0.lowerBound >= 0.05 }
    }

    /// Says when a command brought sound. By the clock: a place 0.1 s past `from`, believed once it moved on by another 0.5 s.
    /// `SOUND` only if the probe then heard it: at least 0.4 s newly decoded there. What was decoded ahead before a pause is not
    /// decoded again, so the very places cannot be asked for. Else `CLOCK ONLY`.
    func sound(
      _ label: String, since: ContinuousClock.Instant, from: Double, before: (nudges: Int, rebuilds: Int),
      limit: Double = 120
    ) async {
      var first: (after: Double, place: Double, bytes: Int64)?
      var confirmed: Double?
      while (ContinuousClock.now - since) / .seconds(1) < limit {
        let now = engine.snapshot
        let after = (ContinuousClock.now - since) / .seconds(1)
        if now.status == .playing, !now.isSeeking, now.time >= from + 0.1 {
          if first == nil {
            first = (max(0, after - 0.1 / Double(controller.rate)), now.time, file?.ranges.byteCount ?? 0)
          }
          if let first, now.time >= first.place + 0.5 {
            confirmed = confirmed ?? after
            let range = (first.place - 0.1)...(first.place + 3)
            let gaps = unheard(in: range, decodedAfter: since)
            let decoded = gaps.map { range.upperBound - range.lowerBound - $0.reduce(0) { $0 + $1.upperBound - $1.lowerBound } }
            let unjudged = blind(from: from, to: now.time)
            let isHeard = (decoded ?? 0) >= 0.4 && amount(unjudged) <= mostBlind
            // The probe runs a little ahead of the clock, or comes late to a new player: give it some seconds of the episode.
            if isHeard || arguments.noProbe || now.time >= first.place + 2.5 {
              let done = controller.diagnostics
              let judged =
                isHeard ? ""
                : arguments.noProbe ? " (no probe)" : amount(unjudged) > mostBlind ? " (not proven)" : " (nothing decoded)"
              write(
                "\(isHeard ? "SOUND" : "CLOCK ONLY") \(label)\(judged) after \(Self.seconds(first.after)) s"
                  + " (0.5 s on after \(Self.seconds(confirmed ?? after)) s), at \(Self.seconds(first.place)),"
                  + " nudges \(done.nudges - before.nudges), rebuilds \(done.rebuilds - before.rebuilds), bytes on disk \(first.bytes),"
                  + " not judged \(arguments.noProbe ? "-" : Self.seconds(amount(unjudged)) + places(unjudged))")
              return
            }
          }
        }
        try? await Task.sleep(for: .milliseconds(20))
      }
      write("NO SOUND \(label) after \(Self.seconds(limit)) s")
    }

    /// Whether the app ran through a long stall: the longest time between two `1s` lines in it, when that was, and how many of
    /// the lines say that the screen was dark. The two times are to be set against the screen log of the script.
    private func reportAwake(_ name: String, from: ContinuousClock.Instant, to: ContinuousClock.Instant) {
      let lines = secondLines.filter { $0.at >= from && $0.at <= to }
      var previous = from
      var longest = 0.0
      var endedAt = Date.now
      for (at, time) in lines.map({ ($0.at, $0.time) }) + [(to, Date.now)] {
        if (at - previous) / .seconds(1) > longest { (longest, endedAt) = ((at - previous) / .seconds(1), time) }
        previous = at
      }
      let states = Set(lines.map(\.app)).sorted().joined(separator: "+")
      let dark = lines.count { $0.screen == "dark" }
      let style = Date.FormatStyle.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits)
      func wallTime(_ instant: ContinuousClock.Instant) -> Date {
        let ago = (ContinuousClock.now - instant) / .seconds(1)
        return Date.now.addingTimeInterval(-ago)
      }
      let (began, ended) = (wallTime(from), wallTime(to))
      write(
        "AWAKE \(name): stalled \(Self.seconds((to - from) / .seconds(1))) s from \(began.formatted(style)) to \(ended.formatted(style)),"
          + " \(lines.count) one-second lines, app \(states), screen dark in \(dark) of them,"
          + " longest gap between lines \(Self.seconds(longest)) s, ending \(endedAt.formatted(style))")
    }

    /// Cuts the network for `length` seconds and follows the player until the sound is back for good, or, with `soundAfter`,
    /// until that much has sounded again after the stop.
    private func outage(
      _ name: String, _ scale: Scale, length: Double, soundAfter: Double? = nil, jumpLimit: Double = 0.1
    ) async -> Judged {
      let start = look(scale)
      let before = controller.diagnostics
      // From where the last judgement ended, so that nothing between two outages goes unheard unnoticed. Taken now: a rebuild
      // during the outage forgets it.
      let from = judgedUpTo ?? start.time
      let rate = Double(controller.rate)
      var previous = start
      var movedAt = start.at
      var isStanding = false
      var isOver = false
      var stall: Double?, back: Double?
      // Where and when the current stretch of sound began, and how far the clock jumped to get there.
      var stretch = start
      var resumeJump = 0.0
      var stops = 0, longestJump = 0.0, wentBack = 0.0, past = 0.0, longestStop = 0.0, longestGap = 0.0
      var wayBack = ""
      var endedAt = start.at
      var rebuiltAt: ContinuousClock.Instant?
      var enoughAt: ContinuousClock.Instant?, soundSince: ContinuousClock.Instant?
      // The first stop, from the last movement to the first one after it.
      var stoodFrom: ContinuousClock.Instant?, stoodTo: ContinuousClock.Instant?
      /// Where the bytes ended when the network came back.
      var edge = Double.infinity
      func follow(_ now: Look) {
        let step = now.time - previous.time
        let waited = (now.at - previous.at) / .seconds(1)
        longestGap = max(longestGap, waited)
        if -step > wentBack {
          wentBack = -step
          wayBack = "from \(Self.seconds(previous.time)) to \(Self.seconds(now.time))"
        }
        past = max(past, now.time - now.edge)
        // The engine went back: what comes is measured from the new place, or the way back would hide a jump of its length.
        if step < -0.05 { (stretch, resumeJump) = (now, 0) }
        if step > 0 {
          if isStanding {
            if back == nil { back = now.time }
            stoodTo = stoodTo ?? now.at
            resumeJump = max(0, step - waited * rate)
            stretch = now
          }
          if isStanding || soundSince == nil { soundSince = now.at }
          isStanding = false
          movedAt = now.at
        } else {
          longestStop = max(longestStop, (now.at - movedAt) / .seconds(1))
          if now.at - movedAt > .milliseconds(200), !isStanding {
            isStanding = true
            stops += 1
            soundSince = nil
            stall = stall ?? now.time
            stoodFrom = stoodFrom ?? movedAt
          }
        }
        // Faster than the clock on the wall since the stretch began: sound that nobody heard.
        let ahead = now.time - stretch.time - (now.at - stretch.at) / .seconds(1) * rate
        longestJump = max(longestJump, resumeJump + ahead)
        // 4 s beyond where the bytes had ended: what lies before it was there all the time, also behind a player gone back.
        if isOver, enoughAt == nil, now.edge - max(edge, now.time) >= 4 || scale.byte(now.edge) >= scale.total - 1 {
          enoughAt = now.at
        }
        if rebuiltAt == nil, controller.diagnostics.rebuilds > before.rebuilds { rebuiltAt = now.at }
        previous = now
      }

      write("OUTAGE \(name) starts at \(Self.seconds(start.time)), on disk \(Self.seconds(start.onDisk)), length \(Self.seconds(length))")
      isOffline = true
      _ = await watch(scale, for: length) {
        follow($0)
        return false
      }
      isOffline = false
      isOver = true
      endedAt = .now

      edge = previous.edge
      let returned = await watch(scale, for: 60) {
        follow($0)
        if let soundAfter { return !isStanding && $0.time >= (stall ?? start.time) + soundAfter && $0.edge > edge }
        if stall == nil { return $0.edge > edge + 4 || scale.byte($0.edge) >= scale.total - 1 }
        guard let enoughAt, let soundSince else { return false }
        return $0.at - max(enoughAt, soundSince) >= .seconds(1)
      }
      let late = enoughAt.map { enough in soundSince.map { max(0, ($0 - enough) / .seconds(1)) } ?? .infinity }
      let gaps = unheard(from: from, to: previous.time, since: start.at)
      judgedUpTo = gaps == nil ? nil : max(from, previous.time)
      let unheard = gaps.map(amount)
      let unjudged = blind(from: from, to: previous.time)

      let after = controller.diagnostics
      // The engine counts anew after a rebuild.
      let isSameLoad = after.rebuilds == before.rebuilds
      let repeated = after.repairs.repeatedSeeks - (isSameLoad ? before.repairs.repeatedSeeks : 0)
      let corrective = after.repairs.correctiveSeeks - (isSameLoad ? before.repairs.correctiveSeeks : 0)
      let returns = after.repairs.returnSeeks - (isSameLoad ? before.repairs.returnSeeks : 0)
      let rebuilds = after.rebuilds - before.rebuilds
      var faults: [String] = []
      if !returned { faults.append("not recovered within a minute") }
      if length > start.onDisk + 1, stall == nil, returned { faults.append("did not stall") }
      if length < start.onDisk - engineGoesBack, longestStop > 0.2 { faults.append("stopped with data on disk") }
      if longestJump >= jumpLimit { faults.append("jumped") }
      if wentBack > (stall == nil ? 0.05 : longestWayBack) { faults.append("went back by \(Self.seconds(wentBack))") }
      if past > 0.5 { faults.append("ran past the data") }
      if let late, late > 5 { faults.append("late") }
      if longestGap > longestGapAllowed { faults.append("the app stood still for \(Self.seconds(longestGap)) s") }
      if let unheard, unheard > mostUnheard { faults.append("\(Self.seconds(unheard)) s never sounded") }
      let twice = gaps == nil ? nil : probe.repeated(since: start.at, rate: controller.rate)
      let count = returns + corrective + rebuilds
      let allowed =
        stall == nil && count == 0
        ? 0.05
        : mostRepeated * Double(max(1, count)) + countedTooMuchPerSeek * rate * 2 * Double(max(1, count) + 1)
      if let twice, twice > allowed { faults.append("\(Self.seconds(twice)) s heard twice") }
      // The engine reports a place of its own while AVPlayer is astray; once there is sound, both are the same.
      let clock = engine.player?.currentTime().seconds ?? .nan
      if returned, !(abs(clock - engine.snapshot.time) < 0.1) { faults.append("the player is at \(Self.seconds(clock))") }
      let stalled =
        stall.map { "stall at \(Self.seconds($0)), back at \(back.map(Self.seconds) ?? "-")" } ?? "no stall"
      // `early`: the sound was back before 4 s were on disk, so there is no time from then to tell.
      let isEarly = soundSince.map { sound in enoughAt.map { sound < $0 } ?? true } ?? false
      let sound = stall == nil ? "-" : isEarly ? "early" : late.map { "\(Self.seconds($0)) s after 4 s on disk" } ?? "-"
      // Apart, or the compiler gives up on one long line.
      let clockText =
        "RESULT \(name): \(stalled), \(stops) stops, jump \(Self.seconds(longestJump)), past the data \(Self.seconds(past))"
        + " | sound \(sound), nudges \(after.nudges - before.nudges), rebuilds \(rebuilds),"
        + " seeks of the engine: repeated \(repeated), corrective \(corrective)"
      let wayText = wentBack > 0.05 ? " (\(wayBack))" : ""
      let soundJudged =
        " | unheard \(soundText(gaps, unheard)), not judged \(gaps == nil ? "-" : Self.seconds(amount(unjudged)) + places(unjudged)),"
        + " heard twice \(twice.map(Self.seconds) ?? "-"), went back \(Self.seconds(wentBack))\(wayText),"
        + " return seeks \(returns), longest gap \(Self.seconds(longestGap)), app \(appState)"
      let verdict = faults.isEmpty ? (gaps == nil ? "NOT JUDGED" : "ok") : "FAILED: " + faults.joined(separator: ", ")
      write(clockText + soundJudged + " | " + verdict)
      // Apart and plain: a player that stays dead after an outage shows as a rebuild some 5 s after the network came back.
      func afterTheNet(_ instant: ContinuousClock.Instant?) -> String {
        instant.map { "\(Self.seconds(($0 - endedAt) / .seconds(1))) s after the net came back" } ?? "-"
      }
      write(
        "WATCHDOG \(name): nudges \(after.nudges - before.nudges), rebuilds \(rebuilds),"
          + " first rebuild \(afterTheNet(rebuiltAt)), sound \(afterTheNet(soundSince))")
      if let stoodFrom, ((stoodTo ?? previous.at) - stoodFrom) / .seconds(1) >= longStall {
        reportAwake(name, from: stoodFrom, to: stoodTo ?? previous.at)
      }
      return Judged(
        stalled: stall != nil, ok: faults.isEmpty, isUnjudged: gaps == nil, blind: amount(unjudged), returned: returned)
    }

    private func soundText(_ gaps: [ClosedRange<Double>]?, _ total: Double?) -> String {
      guard let gaps, let total else { return arguments.noProbe ? "NOT JUDGED (no probe)" : "NOT JUDGED (nothing from the probe)" }
      let places = gaps.map { "\(Self.seconds($0.lowerBound))-\(Self.seconds($0.upperBound))" }.joined(separator: " ")
      return Self.seconds(total) + (places.isEmpty ? "" : " at \(places)")
    }

    // MARK: - Seeks into holes

    /// The middle of the widest hole, in seconds.
    private func hole() -> Double? {
      guard let scale = scale(), let file else { return nil }
      let widest = file.ranges.gaps(in: scale.start..<scale.total).max { $0.count < $1.count }
      guard let widest, scale.time(widest.upperBound) - scale.time(widest.lowerBound) > 60 else { return nil }
      return scale.time(widest.lowerBound + Int64(widest.count / 2))
    }

    /// Seeks into a hole and back. In odd turns it goes back after a second, still waiting; in even turns once the hole has
    /// sounded. A player is alive if sound comes: from the hole within 30 s, on disk within 10 s. A turn in which it did not
    /// wait in the hole proves nothing and counts as not stalled.
    private func holeSeeks(_ count: Int) async {
      var tally = Tally()
      defer { report("seeks", of: count, tally) }
      for number in 1...count {
        guard await play(2, &tally) else { return }
        guard let target = hole() else {
          write("no hole left, or the length is not known yet")
          break
        }
        let origin = engine.snapshot.time
        var waited = true
        var ok = true
        var isUnjudged = false
        var blindIn = 0.0
        if number.isMultiple(of: 2) {
          let into = await seekAndJudge("\(number)/\(count) into the hole", to: target, limit: 30)
          (ok, isUnjudged, blindIn) = (into.ok, into.isUnjudged, into.blind)
        } else {
          let start = ContinuousClock.now
          controller.seek(to: target)
          try? await Task.sleep(for: .seconds(1))
          let now = engine.snapshot
          waited = !(now.status == .playing && !now.isSeeking && now.time >= target + 0.3)
          let gap = (ContinuousClock.now - start) / .seconds(1)
          ok = gap <= 1 + longestGapAllowed
          write(
            "seek \(number)/\(count) into the hole \(Self.seconds(target)), back after \(Self.seconds(gap)) s,"
              + " still waiting \(waited ? "yes" : "no")")
        }
        let back = await seekAndJudge("\(number)/\(count) back", to: origin, limit: 10)
        tally.add(
          Judged(
            stalled: waited, ok: ok && back.ok, isUnjudged: isUnjudged || back.isUnjudged, blind: blindIn + back.blind,
            returned: back.returned))
      }
    }

    func seekIntoHole() {
      guard let target = hole() else { return write("no hole to seek into") }
      Task { _ = await seekAndJudge("button", to: target, limit: 30) }
    }

    /// Alive is the clock moving on from the target; then two more seconds, and what the probe decoded of all that since the
    /// seek. `ok` needs both.
    private func seekAndJudge(_ name: String, to target: Double, limit: Double) async -> Judged {
      let before = controller.diagnostics
      let start = ContinuousClock.now
      var last = start
      var longestGap = 0.0
      judgedUpTo = nil  // what lies between was not to be heard
      controller.seek(to: target)
      // Sound that has moved on from the target, not a mere word of the player.
      let sounded = await watch(nil, for: limit) {
        longestGap = max(longestGap, ($0.at - last) / .seconds(1))
        last = $0.at
        return $0.sounds && $0.time >= target + 0.3 && $0.time < target + 30
      }
      let alive = sounded && longestGap <= longestGapAllowed
      let waited = (last - start) / .seconds(1) - 0.3 / Double(controller.rate)
      var on = Tally()
      var gaps: [ClosedRange<Double>]?
      var unjudged: [ClosedRange<Double>] = []
      if alive {
        _ = await play(2, &on)
        let head = target + neverDecodedAfterStart
        let range = head...max(head, engine.snapshot.time)
        gaps = unheard(in: range, decodedAfter: start)
        unjudged = blind(from: range.lowerBound, to: range.upperBound)
        // What played before a new player's tap came in is not missing, it is not judged.
        gaps = gaps?.flatMap { gap in
          var parts = [gap]
          for hole in unjudged {
            parts = parts.flatMap { part -> [ClosedRange<Double>] in
              guard part.overlaps(hole) else { return [part] }
              let before = part.lowerBound < hole.lowerBound ? [part.lowerBound...hole.lowerBound] : []
              return before + (part.upperBound > hole.upperBound ? [hole.upperBound...part.upperBound] : [])
            }
          }
          return parts.filter { $0.upperBound - $0.lowerBound >= 0.05 }
        }
      }
      let after = controller.diagnostics
      let isSameLoad = after.rebuilds == before.rebuilds
      let repeated = after.repairs.repeatedSeeks - (isSameLoad ? before.repairs.repeatedSeeks : 0)
      let corrective = after.repairs.correctiveSeeks - (isSameLoad ? before.repairs.correctiveSeeks : 0)
      let returns = after.repairs.returnSeeks - (isSameLoad ? before.repairs.returnSeeks : 0)
      let unheard = gaps.map(amount)
      let isHeard = unheard.map { $0 <= mostUnheard } ?? true
      write(
        "SEEK \(name) to \(Self.seconds(target)): \(alive ? "alive" : "DEAD"),"
          + " sound after \(sounded ? Self.seconds(waited) : "-") s,"
          + " nudges \(after.nudges - before.nudges), rebuilds \(after.rebuilds - before.rebuilds),"
          + " repeated seeks \(repeated), return \(returns), corrective \(corrective), longest gap \(Self.seconds(longestGap)), app \(appState)"
          + " | unheard \(alive ? soundText(gaps, unheard) : "-"), not judged \(gaps == nil ? "-" : Self.seconds(amount(unjudged)) + places(unjudged))"
          + " | \(!alive || !isHeard || on.failed > 0 ? "FAILED" : gaps == nil ? "NOT JUDGED" : "ok")")
      return Judged(
        stalled: true, ok: alive && isHeard && on.failed == 0, isUnjudged: alive && gaps == nil, blind: amount(unjudged),
        returned: alive)
    }
  }
#endif
