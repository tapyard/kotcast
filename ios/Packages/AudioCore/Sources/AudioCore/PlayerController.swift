import Foundation
import Observation

/// What the app sees of the player: it keeps the wish of the listener, the place and the fetchers, and brings a silent player
/// back to life by itself. An outage never shows as an error and never needs a call from outside.
///
/// The engine is told to pause only by `pause()`. A missing network changes nothing but `status`.
@MainActor @Observable public final class PlayerController {
  public enum Status: Equatable, Sendable {
    case empty, paused, playing
    /// Sound is wanted, and the bytes for it have been missing for half a second.
    case waitingForNetwork
    /// Sound is wanted and will come without the network. A pause in the sound of under half a second still shows as `playing`.
    case starting
  }

  /// For the log of the lab.
  public struct Diagnostics: Sendable {
    public var engine: EngineSnapshot
    /// Seconds of sound on disk from the byte the player needs next.
    public var secondsOnDisk: TimeInterval
    public var fetchState: Fetcher.State
    public var hostMode: HostPolicy.Mode
    /// The last one that was not `none`.
    public var lastAction: Watchdog.Action
    /// How often the watchdog did each since the controller was made.
    public var nudges: Int
    public var rebuilds: Int
    /// Seeks the engine made by itself since its last `load`.
    public var repairs: AVPlayerEngine.Repairs
  }

  /// The episode whose file the engine holds.
  private struct Episode {
    let file: EpisodeFile
    let download: Download
    /// Of the file, as the engine got it.
    var version = 0
    /// Length of the ID3 tag at the start; `nil` until its first bytes are there.
    var audioStart: Int64?
    /// Of this version, from the engine.
    var duration: TimeInterval?
    /// The place was compared with the duration since the last `load`.
    var isPlaceChecked = false
    var changes: Task<Void, Never>?
  }

  private static let tickLength = 0.25
  /// Shorter silence is normal after a seek and after a pause, and is not shown.
  private static let hiddenSilence: Duration = .milliseconds(500)
  /// The current one, and the one left last until it is complete: enough for "back to the one before", and ten episodes opened
  /// in a row do not share the line with the one that should sound.
  static let mostDownloads = 2

  public private(set) var status = Status.empty
  public private(set) var current: EpisodeID?
  /// During a seek, the place asked for.
  public private(set) var position: TimeInterval = 0
  /// The hint, until the file itself says.
  public private(set) var duration: TimeInterval?
  /// What the file itself says, not the hint. `nil` until known.
  public var fileDuration: TimeInterval? { episode?.duration }
  /// Parts on disk, as shares of the episode.
  public private(set) var downloaded: [ClosedRange<Double>] = []
  public private(set) var fetchState = Fetcher.State.idle
  /// Episodes that are not complete and that a fetcher of the player works on. One leaves only when it is complete or its fetcher has
  /// stopped, so another fetcher may then start on its file.
  public private(set) var downloading: Set<EpisodeID> = []
  public var listening: ListeningState { tracker?.state ?? ListeningState() }

  public var rate: Float {
    get { chosenRate }
    set {
      guard newValue.isFinite, newValue > 0 else { return }
      chosenRate = newValue
      engine.rate = newValue
    }
  }
  private var chosenRate: Float = 1

  /// Once for every time the episode was heard to its end or marked as finished (`setFinished`). The controller is paused by then; another `open` may follow at once.
  @ObservationIgnored public var onEnded: (@MainActor (EpisodeID) -> Void)?
  /// The player has let go of an episode that is not complete, and its fetcher has stopped.
  @ObservationIgnored public var onReleased: (@MainActor (EpisodeID) -> Void)?
  /// Called before every start of playback. Playback is tried also when it throws.
  @ObservationIgnored public var activateSession: (@MainActor () throws -> Void)?

  private let engine: any PlaybackEngine
  private let library: EpisodeFiles
  private let makeFetcher: @Sendable (EpisodeFile, any AudioSource) -> Fetcher
  private let store: any ListeningStore
  private let policy: HostPolicyStore?
  private let clock: any Clock<Duration>
  private let elapsed: () -> Duration
  private let writer: ListeningWriter
  private let log = Log("player")

