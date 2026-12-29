import AVFoundation
import Combine

/// `PlaybackEngine` over `AVPlayer`. Every `load` makes a new player, item and loader.
@MainActor public final class AVPlayerEngine: PlaybackEngine {
  /// Everything that belongs to one `load`. A callback carries the number of its load and is dropped when that is not current.
  private struct Load {
    let number: Int
    let id: EpisodeID
    let file: EpisodeFile
    let player: AVPlayer
    let item: AVPlayerItem
    let loader: ResourceLoader
    /// `SoundTap` has been asked for.
    var isTapped = false
    var observers: Set<AnyCancellable> = []
    var ticks: Task<Void, Never>?
    /// The place asked for, until it is reached.
    var target: TimeInterval?
    /// By `load` or `seek`, and not by the engine, which only goes back to what has sounded.
    var isTargetAskedFor = true
    /// Counts the seeks; 0 when playback begins at the start of the file.
    var seeks = 0
    /// The last good place.
    var time: TimeInterval = 0
    /// The place where playback began last, by `load` or by a seek of the listener.
    var origin: TimeInterval
    /// The engine went back to it once. Not again: on a slow line that could go on and on.
    var isOriginRepeated = false
    /// The end of the loaded range that held the clock last.
    var heldEnd: TimeInterval?
    /// Since when too little is left before a hole.
    var lowSince: ContinuousClock.Instant?
    /// The answer of `SeekPrecision` for the hole at this byte.
    var precision: (hole: Int64, isExact: Bool)?
    /// The bytes ran out and the player waits at the hole. The place it will go on from, and what is loaded from there.
    var parked: (place: TimeInterval, ahead: TimeInterval)?
    /// `playNow` ended that wait: it starts as soon as it is back and has something in the buffer.
    var startsWhenBack = false
    /// iOS paused the player: a call, headphones pulled out.
    var isInterrupted = false
    /// What the listener asked for last, unlike the state of the player, which also pauses itself.
    var wantsPlay: Bool
    /// `nil` until the time moves after an arrival.
    var movedAt: ContinuousClock.Instant?
    /// Since when the player says it plays after an arrival, with the time still.
    var silentSince: ContinuousClock.Instant?
    /// How long that may last; doubles with every repeated seek, so that a slow start is not started over forever.
    var silenceLimit = Load.firstSilenceLimit
    /// The time normally moves 0.1–0.2 s after an arrival, at 32 kbit/s after a hole up to 0.9 s (measured): a shorter limit
    /// starts it over and doubles the wait.
    static let firstSilenceLimit: TimeInterval = 1
    var duration: TimeInterval?
    var ended = false
    /// The player said "played to the end" during a seek; judged when it arrives.
    var endPending = false
    var reports = 0
    var repairs = Repairs()
  }

  /// Seeks the engine made by itself in the current load, for the lab log.
  public struct Repairs: Equatable, Sendable {
    /// The player stood still after an arrival although it said it plays.
    public var repeatedSeeks = 0
    /// The bytes ran out: back to the last audio that surely sounded, to wait there. One for each stall is normal.
    public var returnSeeks = 0
    /// The clock ran on past the last byte.
    public var correctiveSeeks = 0
  }

  /// What the watchdog calls enough. A player that holds so much waits for no byte.
  private static let enoughAhead: TimeInterval = 4
  /// From a hole back to audio that surely sounded, see `SeekPrecision`: a portion, and what the decoder needs to begin.
  private static let wayBack: TimeInterval = 2.2
  /// `loadedTimeRanges` is up to 0.7 s late while the player plays (measured), and there is no other source.
  private static let listDelay: Duration = .milliseconds(800)

  public var onChange: (@MainActor () -> Void)?
  public var onDemands: (@Sendable (Demands) -> Void)?

  public var rate: Float = 1 {
    didSet {
      guard rate.isFinite, rate > 0 else {
        rate = oldValue
        return
      }
      guard let player = current?.player else { return }
      player.defaultRate = rate
      // Setting `rate` on a paused player starts it.
      if player.timeControlStatus != .paused { player.rate = rate }
    }
  }

  public var volume: Float = 1 {
    didSet { current?.player.volume = volume }
  }

