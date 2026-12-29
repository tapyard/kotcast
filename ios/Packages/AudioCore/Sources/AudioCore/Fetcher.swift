import Foundation

/// Where the bytes of an episode come from.
///
/// One instance serves its episode for as long as that is open or loaded; another one that comes later with the same `id` is not
/// asked. So look the address up at every call, or a feed that moved is asked at its old place until the app starts again.
public protocol AudioSource: Sendable {
  var id: EpisodeID { get }
  /// `refresh`: the last URL was refused, ask for a new one.
  func url(refresh: Bool) async throws -> URL
}

/// The plain case: the feed names the file, and there is no other URL to ask for.
public struct FeedAudioSource: AudioSource {
  public let id: EpisodeID
  private let url: URL

  public init(id: EpisodeID, url: URL) {
    self.id = id
    self.url = url
  }

  public func url(refresh: Bool) async throws -> URL { url }
}

/// Fills an `EpisodeFile` from the network until it is complete: first what the player waits for, then from the playhead on,
/// then the rest. Network errors stay inside: it tries again for as long as it runs. `stop()` or dropping the last reference
/// ends everything. It has one normal request or four small pieces in flight. While the listener is short of sound there are up to
/// two more if all are silent, or a rival if the one that matters is slow. One patient request (`patience`) may be beside them. Two
/// fetchers on one host do not know of each other and may have twice that.
///
/// Every decision is made without an `await`, in `plan()`. A request leaves `requests` in the same step that cancels it, and
/// an event of a request that is not there is dropped, so a cancelled request never writes.
public actor Fetcher {
  public enum State: Equatable, Sendable {
    /// Not started, or stopped.
    case idle
    /// Bytes are coming, or were asked for not long ago.
    case running
    /// Bytes are wanted and none come. It begins when none has come for 6 s, or at once when no request is in flight and the
    /// system reports no network. A new attempt or the return of the network does not end it: only a byte of the episode
    /// does (or `complete`, `gone`, `noSpace`, `stop()`). A cut that is repaired sooner, or one silent request among
    /// several, never shows.
    case waitingForNetwork
    /// Everything is on disk. Left by itself if the disk loses bytes again.
    case complete
    /// The disk is full. Left by `start()`.
    case noSpace
    /// The server refuses the file, also under a fresh URL. Left by `start()` and by a change of network.
    case gone
  }

  static let stallLimit: Duration = .seconds(6)
  /// So long the oldest normal request without its first byte may stay, beside those that are tried meanwhile. A server under load
  /// takes over 7 s for the handshake alone (measured), and if all were dropped after 6 s, none could ever succeed. The verdict
  /// about a silenced host, after 12.5 s at the earliest, ends it sooner.
  static let patience: Duration = .seconds(15)
  /// The same until anybody has answered for the episode. Then only its address in the feed is known, often a redirect, and there is
  /// nothing else to ask: on a loaded line its handshakes got lost for 90 s because each was ended too soon (both phones, 2026-12-25).
  static let firstPatience: Duration = .seconds(30)
  static let pauses: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(15)]
  static let longestRetryAfter: TimeInterval = 60
  /// A demand this close behind the incoming bytes is waited for; farther, a new request is faster.
  static let nearDemand: Int64 = 262_144
  /// The clock is looked at this often; a look this late means the app was asleep.
  private static let heartbeat: Duration = .seconds(1)
  private static let sleepGap: Duration = .seconds(4)
  /// A request silent for this long when the network comes back is taken for dead.
  private static let silentAtReturn: Duration = .seconds(1)
  /// A request silent for this long when a demand cancels it says as much as a stall. Else frequent seeks would hide one.
  private static let silentAtDemand: Duration = .seconds(3)
  /// When all requests have been silent for this long, one more is sent beside them, and then a second one.
  private static let hedgeAfter: Duration = .milliseconds(2_500)
  private static let mostHedges = 2
  /// A dead final URL, or a redirect that takes its time, may cost the listener no more than this when the other way is alive.
  private static let otherWayAfter: Duration = .seconds(1)
  /// While sound is short, progress is measured over this long; less than `slowShare` of what playback uses up is slow.
  private static let slowWindow: Duration = .seconds(4)
  private static let slowShare = 0.5
  /// Judged by this while an episode opens and its length is unknown: 64 kbit/s, less than most have. Only for what is slow.
  private static let assumedBytesPerSecond = 8_000.0
  /// A rival has proven faster with so many bytes, if the slow one got less than two thirds of that meanwhile.
  private static let rivalProof: Int64 = 4_096
  /// One that has not done so by then, counted from its first byte, was no faster. The next one comes after a pause that doubles
  /// until there was enough sound again, or progress at full speed, or a rival has helped.
  private static let rivalLimit: Duration = .seconds(5)
  private static let rivalPauses: ClosedRange<Duration> = .seconds(15) ... .seconds(240)
  private static let resolveLimit: Duration = .seconds(15)
  /// A trial may cost a whole stall, so there must be sound for much longer.
  private static let aheadForTrial: Int64 = 1 << 20
  /// A verdict without proof gets its trial with this much sound: longer than the stall it may cost.
  private static let secondsForWeakTrial = 10.0

  private struct Request {
    var task: Task<Void, Never>
    var range: Range<Int64>
    /// Where the next byte to arrive belongs.
    var next: Int64
    var mode: HostPolicy.Mode
    var host: String
    var way: DownloadRoute.Way
    /// Asks what the file is now, without `If-Range`.
    var isRecheck: Bool
    /// Sent beside a silent one. The regular attempts keep their times and do not wait for it: the verdict about a silenced host
    /// hangs on them.
    var isHedge: Bool
    /// It has had its stall and waits on for its first byte (`patience`). One at a time, two before the first answer, and no
    /// other request waits for it.
    var isPatient = false
    /// The first answer of all for the episode, after a long wait. It goes on, whatever was thought of the host meanwhile.
    var isFirstAnswer = false
    /// Set for a rival, sent beside a slow request for the same bytes: when it was sent, then when its first byte came. Both write
    /// until it has proven faster or its time is over (`win`, `tick`).
    var rivalSince: Duration?
    var isRival: Bool { rivalSince != nil }
    var hadIfRange: Bool
    var sent: Date
    var lastByte: Duration
    var sentAt: Duration
    /// `failures` and `networkEpoch` when it was sent.
    var failures: Int
    var epoch: Int
    /// Set by an accepted head.
    var version: Int?
    /// A 200: the whole file from 0, whatever was asked for.
    var isWhole = false
    /// A 200 only because the file changed, from a server that knows ranges.
    var mayBeLeft = false
    var received: Int64 = 0
    var hasPassed = false
  }

  private let file: EpisodeFile
  private let source: any AudioSource
  private let transport: any Transport
  private let policy: HostPolicyStore
  private let network: any NetworkStatus
  private let clock: any Clock<Duration>
  private let isAudio: Bool
  private let elapsed: @Sendable () -> Duration
  private let log = Log("fetcher")

  private nonisolated let status = Broadcast<State>(.idle)
  private var isStarted = false
  private var observers: [Task<Void, Never>] = []
  private var ticker: Task<Void, Never>?
  private var lastTick: Duration = .zero

  private var playhead: Int64 = 0
  private var demands: Demands?
  /// The newest open read, kept while there is none.
  private var lastDemand: Int64?

  private var requests: [Int: Request] = [:]
  /// Cancelled, but the stream has not ended yet: each still takes the place of a request, for a moment.
  private var closing: Set<Int> = []
  private var requestsMade = 0

  private var sourceURL: URL?
  private var resolving: Task<Void, Never>?
  private var resolvings = 0
  private var resolvingSince: Duration = .zero
  /// Only `askOtherWay` wants the URL. If there is none, that is no failed attempt.
  private var isResolvingAhead = false
  /// The source was asked for a new URL, and no byte has come since.
  private var isRefreshed = false
  /// Kept over `stop()` and `start()`, and its final URL with the file.
  private var route: DownloadRoute
  /// The running regular request has had its one from the other way.
  private var hasAskedOtherWay = false
  /// An answer contradicted what is known about the file: ask what it is now, one byte and no `If-Range`.
  private var needsRecheck = false
  /// A running 200 was left for a demand, and no 206 has come since. A server with a new validator in every answer would
  /// otherwise be left, and the file wiped, for ever.
  private var hasLeftWhole = false
  /// Accepted heads since the last byte. Normally the byte comes with the head.
  private var headsWithoutByte = 0

  /// Failed attempts in a row without a byte between them.
  private var failures = 0
  private var pauseUntil: Duration?
  /// The server or the disk asked for this pause, so bytes of other requests do not end it.
  private var isPauseFirm = false
  /// A second request was refused: the next one not before this.
  private var noHedgeUntil: Duration = .zero
  /// Where the first missing byte was at the start of the running `slowWindow`.
  private var progress: (since: Duration, hole: Int64)?
  /// The next rival comes no sooner than `rivalPause` after the last one.
  private var lastRival: Duration = .zero
  private var rivalPause: Duration = .zero
  /// What playback uses up; `nil` while that is unknown.
  private var bytesPerSecond: Double?
  /// Last byte of the episode, or the start of the wait for one.
  private var lastByte: Duration = .zero

  private var path = NetworkPath(isSatisfied: true)
  private var lastSatisfiedPath: NetworkPath?
  /// Grows when the network goes, returns or changes: a request that lived through that says nothing about its host.
  private var networkEpoch = 0

  private var counted = (version: 0, bytes: Int64(0))
  /// How often the disk lost bytes since `start()`.
  private var losses = 0

  /// `isAudio: false`: text is no reason to refuse an answer; who asks checks the bytes.
  public init(
    file: EpisodeFile, source: any AudioSource, transport: any Transport, policy: HostPolicyStore,
    network: any NetworkStatus, clock: any Clock<Duration>, finalURL: URL? = nil, isAudio: Bool = true
  ) {
    self.isAudio = isAudio
    self.file = file
    self.source = source
    self.transport = transport
    self.policy = policy
    self.network = network
    self.clock = clock
    // Without bytes there is nothing that another mirror could contradict, and an old address may be wrong by now; `finalURL` is a fresh
    // one from `AddressScout`.
    route = DownloadRoute(finalURL: file.ranges.ranges.isEmpty ? finalURL : file.finalURL ?? finalURL)
    elapsed = Self.stopwatch(clock)
  }

  deinit {
    ticker?.cancel()
    resolving?.cancel()
    for observer in observers { observer.cancel() }
    for request in requests.values { request.task.cancel() }
  }

  private static func stopwatch(_ clock: some Clock<Duration>) -> @Sendable () -> Duration {
    let start = clock.now
    return { start.duration(to: clock.now) }
  }

  // MARK: - Interface

  /// Does nothing while it runs, except that it leaves `gone` and `noSpace`.
  public func start() {
    if isStarted {
      guard state == .gone || state == .noSpace else { return }
    } else {
      isStarted = true
      observe()
    }
    losses = 0
    count(file.snapshot())
    restart()
  }

  public func stop() {
    guard isStarted else { return }
    isStarted = false
    for observer in observers { observer.cancel() }
    observers = []
    halt(.idle)
  }

  /// Where the sound is, and how much it uses up. Must be called regularly while it plays, and at every seek: a trial of the normal
  /// mode, which may bring nothing for 6 s, is started only if there is enough on disk from here on.
  public func setPlayhead(_ offset: Int64, bytesPerSecond: Double? = nil) {
    playhead = offset
    self.bytesPerSecond = bytesPerSecond ?? self.bytesPerSecond
    plan()
  }

  /// A report older than the one it has is ignored, and so is one for another episode. A jump into a hole is asked for at
  /// once, whatever pause was running; a read that only moves on leaves the pauses the server or the disk asked for.
  public func setDemands(_ demands: Demands) {
    guard demands.id == source.id else { return }
    if let last = self.demands, (demands.load, demands.seq) < (last.load, last.seq) { return }
    let before = unmetDemand(file.snapshot())
    self.demands = demands
    if let now = unmetDemand(file.snapshot()), now != before {
      // A read moves on to the end of what has arrived; anything else is a jump.
      let isJump = lastDemand.map { now != $0 + file.ranges.contiguous(from: $0) } ?? true
      if isJump { failures = 0 }
      if isJump || !isPauseFirm { endPause() }
    }
    lastDemand = demands.offsets.first ?? lastDemand
    noticeSleep()
    plan()
  }

  /// The sound is about to run out: ends the pause between two attempts and makes one now. Not a pause that the server or the
  /// disk asked for, and nothing happens while a request is under way or without a network. The next pause is as long as it would
  /// have been. May be called at any rate.
  public func hurry() {
    guard isActive, path.isSatisfied, pauseUntil != nil, !isPauseFirm, inFlight == closing.count,
      resolving == nil || isResolvingAhead
    else { return }
    endPause()
    plan()
  }

  /// The listener needs bytes soon. If every request under way has been silent for `hedgeAfter`, the first missing bytes are asked for
  /// once more beside them, on a connection of its own: in a lift the old ones are dead, and nobody can tell that from a slow line.
  /// Before that the other way gets its question (`askOtherWay`). The first byte wins (`win`). Nothing is sent beside a patient
  /// request alone: the pauses hold for it too. If bytes come but too slowly, a trial makes room for small pieces, and any other
  /// request gets a rival. May be called at any rate.
  public func hedge() {
    let snapshot = file.snapshot()
    let mode = policy.currentMode(for: policyHost ?? "")
    let limit = (mode == .normal ? 1 : HostPolicy.piecesAtOnce) + Self.mostHedges
    guard isActive, path.isSatisfied, !isPauseFirm, !needsRecheck, requests.values.contains(where: { !$0.isHedge }),
      snapshot.info?.acceptsRanges != false,
      var range = FetchPlanner.next(
        total: snapshot.info?.total, have: snapshot.ranges, demands: demands?.offsets ?? [], playhead: playhead)
    else { return }
    let isSlow = isSlow(at: range.lowerBound)
    if isSlow, mode == .smallPieces,
      let (id, trial) = requests.first(where: { $0.value.mode == .normal && !$0.value.isWhole }),
      elapsed() - trial.lastByte < Self.hedgeAfter
    {
      // The sound runs out while a trial crawls: back to the pieces. A silent one is left to the stall rule, which closes the host.
      drop(id)
      record(trial, .failed, received: 0)  // nobody cut it, wherever it stood
      return plan()
    }
    guard elapsed() >= noHedgeUntil, inFlight < limit, requests.values.allSatisfy({ ($0.mode == mode || $0.isPatient) && !$0.isWhole })
    else { return }
    if mode == .normal, askOtherWay(range, validator: snapshot.info?.validator) { return }
    guard let url = url(route.next) else { return }
    let isSilent = requests.values.allSatisfy { elapsed() - $0.lastByte >= Self.hedgeAfter }
    if !isSilent {
      guard isSlow, let slow = slowRequest(at: range.lowerBound) else { return }
      range = range.clamped(to: slow.range)
      lastRival = elapsed()
      rivalPause = min(max(rivalPause * 2, Self.rivalPauses.lowerBound), Self.rivalPauses.upperBound)
    } else if mode == .smallPieces {
      range = range.clamped(to: range.lowerBound..<range.lowerBound + HostPolicy.pieceSize)
    }
    send(range, to: url, route.next, mode: mode, isHedge: true, isRival: !isSilent, validator: snapshot.info?.validator)
  }

  /// The source beside a silent final URL, or the final URL beside a silent source: once for each regular request, and not while
  /// both are asked anyway.
  private func askOtherWay(_ range: Range<Int64>, validator: String?) -> Bool {
    guard !hasAskedOtherWay, route.finalURL != nil, route.finalURL != sourceURL,
      let way = requests.values.first(where: { !$0.isHedge })?.way, requests.values.allSatisfy({ $0.way == way })
    else { return false }
    let other: DownloadRoute.Way = way == .final ? .source : .final
    guard let url = url(other) else {
      // After a restart the source was not needed so far. A fresh URL may cost a trip to the feed, and waits for its turn.
      if !isRefreshed { resolve(ahead: true) }
      return false
    }
    guard requests.values.allSatisfy({ elapsed() - $0.lastByte >= Self.otherWayAfter }) else { return false }
    hasAskedOtherWay = true
    send(range, to: url, other, mode: .normal, isHedge: true, validator: validator)
    return true
  }

  private func url(_ way: DownloadRoute.Way) -> URL? { way == .final ? route.finalURL : sourceURL }

  /// Bytes come, but over the last `slowWindow` clearly less than playback uses up. Called while sound is short; after a pause in
  /// the calls or a jump back the measurement begins anew.
  private func isSlow(at hole: Int64) -> Bool {
    let now = elapsed()
    if let last = progress, now - last.since >= Self.slowWindow + .seconds(2) {
      progress = nil
      forgetRivals()
    }
    guard let progress, hole >= progress.hole else {
      progress = (now, hole)
      return false
    }
    let seconds = (now - progress.since) / .seconds(1)
    guard seconds >= Self.slowWindow / .seconds(1) else { return false }
    self.progress = (now, hole)
    let share = Double(hole - progress.hole) / ((bytesPerSecond ?? Self.assumedBytesPerSecond) * seconds)
    if share >= 1 { forgetRivals() }
    return share < Self.slowShare
  }

  /// The bad time is over: the next one does not wait for the long pause of this one.
  private func forgetRivals() { rivalPause = min(rivalPause, Self.rivalPauses.lowerBound) }

  /// The request that works on the first missing byte, if it has brought bytes and has no rival yet.
  private func slowRequest(at hole: Int64) -> Request? {
    let there = requests.values.filter { $0.range.contains(hole) }
    return elapsed() - lastRival >= rivalPause && there.count == 1 && there[0].received > 0 ? there[0] : nil
  }

  /// The current state first, then every change.
  public nonisolated func states() -> AsyncStream<State> { status.stream() }

  /// The host the policy is asked about: that of the final URL once known.
  public var policyHost: String? { (route.finalURL ?? sourceURL)?.policyHost }

  nonisolated var state: State { status.value ?? .idle }

  // MARK: - Life cycle

  private var isActive: Bool { isStarted && state != .gone && state != .noSpace }

  private func set(_ new: State) {
    guard new != state else { return }
    log.info("\(String(describing: new), privacy: .public), host \(self.policyHost ?? "-", privacy: .public)")
    status.send(new)
  }

  /// A fresh attempt: from `start()`, or out of `gone` on another network.
  private func restart() {
    isRefreshed = false
    failures = 0
    endPause()
    lastByte = elapsed()
    if !file.isComplete { set(.running) } else if state != .complete { set(.complete) }
    startTicker()
    plan()
  }

  private func halt(_ final: State) {
    cancelRequests()
    cancelResolving()
    ticker?.cancel()
    ticker = nil
    set(final)
  }

  private func observe() {
    observers = [
      Task { [weak self, network] in
        for await path in network.paths() { await self?.networkReported(path) }
      },
      Task { [weak self, file] in
        for await _ in file.changes() { await self?.fileChanged() }
        if !Task.isCancelled { await self?.stop() }  // the file was removed
      },
    ]
  }

  private func startTicker() {
    ticker?.cancel()
    lastTick = elapsed()
    ticker = Task { [weak self, clock] in
      while !Task.isCancelled, let pause = await self?.tick() {
        try? await clock.sleep(for: pause)
      }
    }
  }

  /// Ends what is overdue and says how long to sleep; `nil` when there is nothing to watch.
  private func tick() -> Duration? {
    guard !Task.isCancelled, isActive, state != .complete else { return nil }
    noticeSleep()
    let now = elapsed()
    lastTick = now
    for (id, request) in requests {
      guard let since = request.rivalSince, !request.isPatient, now - since >= Self.rivalLimit else { continue }
      // Without its first byte it may be as slow to begin as any other, and is not counted as a stall: the old one brings bytes.
      if request.received == 0, mayBePatient { requests[id]?.isPatient = true } else { drop(id) }
    }
    for (id, request) in requests where now - request.lastByte >= Self.stallLimit {
      if request.isPatient {
        if now - request.lastByte >= patience { drop(id) }
        continue
      }
      if request.mode == .normal, request.received == 0, !request.isRecheck, mayBePatient {
        requests[id]?.isPatient = true
        requests[id]?.isHedge = true
      } else {
        drop(id)
      }
      log.info("stall, host \(request.host, privacy: .public), \(request.received) bytes")
      record(request, .stalled)
      fail(request)
    }
    if resolving != nil, now - resolvingSince >= Self.resolveLimit {
      cancelResolving()
      gotNoURL()
    }
    plan()
    guard state != .complete else { return nil }
    var deadlines = requests.values.map {
      if $0.isPatient { return $0.lastByte + patience }
      return $0.rivalSince.map { $0 + Self.rivalLimit } ?? $0.lastByte + Self.stallLimit
    }
    if resolving != nil { deadlines.append(resolvingSince + Self.resolveLimit) }
    if let pauseUntil { deadlines.append(pauseUntil) }
    if state == .running { deadlines.append(lastByte + Self.stallLimit) }
    let nearest = deadlines.min().map { $0 - elapsed() } ?? Self.heartbeat
    return min(max(nearest, .milliseconds(1)), Self.heartbeat)
  }

  /// After the app slept its connections are dead and its clocks are wrong: ask again, and blame nobody.
  private func noticeSleep() {
    guard isActive, state != .complete, elapsed() - lastTick >= Self.sleepGap else { return }
    cancelRequests()
    cancelResolving()
    failures = 0
    endPause()
    lastByte = elapsed()
    startTicker()
    plan()
  }

  private func networkReported(_ new: NetworkPath) {
    guard isStarted, !Task.isCancelled else { return }
    noticeSleep()
    policy.observe(new)
    let returned = new.isSatisfied && !path.isSatisfied
    let changed = new.isSatisfied && lastSatisfiedPath.map { !new.isSameNetwork(as: $0) } ?? false
    if returned || changed || !new.isSatisfied {
      networkEpoch += 1
      route.networkChanged()
    }
    path = new
    if new.isSatisfied { lastSatisfiedPath = new.following(lastSatisfiedPath) }

    if changed, state == .gone { return restart() }
    guard isActive else { return }
    if returned || changed {
      rivalPause = .zero
      noHedgeUntil = .zero
      progress = nil
      // Connections do not move to another network; on the same one they may have survived, but not one that was still being
      // made: its packets were lost, and it would be waited for in vain.
      for (id, request) in requests
      where changed || request.received == 0 || elapsed() - request.lastByte >= Self.silentAtReturn { drop(id) }
      cancelResolving()
      failures = 0
      endPause()
    }
    plan()
  }

  private func fileChanged() {
    guard isActive, !Task.isCancelled else { return }
    let snapshot = file.snapshot()
    if hasLost(snapshot) || (state == .complete && !file.isComplete) { plan() } else { count(snapshot) }
  }

  private func count(_ snapshot: EpisodeFile.Snapshot) {
    counted = (snapshot.version, snapshot.ranges.byteCount)
  }

  private func hasLost(_ snapshot: EpisodeFile.Snapshot) -> Bool {
    snapshot.version == counted.version && snapshot.ranges.byteCount < counted.bytes
  }

  /// A failed sync took bytes back. Without a growing pause a sick disk would download the episode for ever.
  private func pauseAfterLoss() {
    losses += 1
    cancelRequests()
    pause(Self.pauses[min(losses, Self.pauses.count) - 1], firm: true)
  }

  // MARK: - Decisions

  private func unmetDemand(_ snapshot: EpisodeFile.Snapshot) -> Int64? {
    guard let total = snapshot.info?.total, let demands else { return nil }
    return FetchPlanner.unmet(total: total, have: snapshot.ranges, demands: demands.offsets)
  }

  /// Compares what is wanted with what is in flight, cancels and sends. May be called at any time.
  private func plan() {
    guard isActive else { return }
    let snapshot = file.snapshot()
    if hasLost(snapshot) { pauseAfterLoss() }
    count(snapshot)

    if file.isComplete, !needsRecheck {
      guard state != .complete else { return }
      return halt(.complete)
    }
    if state == .complete {
      lastByte = elapsed()
      set(.running)
      startTicker()
    }

    let demand = unmetDemand(snapshot)
    cancelUseless(snapshot, demand: demand)
    if let pauseUntil, pauseUntil <= elapsed() { endPause() }
    if pauseUntil == nil { send(snapshot, demand: demand) }

    if state == .running,
      elapsed() - lastByte >= Self.stallLimit || (!path.isSatisfied && inFlight == 0 && resolving == nil)
    {
      set(.waitingForNetwork)
    }
  }

  private var hasNoAnswerYet: Bool { file.info == nil }
  private var patience: Duration { hasNoAnswerYet ? Self.firstPatience : Self.patience }
  private var mayBePatient: Bool { requests.values.count(where: \.isPatient) < (hasNoAnswerYet ? 2 : 1) }
  private var inFlight: Int { requests.values.count { !$0.isPatient } + closing.count }

  private func cancelUseless(_ snapshot: EpisodeFile.Snapshot, demand: Int64?) {
    // A server without ranges starts from 0 again, so a new request is never faster.
    if requests.isEmpty || snapshot.info?.acceptsRanges == false { return }
    if requests.values.contains(where: { $0.isRecheck }) { return }
    if let (id, whole) = requests.first(where: { $0.value.isWhole }) {
      guard whole.mayBeLeft, !hasLeftWhole, let demand, demand - whole.next > Self.nearDemand else { return }
      hasLeftWhole = true
      return cancelForDemand(id)
    }

    let host = policyHost ?? ""
    let isSmall = policy.currentMode(for: host) == .smallPieces
    // Without an answer the verdict is a guess about a redirect, and the patient ones stay beside the small pieces.
    for (id, request) in requests where request.mode == .normal && !(request.isPatient && hasNoAnswerYet) {
      let isNear = demand.map { request.range.contains($0) && (0...Self.nearDemand).contains($0 - request.next) } ?? true
      // A trial may stay silent to its end, so a demand waits for it only while there is sound up to that demand.
      let isDoubted = isSmall && !request.isFirstAnswer
      if let demand, !isNear || (isDoubted && !hasSound(upTo: demand, snapshot)) {
        cancelForDemand(id)
      } else if isDoubted, !policy.isTrialDue(for: host) {
        drop(id)
      }
    }
    if !isSmall {
      for (id, request) in requests where request.mode == .smallPieces { drop(id) }
    } else if let demand, !requests.values.contains(where: { $0.range.contains(demand) }) {
      let useful = demand..<demand + Int64(HostPolicy.piecesAtOnce * 2) * HostPolicy.pieceSize
      for (id, request) in requests where !useful.contains(request.next) { drop(id) }
    }
  }

  private func cancelForDemand(_ id: Int) {
    if let request = requests[id], request.mode == .normal, request.received < HostPolicy.enoughToPass,
      elapsed() - request.lastByte >= Self.silentAtDemand
    {
      record(request, .stalled)
      if request.received == 0 { route.gaveNothing(request.way) }
    }
    drop(id)
  }

  /// The player reads up to half an hour ahead of the sound: at the edge of what is on disk its demand is not urgent.
  private func hasSound(upTo demand: Int64, _ snapshot: EpisodeFile.Snapshot) -> Bool {
    demand > playhead && snapshot.ranges.contiguous(from: playhead) >= demand - playhead
  }

  private func canAffordTrial(_ snapshot: EpisodeFile.Snapshot, demand: Int64?) -> Bool {
    let read = demand ?? demands?.offsets.first ?? playhead
    let place = max(hasSound(upTo: read, snapshot) ? playhead : read, 0)
    let ahead = snapshot.ranges.contiguous(from: place)
    let enough =
      policy.isWeak(policyHost ?? "")
      ? bytesPerSecond.map { min(Self.aheadForTrial, Int64($0 * Self.secondsForWeakTrial)) } : nil
    return ahead >= enough ?? Self.aheadForTrial || place + ahead >= snapshot.info?.total ?? .max
  }

  private func send(_ snapshot: EpisodeFile.Snapshot, demand: Int64?) {
    let way = route.next
    guard let url = url(way) else { return resolve() }
    if needsRecheck {
      if inFlight == 0 { send(0..<1, to: url, way, mode: .normal, recheck: true) }
      return
    }
    let info = snapshot.info
    let host = policyHost ?? ""
    let next = FetchPlanner.next(
      total: info?.total, have: snapshot.ranges, demands: demands?.offsets ?? [], playhead: playhead)
    guard let next else { return }

    let isSmall = policy.currentMode(for: host) == .smallPieces
    let isTrial =
      isSmall && info != nil && next.upperBound - next.lowerBound >= HostPolicy.enoughForNormal
      && policy.isTrialDue(for: host) && canAffordTrial(snapshot, demand: demand)
      && !requests.values.contains { $0.isWhole }
    if isTrial {
      for (id, request) in requests where request.mode == .smallPieces { drop(id) }
    }
    if !isSmall || isTrial {
      if inFlight == 0 || !isTrial && inFlight <= Self.mostHedges && requests.values.allSatisfy({ $0.isHedge }) {
        send(next, to: url, way, mode: .normal, validator: info?.validator)
      }
      return
    }

    // Without the size a second piece might lie past the end, and without ranges each answer would be the whole file.
    // A normal or whole answer runs alone.
    let limit = info?.acceptsRanges == true ? HostPolicy.piecesAtOnce : 1
    guard !requests.values.contains(where: { $0.mode == .normal && !$0.isPatient || $0.isWhole || $0.isRecheck }) else { return }
    while inFlight < limit {
      var have = snapshot.ranges
      for request in requests.values { have.insert(request.range) }
      // Once the demand itself is on its way, what follows it is next.
      let hole = FetchPlanner.next(
        total: info?.total, have: have, demands: demand.map { [$0] } ?? [], playhead: demand ?? playhead)
      guard let hole else { return }
      let piece = hole.lowerBound..<min(hole.upperBound, hole.lowerBound + HostPolicy.pieceSize)
      send(piece, to: url, way, mode: .smallPieces, validator: info?.validator)
    }
  }

  private func resolve(ahead: Bool = false) {
    guard resolving == nil else {
      isResolvingAhead = isResolvingAhead && ahead
      return
    }
    isResolvingAhead = ahead
    resolvings += 1
    resolvingSince = elapsed()
    resolving = Task { [weak self, source, isRefreshed, resolvings] in
      let url = try? await source.url(refresh: isRefreshed)
      await self?.resolved(url, resolvings)
    }
  }

  private func cancelResolving() {
    resolving?.cancel()
    resolving = nil
  }

  private func resolved(_ url: URL?, _ number: Int) {
    guard number == resolvings, resolving != nil else { return }
    resolving = nil
    sourceURL = url
    if url != nil { return plan() }
    gotNoURL()
  }

  private func gotNoURL() {
    if isResolvingAhead {
      hasAskedOtherWay = true
      return
    }
    route.gaveNothing(.source)
    fail(nil)
  }

  private func send(
    _ range: Range<Int64>, to url: URL, _ way: DownloadRoute.Way, mode: HostPolicy.Mode, recheck: Bool = false,
    isHedge: Bool = false, isRival: Bool = false, validator: String? = nil
  ) {
    requestsMade += 1
    if !isHedge { hasAskedOtherWay = false }
    let id = requestsMade
    let host = policyHost ?? ""
    // A rival goes out before its host can be suspected, and must not use up a connection of the usual kind.
    let events = transport.send(
      RangeRequest(url: url, range: range, ifRange: validator, isHostSuspected: policy.isSuspected(host) || isRival))
    let task = Task { [weak self] in
      do {
        // A cancelled task goes on to the next event, finds the end there, and so closes the request.
        for try await event in events { await self?.received(event, id) }
        await self?.ended(id, nil)
      } catch {
        await self?.ended(id, error)
      }
    }
    requests[id] = Request(
      task: task, range: range, next: range.lowerBound, mode: mode, host: host, way: way,
      isRecheck: recheck, isHedge: isHedge, rivalSince: isRival ? elapsed() : nil, hadIfRange: validator != nil,
      sent: policy.date, lastByte: elapsed(), sentAt: elapsed(), failures: failures, epoch: networkEpoch)
  }

  private func drop(_ id: Int) {
    guard let request = requests.removeValue(forKey: id) else { return }
    closing.insert(id)
    request.task.cancel()
  }

  private func cancelRequests() {
    for id in Array(requests.keys) { drop(id) }
  }

  // MARK: - Answers

  private func received(_ event: TransportEvent, _ id: Int) {
    noticeSleep()
    guard let request = requests[id] else { return }
    do {
      switch event {
      case .head(let head): try accept(head, id, request)
      case .data(let data): try write(data, id, request)
      }
    } catch {
      failedToStore(error, id, request)
    }
  }

  private func accept(_ head: ResponseHead, _ id: Int, _ asked: Request) throws {
    guard head.status == 200 || head.status == 206 else { return refused(head, id, asked) }
    let stored = file.info
    var info = head.info
    guard info.total > 0, !isAudio || Self.canBeAudio(info.mimeType) else { return reject(id, asked) }
    if let stored, stored.total == info.total {
      info.validator = info.validator ?? stored.validator
      info.mimeType = info.mimeType ?? stored.mimeType
    }
    let isSame = stored.map { $0.total == info.total && $0.validator == info.validator } ?? false

    headsWithoutByte += 1
    if headsWithoutByte > 2 * HostPolicy.piecesAtOnce {
      // Each head makes the plan drop its request, as when a source sends big and small ones to different hosts.
      headsWithoutByte = 0
      if gaveUpHedge(id, asked) { return }
      drop(id)
      return fail(asked)
    }

    if stored != nil, !isSame {
      if gaveUpHedge(id, asked) { return }
      // The question protects what is on disk. The one byte of an earlier question is nothing to lose, and a final URL that
      // never works alone would keep it that way.
      guard file.ranges.byteCount <= 1 || route.believesChange(from: asked.way) else {
        needsRecheck = true
        cancelRequests()
        return plan()
      }
      // A 206 for `If-Range` claims to continue the file, and this one does not. Only a plain answer is believed.
      guard head.status == 200 || asked.isRecheck else {
        needsRecheck = true
        return reject(id, asked)
      }
    }

    // The whole file from 0 is no help beside one that is only slow.
    if asked.isRival, head.status == 200, gaveUpHedge(id, asked) { return }

    var request = asked
    if head.status == 206 {
      info.acceptsRanges = true
      hasLeftWhole = false
      request.next = head.rangeStart
      request.range = asked.range.clamped(to: 0..<info.total)
    } else {
      if isSame { info.acceptsRanges = false }
      request.isWhole = true
      request.isHedge = false
      request.rivalSince = nil
      request.mayBeLeft = asked.hadIfRange && stored != nil && !isSame && info.acceptsRanges
      request.next = 0
      request.range = 0..<info.total
    }
    request.isFirstAnswer = asked.isPatient && stored == nil
    if asked.isRecheck { needsRecheck = false }
    if info != stored { try file.begin(info) }

    if let host = head.finalURL.policyHost, host != asked.host {
      // Not from an old final host: another node has nothing to do with it.
      if asked.host == sourceURL?.policyHost { policy.redirected(from: asked.host, to: host) }
      request.host = host
    }
    route.accepted(from: head.finalURL, source: sourceURL)
    file.finalURL = route.finalURL
    request.version = file.version
    requests[id] = request
    if request.isWhole || stored != nil && !isSame {
      for other in Array(requests.keys) where other != id { drop(other) }
    }
    plan()
  }

  private func write(_ data: Data, _ id: Int, _ request: Request) throws {
    guard let version = request.version, !data.isEmpty else { return }
    let now = elapsed()
    requests[id]?.lastByte = now
    lastByte = now
    try file.write(data, at: request.next, version: version)
    let snapshot = file.snapshot()
    guard snapshot.ranges.contiguous(from: request.next) >= Int64(data.count) else {
      // The write that completes a file syncs it, and that can fail without an error here.
      count(snapshot)
      pauseAfterLoss()
      return plan()
    }

    let received = request.received + Int64(data.count)
    requests[id]?.next += Int64(data.count)
    requests[id]?.received = received
    requests[id]?.isPatient = false
    if !request.isRival || !requests.values.contains(where: { !$0.isHedge }) {
      requests[id]?.isHedge = false
      requests[id]?.rivalSince = nil
    } else if request.received == 0 {
      requests[id]?.rivalSince = now
    }
    if requests.count > 1 { win(id, request) }
    if request.received < HostPolicy.enoughToPass, received >= HostPolicy.enoughToPass,
      (route.finalURL ?? sourceURL)?.scheme != "http"  // plain `http` proves nothing for the TLS greeting
    { policy.hasPassed(request.host) }
    // The verdict without proof ends at once, not with its trial: that may be left for a demand.
    let enough = policy.isWeak(request.host) ? HostPolicy.enoughToPass : HostPolicy.enoughForNormal
    if received >= enough, !request.hasPassed {
      requests[id]?.hasPassed = true
      record(request, .succeeded, received: received)
    }
    if state == .waitingForNetwork { set(.running) }
    if request.isRecheck { return }  // one byte that may be on disk already is no progress
    headsWithoutByte = 0
    failures = 0
    isRefreshed = false
    if pauseUntil != nil, !isPauseFirm {
      endPause()
      plan()
    }
  }

  /// A byte came. Others that asked for the same bytes are not needed. And where a newer connection brings bytes, those that are
  /// silent are dead: their pieces are asked for anew at once.
  private func win(_ winner: Int, _ won: Request) {
    for (id, request) in requests where id != winner {
      var isSilent = elapsed() - request.lastByte >= Self.hedgeAfter
      if won.isRival || request.isRival, request.range.overlaps(won.range) {
        // Counted from the byte the rival began at. On a line that both share neither gets clearly ahead.
        let start = won.range.lowerBound
        let (its, others) = ((requests[winner]?.next ?? start) - start, request.next - start)
        guard won.isRival, its >= min(Self.rivalProof, Int64(won.range.count)), its * 2 > others * 3 else { continue }
        requests[winner]?.rivalSince = nil
        requests[winner]?.isHedge = false
        forgetRivals()
        // Sooner than others: not one byte since the rival was sent, and that where a silencing network cuts.
        isSilent = isSilent || request.lastByte <= won.sentAt && HostPolicy.cut.contains(request.received)
      } else {
        guard request.range.overlaps(won.range) || id < winner && isSilent else { continue }
      }
      drop(id)
      // A normal request that never began may have been only slow. But one that began well and then went silent, while a new
      // connection brings bytes, is what a silencing network does to every connection. Without this no stall would ever count there,
      // because each new request wins before the old one has been silent for 6 s. When all small pieces were silent it was an
      // outage; that ends them only if none has ever passed.
      if isSilent, request.mode == .normal ? request.received > 0 : won.isHedge { record(request, .stalled) }
    }
  }

  private func ended(_ id: Int, _ error: (any Error)?) {
    noticeSleep()
    if closing.remove(id) != nil { return plan() }
    guard let request = requests.removeValue(forKey: id) else { return }
    if error as? EpisodeFileError == .noSpace { return halt(.noSpace) }  // the limit of the listener (`RoomTransport`)
    if error == nil, request.received > 0 {
      record(request, .succeeded)
      return plan()
    }
    let code = (error as? URLError)?.errorCode ?? 0
    log.info("failure \(code), host \(request.host, privacy: .public), \(request.received) bytes")
    record(request, .failed)
    if holdsHedges(after: request) { return plan() }
    fail(request)
  }

  /// A status other than 200 and 206.
  private func refused(_ head: ResponseHead, _ id: Int, _ request: Request) {
    log.info("status \(head.status), host \(request.host, privacy: .public)")
    if head.status == 416 {
      if gaveUpHedge(id, request) { return }
      needsRecheck = true
      reject(id, request)
    } else if request.way == .final, (400..<500).contains(head.status), head.status != 429 {
      route.gaveNothing(.final, refused: true)
      drop(id)
      plan()
    } else if [401, 403, 404, 410].contains(head.status) {
      if gaveUpHedge(id, request) { return }
      // The source refuses. A known final URL gets its turn before the fresh source URL, and so before `gone`.
      route.gaveNothing(.source)
      // The key to the server of the listener may run out again before a byte has come for it: that takes no episode away.
      let isKey = head.status == 401 && sourceURL?.isOfServer == true
      guard !isRefreshed || isKey else { return halt(.gone) }
      let isAgain = isRefreshed
      isRefreshed = true
      sourceURL = nil
      for (id, request) in requests where request.way == .source { drop(id) }
      if isAgain { fail(request) } else { plan() }
    } else {
      reject(id, request, retryAfter: head.retryAfter)
    }
  }

  /// The second request asked in vain while the regular one is still under way: that decides nothing for the regular one.
  private func gaveUpHedge(_ id: Int, _ request: Request, retryAfter: TimeInterval? = nil) -> Bool {
    guard holdsHedges(after: request, retryAfter) else { return false }
    drop(id)
    plan()
    return true
  }

  private func holdsHedges(after request: Request, _ retryAfter: TimeInterval? = nil) -> Bool {
    guard request.isHedge, requests.values.contains(where: { !$0.isHedge }) else { return false }
    noHedgeUntil = elapsed() + max(Self.hedgeAfter, .seconds(min(retryAfter ?? 0, Self.longestRetryAfter)))
    return true
  }

  private func reject(_ id: Int, _ request: Request, retryAfter: TimeInterval? = nil) {
    if !needsRecheck, gaveUpHedge(id, request, retryAfter: retryAfter) { return }
    drop(id)
    if needsRecheck { cancelRequests() }
    record(request, .failed)
    fail(request, retryAfter: retryAfter)
  }

  private func failedToStore(_ error: any Error, _ id: Int, _ request: Request) {
    switch error as? EpisodeFileError {
    case .removed: stop()
    case .noSpace: halt(.noSpace)
    case .staleVersion:
      drop(id)
      plan()
    case .io, nil:
      log.error("cannot write the episode")
      drop(id)
      fail(request)
    }
  }

  private func record(_ request: Request, _ outcome: HostPolicy.Outcome, received: Int64? = nil) {
    // One byte passes everywhere.
    guard path.isSatisfied, request.epoch == networkEpoch, !request.isRecheck || request.isWhole else { return }
    policy.record(
      host: request.host, mode: request.mode, outcome: outcome, received: received ?? request.received,
      sent: request.sent)
  }

  // MARK: - Pauses

  /// Requests that were in flight together fail together: they count as one attempt.
  private func fail(_ request: Request?, retryAfter: TimeInterval? = nil) {
    if let request, request.received == 0 { route.gaveNothing(request.way) }
    if (request?.failures ?? failures) >= failures {
      failures = min(failures + 1, Self.pauses.count)
      pause(Self.pauses[failures - 1], firm: false)
    }
    if let retryAfter { pause(.seconds(min(retryAfter, Self.longestRetryAfter)), firm: true) }
    startTicker()
    plan()
  }

  /// Never shortens a pause.
  private func pause(_ length: Duration, firm: Bool) {
    let end = elapsed() + length
    isPauseFirm = isPauseFirm || firm
    if let pauseUntil, pauseUntil >= end { return }
    pauseUntil = end
    startTicker()
  }

  private func endPause() {
    pauseUntil = nil
    isPauseFirm = false
  }

  /// A captive portal or an error page is not a new version of the episode.
  static func canBeAudio(_ mimeType: String?) -> Bool {
    guard let type = mimeType?.lowercased() else { return true }
    return !type.hasPrefix("text/") && !["/json", "+json", "/xml", "+xml"].contains { type.hasSuffix($0) }
  }
}