  @ObservationIgnored private var wantsPlay = false
  @ObservationIgnored private var source: (any AudioSource)?
  @ObservationIgnored private var durationHint: TimeInterval?
  /// `nil` until the store has answered.
  private var tracker: ListeningTracker?
  /// `nil` while an episode is being opened, and when its file was removed or could not be made.
  @ObservationIgnored private var episode: Episode?
  /// The newest last.
  @ObservationIgnored private var downloads: [(id: EpisodeID, download: Download)] = []
  /// Let go of, until their fetchers have stopped.
  @ObservationIgnored private var leaving: [(id: EpisodeID, download: Download, number: Int)] = []
  @ObservationIgnored private var leavings = 0

  @ObservationIgnored private var openings = 0
  @ObservationIgnored private var isOpening = false
  @ObservationIgnored private var nextOpening = Duration.zero
  /// Seeks made before the place was known.
  @ObservationIgnored private var whenOpened: [(PlayerController) -> Void] = []

  @ObservationIgnored private var ticker: Task<Void, Never>?
  @ObservationIgnored private var ticks = 0
  @ObservationIgnored private var watchdog = Watchdog()
  @ObservationIgnored private var lastAction = Watchdog.Action.none
  @ObservationIgnored private var nudges = 0
  @ObservationIgnored private var rebuilds = 0
  /// The end was reached and reported.
  @ObservationIgnored private var isAtEnd = false
  @ObservationIgnored private var wasRebuiltAtEnd = false

  @ObservationIgnored private var lastEngineStatus = EngineStatus.idle
  /// The clock of the engine has gone on in a hole, see `isEmptyClaim`. Until it sounds again the place stays where it was.
  @ObservationIgnored private var hasCrept = false
  @ObservationIgnored private var silentSince: Duration?
  @ObservationIgnored private var missingSince: Duration?
  @ObservationIgnored private var shownRanges: (ranges: ByteRanges, start: Int64, total: Int64)?

  /// What was last given to the writer.
  @ObservationIgnored private var saved: ListeningState?
  /// What the store has and nothing may replace before the listener seeks or really listens: 5 s of sound.
  @ObservationIgnored private var kept = Kept.nothing {
    didSet { heardSinceKept = 0 }
  }
  @ObservationIgnored private var heardSinceKept: TimeInterval = 0
  /// The place the store gave, until the listener seeks. It may never have sounded: chosen, and then the app was closed.
  @ObservationIgnored private var storedPlace: TimeInterval?

  private enum Kept {
    case nothing
    /// The store could not read it.
    case unreadable
    /// A place behind the end that the player knows.
    case place
  }

  /// `clock` must run on while the device sleeps, as `ContinuousClock` does. `policy` is only read, for `diagnostics`.
  public init(
    engine: any PlaybackEngine, library: EpisodeFiles,
    makeFetcher: @escaping @Sendable (EpisodeFile, any AudioSource) -> Fetcher, listening: any ListeningStore,
    clock: any Clock<Duration>, policy: HostPolicyStore? = nil
  ) {
    self.engine = engine
    self.library = library
    self.makeFetcher = makeFetcher
    self.clock = clock
    self.policy = policy
    store = listening
    elapsed = Self.stopwatch(clock)
    writer = ListeningWriter(listening)
    writer.onSaved = { [weak self] in self?.saveIfMoved() }
    engine.onChange = { [weak self] in self?.refresh() }
    engine.onDemands = { [weak self] demands in MainActor.assumeIsolated { self?.pass(demands) } }
  }

  private static func stopwatch(_ clock: some Clock<Duration>) -> () -> Duration {
    let start = clock.now
    return { start.duration(to: clock.now) }
  }

  // MARK: - Commands

  /// Returns when the episode is with the engine, at the saved place. For the episode that is open already, `play: true` is
  /// `play()` and `play: false` changes nothing. Of two calls at once the later one wins. The download goes on also while
  /// paused; that of the episode before goes on until it is complete or a third one is opened.
  public func open(_ source: any AudioSource, durationHint: TimeInterval?, play: Bool) async {
    if episode != nil, current == source.id {
      if play { self.play() }
      return
    }
    leave()
    current = source.id
    self.source = source
    self.durationHint = durationHint.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    wantsPlay = play
    duration = self.durationHint
    showStatus()
    startTicker()
    await bring()
  }

