import Foundation

/// One whole body, from its first request to its last byte.
///
/// A normal request first. When it goes silent as on a silenced host, the rest comes in small pieces, each on a connection of its own, without
/// waiting for the verdict of the policy, unless the server knows no ranges. The bytes of two versions are never put together.
///
/// It keeps to the rules of the shared policy as the `Fetcher` does, but leaves the trials to that. Like there, a request leaves
/// `requests` in the step that cancels it, and an event of a request that is not there is dropped.
actor BodyDownload {
  static let stallLimit = Fetcher.stallLimit
  /// Without a byte for so long it is over, whatever is tried.
  static let patience: Duration = .seconds(20)
  /// Before the first byte, so many errors in a row are enough.
  static let mostErrors = 3
  /// Tries for a server without ranges, where each begins at 0.
  static let mostWholes = 3
  /// A body that is another one each time will not come together.
  static let mostChanges = 3
  /// The clock is looked at this often; a look this late means that the app was asleep.
  private static let heartbeat: Duration = .seconds(1)
  private static let sleepGap: Duration = .seconds(4)
  /// A request silent for this long when the network comes back is taken for dead.
  private static let silentAtReturn: Duration = .seconds(1)

  private enum Event: Sendable {
    /// Its connection is about to be opened: a small piece may have to wait for that.
    case opened(Int, sent: Date, epoch: Int)
    case answer(Int, TransportEvent)
    case ended(Int, (any Error)?)
    case network(BodyNetwork.State)
    case tick
  }

  private struct Request {
    var task: Task<Void, Never>
    /// `nil`: the whole body, whatever was asked for.
    var range: Range<Int64>?
    var isPiece: Bool
    var hadIfRange: Bool
    var host: String
    /// `errors` when it was made: those under way together fail as one.
    var errors: Int
    var isOpen = false
    var sent = Date.distantPast
    var epoch = 0
    var lastByte: Duration = .zero
    /// It has had its stall without a byte and stays beside the pieces: the server may only be slow to begin.
    var isPatient = false
    var isAccepted = false
    var next: Int64 = 0
    var received: Int64 = 0
    /// `received` is then no measure of what the connection brought, and says nothing to the policy.
    var isCompressed = false

    /// So much does not pass on a silenced connection.
    var hasPassed: Bool { !isCompressed && received >= HostPolicy.enoughToPass }
  }

  /// What came of a body that was given up.
  struct Part: Sendable {
    fileprivate var version: Version
    fileprivate var finalURL: URL?
    fileprivate var mimeType: String?
    fileprivate var data: Data
    fileprivate var have: ByteRanges
  }

  fileprivate struct Version {
    /// `nil`: the server has not said.
    var total: Int64?
    var validators: BodyValidator

    init(_ head: ResponseHead) {
      total = head.status == 206 ? head.info.total : head.length
      validators = head.validators
    }

    /// Only what both name can be compared; with nothing to compare they count as different.
    func isSame(as other: Version) -> Bool {
      func opaque(_ version: Version) -> String? {
        version.validators.etag.map { $0.hasPrefix("W/") ? String($0.dropFirst(2)) : $0 }
      }
      let checks = [
        total.flatMap { total in other.total.map { $0 == total } },
        opaque(self).flatMap { tag in opaque(other).map { $0 == tag } },
        validators.lastModified.flatMap { date in other.validators.lastModified.map { $0 == date } },
      ].compactMap { $0 }
      return !checks.isEmpty && checks.allSatisfy { $0 }
    }

    var ifRange: String? {
      if let etag = validators.etag, !etag.hasPrefix("W/") { return etag }
      return validators.lastModified
    }
  }

  private let url: URL
  private let kind: BodyKind
  /// What the caller has already.
  private let known: BodyValidator?
  private let transport: any Transport
  private let policy: HostPolicyStore
  private let network: BodyNetwork
  private let pieces: Turnstile
  private let clock: any Clock<Duration>
  private let elapsed: @Sendable () -> Duration
  private let stream: AsyncStream<Event>
  private let events: AsyncStream<Event>.Continuation

  private var requests: [Int: Request] = [:]
  private var made = 0

  private var version: Version?
  private var finalURL: URL?
  private var mimeType: String?
  /// With holes where pieces are missing.
  private var data = Data()
  private var have = ByteRanges()

  /// Whether the server knows ranges; `nil` until it has shown that.
  private var hasRanges: Bool?
  /// It answers `If-Range` with the whole body although nothing has changed.
  private var refusesIfRange = false
  /// A long connection went silent here.
  private var isSilenced = false

  /// A byte came in this load; `data` may also hold what an earlier one left.
  private var hasBegun = false
  private var errors = 0
  private var wholes = 0
  private var changes = 0
  private var lastError: (any Error)?
  private var pauseUntil: Duration?
  /// Time spent in the queue for pieces does not count for either.
  private var started: Duration
  private var lastByte: Duration
  private var lastTick: Duration
  private var seen: BodyNetwork.State

  init(
    _ url: URL, _ kind: BodyKind, _ known: BodyValidator?, part: Part? = nil, transport: any Transport, policy: HostPolicyStore,
    network: BodyNetwork, pieces: Turnstile, clock: any Clock<Duration>
  ) {
    self.url = url
    self.kind = kind
    self.known = known
    self.transport = transport
    self.policy = policy
    self.network = network
    self.pieces = pieces
    self.clock = clock
    elapsed = clock.stopwatch()
    (started, lastByte, lastTick) = (elapsed(), elapsed(), elapsed())
    seen = network.state
    (stream, events) = AsyncStream.makeStream()
    if let part {
      (version, finalURL, mimeType, data, have) = (part.version, part.finalURL, part.mimeType, part.data, part.have)
      hasRanges = true
    }
  }

  /// To go on from there with the next load. `nil` when that would begin at 0 all the same.
  func part(after error: any Error) -> Part? {
    switch error {
    case BodyError.timedOut, BodyError.offline, BodyError.failed, is CancellationError: break
    default: return nil
    }
    guard hasRanges == true, let version, version.total != nil, !data.isEmpty else { return nil }
    return Part(version: version, finalURL: finalURL, mimeType: mimeType, data: data, have: have)
  }

  /// Throws only `BodyError` and `CancellationError`. To be called once.
  func run() async throws -> Body {
    let helpers = [
      Task { [network, events] in for await state in network.states() { events.yield(.network(state)) } },
      Task { [clock, events] in
        while !Task.isCancelled {
          events.yield(.tick)
          try? await clock.sleep(for: Self.heartbeat)
        }
      },
    ]
    defer {
      for helper in helpers { helper.cancel() }
      for id in Array(requests.keys) { drop(id) }
    }
    try plan()
    for await event in stream {
      try noticeSleep()
      if let body = try handle(event) { return body }
    }
    throw CancellationError()
  }

  private func handle(_ event: Event) throws -> Body? {
    switch event {
    case .opened(let id, let sent, let epoch):
      requests[id]?.isOpen = true
      requests[id]?.sent = sent
      requests[id]?.epoch = epoch
      requests[id]?.lastByte = elapsed()
    case .answer(let id, .head(let head)): return try accept(head, id)
    case .answer(let id, .data(let data)): return try write(data, id)
    case .ended(let id, let error): return try ended(id, error)
    case .network(let state): try networkReported(state)
    case .tick: try tick()
    }
    return nil
  }

  // MARK: - Decisions

  /// The host the policy is asked about.
  private var host: String { (finalURL ?? url).policyHost ?? "" }

  private func plan() throws {
    if let pauseUntil {
      guard elapsed() >= pauseUntil else { return }
      self.pauseUntil = nil
    }
    guard !requests.values.contains(where: { !$0.isPiece && !$0.isPatient }) else { return }
    let total = version?.total
    let start = have.contiguous(from: 0)

    guard hasRanges != false, isSilenced || policy.currentMode(for: host) == .smallPieces else {
      guard requests.isEmpty else { return }
      if hasRanges == true, let total, start > 0 { return send(start..<total, isPiece: false) }
      wholes += 1
      guard wholes <= Self.mostWholes else { throw reason() }
      return send(nil, isPiece: false)
    }

    // Without the total a second piece might lie past the end, and without ranges each answer would be the whole body.
    let limit = hasRanges == true && total != nil ? HostPolicy.piecesAtOnce : 1
    var taken = have
    for request in requests.values { if request.isPiece, let range = request.range { taken.insert(range) } }
    var count = requests.values.count { $0.isPiece }
    while count < limit, let hole = taken.gaps(in: 0..<(total ?? start + HostPolicy.pieceSize)).first {
      let piece = hole.lowerBound..<min(hole.upperBound, hole.lowerBound + HostPolicy.pieceSize)
      send(piece, isPiece: true)
      taken.insert(piece)
      count += 1
    }
  }

  private func send(_ range: Range<Int64>?, isPiece: Bool) {
    made += 1
    let id = made
    let host = host
    let condition = version == nil ? known : nil
    let ifRange = range == nil || refusesIfRange ? nil : version?.ifRange
    let request = RangeRequest(
      url: finalURL ?? url, range: range, ifRange: ifRange, isWholeBody: true, ifNoneMatch: condition?.etag,
      ifModifiedSince: condition?.lastModified)
    let task = Task { [request, transport, policy, network, pieces, events, rank = kind.rank] in
      var request = request
      do {
        if isPiece { try await pieces.enter(rank: rank) }
        defer { if isPiece { pieces.leave(rank: rank) } }
        guard !Task.isCancelled else { return }
        events.yield(.opened(id, sent: policy.date, epoch: network.state.epoch))
        // Pieces are many, also while the policy does not suspect the host.
        request.isHostSuspected = policy.isSuspected(host) || isPiece
        for try await event in transport.send(request) { events.yield(.answer(id, event)) }
        events.yield(.ended(id, nil))
      } catch {
        events.yield(.ended(id, error))
      }
    }
    requests[id] = Request(
      task: task, range: range, isPiece: isPiece, hadIfRange: ifRange != nil, host: host, errors: errors)
  }

  private func drop(_ id: Int) { requests.removeValue(forKey: id)?.task.cancel() }

  private func dropAll(but kept: Int? = nil) {
    for id in Array(requests.keys) where id != kept { drop(id) }
  }

  // MARK: - Answers

  private func accept(_ head: ResponseHead, _ id: Int) throws -> Body? {
    guard var request = requests[id] else { return nil }
    request.lastByte = elapsed()
    if let final = head.finalURL.policyHost, final != request.host {
      if request.host == url.policyHost { policy.redirected(from: request.host, to: final) }
      request.host = final
    }
    let new = Version(head)

    switch head.status {
    case 200:
      if request.range != nil {
        if !request.hadIfRange {
          hasRanges = false
        } else if version?.isSame(as: new) == true {
          refusesIfRange = true
          drop(id)
          try plan()
          return nil
        }
      }
      try begin(new)
      dropAll(but: id)
      // From 0, also when it is the version we have.
      (data, have) = (Data(), ByteRanges())
      if hasRanges == nil, head.info.acceptsRanges { hasRanges = true }
      // From here on it is a long connection.
      (request.range, request.isPiece) = (nil, false)
    case 206:
      if try begin(new) { dropAll(but: id) }
      for (other, request) in requests where other != id && request.isPatient { drop(other) }
      hasRanges = true
      request.next = head.rangeStart
    case 304 where version == nil && known != nil:
      record(request, .succeeded)
      let validators = head.validators == BodyValidator() ? known : head.validators
      return Body(data: Data(), finalURL: head.finalURL, mimeType: head.info.mimeType, validator: validators, isNotModified: true)
    case 416 where request.range != nil:
      // Shorter than it was; or empty, and then only the whole of it can be asked for.
      if version == nil { hasRanges = false }
      try startAnew()
      return nil
    case 429 where version != nil, 500...599 where version != nil:
      drop(id)
      record(request, .failed)
      try fail(request, URLError(.badServerResponse), retryAfter: head.retryAfter)
      return nil
    default:
      throw BodyError.status(head.status)
    }

    request.isPatient = false
    request.isAccepted = true
    request.isCompressed = head.isCompressed
    requests[id] = request
    finalURL = head.finalURL
    mimeType = head.info.mimeType ?? mimeType
    if !request.isPiece, hasRanges == true, policy.currentMode(for: request.host) == .smallPieces {
      // It led to a host that is known to be silenced.
      drop(id)
      try plan()
      return nil
    }
    return finished()
  }

  /// `true`: what was there belonged to another version and is gone.
  @discardableResult
  private func begin(_ new: Version) throws -> Bool {
    if let total = new.total, total > kind.sizeLimit { throw BodyError.tooLarge }
    guard let old = version, old.isSame(as: new) else {
      let isChange = version != nil
      if isChange { try countChange() }
      version = new
      (data, have) = (Data(), ByteRanges())
      return isChange
    }
    version?.total = old.total ?? new.total
    return false
  }

  private func startAnew() throws {
    try countChange()
    dropAll()
    version = nil
    (data, have) = (Data(), ByteRanges())
    try plan()
  }

  private func countChange() throws {
    changes += 1
    guard changes <= Self.mostChanges else { throw BodyError.failed }
  }

  private func write(_ bytes: Data, _ id: Int) throws -> Body? {
    guard var request = requests[id], request.isAccepted, !bytes.isEmpty else { return nil }
    let range = request.next..<request.next + Int64(bytes.count)
    guard range.upperBound <= kind.sizeLimit else { throw BodyError.tooLarge }
    if data.count < Int(range.lowerBound) { data.append(Data(count: Int(range.lowerBound) - data.count)) }
    data.replaceSubrange(Int(range.lowerBound)..<min(Int(range.upperBound), data.count), with: bytes)
    have.insert(range)

    let hadPassed = request.hasPassed
    request.next = range.upperBound
    request.received += Int64(bytes.count)
    request.lastByte = elapsed()
    requests[id] = request
    // Plain `http` proves nothing for `https`.
    if !hadPassed, request.hasPassed, finalURL?.scheme != "http" { policy.hasPassed(request.host) }
    lastByte = elapsed()
    hasBegun = true
    errors = 0
    let body = finished()
    if body != nil { record(request, .succeeded) }
    return body
  }

  private func finished() -> Body? {
    guard let version, let total = version.total, have.byteCount == total else { return nil }
    return Body(
      data: data, finalURL: finalURL ?? url, mimeType: mimeType,
      validator: version.validators == BodyValidator() ? nil : version.validators)
  }

  private func ended(_ id: Int, _ error: (any Error)?) throws -> Body? {
    guard let request = requests.removeValue(forKey: id) else { return nil }
    if error == nil, request.isAccepted {
      record(request, .succeeded)
      if request.range == nil { version?.total = Int64(data.count) }
      if let body = finished() { return body }
      try plan()
      return nil
    }
    record(request, .failed)
    if error is TransportError {
      // Its ranges cannot be used: compressed, or without a total.
      guard request.range != nil, hasRanges != false else { throw BodyError.failed }
      hasRanges = false
      try startAnew()
      return nil
    }
    if request.isPatient { return nil }
    // Some networks cut with an error, but only there.
    if !request.isPiece, request.isCompressed || HostPolicy.cut.contains(request.received) { isSilenced = true }
    try fail(request, error ?? URLError(.networkConnectionLost))
    return nil
  }

  private func fail(_ request: Request, _ error: any Error, retryAfter: TimeInterval? = nil) throws {
    lastError = error
    if request.errors == errors {
      errors += 1
      guard hasBegun || errors < Self.mostErrors && network.state.isSatisfied else { throw reason() }
      pause(Fetcher.pauses[min(errors, Fetcher.pauses.count) - 1])
    }
    if let retryAfter { pause(.seconds(min(retryAfter, Fetcher.longestRetryAfter))) }
    try plan()
  }

  private func pause(_ length: Duration) { pauseUntil = max(pauseUntil ?? .zero, elapsed() + length) }

  /// Why it is given up.
  private func reason() -> BodyError {
    let code = errors > 0 ? (lastError as? URLError)?.code : .timedOut
    let withoutNetwork: [URLError.Code] = [.notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff]
    if !network.state.isSatisfied || code.map(withoutNetwork.contains) == true { return .offline }
    return code == .timedOut ? .timedOut : .failed
  }

  private func record(_ request: Request, _ outcome: HostPolicy.Outcome) {
    let state = network.state
    guard request.isOpen, !request.isCompressed, state.isSatisfied, request.epoch == state.epoch else { return }
    policy.recordBody(
      host: request.host, mode: request.isPiece ? .smallPieces : .normal, outcome: outcome, received: request.received,
      sent: request.sent)
  }

  // MARK: - Time and network

  private func tick() throws {
    let now = elapsed()
    if !requests.isEmpty, !requests.values.contains(where: \.isOpen) {
      started += now - lastTick
      lastByte += now - lastTick
    }
    lastTick = now
    guard now - started < kind.timeLimit, now - lastByte < Self.patience else { throw reason() }
    for (id, request) in requests where request.isOpen && !request.isPatient && now - request.lastByte >= Self.stallLimit {
      if request.received == 0, !request.isPiece, request.range == nil, hasRanges != false {
        requests[id]?.isPatient = true
      } else {
        drop(id)
      }
      record(request, .stalled)
      if !request.isPiece, !request.hasPassed { isSilenced = true }
      if !hasBegun, !network.state.isSatisfied { throw BodyError.offline }
    }
    try plan()
  }

  /// After the app slept its connections are dead and its clocks are wrong: ask again, and blame nobody.
  private func noticeSleep() throws {
    let now = elapsed()
    let slept = now - lastTick
    guard slept >= Self.sleepGap else { return }
    lastTick = now
    started += slept
    dropAll()
    try goOn()
  }

  private func networkReported(_ new: BodyNetwork.State) throws {
    let isChange = new.changes != seen.changes
    let isReturn = new.returns != seen.returns
    seen = new
    guard isChange || isReturn else { return }
    // Connections do not move to another network. On the same one they may have survived.
    for (id, request) in requests
    where isChange || request.received == 0 || elapsed() - request.lastByte >= Self.silentAtReturn { drop(id) }
    if isChange { isSilenced = false }
    try goOn()
  }

  private func goOn() throws {
    (errors, wholes, pauseUntil, lastByte) = (0, 0, nil, elapsed())
    try plan()
  }
}