  /// The equalizer and the de-esser. They change while it plays, without a gap; only when an episode was begun without them, the sound stops
  /// for 0.2 s as they come in (measured on a Mac).
  public var sound = SoundShape.flat {
    didSet {
      guard sound != oldValue else { return }
      soundControl.set(sound)
      tapTheSound()
    }
  }
  private let soundControl = SoundControl()

  /// How far the de-esser turned the hissing down since the last call, in decibels: 0 or more; 0 while nothing sounds. For a meter.
  public func takeSoftening() -> Double { Double(soundControl.takeSoftening()) }

  private let muted: Bool
  private var current: Load?
  private var loads = 0
  private var reported = EngineSnapshot()

  public init(muted: Bool = false) {
    self.muted = muted
  }

  public var repairs: Repairs { current?.repairs ?? Repairs() }

  // For tests.
  var player: AVPlayer? { current?.player }
  var loader: ResourceLoader? { current?.loader }
  #if DEBUG
    /// The place of every new item, before it plays; for `SoundProbe`.
    var onItem: (@MainActor (TimeInterval) -> SoundTap.Listener)?
  #endif

  // MARK: Commands

  public func load(_ file: EpisodeFile, id: EpisodeID, at time: TimeInterval, playing: Bool, rate: Float) {
    drop()
    self.rate = rate
    loads += 1
    let number = loads

    let loader = ResourceLoader(file) { [weak self] offsets in
      DispatchQueue.main.async { self?.report(offsets, number) }
    }
    let asset = AVURLAsset(url: URL(string: "kotcast-file://episode/\(number)")!)
    asset.resourceLoader.setDelegate(loader, queue: loader.queue)
    let item = AVPlayerItem(asset: asset)
    // For voice, keeps the pitch at any speed. The default changed between systems.
    item.audioTimePitchAlgorithm = .timeDomain
    let player = AVPlayer(playerItem: item)
    player.isMuted = muted
    player.volume = volume
    player.defaultRate = self.rate

    let place = time.isFinite ? max(0, time) : 0
    var load = Load(
      number: number, id: id, file: file, player: player, item: item, loader: loader, origin: place, wantsPlay: playing)
    load.observers = observe(player, item, number)
    load.ticks = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(250))
        guard let self else { return }
        self.refresh(number)
      }
    }
    load.target = place
    load.time = place
    current = load
    #if DEBUG
      tapTheSound(onItem?(place))
    #else
      tapTheSound()
    #endif
    if place > 0 { goToTarget() }
    // Before the item is ready, too: a player that waits keeps the app awake in the background, a paused one does not.
    if playing { player.play() }
    refreshSoon()
  }

  public func play() {
    current?.wantsPlay = true
    current?.isInterrupted = false
    current?.player.play()
    refreshSoon()
  }

  public func playNow() {
    guard let load = current else { return }
    if load.parked != nil {
      return hasBytesAtTheHole ? leaveTheHole() : play()
    }
    let state = snapshot
    let toTheEnd = load.file.isComplete || state.time + state.loadedAhead > (state.duration ?? .infinity) - 0.5
    // With the buffer run dry the clock would go on through silence: 4 s were lost with 0.08 s in it (measured).
    guard state.loadedAhead >= 1 || state.loadedAhead > 0 && toTheEnd else { return play() }
    current?.wantsPlay = true
    current?.isInterrupted = false
    load.player.playImmediately(atRate: rate)
    refreshSoon()
  }

  public func pause() {
    current?.wantsPlay = false
    current?.player.pause()
    refreshSoon()
  }

  public func seek(to time: TimeInterval) {
    guard let load = current, time.isFinite else { return }
    let place = min(max(0, time), load.duration ?? .infinity)
    current?.target = place
    current?.isTargetAskedFor = true
    current?.origin = place
    current?.isOriginRepeated = false
    current?.ended = false
    current?.endPending = false
    current?.silenceLimit = Load.firstSilenceLimit
    current?.heldEnd = nil
    current?.lowSince = nil
    current?.startsWhenBack = false
    current?.parked = nil
    load.loader.release()
    load.loader.setTimeMoves(false)
    goToTarget()
    refreshSoon()
  }

  public func unload() {
    drop()
    let changed = reported.status != .idle
    reported = EngineSnapshot()
    if changed { onChange?() }
  }

  private func drop() {
    guard let load = current else { return }
    current = nil
    load.ticks?.cancel()
    for observer in load.observers { observer.cancel() }
    load.player.pause()
    load.item.cancelPendingSeeks()  // AVPlayer leaks an item that is dropped with a seek under way (measured)
    load.player.replaceCurrentItem(with: nil)
    load.loader.stop()
  }

  // MARK: Sound

  /// Only when there is something to do: without the equalizer the way of the sound is as short as it can be. Once there, the tap stays with
  /// its item.
  private func tapTheSound(_ listener: SoundTap.Listener? = nil) {
    guard let load = current, !load.isTapped, !sound.isFlat || listener != nil else { return }
    current?.isTapped = true
    let item = load.item
    let place = sound.isFlat ? SoundTap.Place.decoder : .speaker
    func tap(_ trackID: CMPersistentTrackID) { item.audioMix = SoundTap.mix(trackID: trackID, at: place, soundControl, listener) }
    // To be there before the first sound it cannot wait until the track is known. In an MP3 it has this number, and in nearly every M4A.
    let usual: CMPersistentTrackID = 1
    tap(usual)
    Task {
      guard let track = try? await item.asset.loadTracks(withMediaType: .audio).first, track.trackID != usual else { return }
      tap(track.trackID)
    }
  }

  // MARK: Seeks

  private func goToTarget() {
    guard let target = current?.target else { return }
    current?.seeks += 1
    guard let load = current else { return }
    let time = CMTime(seconds: target, preferredTimescale: 48_000)
    guard load.item.status == .readyToPlay else {
      // Honoured by a player that is not ready, but a completion handler may throw there. `becameReady` repeats it with one.
      load.player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
      return
    }
    let (number, seek) = (load.number, load.seeks)
    load.player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
      DispatchQueue.main.async { self?.arrived(finished, number, seek: seek) }
    }
  }

  private func becameReady(_ number: Int) {
    guard let load = current, load.number == number else { return }
    if load.seeks > 0 { goToTarget() } else { current?.target = nil }
    refresh(number)
  }

  private func arrived(_ finished: Bool, _ number: Int, seek: Int) {
    // Not finished and still the newest: the player gave it up. The place stays the one asked for, and the watchdog sees a time
    // that stands still.
    guard let load = current, load.number == number, load.seeks == seek, finished else { return }
    guard load.parked == nil else {
      current?.target = nil
      return
    }
    guard let target = load.target else { return }  // `sample` has seen it
    let time = load.player.currentTime().seconds
    // A file without a usable sound track "arrives" at 0. Nothing plays there, and the place must not be lost.
    if time < target - 1, target < load.duration ?? .infinity { return }
    current?.time = time.isFinite ? max(0, time) : load.target ?? load.time
    current?.target = nil
    current?.movedAt = nil  // the jump itself is no sound
    // An end from before a seek back does not count here.
    if load.endPending, isNearTheEnd(time) { end() }
    current?.endPending = false
    refresh(number)
  }

  /// After a seek from a hole back to data the player is dead in up to 45 of 100 cases (measured on a Mac, worst under load): it
  /// says it plays, with its buffer full or empty, and stands still. Its newest read is at the edge of the data, so the watchdog
  /// may see nothing on disk. The same seek again revives it; if the bytes are really missing, that seek waits for them.
  private func repeatSeekIfSilent() {
    guard let load = current else { return }
    guard load.target == nil, load.parked == nil, load.movedAt == nil, load.item.status == .readyToPlay,
      load.player.timeControlStatus == .playing
    else {
      current?.silentSince = nil
      return
    }
    guard let since = load.silentSince else {
      current?.silentSince = .now
      let number = load.number
      DispatchQueue.main.asyncAfter(deadline: .now() + load.silenceLimit) { [weak self] in self?.refresh(number) }
      return
    }
    guard .now - since >= .seconds(load.silenceLimit) else { return }
    current?.repairs.repeatedSeeks += 1
    current?.silentSince = nil
    current?.silenceLimit *= 2
    current?.isTargetAskedFor = false
    current?.target = load.time
    goToTarget()
  }

  /// Before a hole the last portion never sounds, see `SeekPrecision`, and in quick outages on a slow line the clock even runs
  /// on for seconds past the last byte. Both end in a seek back to audio that surely sounded, where the player waits for the
  /// bytes.
  ///
  /// In a file where `SeekPrecision` says no only the second is done: a seek would skip more than it saves. Keeping the
  /// bytes back without a seek does not help there: with a Xing header the list promises sound far beyond the bytes (tried, 50
  /// s of 60 lost as before). Open: an index of our own over the frames.
  private func watchTheHole(_ clock: TimeInterval) {
    guard let load = current else { return }
    let ahead = loadedAhead(load.item, from: clock)
    if ahead > 0 { current?.heldEnd = clock + ahead }
    // At this point the list, which is late, may stand for as little as `wayBack`.
    let warning = Self.wayBack + 0.8 * max(1, Double(rate))
    guard let end = current?.heldEnd, let read = load.loader.newestRead, !load.ended, !isCutAtTheLength(end),
      // Nothing has sounded since the start or the last seek: nothing to go back to, and the list is still the old one.
      load.movedAt != nil, load.player.timeControlStatus != .paused,
      ahead < warning, load.lowSince != nil || read.inHole
    else {
      current?.lowSince = nil
      return
    }
    // Asked again while the answer is no: the end may have been a late one.
    if read.inHole, load.precision?.hole != read.offset || load.precision?.isExact == false {
      let isExact = SeekPrecision.isExact(
        load.file, version: load.loader.version, second: end, offset: read.offset, late: 0.2 + 0.8 * max(1, Double(rate)))
      current?.precision = (read.offset, isExact)
    }
    let isExact = current?.precision?.isExact ?? false
    let isPast = ahead == 0 && clock > end && load.player.timeControlStatus == .playing
    guard isExact || isPast else {
      current?.lowSince = nil
      return
    }
    let now = ContinuousClock.now
    let since = load.lowSince ?? now
    if load.lowSince == nil {
      current?.lowSince = now
      let number = load.number
      DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(820)) { [weak self] in self?.refresh(number) }
    }
    // Without new bytes for so long the list is up to date.
    let isUpToDate = isExact && read.inHole && now - read.changedAt >= Self.listDelay
    guard now - since >= Self.listDelay || isUpToDate, isPast || ahead <= Self.wayBack else { return }
    goBack(from: clock, end: end)
  }

  /// AVPlayer ends the list at the length it takes the file for. When that is a guess and too short, the list says nothing
  /// beyond it, though the sound goes on, and no seek gets there. Open: after a real stall there the watchdog rebuilds, and
  /// AVPlayer begins at its guessed end; only a precise length would help.
  private func isCutAtTheLength(_ end: TimeInterval) -> Bool { end > (current?.duration ?? .infinity) - 0.1 }

  private func goBack(from clock: TimeInterval, end: TimeInterval) {
    guard let load = current else { return }
    let isExact = load.precision?.isExact == true
    // Bytes have come in this moment: nothing to wait for.
    if isExact, !load.loader.hold() { return }
    // A little past the end is the last stretch before a stall.
    if clock > end + 0.3 { current?.repairs.correctiveSeeks += 1 } else { current?.repairs.returnSeeks += 1 }
    // Soon after a jump the list of an MP4 may promise seconds whose bytes are not there, and the clock runs through them without
    // sound (measured, 1.5 s). So from the start again.
    let isFresh =
      isExact && !load.isOriginRepeated && clock - load.origin < Self.wayBack + 0.8 * max(1, Double(rate))
      && SeekPrecision.isMP4(load.file, version: load.loader.version)
    if isFresh { current?.isOriginRepeated = true }
    let place = min(clock, !isExact ? end : isFresh ? load.origin : max(end - Self.wayBack, load.origin))
    current?.lowSince = nil
    current?.silenceLimit = Load.firstSilenceLimit
    current?.isTargetAskedFor = false
    if isExact {
      // Not at the place itself: AVPlayer gives up a pending seek after 9 s, and then sometimes plays on into the unfinished
      // portion (measured). At the hole there is nothing to play.
      // Not more than that: the list may promise what is not there, and the watchdog would take it for enough.
      current?.parked = (place, min(end - place, Self.wayBack))
      current?.time = place
      current?.target = end - 0.05
    } else {
      current?.target = place
    }
    goToTarget()
  }

  private var hasBytesAtTheHole: Bool {
    current.map { load in load.precision.map { load.file.ranges.contains($0.hole) } ?? true } ?? false
  }

  /// Enough is on disk.
  private func leaveTheHole() {
    guard let load = current, let place = load.parked?.place else { return }
    current?.parked = nil
    current?.wantsPlay = true
    current?.isInterrupted = false
    current?.isTargetAskedFor = false
    current?.target = place
    current?.seeks += 1  // the seek to the hole may still arrive
    // First the bytes, then the seek: it would start with what was there before.
    let number = load.number
    load.loader.release { [weak self] in
      DispatchQueue.main.async {
        guard let self, self.current?.number == number, self.current?.target == place else { return }
        self.current?.startsWhenBack = true
        self.goToTarget()
        if self.current?.wantsPlay == true { self.current?.player.play() }
      }
    }
  }

  /// By itself a player that waited long starts late or never.
  private func startIfBack() {
    guard let load = current, load.startsWhenBack, load.target == nil, loadedAhead(load.item, from: load.time) >= 1
    else { return }
    current?.startsWhenBack = false
    if load.wantsPlay, !load.isInterrupted { load.player.playImmediately(atRate: rate) }
  }

  // MARK: State

  public var snapshot: EngineSnapshot {
    sample()
    guard let load = current else { return EngineSnapshot() }
    let time = load.parked?.place ?? load.target ?? load.time
    // While it is parked the loader holds back what has come: that counts, or the watchdog would wait for it forever.
    let loadedAhead =
      load.parked.map { hasBytesAtTheHole ? max($0.ahead, 1) : $0.ahead }
      ?? loadedAhead(load.item, from: time)
    return EngineSnapshot(
      status: status(load), time: time, duration: load.duration, loadedAhead: loadedAhead,
      isSeeking: load.target != nil && load.isTargetAskedFor,
      needFrom: loadedAhead < Self.enoughAhead ? load.loader.needFrom : nil)
  }

  private func sample() {
    // A failed item says 0 or NaN.
    guard let load = current, load.item.status != .failed else {
      current?.loader.setTimeMoves(false)
      return
    }
    let duration = load.item.duration.seconds
    if duration.isFinite, duration > 0 { current?.duration = duration }
    let clock = load.player.currentTime().seconds
    // Back from a hole the player sounds up to 0.5 s before it says that it has arrived (measured, under load): the time that
    // moves says it first. `startsWhenBack` is set only once that seek has been asked for.
    if let target = load.target, load.startsWhenBack, load.parked == nil, load.player.timeControlStatus == .playing,
      clock > target + 0.02, clock < target + 1, loadedAhead(load.item, from: clock) > 0
    {
      current?.target = nil
      current?.time = target
    }
    if current?.target == nil, load.parked == nil, clock.isFinite {
      let time = max(0, clock)
      if abs(time - (current?.time ?? 0)) > 0.001 {
        current?.time = time
        current?.movedAt = .now
      }
    }
    if let load = current { load.loader.setTimeMoves(status(load) == .playing) }
  }

  private func status(_ load: Load) -> EngineStatus {
    if load.item.status == .failed { return .broken }
    if load.ended { return .ended }
    switch load.player.timeControlStatus {
    case .paused: return .paused
    case .playing:
      // The player also says this after a seek into a hole, with no sound.
      guard load.target == nil, load.parked == nil, let movedAt = load.movedAt, .now - movedAt < .seconds(1)
      else { return .waiting }
      return .playing
    default: return .waiting
    }
  }

  private func loadedAhead(_ item: AVPlayerItem, from time: TimeInterval) -> TimeInterval {
    for range in item.loadedTimeRanges.map(\.timeRangeValue) {
      let end = range.end.seconds
      if range.start.seconds <= time, time < end { return end - time }
    }
    return 0
  }

  // MARK: Callbacks, always on a later turn of the main queue

  private func observe(_ player: AVPlayer, _ item: AVPlayerItem, _ number: Int) -> Set<AnyCancellable> {
    var observers: Set<AnyCancellable> = [
      player.publisher(for: \.timeControlStatus).receive(on: DispatchQueue.main)
        .sink { [weak self] _ in self?.refresh(number) },
      item.publisher(for: \.duration).receive(on: DispatchQueue.main)
        .sink { [weak self] _ in self?.refresh(number) },
      item.publisher(for: \.loadedTimeRanges).receive(on: DispatchQueue.main)
        .sink { [weak self] _ in self?.refresh(number) },
      item.publisher(for: \.status).receive(on: DispatchQueue.main)
        .sink { [weak self] status in
          if status == .readyToPlay { self?.becameReady(number) } else { self?.refresh(number) }
        },
      NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification, object: item)
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in self?.reachedEnd(number) },
      NotificationCenter.default.publisher(for: AVPlayer.rateDidChangeNotification, object: player)
        .map { $0.userInfo?[AVPlayer.rateDidChangeReasonKey] as? AVPlayer.RateDidChangeReason }
        .receive(on: DispatchQueue.main)
        .sink { [weak self] in if $0 == .audioSessionInterrupted || $0 == .appBackgrounded { self?.interrupted(number) } },
    ]
    #if os(iOS)
      // Headphones pulled out: the reason above does not tell this from other pauses.
      NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
        .map { $0.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt }
        .receive(on: DispatchQueue.main)
        .sink { [weak self] in
          if $0 == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { self?.interrupted(number) }
        }
        .store(in: &observers)
    #endif
    return observers
  }

  private func interrupted(_ number: Int) {
    if current?.number == number { current?.isInterrupted = true }
  }

  private func reachedEnd(_ number: Int) {
    guard current?.number == number else { return }
    sample()
    if current?.parked != nil {
      goOn()
    } else if let target = current?.target {
      // It may belong to the place before the seek or to the one after it: at the very end it comes just before the arrival.
      current?.endPending = true
      if !isNearTheEnd(target) { goOn() }
    } else {
      judgeEnd()
    }
    refresh(number)
  }

  /// The player also says "played to the end" where a read broke off, at 19 s of 600 (measured). The length may be an estimate
  /// and far too short or too long, so only a missing byte or a complete file says for sure.
  private func judgeEnd() {
    guard let load = current else { return }
    if load.loader.newestRead?.inHole == true {
      let end = load.heldEnd ?? load.time
      if isCutAtTheLength(end) { return goOn() }
      goBack(from: load.time, end: end)
      goOn()
    } else if isNearTheEnd(load.time) || load.file.isComplete {
      end()
    }
  }

  private func isNearTheEnd(_ time: TimeInterval) -> Bool { time > (current?.duration ?? .infinity) - 1 }

  private func end() {
    current?.ended = true
    current?.wantsPlay = false  // the player has paused itself for good
  }

  /// The player paused itself at an end that is none. Paused, it would also let iOS put the app to sleep.
  private func goOn() {
    guard let load = current, load.wantsPlay, !load.isInterrupted, load.player.timeControlStatus == .paused else { return }
    load.player.play()
  }

  private func report(_ offsets: [Int64], _ number: Int) {
    guard let load = current, load.number == number else { return }
    current?.reports += 1
    onDemands?(Demands(id: load.id, load: number, seq: load.reports + 1, offsets: offsets))
  }

  private func refreshSoon() {
    guard let number = current?.number else { return }
    DispatchQueue.main.async { [weak self] in self?.refresh(number) }
  }

  private func refresh(_ number: Int) {
    guard current?.number == number else { return }
    sample()
    startIfBack()
    if let load = current, load.target == nil, load.parked == nil { watchTheHole(load.time) }
    repeatSeekIfSilent()
    let now = snapshot
    let changed =
      now.status != reported.status || now.duration != reported.duration || now.isSeeking != reported.isSeeking
    reported = now
    if changed { onChange?() }
  }
}