  public func play() {
    guard current != nil else { return }
    wantsPlay = true
    guard let episode else {
      showStatus()
      return retryOpening()
    }
    episode.download.start()
    activate()
    if isAtEnd {
      isAtEnd = false
      wasRebuiltAtEnd = false
      engine.seek(to: 0)
    }
    engine.play()
    refresh()
  }

  public func pause() {
    guard current != nil else { return }
    record()
    wantsPlay = false
    engine.pause()
    refresh()
    showStatus()  // also while there is no file yet
    save()
  }

  public func toggle() {
    if wantsPlay { pause() } else { play() }
  }

  public func skip(_ seconds: TimeInterval) {
    guard current != nil else { return }
    guard tracker != nil else { return whenOpened.append { $0.skip(seconds) } }
    refresh()
    seek(to: position + seconds)
  }

  /// Stops one second before the end at the latest, so that the end is always reached by playing.
  public func seek(to time: TimeInterval, showFlag: FlagRule = .overAMinute) {
    guard current != nil, time.isFinite else { return }
    guard tracker != nil else { return whenOpened.append { $0.seek(to: time, showFlag: showFlag) } }
    record()
    if let last = lastPlace, position >= last, time > position { return }  // already playing out
    let place = limited(time)
    // Where the player cannot go, the listener has been: that place stays as the flag.
    let isSentBack = isBehindEnd(time) && place < position
    tracker?.jumped(to: place, showFlag: isSentBack ? .always : showFlag, at: .now)
    kept = .nothing
    storedPlace = nil
    isAtEnd = false
    wasRebuiltAtEnd = false
    hasCrept = false
    position = place
    if let episode {
      engine.seek(to: place)
      tellPlayhead(place, episode.download)
      refresh()
    }
    save()
  }

  public func returnToFlag() {
    if let flag = listening.flag { seek(to: flag) }
  }

  /// The mark of the listener on the open episode. `true` is its end, wherever it stands and also while paused: the sound stops, the
  /// place goes back to the start, `onEnded` is called. `false` takes back the mark and nothing else.
  public func setFinished(_ finished: Bool) {
    guard let id = current else { return }
    guard tracker != nil else { return whenOpened.append { $0.setFinished(finished) } }
    guard finished else { return takeBackEnd(of: id) }
    guard !isAtEnd || !listening.finished else { return }
    record()
    markFinished()
    storedPlace = nil
    wantsPlay = false
    position = 0
    if episode != nil {
      isAtEnd = true
      engine.pause()
      engine.seek(to: 0)
      refresh()
    }
    save()
    showStatus()
    onEnded?(id)
  }

  private func takeBackEnd(of id: EpisodeID) {
    tracker?.takeBackEnd()
    guard kept == .place, var stored = saved, stored.finished else { return save() }
    // The place in the store is still not to be replaced; the mark beside it is.
    stored.finished = false
    saved = stored
    writer.save(stored, for: id)
  }

  /// Nothing is open any more, as before the first episode: the place is saved, the download of the episode ends and `onReleased`
  /// follows. For «Удалить из кэша».
  public func close() {
    guard let id = current else { return }
    wantsPlay = false
    leave()
    current = nil
    source = nil
    durationHint = nil
    duration = nil
    letGo { $0.id == id }
    showStatus()
  }

  /// Ends the download of an episode that is not open, because the listener paused it. `onReleased` follows.
  public func stopLoading(_ id: EpisodeID) {
    if id != current { letGo { $0.id == id } }
  }

  /// Puts the same second of the same file into a new player.
  public func rebuild() {
    guard episode != nil else { return }
    record()
    let place = engine.snapshot.time
    load(at: isBehindEnd(place) ? place : limited(place))
    save()
  }

  /// Whatever happened to the player in the meantime, sound that is wanted comes back within seconds.
  public func appBecameActive() {
    guard current != nil else { return }
    guard let episode else {
      if wantsPlay { retryOpening() }
      return
    }
    episode.download.start()
    refresh()
    watch()
  }

  public func appEnteredBackground() {
    refresh()
    save()
  }

  /// Returns when the places of all episodes are in the store, or cannot be saved now.
  public func saved() async { await writer.finish() }

  public var diagnostics: Diagnostics {
    let now = engine.snapshot
    return Diagnostics(
      engine: now, secondsOnDisk: disk(now).seconds, fetchState: fetchState,
      hostMode: episode?.download.hostMode ?? .normal, lastAction: lastAction, nudges: nudges, rebuilds: rebuilds,
      repairs: (engine as? AVPlayerEngine)?.repairs ?? AVPlayerEngine.Repairs())
  }

  // MARK: - Opening and leaving

  /// The sound of the old episode ends here, its download does not.
  private func leave() {
    record()
    save()
    episode?.changes?.cancel()
    episode?.download.clearDemands()
    episode = nil
    engine.unload()
    tracker = nil
    whenOpened = []
    kept = .nothing
    storedPlace = nil
    saved = nil
    isAtEnd = false
    wasRebuiltAtEnd = false
    hasCrept = false
    forgetSilence()
    position = 0
    downloaded = []
    shownRanges = nil
    fetchState = .idle
  }

  /// Gets the file and the saved state and gives them to the engine.
  private func bring() async {
    guard let source else { return }
    openings += 1
    let number = openings
    isOpening = true
    let file: EpisodeFile
    do {
      file = try await library.file(for: source.id)
    } catch {
      guard number == openings else { return }
      log.error("cannot open the episode file: \(String(describing: error), privacy: .public)")
      isOpening = false
      nextOpening = elapsed() + .seconds(2)
      fetchState = error as? EpisodeFileError == .noSpace ? .noSpace : .idle
      return
    }
    guard number == openings else { return }
    if tracker == nil {
      var state = writer.unsavedState(of: source.id)
      if state == nil {
        do { state = try await store.load(source.id) } catch {
          guard number == openings else { return }
          log.error("cannot read the saved position: \(String(describing: error), privacy: .public)")
          kept = .unreadable
        }
        guard number == openings else { return }
      }
      tracker = ListeningTracker(state ?? ListeningState())
      saved = tracker?.state
      storedPlace = saved?.position
    }
    isOpening = false
    begin(file, source)
  }

  private func begin(_ file: EpisodeFile, _ source: any AudioSource) {
    let download = download(of: file, source)
    episode = Episode(file: file, download: download)
    episode?.changes = Task { [weak self, weak file, changes = file.changes()] in
      for await _ in changes {
        guard let self, let file else { return }
        fileChanged(file)
      }
      if !Task.isCancelled, let file { self?.fileRemoved(file) }
    }
    fetchState = download.state
    let place = tracker?.state.position ?? 0
    tellPlayhead(place, download)
    download.start()
    load(at: place)
    let commands = whenOpened
    whenOpened = []
    for command in commands { command(self) }
  }

  private func retryOpening() {
    guard episode == nil, !isOpening, current != nil else { return }
    isOpening = true
    Task { [openings] in
      // Another `open` has begun in the meantime.
      if openings == self.openings { await bring() }
    }
  }

  private func download(of file: EpisodeFile, _ source: any AudioSource) -> Download {
    // One that is about to stop goes on instead: a second fetcher would write to the same file.
    let known = downloads.map(\.download) + leaving.map(\.download)
    let download = known.first { $0.file === file } ?? Download(makeFetcher(file, source), file: file)
    downloads.removeAll { $0.download === download }
    leaving.removeAll { $0.download === download }
    download.onState = { [weak self, weak download] in
      if let self, let download { fetcherReported(download) }
    }
    letGo { $0.id == source.id || $0.download.isOver }
    downloads.append((source.id, download))
    let surplus = downloads.dropLast(Self.mostDownloads).map(\.id)
    letGo { surplus.contains($0.id) }
    return download
  }

  private func letGo(_ isMeant: ((id: EpisodeID, download: Download)) -> Bool) {
    for (id, download) in downloads where isMeant((id, download)) {
      leavings += 1
      let number = leavings
      leaving.append((id, download, number))
      download.stop { [weak self] in self?.hasStopped(number) }
    }
    downloads.removeAll(where: isMeant)
    showDownloading()
  }

  private func hasStopped(_ number: Int) {
    // Not there when the episode was opened again meanwhile.
    guard let index = leaving.firstIndex(where: { $0.number == number }) else { return }
    let (id, download, _) = leaving.remove(at: index)
    showDownloading()
    if !download.file.isComplete, !downloading.contains(id) { onReleased?(id) }
  }

  private func showDownloading() {
    let all = downloads + leaving.map { ($0.id, $0.download) }
    let new = Set(all.filter { !$0.download.file.isComplete }.map(\.id))
    if new != downloading { downloading = new }
  }

  private func fetcherReported(_ download: Download) {
    if download === episode?.download {
      if fetchState != download.state { fetchState = download.state }
    } else if download.isOver {
      letGo { $0.download === download }
    }
    showDownloading()
  }

  private func fileChanged(_ file: EpisodeFile) {
    guard let episode, episode.file === file, file.version != episode.version else { return }
    // The server has another file now. The same second is the best guess for the place.
    record()
    load(at: engine.snapshot.time)
    save()
  }

  /// Somebody deleted the audio of this episode. Sound that is wanted goes on from the network, with a new file; without it
  /// nothing is downloaded until `play()`. The place stays in both cases.
  private func fileRemoved(_ file: EpisodeFile) {
    guard let episode, episode.file === file else { return }
    record()
    save()
    letGo { $0.download === episode.download }
    self.episode = nil
    isAtEnd = false
    wasRebuiltAtEnd = false
    hasCrept = false
    engine.unload()
    forgetSilence()
    downloaded = []
    shownRanges = nil
    fetchState = .idle
    showStatus()
    if wantsPlay { retryOpening() }
  }

  private func pass(_ demands: Demands) {
    guard demands.id == current else { return }
    episode?.download.setDemands(demands)
  }

  // MARK: - The engine

  private func activate() {
    do { try activateSession?() } catch {
      log.error("cannot activate the audio session: \(String(describing: error), privacy: .public)")
    }
  }

  private func load(at place: TimeInterval) {
    guard let episode, let id = current else { return }
    if wantsPlay { activate() }
    // Before the engine looks: a change in between is then loaded twice, and not never.
    let version = episode.file.version
    if version != episode.version {
      self.episode?.audioStart = nil
      self.episode?.duration = nil
    }
    self.episode?.version = version
    self.episode?.isPlaceChecked = false
    engine.load(episode.file, id: id, at: place, playing: wantsPlay, rate: rate)
    refresh()
  }

  private func startTicker() {
    guard ticker == nil else { return }
    ticker = Task { [weak self, clock] in
      while !Task.isCancelled {
        try? await clock.sleep(for: .seconds(Self.tickLength))
        guard let self else { return }
        tick()
      }
    }
  }

  private func tick() {
    ticks += 1
    writer.resume()
    guard let episode else {
      if wantsPlay, elapsed() >= nextOpening { retryOpening() }
      return
    }
    refresh()
    saveIfMoved()
    if ticks.isMultiple(of: 2) { watch() }
    if ticks.isMultiple(of: 4) {
      tellPlayhead(position, episode.download)
      if let policy { episode.download.askHostMode(policy) }
    }
    let now = engine.snapshot
    let disk = disk(now)
    // An outage shorter than what was on disk must not be heard, so the next attempt cannot wait for its turn: with 5 s left it
    // comes every second, with 2 s left at every tick.
    if now.status == .playing, disk.seconds < 5, !disk.reachesEnd, ticks.isMultiple(of: disk.seconds < 2 ? 1 : 4) {
      episode.download.hurry()
    }
    // Neither can it wait for a request that may be dead.
    if wantsPlay, disk.seconds < 5, !disk.reachesEnd, ticks.isMultiple(of: 2) { episode.download.hedge() }
    guard wantsPlay, now.status != .playing, disk.seconds < 4, !disk.reachesEnd else { return }
    // The listener waits for bytes: no pause of our own lasts longer than this.
    if ticks.isMultiple(of: 20) { episode.download.hurry() }
    // Space may be free again, and a server that refused may be well again.
    if ticks.isMultiple(of: 120), fetchState == .gone || fetchState == .noSpace { episode.download.start() }
  }

  private func watch() {
    guard episode != nil else { return }
    let now = engine.snapshot
    let disk = disk(now)
    let action = watchdog.step(
      Watchdog.Input(
        wantsPlay: wantsPlay, status: now.status, time: now.time, secondsOnDisk: disk.seconds,
        loadedAhead: now.loadedAhead, reachesEnd: disk.reachesEnd, now: elapsed() / .seconds(1)))
    if action != .none { lastAction = action }
    switch action {
    case .none: break
    case .playNow:
      nudges += 1
      activate()
      engine.playNow()
    case .rebuild:
      if disk.reachesEnd, let last = lastPlace, now.time >= last, !isBehindEnd(now.time) {
        // The player may lose the news that it has reached the end. One rebuild makes it play the last second again; if it
        // still stands there, everything there is has been heard.
        if wasRebuiltAtEnd { return reachEnd() }
        wasRebuiltAtEnd = true
      }
      rebuilds += 1
      log.info("rebuild at \(now.time)")
      rebuild()
    }
  }

  /// Takes over what the engine says now.
  private func refresh() {
    guard let episode else { return }
    record()
    let now = engine.snapshot
    if let length = now.duration {
      if episode.duration != length {
        self.episode?.duration = length
        duration = length
      }
      if !episode.isPlaceChecked {
        self.episode?.isPlaceChecked = true
        if !isAtEnd, let last = lastPlace, now.time > last {
          if isBehindEnd(now.time), wasHeard(now.time) || now.time == storedPlace {
            // The file is shorter than the one the place was saved for, or the player takes it for shorter: for some MP3 it only
            // guesses. The true place stays in the store, and in sight. A place that was only sought just now, before the length was
            // known, is nothing to keep. There is one flag: if an older one stands further on, that stays, and this place is given
            // up once the listener listens on from here.
            tracker?.jumped(to: last, showFlag: .always, at: .now)
            kept = .place
          } else {
            move(to: last)
          }
          engine.seek(to: last)
          return refresh()
        }
      }
    }
    let place = hasCrept ? tracker?.state.position ?? now.time : now.time
    if position != place { position = place }
    let hasStalled = lastEngineStatus == .playing && now.status == .waiting && !now.isSeeking
    lastEngineStatus = now.status
    if hasStalled { save() }
    showDownloaded()
    if now.status == .ended, wantsPlay { return reachEnd() }
    showStatus()
  }

  private func reachEnd() {
    guard let id = current, !isAtEnd else { return }
    let end = engine.snapshot.time
    // Sent to the end and stopped there is not heard to the end.
    if kept != .place {
      tracker?.played(to: end, at: .now)
      markFinished()
    }
    isAtEnd = true
    wantsPlay = false
    position = end
    if engine.snapshot.status != .ended { engine.pause() }
    save()
    showStatus()
    // Else a queue would go on to the next episode after one second of this one.
    if kept != .place { onEnded?(id) }
  }

  /// An episode heard to its end begins anew the next time, also after a restart of the app.
  private func markFinished() {
    tracker?.reachedEnd(at: .now)
    move(to: 0)
    kept = .nothing
  }

  /// To another place without a jump of the listener: no flag, nothing heard on the way.
  private func move(to place: TimeInterval) {
    guard var state = tracker?.state else { return }
    state.position = place
    tracker = ListeningTracker(state)
  }

  private func limited(_ time: TimeInterval) -> TimeInterval { max(0, min(time, lastPlace ?? .infinity)) }

  private var lastPlace: TimeInterval? { episode?.duration.map { max(0, $0 - 1) } }

  /// Not just the last moment before the end: two estimates of one length differ by up to 0.25 %.
  private func isBehindEnd(_ time: TimeInterval) -> Bool {
    episode?.duration.map { time > $0 + max(1, $0 * 0.005) } ?? false
  }

  private func wasHeard(_ place: TimeInterval) -> Bool {
    listening.heard.contains { $0.from - 1 <= place && place <= $0.to + 1 }
  }

  // MARK: - The saved state

  /// What has sounded up to now. Only while it sounds: a place asked for is not a place heard. But in a stall the engine may go
  /// back by itself to what surely sounded, and that is followed.
  private func record() {
    guard episode != nil, tracker != nil, !isAtEnd else { return }
    let now = engine.snapshot
    guard let place = tracker?.state.position, !now.isSeeking,
      now.status == .playing && now.time != place || now.status == .waiting && now.time < place
    else { return }
    if now.status == .playing, isEmptyClaim(disk(now)) {
      hasCrept = true
      return
    }
    if hasCrept {
      hasCrept = false
      if now.status == .playing {
        tracker?.crept(to: now.time)
        return
      }
    }
    tracker?.played(to: now.time, at: .now)
    guard kept != .nothing else { return }
    heardSinceKept += (0...5).contains(now.time - place) ? now.time - place : 0
    if heardSinceKept > 5 { kept = .nothing }
  }

  private func saveIfMoved() {
    record()
    guard let tracker, let saved else { return }
    let moved = abs(tracker.state.position - saved.position)
    // At higher speeds the next tick would come too late.
    if moved >= 0.5 || moved > 0 && moved + Double(rate) * Self.tickLength >= 0.75 { save() }
  }

  private func save() {
    guard let id = current, let state = tracker?.state, kept == .nothing, state != saved else { return }
    saved = state
    writer.save(state, for: id)
  }

  // MARK: - Bytes and seconds

  /// Seconds and bytes are taken as proportional, only to steer the fetcher, the watchdog and the bar.
  private struct Scale {
    var start: Int64
    var total: Int64
    var bytesPerSecond: Double?

    func byte(at time: TimeInterval) -> Int64 {
      min(start + Int64(min(time * (bytesPerSecond ?? 0), Double(total))), total - 1)
    }
  }

  private func scale(_ info: RemoteInfo?) -> Scale? {
    guard let info, info.total > 0 else { return nil }
    let tag = audioStart()
    let start = tag < info.total ? tag : 0
    return Scale(
      start: start, total: info.total, bytesPerSecond: duration.map { Double(info.total - start) / $0 })
  }

  private func byte(at time: TimeInterval) -> Int64 {
    scale(episode?.file.info)?.byte(at: time) ?? 0
  }

  private func tellPlayhead(_ place: TimeInterval, _ download: Download) {
    let bytesPerSecond = scale(episode?.file.info)?.bytesPerSecond.map { $0 * Double(rate) }
    download.setPlayhead(byte(at: place), bytesPerSecond: bytesPerSecond)
  }

  private func audioStart() -> Int64 {
    guard let episode else { return 0 }
    if let start = episode.audioStart { return start }
    guard let start = episode.file.tagLength(version: episode.version) else { return 0 }
    self.episode?.audioStart = start
    return start
  }

  private func disk(_ now: EngineSnapshot) -> (seconds: TimeInterval, reachesEnd: Bool) {
    let file = episode?.file.snapshot()
    guard let file, let scale = scale(file.info) else { return (now.loadedAhead, false) }
    let place = min(max(now.needFrom ?? scale.byte(at: now.time), scale.start), scale.total - 1)
    let bytes = file.ranges.contiguous(from: place)
    // With an unknown length, 320 kbit/s: no MP3 has more, so it never claims too much.
    let seconds = Double(bytes) / (scale.bytesPerSecond ?? 40_000)
    return (max(now.loadedAhead, seconds), place + bytes >= scale.total)
  }

  // MARK: - What is shown

  private func showDownloaded() {
    let file = episode?.file.snapshot()
    guard let file, let scale = scale(file.info) else { return }
    if let shownRanges, shownRanges == (file.ranges, scale.start, scale.total) { return }
    shownRanges = (file.ranges, scale.start, scale.total)
    downloaded = file.ranges.shares(from: scale.start, to: scale.total)
  }

  private func forgetSilence() {
    silentSince = nil
    missingSince = nil
    lastEngineStatus = .idle
  }

  private func showStatus() {
    let new = newStatus()
    if new != status { status = new }
  }

  /// AVPlayer that was sent into a hole and stands there says `playing` for a second about every 9 s, with an empty buffer (m). Its clock
  /// goes on by about 0.1 s each time, and nothing sounds.
  private func isEmptyClaim(_ disk: (seconds: TimeInterval, reachesEnd: Bool)) -> Bool {
    status == .waitingForNetwork && disk.seconds == 0 && !disk.reachesEnd
  }

  private func newStatus() -> Status {
    guard current != nil else { return .empty }
    guard wantsPlay else {
      forgetSilence()
      return .paused
    }
    guard episode != nil else { return .starting }
    let now = engine.snapshot
    let disk = disk(now)
    if now.status == .playing, !isEmptyClaim(disk) {
      silentSince = nil
      missingSince = nil
      return .playing
    }
    let time = elapsed()
    let silent = silentSince ?? time
    silentSince = silent
    guard disk.seconds < 4, !disk.reachesEnd else {
      missingSince = nil
      return status == .playing && time - silent < Self.hiddenSilence ? .playing : .starting
    }
    let missing = missingSince ?? time
    missingSince = missing
    if status == .waitingForNetwork || time - missing >= Self.hiddenSilence { return .waitingForNetwork }
    return status == .playing && time - silent < Self.hiddenSilence ? .playing : .starting
  }
}
