import Foundation
import Synchronization
import Testing
@testable import AudioCore

// MARK: - Helpers

private func bytes(_ count: Int, seed: Int = 0) -> Data {
  Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8 &+ seed) })
}

private func eventually(
  _ what: Comment, within limit: Duration = .seconds(20), _ condition: () async -> Bool
) async throws {
  let deadline = ContinuousClock.now + limit
  while !(await condition()) {
    guard ContinuousClock.now < deadline else {
      Issue.record(what)
      throw CancellationError()
    }
    try await Task.sleep(for: .milliseconds(5))
  }
}

private final class Folder: Sendable {
  let url = FileManager.default.temporaryDirectory.appending(path: "FetcherTests-\(UUID().uuidString)")
  deinit { try? FileManager.default.removeItem(at: url) }

  func file(_ ops: FileOps = FileOps(), flushDelay: TimeInterval = 1) throws -> EpisodeFile {
    try EpisodeFile(directory: url, id: id, ops: ops, flushDelay: flushDelay)
  }

  func withMap(_ body: (String) -> Void) throws {
    body(try String(contentsOf: url.appending(path: "\(id.rawValue).map"), encoding: .utf8))
  }
}

private let id = EpisodeID(rawValue: "episode")

private func content(of file: EpisodeFile) throws -> Data {
  try file.read(at: 0, count: Int(file.info?.total ?? 0), version: file.version)
}

extension HostPolicyStore {
  /// Two stalls in a row.
  fileprivate nonisolated func suspect(_ host: String) {
    for _ in 0..<2 { record(host: host, mode: .normal, outcome: .stalled, received: 0, sent: date) }
  }

  /// The host is known to need small pieces.
  fileprivate nonisolated func useSmallPieces(_ host: String) {
    suspect(host)
    record(host: host, mode: .smallPieces, outcome: .succeeded, received: 8_192, sent: date)
  }
}

private struct Source: AudioSource {
  var id = AudioCoreTests.id
  var urls: @Sendable (_ refresh: Bool) async throws -> URL
  func url(refresh: Bool) async throws -> URL { try await urls(refresh) }
}

/// Everything a transport was asked for, with the number of requests in flight.
private final class WatchedTransport: Transport {
  private struct State {
    var requests: [RangeRequest] = []
    var running = 0
    var peak = 0
  }

  private let base: any Transport
  private let state = Mutex(State())
  init(_ base: any Transport = URLSessionTransport()) { self.base = base }

  var requests: [RangeRequest] { state.withLock { $0.requests } }
  var ranges: [Range<Int64>] { requests.compactMap(\.range) }
  var peak: Int { state.withLock { $0.peak } }

  func send(_ request: RangeRequest) -> AsyncThrowingStream<TransportEvent, any Error> {
    state.withLock {
      $0.requests.append(request)
      $0.running += 1
      $0.peak = max($0.peak, $0.running)
    }
    let mailbox = Mailbox()
    let (pulls, pull) = AsyncStream<Void>.makeStream()
    let pump = Task { [base] in
      var events = base.send(request).makeAsyncIterator()
      for await _ in pulls {
        do {
          guard let event = try await events.next() else { return mailbox.finish() }
          mailbox.push(event)
        } catch { return mailbox.finish(throwing: error) }
      }
    }
    mailbox.attach(
      Mailbox.Hooks(
        pull: { pull.yield() },
        end: {
          pump.cancel()
          self.state.withLock { $0.running -= 1 }
        }))
    return mailbox.stream()
  }
}

/// A transport whose answers a test writes by hand.
private final class ScriptedTransport: Transport {
  final class Call: Sendable {
    let request: RangeRequest
    let time: Duration
    fileprivate let mailbox = Mailbox()
    /// Body bytes a test has given so far, when it counts them.
    var given: Int {
      get { bytes.load(ordering: .relaxed) }
      set { bytes.store(newValue, ordering: .relaxed) }
    }
    private let bytes = Atomic(0)
    fileprivate let over = Atomic(false)

    fileprivate init(_ request: RangeRequest, _ time: Duration) {
      self.request = request
      self.time = time
    }

    var range: Range<Int64> { request.range ?? 0..<0 }
    var isRunning: Bool { !over.load(ordering: .relaxed) }

    func head(
      _ status: Int = 206, total: Int, validator: String? = "v1", type: String? = "audio/mpeg", ranges: Bool = true,
      finalURL: URL? = nil, retryAfter: TimeInterval? = nil
    ) {
      mailbox.push(
        .head(
          ResponseHead(
            status: status,
            info: RemoteInfo(total: Int64(total), validator: validator, mimeType: type, acceptsRanges: ranges),
            rangeStart: status == 206 ? range.lowerBound : 0, finalURL: finalURL ?? request.url, retryAfter: retryAfter)))
    }
    func data(_ data: Data) { mailbox.push(.data(data)) }
    func finish(_ error: (any Error)? = nil) { mailbox.finish(throwing: error) }
    func fail(_ code: URLError.Code = .networkConnectionLost) { finish(URLError(code)) }

    /// The whole answer, or its first `limit` bytes without an end.
    func answer(_ content: Data, limit: Int? = nil, validator: String? = "v1", finalURL: URL? = nil) {
      let range = range.clamped(to: 0..<Int64(content.count))
      head(total: content.count, validator: validator, finalURL: finalURL)
      let body = content[Int(range.lowerBound)..<Int(range.upperBound)]
      data(Data(body.prefix(limit ?? body.count)))
      if limit == nil { finish() }
    }
  }

  private struct State {
    var calls: [Call] = []
    var peak = 0
    var responder: (@Sendable (Call) -> Void)?
  }

  private let clock: ManualClock
  private let state = Mutex(State())
  init(_ clock: ManualClock) { self.clock = clock }

  var calls: [Call] { state.withLock { $0.calls } }
  var running: [Call] { calls.filter(\.isRunning) }
  var peak: Int { state.withLock { $0.peak } }

  /// Answers every request from now on.
  func respond(_ responder: (@Sendable (Call) -> Void)?) { state.withLock { $0.responder = responder } }

  func send(_ request: RangeRequest) -> AsyncThrowingStream<TransportEvent, any Error> {
    let call = Call(request, clock.time)
    call.mailbox.attach(Mailbox.Hooks(end: { call.over.store(true, ordering: .relaxed) }))
    let responder = state.withLock { state in
      state.calls.append(call)
      state.peak = max(state.peak, state.calls.count { $0.isRunning })
      return state.responder
    }
    responder?(call)
    return call.mailbox.stream()
  }
}

// MARK: - Against a real server, in real time

@Suite(.serialized, .timeLimit(.minutes(3))) struct FetcherTests {
  private let folder = Folder()
  private let transport = WatchedTransport()

  private func fetcher(
    _ file: EpisodeFile, _ server: LocalAudioServer, policy: HostPolicyStore = HostPolicyStore()
  ) -> Fetcher {
    Fetcher(
      file: file, source: FeedAudioSource(id: id, url: server.url), transport: transport, policy: policy,
      network: TestNetwork(), clock: ContinuousClock())
  }

  /// A host already known to need small pieces.
  private func smallPieces() -> HostPolicyStore {
    let policy = HostPolicyStore()
    policy.useSmallPieces("127.0.0.1")
    return policy
  }

  @Test func aFileCompletes() async throws {
    let original = bytes(1_000_000)
    let server = try await LocalAudioServer(data: original)
    let file = try folder.file()
    let fetcher = fetcher(file, server)
    await fetcher.start()
    try await eventually("complete") { fetcher.state == .complete }
    #expect(try content(of: file) == original)
    #expect(transport.peak == 1)
    #expect(transport.ranges == [0..<65_536, 65_536..<1_000_000])
  }

  @Test(arguments: [1, 5, 8_191, 8_192, 8_193, 16_384, 65_536, 65_537], [false, true])
  func filesOfAnySizeComplete(size: Int, small: Bool) async throws {
    let original = bytes(size)
    let server = try await LocalAudioServer(data: original)
    let file = try folder.file()
    let fetcher = fetcher(file, server, policy: small ? smallPieces() : HostPolicyStore())
    await fetcher.start()
    try await eventually("complete") { fetcher.state == .complete }
    #expect(try content(of: file) == original)
    let asked = transport.ranges.map { $0.clamped(to: 0..<Int64(size)) }
    #expect(asked.reduce(0) { $0 + $1.count } == size, "every byte once: \(asked)")
    if small { #expect(transport.ranges.allSatisfy { $0.count <= 8_192 }) }
  }

  @Test func aSeekGetsItsBytesFirstAndKeepsTheIslands() async throws {
    let original = bytes(3_000_000)
    let server = try await LocalAudioServer(data: original) { $0.bytesPerSecond = 2_000_000 }
    let file = try folder.file()
    let fetcher = fetcher(file, server)
    await fetcher.start()
    try await eventually("a first island") { file.ranges.contiguous(from: 0) > 200_000 }
    await fetcher.setDemands(Demands(id: id, load: 1, seq: 1, offsets: [2_000_000]))
    let island = file.ranges.contiguous(from: 0)
    try await eventually("the demanded bytes") { file.ranges.contains(2_000_000) }
    #expect(file.ranges.ranges.count == 2)
    #expect(file.ranges.contiguous(from: 0) == island, "nothing else came first")
    #expect(transport.ranges.last == 2_000_000..<3_000_000)
    try await eventually("complete") { fetcher.state == .complete }
    #expect(try content(of: file) == original)
    #expect(transport.peak == 1)
  }

  @Test func aSilencedHostCompletesInSmallPieces() async throws {
    let original = bytes(1_500_000)
    let server = try await LocalAudioServer(data: original) { $0.stallAfter = 16_384 }
    let file = try folder.file()
    let policy = HostPolicyStore()
    let fetcher = fetcher(file, server, policy: policy)
    let watch = Task {
      var excess = 0  // samples in a row: a cancelled connection takes a moment to close
      var longest = 0
      while !Task.isCancelled {
        excess = server.openConnections > 4 ? excess + 1 : 0
        longest = max(longest, excess)
        try? await Task.sleep(for: .milliseconds(5))
      }
      return longest
    }
    await fetcher.start()
    try await eventually("small pieces") { await policy.mode(for: "127.0.0.1") == .smallPieces }
    try await eventually("some pieces") { file.ranges.contiguous(from: 0) > 100_000 }
    await fetcher.setDemands(Demands(id: id, load: 1, seq: 1, offsets: [1_000_000]))
    try await eventually("the demanded bytes") { file.ranges.contains(1_000_000) }
    #expect(!file.ranges.contains(900_000), "the jump did not wait for the rest")
    try await eventually("complete") { fetcher.state == .complete }
    watch.cancel()
    #expect(try content(of: file) == original)
    #expect(transport.peak == 4)
    #expect(await watch.value < 50, "no more than 4 connections stay open")
    #expect(transport.ranges.count { $0.count > 8_192 } == 2, "two normal requests told enough")
  }

  @Test func aCutResumesWithoutAskingAgain() async throws {
    let original = bytes(2_000_000)
    let server = try await LocalAudioServer(data: original) { $0.bytesPerSecond = 1_000_000 }
    let file = try folder.file()
    let fetcher = fetcher(file, server)
    await fetcher.start()
    try await eventually("half") { file.ranges.byteCount > 500_000 }
    server.update { $0.offline = true }
    try await eventually("still") { transport.requests.count > 2 }
    let there = file.ranges.byteCount
    server.update {
      $0.offline = false
      $0.bytesPerSecond = nil
    }
    try await eventually("complete") { fetcher.state == .complete }
    #expect(try content(of: file) == original)
    #expect(transport.ranges.last == there..<2_000_000)
    #expect(server.requests.last?.headers["if-range"] == "\"v1\"")
  }

  @Test func aRelaunchAsksOnlyForWhatIsMissing() async throws {
    let original = bytes(300_000)
    let server = try await LocalAudioServer(data: original)
    do {
      let file = try folder.file()
      try file.begin(RemoteInfo(total: 300_000, validator: "\"v1\"", mimeType: "audio/mpeg", acceptsRanges: true))
      try file.write(original.prefix(100_000), at: 0, version: file.version)
      try file.write(original[200_000..<250_000], at: 200_000, version: file.version)
      try file.flush()
    }
    let file = try folder.file()
    let fetcher = fetcher(file, server)
    await fetcher.start()
    try await eventually("complete") { fetcher.state == .complete }
    #expect(try content(of: file) == original)
    #expect(transport.ranges == [100_000..<200_000, 250_000..<300_000])
    #expect(server.requests.allSatisfy { $0.headers["if-range"] == "\"v1\"" })

    await fetcher.stop()
    await fetcher.start()
    #expect(fetcher.state == .complete)
    #expect(transport.requests.count == 2, "a complete file needs no network")
  }

  @Test(arguments: [false, true]) func aChangedFileReplacesTheOldOne(small: Bool) async throws {
    let old = bytes(600_000)
    let new = bytes(500_000, seed: 77)
    let server = try await LocalAudioServer(data: old) { $0.bytesPerSecond = 400_000 }
    let file = try folder.file()
    let fetcher = fetcher(file, server, policy: small ? smallPieces() : HostPolicyStore())
    await fetcher.start()
    try await eventually("a part") { file.ranges.byteCount > 100_000 }
    server.update {
      $0.data = new
      $0.etag = "\"v2\""
    }
    await fetcher.stop()
    #expect(fetcher.state == .idle)
    await fetcher.start()
    try await eventually("complete") { fetcher.state == .complete }
    #expect(file.version == 1)
    #expect(try content(of: file) == new)
  }

  @Test func aServerWithoutRangesCompletesOnOneConnection() async throws {
    let original = bytes(1_000_000)
    let server = try await LocalAudioServer(data: original) {
      $0.ranges = false
      $0.bytesPerSecond = 1_000_000
    }
    let file = try folder.file()
    let fetcher = fetcher(file, server)
    await fetcher.start()
    try await eventually("first bytes") { file.ranges.byteCount > 0 }
    await fetcher.setDemands(Demands(id: id, load: 1, seq: 1, offsets: [800_000]))
    try await eventually("complete") { fetcher.state == .complete }
    #expect(try content(of: file) == original)
    #expect(server.connections == 1)
  }

  @Test func aServerThatLosesRangesWritesFromTheStart() async throws {
    let original = bytes(400_000)
    let server = try await LocalAudioServer(data: original) { $0.ranges = false }
    let file = try folder.file()
    try file.begin(RemoteInfo(total: 400_000, validator: "\"v1\"", mimeType: "audio/mpeg", acceptsRanges: true))
    try file.write(original.prefix(100_000), at: 0, version: 0)
    let fetcher = fetcher(file, server, policy: smallPieces())
    await fetcher.start()
    try await eventually("complete") { fetcher.state == .complete }
    #expect(try content(of: file) == original)
    #expect(file.version == 0)
    #expect(file.info?.acceptsRanges == false)
  }

  @Test func aFullDiskStopsUntilStart() async throws {
    let original = bytes(500_000)
    let server = try await LocalAudioServer(data: original)
    let room = Room(true)
    var ops = FileOps()
    ops.freeSpace = { _ in room.isFull ? 0 : .max }
    let file = try folder.file(ops)
    let fetcher = fetcher(file, server)
    await fetcher.start()
    try await eventually("no space") { fetcher.state == .noSpace }
    let asked = transport.requests.count
    await fetcher.setPlayhead(5)
    #expect(transport.requests.count == asked)
    room.isFull = false
    await fetcher.start()
    try await eventually("complete") { fetcher.state == .complete }
    #expect(try content(of: file) == original)
  }

  @Test func aWebPageKeepsTheRanges() async throws {
    let original = bytes(300_000)
    let server = try await LocalAudioServer(data: original)
    let file = try folder.file()
    try file.begin(RemoteInfo(total: 300_000, validator: "\"v1\"", mimeType: "audio/mpeg", acceptsRanges: true))
    try file.write(original.prefix(100_000), at: 0, version: 0)
    server.update { $0.replies = [.html] }
    let fetcher = fetcher(file, server)
    await fetcher.start()
    try await eventually("complete") { fetcher.state == .complete }
    #expect(file.version == 0)
    #expect(transport.ranges == [100_000..<300_000, 100_000..<300_000])
    #expect(try content(of: file) == original)
  }

  @Test func aBusyServerIsAskedAgain() async throws {
    let original = bytes(100_000)
    let server = try await LocalAudioServer(data: original) { $0.replies = [.status(503), .status(503)] }
    let file = try folder.file()
    let fetcher = fetcher(file, server)
    await fetcher.start()
    try await eventually("complete") { fetcher.state == .complete }
    #expect(try content(of: file) == original)
  }

  @Test func aPieceWithoutAValidatorIsWritten() async throws {
    let original = bytes(300_000)
    let server = try await LocalAudioServer(data: original) { $0.omitsValidatorIn206 = true }
    let file = try folder.file()
    try file.begin(RemoteInfo(total: 300_000, validator: "\"v1\"", mimeType: "audio/mpeg", acceptsRanges: true))
    try file.write(original.prefix(100_000), at: 0, version: 0)
    let fetcher = fetcher(file, server)
    await fetcher.start()
    try await eventually("complete") { fetcher.state == .complete }
    #expect(file.version == 0 && file.info?.validator == "\"v1\"")
    #expect(try content(of: file) == original)
  }
}

private final class Room: Sendable {
  private let full: Mutex<Bool>
  init(_ full: Bool) { self.full = Mutex(full) }
  var isFull: Bool {
    get { full.withLock { $0 } }
    set { full.withLock { $0 = newValue } }
  }
}

// MARK: - With a manual clock and answers written by hand

@Suite(.serialized, .timeLimit(.minutes(2))) struct FetcherClockTests {
  private static let url = URL(string: "https://feed.example.com/a.mp3?token=1")!
  private static let final = URL(string: "https://cdn.example.com/b.mp3?token=2")!
  private static let size = 2_000_000

  private let folder = Folder()
  private let clock = ManualClock()
  private let network = TestNetwork()
  private let transport: ScriptedTransport
  private let policy: HostPolicyStore
  private let original = bytes(FetcherClockTests.size)
  private let later = Later()

  /// Moves the policy's date without moving the clock.
  private final class Later: Sendable {
    private let seconds = Mutex(0.0)
    func add(_ more: Double) { seconds.withLock { $0 += more } }
    var value: Double { seconds.withLock { $0 } }
  }

  init() {
    transport = ScriptedTransport(clock)
    policy = HostPolicyStore(now: { [clock, later] in
      Date(timeIntervalSince1970: 1_000_000 + later.value + clock.time / .seconds(1))
    })
  }

  private func fetcher(_ file: EpisodeFile, _ source: (any AudioSource)? = nil) -> Fetcher {
    clock.watch(
      Fetcher(
        file: file, source: source ?? FeedAudioSource(id: id, url: Self.url), transport: transport, policy: policy,
        network: network, clock: clock))
  }

  private func begun(_ have: [Range<Int>] = [], ops: FileOps = FileOps()) throws -> EpisodeFile {
    let file = try folder.file(ops, flushDelay: 0.05)
    try file.begin(
      RemoteInfo(total: Int64(Self.size), validator: "v1", mimeType: "audio/mpeg", acceptsRanges: true))
    for range in have { try file.write(original[range], at: Int64(range.lowerBound), version: 0) }
    return file
  }

  private func useSmallPieces(_ host: String = "feed.example.com") {
    policy.useSmallPieces(host)
  }

  private func demand(_ offset: Int64, seq: Int = 1, load: Int = 1) -> Demands {
    Demands(id: id, load: load, seq: seq, offsets: [offset])
  }

  /// More than 14 000 bytes do not pass.
  private func answerUnlessSilenced(_ call: ScriptedTransport.Call) {
    call.answer(original, limit: call.range.count > 14_000 ? 14_000 : nil)
  }

  private var starts: [Int64] { transport.running.map(\.range.lowerBound) }

  /// Of the tests themselves: on a loaded Mac the clock moved on while the fetcher still wrote, and any test here could fail.
  @Test func theClockWaitsForASlowDisk() async throws {
    var ops = FileOps()
    ops.pwrite = { [write = ops.pwrite] in
      usleep(20_000)
      return write($0, $1, $2, $3)
    }
    let file = try begun(ops: ops)
    let fetcher = fetcher(file)
    await fetcher.start()
    await clock.settle()
    let call = transport.calls[0]
    call.head(total: Self.size)
    for part in 0..<5 { call.data(original[part * 1_000..<(part + 1) * 1_000]) }
    await clock.settle()
    #expect(file.ranges.ranges == [0..<5_000])
  }

  // MARK: Pauses

  @Test func thePausesGrowToFifteenSeconds() async throws {
    transport.respond { $0.fail(.cannotConnectToHost) }
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await clock.advance(by: .seconds(46))
    #expect(transport.calls.map(\.time) == [0, 0.5, 1.5, 3.5, 7.5, 15.5, 30.5, 45.5].map { .seconds($0) })
    #expect(fetcher.state == .waitingForNetwork)
  }

  @Test func aByteResetsThePauses() async throws {
    transport.respond { $0.fail() }
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await clock.advance(by: .seconds(4))  // attempts at 0, 0.5, 1.5, 3.5
    transport.respond { [original] call in
      call.answer(original, limit: 1_000)
      call.fail()
    }
    await clock.advance(by: .seconds(3.5))  // 7.5
    transport.respond(nil)
    await clock.advance(by: .milliseconds(500))
    #expect(transport.calls.last?.time == .seconds(8))
    #expect(transport.calls.last?.range.lowerBound == 1_000)
  }

  @Test func theReturnOfTheNetworkRetriesAtOnce() async throws {
    transport.respond { $0.fail(.notConnectedToInternet) }
    let fetcher = fetcher(try begun())
    await fetcher.start()
    network.set(TestNetwork.none)
    await clock.advance(by: .seconds(17))
    let before = transport.calls.count
    #expect(fetcher.state == .waitingForNetwork)
    transport.respond(nil)
    network.set(TestNetwork.home)
    await clock.settle()
    #expect(transport.calls.count == before + 1)
    #expect(transport.calls.last?.time == .seconds(17))
    #expect(fetcher.state == .waitingForNetwork, "only a byte ends the wait")
    transport.calls.last?.answer(original, limit: 10)
    await clock.settle()
    #expect(fetcher.state == .running)
  }

  @Test func aRequestThatWasSilentBeforeTheReturnIsSentAgain() async throws {
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await clock.advance(by: .seconds(2))
    network.set(TestNetwork.none)
    network.set(TestNetwork.home)
    await clock.settle()
    #expect(transport.running.map(\.time) == [.seconds(2)])
  }

  /// Sent into the void just before the return. It would be silent for 6 s more.
  @Test func aRequestSentJustBeforeTheReturnIsSentAgain() async throws {
    let fetcher = fetcher(try begun())
    network.set(TestNetwork.none)
    await fetcher.start()
    await clock.advance(by: .milliseconds(300))
    network.set(TestNetwork.home)
    await clock.settle()
    #expect(transport.running.map(\.time) == [.milliseconds(300)])
  }

  @Test func aRequestOfTheOldNetworkIsSentAgainAtOnce() async throws {
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await clock.settle()
    transport.calls[0].answer(original, limit: 100_000)
    await clock.advance(by: .milliseconds(500))
    network.set(TestNetwork.cellular)
    await clock.settle()
    #expect(transport.calls.map(\.time) == [.zero, .milliseconds(500)])
    #expect(starts == [100_000])
  }

  @Test func aSourceThatHangsIsAskedAgain() async throws {
    let asked = Mutex(0)
    let source = Source { _ in
      asked.withLock { $0 += 1 }
      try await Task.sleep(for: .seconds(3_600))
      return Self.url
    }
    let fetcher = fetcher(try begun(), source)
    await fetcher.start()
    await clock.advance(by: .milliseconds(15_499))
    #expect(asked.withLock { $0 } == 1)
    await clock.advance(by: .milliseconds(1))
    #expect(asked.withLock { $0 } == 2, "15 s and the first pause")
    network.set(TestNetwork.none)
    network.set(TestNetwork.home)
    await clock.settle()
    #expect(asked.withLock { $0 } == 3, "the network returned")
    network.set(TestNetwork.cellular)
    await clock.settle()
    #expect(asked.withLock { $0 } == 4, "another network")
    await clock.jump(by: .seconds(600))
    #expect(asked.withLock { $0 } == 5, "the app slept")
  }

  @Test func bytesOfOtherPiecesDoNotEndThePauseTheServerAskedFor() async throws {
    useSmallPieces()
    let file = try begun()
    let fetcher = fetcher(file)
    await fetcher.start()
    await clock.settle()
    transport.calls[0].head(429, total: 0, retryAfter: 20)
    await clock.settle()
    transport.calls[1].answer(original)
    await clock.advance(by: .seconds(5))
    #expect(file.ranges.contains(8_192))
    #expect(transport.calls.count == 4)
    await clock.advance(by: .seconds(15))
    #expect(transport.calls.last?.time == .seconds(20))
  }

  @Test func aReadThatMovesOnKeepsThePauseTheServerAskedFor() async throws {
    useSmallPieces()
    let fetcher = fetcher(try begun())
    await fetcher.setDemands(demand(0))
    await fetcher.start()
    await clock.settle()
    transport.calls[3].head(429, total: 0, retryAfter: 30)
    await clock.settle()
    for piece in 0..<3 {
      transport.calls[piece].answer(original)
      await clock.settle()
      await fetcher.setDemands(Demands(id: id, load: 1, seq: 2 * piece + 2, offsets: []))
      await fetcher.setDemands(demand(Int64(piece + 1) * 8_192, seq: 2 * piece + 3))
      await clock.advance(by: .milliseconds(200))
    }
    #expect(transport.calls.count == 4)
    await fetcher.setDemands(demand(1_000_000, seq: 10))
    await clock.settle()
    #expect(starts.first == 1_000_000, "a jump does not wait")
  }

  @Test func aReadThatMovesOnKeepsTheLengthOfThePauses() async throws {
    transport.respond { $0.fail() }
    let file = try begun()
    let fetcher = fetcher(file)
    await fetcher.setDemands(demand(1_000_000))
    await fetcher.start()
    await clock.advance(by: .seconds(4))  // four attempts, the next pause is 8 s
    try file.write(original[1_000_000..<1_500_000], at: 1_000_000, version: 0)
    await fetcher.setDemands(demand(1_500_000, seq: 2))
    await clock.advance(by: .seconds(7))
    #expect(transport.calls.map(\.time) == [0, 0.5, 1.5, 3.5, 4].map { .seconds($0) })
  }

  /// Much can arrive between two reports of the loader.
  @Test func aFastReadKeepsThePauseTheServerAskedFor() async throws {
    let fetcher = fetcher(try begun())
    await fetcher.setDemands(demand(0))
    await fetcher.start()
    await clock.settle()
    transport.calls[0].answer(original, limit: 500_000)
    transport.calls[0].fail()
    transport.respond { $0.head(429, total: 0, retryAfter: 30) }
    await clock.advance(by: .milliseconds(600))
    #expect(transport.calls.count == 2)
    await fetcher.setDemands(demand(500_000, seq: 2))
    await clock.advance(by: .seconds(5))
    #expect(transport.calls.count == 2)
    await fetcher.setDemands(demand(600_000, seq: 3))
    await clock.settle()
    #expect(transport.calls.count == 3, "100 KB past what has arrived is a jump")
  }

  @Test func aNewDemandDoesNotWaitInThePauseOfTheOldPlace() async throws {
    transport.respond { $0.fail() }
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await clock.advance(by: .seconds(16))  // the next attempt is due at 30.5
    transport.respond(nil)
    await fetcher.setDemands(demand(0, seq: 1))
    await clock.settle()
    #expect(transport.running.count == 1)
    transport.running.first?.fail()
    await clock.settle()
    #expect(transport.running.isEmpty)
    await fetcher.setDemands(demand(0, seq: 2))
    await clock.settle()
    #expect(transport.running.isEmpty, "the same place again is no reason")
    await fetcher.setDemands(demand(1_000_000, seq: 3))
    await clock.settle()
    #expect(starts == [1_000_000])
    #expect(transport.calls.last?.time == .seconds(16))
  }

  @Test(arguments: [(30.0, 30.0), (300, 60), (0, 0.5)])
  func retryAfterIsHonoured(asked: Double, waited: Double) async throws {
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await clock.settle()
    transport.calls[0].head(503, total: 0, retryAfter: asked)
    await clock.advance(by: .seconds(waited) - .milliseconds(1))
    #expect(transport.calls.count == 1)
    await clock.advance(by: .milliseconds(1))
    #expect(transport.calls.count == 2)
  }

  // MARK: Connections of the usual kind
  // Some networks count them and shut the host out after a few in a short time, whatever became of them.

  private var usual: [Duration] { transport.calls.filter { !$0.request.isHostSuspected }.map(\.time) }

  enum Trouble: CaseIterable { case silencedAfterFourteenKilobytes, silentAtOnce, cut }

  @Test(arguments: Trouble.allCases) func aTroubledHostGetsOneConnectionOfTheUsualKind(trouble: Trouble) async throws {
    transport.respond { call in
      switch trouble {
      case .silencedAfterFourteenKilobytes: answerUnlessSilenced(call)
      case .silentAtOnce: break
      case .cut: call.fail()
      }
    }
    let fetcher = fetcher(try begun())
    await fetcher.setPlayhead(0, bytesPerSecond: 16_000)
    await fetcher.setDemands(demand(1_000_000))
    await fetcher.start()
    await hedge(fetcher, for: 40)
    #expect(transport.calls.count > 6)
    #expect(usual == [.zero])
  }

  /// A jump cancels a request before it could be called silent.
  @Test(arguments: [0.5, 1, 2.5]) func quickJumpsSendNoMoreOfThem(every: Double) async throws {
    transport.respond { answerUnlessSilenced($0) }
    let fetcher = fetcher(try begun())
    await fetcher.start()
    for (jump, place) in [1_900_000, 300_000, 1_600_000, 600_000, 1_300_000, 900_000, 100_000].enumerated() {
      await clock.advance(by: .seconds(every))
      await fetcher.setDemands(demand(Int64(place), seq: jump + 1))
    }
    await clock.settle()
    #expect(transport.calls.count >= 8)
    #expect(usual == [.zero])
  }

  @Test func twoEpisodesAtOnceSendNoMoreOfThem() async throws {
    let other = Folder(), second = try other.file()
    try second.begin(RemoteInfo(total: Int64(Self.size), validator: "v1", mimeType: "audio/mpeg", acceptsRanges: true))
    let fetchers = [fetcher(try begun()), fetcher(second)]
    for fetcher in fetchers {
      await fetcher.setPlayhead(0, bytesPerSecond: 16_000)
      await fetcher.start()
    }
    for _ in 0..<40 {
      await clock.advance(by: .milliseconds(500))
      for fetcher in fetchers { await fetcher.hedge() }
    }
    #expect(transport.calls.count > 8)
    #expect(usual == [.zero])
  }

  @Test func aRedirectTargetGetsNoOneOfItsOwn() async throws {
    transport.respond { [original] in $0.answer(original, limit: 14_000, finalURL: Self.final) }
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await hedge(fetcher, for: 20)
    #expect(transport.calls.contains { $0.request.url == Self.final })
    #expect(usual == [.zero])
  }

  @Test func eachNetworkGetsOne() async throws {
    let fetcher = fetcher(try begun())
    await fetcher.start()
    for path in [TestNetwork.cellular, TestNetwork.home] {
      await hedge(fetcher, for: 10)
      network.set(path)
      await clock.settle()
    }
    await hedge(fetcher, for: 10)
    #expect(usual == [0, 10, 20].map { .seconds($0) })
  }

  /// The network begins to silence a host that had let much through: what runs falls silent, each new connection brings 14 KB. Two
  /// stalls make the verdict, and until the first one counts nothing is suspected. A rival is no third one, wherever the slow window
  /// happens to end.
  @Test(arguments: Array(stride(from: 4, through: 8, by: 0.5))) func aHostSilencedLaterGetsAtMostTwoMore(
    start: Double
  ) async throws {
    let fetcher = await shortOfSound(try begun())
    await play(fetcher, for: start) { _ in 9_000 }
    var pieces: [Double] = []
    while pieces.isEmpty, clock.time < .seconds(start + 20) {
      await play(fetcher, for: 0.5) { call in
        call.time < .seconds(start) || call.range.count <= 8_192 ? 0 : max(0, min(7_000, 14_000 - call.given))
      }
      pieces = transport.calls.filter { $0.range.count <= 8_192 }.map { $0.time / .seconds(1) - start }
    }
    let usual = usual.dropFirst().map { $0 / .seconds(1) - start }
    print("silenced after \(start) s: usual connections at \(usual), first small piece at \(pieces.first ?? .infinity)")
    #expect(usual.count <= 2)
    // 13.5 s without rivals, in all nine cases.
    #expect(pieces.first ?? .infinity <= 14)
  }

  /// A healthy host keeps the usual kind, also when jumps come before its first request has ended.
  @Test func aHostThatLetsALongRequestThroughIsNotSuspected() async throws {
    transport.respond { [original] in $0.answer(original, limit: 65_536) }
    let fetcher = fetcher(try begun())
    await fetcher.start()
    for jump in 1...4 {
      await clock.advance(by: .milliseconds(200))
      await fetcher.setDemands(demand(Int64(jump) * 400_000, seq: jump))
    }
    await clock.settle()
    #expect(transport.calls.count == 5 && usual.count == 5)
  }

  /// The first request hangs and stays as the patient one, all others are refused at once: the pauses hold.
  @Test func besideAPatientRequestThePausesHold() async throws {
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await clock.settle()
    transport.respond { $0.fail(.cannotConnectToHost) }
    await hedge(fetcher, for: 14.5)
    #expect(transport.calls[0].isRunning)
    #expect(transport.calls.map(\.time) == [0, 2.5, 5, 6.5, 7.5, 9.5, 13.5].map { .seconds($0) })
  }

  // MARK: The first answer

  /// A redirect on a loaded line: every handshake needs 14 s. The verdict about the host comes after 12.5 s and must not end them.
  @Test func aSlowRedirectIsWaitedForAtTheFirstOpening() async throws {
    let file = try folder.file()
    let fetcher = fetcher(file)
    await fetcher.start()
    await hedge(fetcher, for: 14)
    #expect(transport.calls[0].isRunning && transport.running.filter { $0.range.count > 8_192 }.count >= 2)
    transport.calls[0].answer(original)
    await clock.settle()
    #expect(file.ranges.byteCount == 65_536)
  }

  @Test func aHeadAfterEightSecondsIsTaken() async throws {
    let file = try folder.file()
    let fetcher = fetcher(file)
    await fetcher.start()
    await hedge(fetcher, for: 8)
    transport.calls[0].answer(original, limit: 50_000)
    await clock.settle()
    #expect(file.ranges.byteCount == 50_000)
    #expect(transport.running.map(\.time) == [.zero])
  }

  /// Silent for good: the small pieces begin with the verdict, beside the two that wait, and these end after 30 s.
  @Test func aSilentRedirectStillGetsItsSmallPieces() async throws {
    let fetcher = fetcher(try folder.file())
    await fetcher.start()
    await hedge(fetcher, for: 14)
    #expect(transport.calls.contains { $0.range.count == 8_192 && $0.time <= .seconds(13.5) })
    await hedge(fetcher, for: 16.5)
    #expect(!transport.calls[0].isRunning)
    #expect(transport.running.count <= 6)
  }

  /// Looked up before: the host of the file is asked, not the redirect.
  @Test func aKnownAddressGoesFirst() async throws {
    let fetcher = clock.watch(
      Fetcher(
        file: try folder.file(), source: FeedAudioSource(id: id, url: Self.url), transport: transport, policy: policy,
        network: network, clock: clock, finalURL: Self.final))
    await fetcher.start()
    await clock.settle()
    #expect(transport.calls.map(\.request.url) == [Self.final])
    await hedge(fetcher, for: 1.5)
    #expect(transport.calls.map(\.request.url) == [Self.final, Self.url])
  }

  // MARK: Hurry

  @Test func hurryEndsAPauseAndTriesAtOnce() async throws {
    transport.respond { $0.fail() }
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await clock.advance(by: .seconds(9))  // attempts at 0, 0.5, 1.5, 3.5, 7.5; the next one at 15.5
    #expect(transport.calls.count == 5)
    await fetcher.hurry()
    await clock.settle()
    #expect(transport.calls.last?.time == .seconds(9))
    // The next pause is as long as it would have been: a dead host is not asked in a new quick series each time.
    await clock.advance(by: .seconds(14.9))
    #expect(transport.calls.count == 6)
    await clock.advance(by: .seconds(0.1))
    #expect(transport.calls.last?.time == .seconds(24))
  }

  @Test func hurryWithoutANetworkSendsNothing() async throws {
    transport.respond { $0.fail(.notConnectedToInternet) }
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await clock.advance(by: .seconds(2))
    network.set(TestNetwork.none)
    await clock.settle()
    let before = transport.calls.count
    await fetcher.hurry()
    await clock.settle()
    #expect(transport.calls.count == before)
  }

  @Test func hurryKeepsThePauseTheServerAskedFor() async throws {
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await clock.settle()
    transport.calls[0].head(503, total: 0, retryAfter: 20)
    for _ in 0..<19 {
      await clock.advance(by: .seconds(1))
      await fetcher.hurry()
    }
    await clock.settle()
    #expect(transport.calls.count == 1)
    await clock.advance(by: .seconds(1))
    #expect(transport.calls.map(\.time) == [.zero, .seconds(20)])
  }

  @Test func hurryDoesNotTouchAFullDisk() async throws {
    var ops = FileOps()
    ops.freeSpace = { _ in 0 }
    let fetcher = fetcher(try begun(ops: ops))
    await fetcher.start()
    await clock.settle()
    transport.calls[0].answer(original)
    try await eventually("no space") { fetcher.state == .noSpace }
    await fetcher.hurry()
    await clock.advance(by: .seconds(5))
    #expect(transport.calls.count == 1)
    #expect(fetcher.state == .noSpace)
  }

  @Test(arguments: [false, true]) func hurryDoesNothingWhileARequestIsUnderWay(small: Bool) async throws {
    if small { useSmallPieces() }
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await clock.settle()
    // Of four pieces one fails, and the pause runs beside the other three.
    if small { transport.calls[0].fail() }
    await clock.settle()
    let before = transport.calls.count
    await fetcher.hurry()
    await clock.settle()
    #expect(transport.calls.count == before)
    #expect(transport.running.count == (small ? 3 : 1))
  }

  @Test func hurryDoesNotHideASilencedHost() async throws {
    let fetcher = fetcher(try begun())
    transport.respond { answerUnlessSilenced($0) }
    await fetcher.start()
    for _ in 0..<12 {
      await clock.advance(by: .seconds(1))
      await fetcher.hurry()
    }
    #expect(await policy.mode(for: "feed.example.com") == .smallPieces)
    await clock.advance(by: .seconds(1))
    #expect(transport.calls.map(\.time).prefix(2) == [.zero, .seconds(6)])
    #expect(transport.calls.count > 2 && transport.calls.dropFirst(2).allSatisfy { $0.range.count <= 8_192 })
  }

  // MARK: A second request beside a silent one

  /// Time passes, and the listener is short of sound: the controller asks every half second.
  private func hedge(_ fetcher: Fetcher, for seconds: Double) async {
    for _ in 0..<Int(seconds * 2) {
      await clock.advance(by: .milliseconds(500))
      await fetcher.hedge()
    }
    await clock.settle()
  }

  @Test func aSecondRequestStartsAfterTwoAndAHalfSilentSeconds() async throws {
    let fetcher = fetcher(try begun([0..<100_000]))
    await fetcher.start()
    await clock.settle()
    transport.calls[0].answer(original, limit: 70_000)
    await hedge(fetcher, for: 2)
    #expect(transport.calls.count == 1)
    await hedge(fetcher, for: 0.5)
    #expect(transport.calls.map(\.time) == [.zero, .seconds(2.5)])
    #expect(starts == [100_000, 170_000])
    await hedge(fetcher, for: 3)
    #expect(starts == [100_000, 170_000, 170_000])
    #expect(transport.running.last?.time == .seconds(5))
  }

  @Test func atMostThreeAreInFlight() async throws {
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await hedge(fetcher, for: 12)
    // And the patient one, sent at 0.
    #expect(transport.peak == 4 && transport.running.count == 4)
    #expect(transport.running.first?.time == .zero)
    // Beside the regular attempts at 0 and 6.5 s.
    #expect(transport.calls.map(\.time) == [0, 2.5, 5, 6.5, 9, 11.5].map { .seconds($0) })
  }

  @Test func theFirstByteWinsAndTheOthersNeverWrite() async throws {
    let file = try begun([0..<100_000])
    let fetcher = fetcher(file)
    await fetcher.start()
    await hedge(fetcher, for: 5.5)
    #expect(transport.running.count == 3)
    let (first, second, third) = (transport.calls[0], transport.calls[1], transport.calls[2])
    second.head(total: Self.size)
    await clock.settle()
    #expect(transport.running.count == 3, "a head alone wins nothing")
    second.data(original[100_000..<101_000])
    await clock.settle()
    #expect(!first.isRunning && second.isRunning && !third.isRunning)
    // What the losers still had under way would be found out in the content.
    for loser in [first, third] {
      loser.head(total: Self.size)
      loser.data(Data(repeating: 0xEE, count: 5_000))
    }
    await clock.settle()
    #expect(file.ranges.ranges == [0..<101_000])
    second.data(original[101_000...])
    second.finish()
    try await eventually("complete") { fetcher.state == .complete }
    #expect(try content(of: file) == original)
    #expect(await policy.mode(for: "feed.example.com") == .normal)
  }

  /// The old one was only slow: its bytes go on and the new ones are dropped, as often as it takes, without a strike.
  @Test func aSlowRequestIsNotReplaced() async throws {
    let file = try begun()
    let fetcher = fetcher(file)
    await fetcher.setPlayhead(0, bytesPerSecond: 300)  // so it is no crawl, only silent for long at times
    await fetcher.start()
    await clock.settle()
    let first = transport.calls[0]
    first.head(total: Self.size)
    for part in 0..<12 {
      await hedge(fetcher, for: 3)
      #expect(transport.running.count == 2)
      first.data(original[part * 1_000..<(part + 1) * 1_000])
      await clock.settle()
      #expect(transport.running.count == 1 && first.isRunning)
    }
    #expect(file.ranges.ranges == [0..<12_000])
    #expect(await policy.mode(for: "feed.example.com") == .normal)
  }

  /// A connection that never began says nothing about the host, however often it happens.
  @Test func aLoserWithoutAByteIsNoStrike() async throws {
    let fetcher = fetcher(try begun())
    await fetcher.start()
    for round in 0..<4 {
      await clock.settle()
      let before = transport.calls.count
      await hedge(fetcher, for: 3)
      #expect(transport.calls.count == before + 1 && transport.running.count == 2)
      let winner = transport.calls[before]
      winner.head(total: Self.size)
      winner.data(original[round * 10_000..<(round + 1) * 10_000])
      await clock.settle()
      #expect(transport.running.count == 1)
      winner.fail()
      await clock.advance(by: .milliseconds(500))
    }
    #expect(await policy.mode(for: "feed.example.com") == .normal)
  }

  /// The first contact over a bad mobile network: every connection needs 3.5 s for its first byte.
  @Test func aLineThatNeedsLongToBeginBegins() async throws {
    let file = try begun()
    let fetcher = fetcher(file)
    await fetcher.start()
    for tick in 1...12 {
      await hedge(fetcher, for: 0.5)
      for call in transport.running where clock.time - call.time == .seconds(3.5) {
        call.head(total: Self.size)
        call.data(original[Int(call.range.lowerBound)..<Int(call.range.lowerBound) + 100_000])
      }
      await clock.settle()
      if tick == 7 { #expect(file.ranges.ranges == [0..<100_000]) }
      if tick == 8 { #expect(transport.running.count == 1) }
    }
    #expect(await policy.mode(for: "feed.example.com") == .normal)
  }

  enum Silence: CaseIterable { case afterFourteenKilobytes, afterTheHead, atOnce }

  /// Seconds from the first request to the first small piece.
  private func verdict(_ silence: Silence, latency: Double, hedged: Bool) async throws -> Double {
    transport.respond { [original, clock] call in
      Task {
        try await clock.sleep(for: .seconds(latency))
        if call.range.count <= 14_000 { return call.answer(original) }
        switch silence {
        case .afterFourteenKilobytes: call.answer(original, limit: 14_000)
        case .afterTheHead: call.head(total: original.count)
        case .atOnce: break
        }
      }
    }
    let fetcher = fetcher(try begun())
    if hedged { await fetcher.setPlayhead(0, bytesPerSecond: 16_000) }
    await fetcher.start()
    for _ in 0..<60 {
      await clock.advance(by: .milliseconds(500))
      if hedged { await fetcher.hedge() }
      await clock.settle()
      if let piece = transport.calls.first(where: { $0.range.count <= 8_192 }) { return piece.time / .seconds(1) }
    }
    return .infinity
  }

  /// Not later than without the second request, and it must come at all: each new connection brings its 14 KB.
  @Test(arguments: Silence.allCases, [0.1, 1]) func theVerdictAboutASilencedHostComesInTime(
    silence: Silence, latency: Double
  ) async throws {
    let plain = try await FetcherClockTests().verdict(silence, latency: latency, hedged: false)
    let hedged = try await FetcherClockTests().verdict(silence, latency: latency, hedged: true)
    print("silenced host, \(silence), latency \(latency) s: first small piece after \(plain) s, with second requests after \(hedged) s")
    #expect(plain < 16)
    #expect(hedged <= plain)
  }

  @Test func noSecondRequestInAPauseTheServerAskedFor() async throws {
    // Two in flight, one is told to wait.
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await hedge(fetcher, for: 2.5)
    #expect(transport.calls.count == 2)
    transport.calls[0].head(503, total: 0, retryAfter: 20)
    await clock.settle()
    await hedge(fetcher, for: 5)
    #expect(transport.calls.count == 2)
  }

  @Test func noSecondRequestWithoutANetworkOrOnAFullDisk() async throws {
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await clock.settle()
    network.set(TestNetwork.none)
    await hedge(fetcher, for: 5)
    #expect(transport.calls.count == 1)

    var ops = FileOps()
    ops.freeSpace = { _ in 0 }
    let other = FetcherClockTests()
    let full = other.fetcher(try other.begun(ops: ops))
    await full.start()
    await other.clock.settle()
    other.transport.calls[0].answer(original)
    try await eventually("no space") { full.state == .noSpace }
    await other.hedge(full, for: 5)
    #expect(other.transport.calls.count == 1)
  }

  @Test func noSecondRequestBesideAQuestionOrAWholeAnswer() async throws {
    let fetcher = fetcher(try begun([0..<100_000]))
    await fetcher.start()
    await clock.settle()
    transport.calls[0].head(416, total: Self.size)
    await clock.advance(by: .milliseconds(500))
    #expect(transport.running.map(\.range) == [0..<1])
    await hedge(fetcher, for: 5)
    #expect(transport.calls.count == 2)

    // From a server without ranges, and because the file changed.
    for validator in ["v1", "v2"] {
      let other = FetcherClockTests()
      let whole = other.fetcher(try other.begun([0..<100_000]))
      await whole.start()
      await other.clock.settle()
      other.transport.calls[0].head(200, total: Self.size, validator: validator)
      other.transport.calls[0].data(original.prefix(1_000))
      await other.hedge(whole, for: 5)
      #expect(other.transport.calls.count == 1)
    }
  }

  @Test func noSecondRequestBesideATrial() async throws {
    useSmallPieces()
    later.add(61)
    let fetcher = fetcher(try begun([0..<1_200_000]))
    await fetcher.start()
    await clock.settle()
    #expect(starts == [1_200_000] && transport.running[0].range.count > 14_000)
    await hedge(fetcher, for: 5)
    #expect(transport.calls.count == 1)
  }

  // MARK: A second request that is refused

  /// The server allows one connection. The first one is well, only slow, and breaks later.
  @Test func aRefusedSecondRequestDoesNotStopTheFirst() async throws {
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await hedge(fetcher, for: 2.5)
    transport.calls[1].head(503, total: 0, retryAfter: 60)
    await hedge(fetcher, for: 1.5)
    #expect(transport.running.count == 1 && transport.calls[0].isRunning)
    transport.calls[0].answer(original, limit: 10_000)
    await hedge(fetcher, for: 4)
    #expect(transport.calls.count == 2, "no third one while the server asks for a pause")
    transport.calls[0].fail()
    await clock.advance(by: .milliseconds(500))
    #expect(transport.calls.last?.time == .seconds(8.5), "the pause was for the second one")
  }

  /// They fail at once. Counted as attempts, they would make the pauses grow.
  @Test func failedSecondRequestsDoNotLengthenThePauses() async throws {
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await clock.settle()
    transport.respond { if $0.time > .zero, $0.time < .seconds(6) { $0.fail() } }
    await hedge(fetcher, for: 6.5)
    #expect(transport.calls.map(\.time) == [0, 2.5, 5, 6.5].map { .seconds($0) })
  }

  /// A mirror puts the file together anew for every caller, or one node says that the place does not exist.
  @Test(arguments: [200, 206, 416, 404]) func aSecondRequestThatContradictsChangesNothing(status: Int) async throws {
    let file = try begun([0..<100_000])
    let fetcher = fetcher(file)
    await fetcher.start()
    await hedge(fetcher, for: 2.5)
    transport.calls[1].head(status, total: Self.size + 1, validator: "v2")
    await clock.settle()
    #expect(transport.running.count == 1 && transport.calls[0].isRunning)
    #expect(file.version == 0)
    transport.calls[0].answer(original)
    try await eventually("complete") { fetcher.state == .complete }
    #expect(try content(of: file) == original)
  }

  @Test(arguments: [false, true]) func aSecondRequestLeftAloneIsTheRegularOne(whole: Bool) async throws {
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await hedge(fetcher, for: 5.5)
    transport.calls[0].fail()
    transport.calls[2].fail()
    await clock.settle()
    transport.calls[1].head(whole ? 200 : 206, total: Self.size)
    transport.calls[1].data(original.prefix(1_000))
    await clock.advance(by: .seconds(2))
    #expect(transport.running.count == 1)
    #expect(transport.calls.count == 3)
  }

  /// A server without ranges: the whole file ends the others already with its head.
  @Test func aWholeAnswerToTheSecondRequestStandsAlone() async throws {
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await hedge(fetcher, for: 2.5)
    transport.calls[1].head(200, total: Self.size)
    await clock.settle()
    #expect(transport.running.count == 1 && transport.calls[1].isRunning)
    #expect(transport.calls.count == 2)
  }

  // MARK: A second request beside small pieces

  @Test func silentPiecesGetTwoMoreForTheFirstMissingBytes() async throws {
    useSmallPieces()
    let fetcher = fetcher(try begun([0..<100_000]))
    await fetcher.start()
    await clock.settle()
    transport.calls[0].answer(original)  // the others still have time
    await hedge(fetcher, for: 2)
    #expect(transport.calls.count == 5)
    await hedge(fetcher, for: 0.5)
    #expect(transport.calls.count == 6)
    #expect(transport.calls[5].range == 108_192..<116_384)
    await hedge(fetcher, for: 3)
    #expect(transport.calls.count == 7 && transport.calls[6].range == 108_192..<116_384)
    #expect(transport.running.count == 6 && transport.peak == 6)
    await hedge(fetcher, for: 0.4)
    #expect(transport.peak == 6)
  }

  /// After a lift every old connection is dead, not only the one whose bytes are missing first.
  @Test func aByteForTheSecondRequestReplacesAllSilentPieces() async throws {
    useSmallPieces()
    let file = try begun([0..<100_000])
    let fetcher = fetcher(file)
    await fetcher.start()
    await hedge(fetcher, for: 5.5)
    #expect(transport.running.count == 6)
    transport.respond { [original] in $0.answer(original) }
    transport.calls[4].answer(original)
    await clock.settle()
    #expect(transport.calls.prefix(6).allSatisfy { !$0.isRunning })
    for loser in transport.calls[0..<4] { loser.data(Data(repeating: 0xEE, count: 8_192)) }
    try await eventually("complete") { fetcher.state == .complete }
    #expect(try content(of: file) == original)
    #expect(await policy.mode(for: "feed.example.com") == .smallPieces)
  }

  /// The regular attempts after a lift: a later piece comes, the first one still hangs on a dead connection.
  @Test func aNewerPieceShowsThatTheSilentOnesAreDead() async throws {
    useSmallPieces()
    let fetcher = fetcher(try begun([0..<100_000]))
    await fetcher.start()
    await clock.settle()
    for call in transport.calls[1..<4] { call.answer(original) }  // makes room for newer ones
    await clock.advance(by: .seconds(3))
    #expect(transport.running.count == 4 && transport.calls[0].isRunning)
    let newer = transport.running[1]
    #expect(newer.range.lowerBound > 100_000)
    newer.answer(original)
    await clock.settle()
    #expect(!transport.calls[0].isRunning)
    #expect(starts.contains(100_000), "asked for anew")
  }

  /// Small pieces that none has passed yet, chosen because of the lift itself. A quick success must not confirm them for a minute.
  @Test func aSecondRequestThatWinsEndsUnprovenSmallPieces() async throws {
    policy.suspect("feed.example.com")
    let fetcher = fetcher(try begun([0..<100_000]))
    await fetcher.start()
    await hedge(fetcher, for: 2.5)
    transport.calls[4].answer(original)
    await clock.settle()
    #expect(await policy.mode(for: "feed.example.com") == .normal)
    #expect(transport.running.map(\.range.upperBound) == [Int64(Self.size)])
  }

  /// Nothing was dead: the first piece answers late, only its double is dropped.
  @Test func aSlowPieceIsNotReplaced() async throws {
    policy.suspect("feed.example.com")  // small pieces, and none has passed yet: one strike would end them
    let fetcher = fetcher(try begun([0..<100_000]))
    await fetcher.start()
    await hedge(fetcher, for: 3)
    #expect(transport.running.count == 5)
    transport.calls[0].head(total: Self.size)
    transport.calls[0].data(original[100_000..<101_000])
    await clock.settle()
    #expect(transport.running.count == 4)
    #expect(transport.calls.prefix(4).allSatisfy { $0.isRunning })
    #expect(await policy.mode(for: "feed.example.com") == .smallPieces)
  }

  @Test func theVerdictOfAnOutageStillEndsUnprovenSmallPieces() async throws {
    policy.suspect("feed.example.com")
    let fetcher = fetcher(try begun([0..<100_000]))
    await fetcher.start()
    await hedge(fetcher, for: 6)
    #expect(await policy.mode(for: "feed.example.com") == .normal)
  }

  // MARK: Stalls and sleep

  @Test func sixSecondsWithoutAByteAreAStall() async throws {
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await clock.advance(by: .seconds(5))
    transport.calls[0].answer(original, limit: 14_000)
    await clock.advance(by: .milliseconds(5_999))
    #expect(transport.calls[0].isRunning && fetcher.state == .running)
    await clock.advance(by: .milliseconds(1))
    #expect(!transport.calls[0].isRunning && fetcher.state == .waitingForNetwork)
    await clock.advance(by: .milliseconds(500))
    #expect(starts == [14_000])

    // Silent without a head: the second stall in a row.
    await clock.advance(by: .seconds(6))
    #expect(await policy.mode(for: "feed.example.com") == .smallPieces)
    await clock.advance(by: .milliseconds(1_000))
    #expect(starts == [14_000, 22_192, 30_384, 38_576])
  }

  /// A server under load: over 7 s for the handshake alone. Dropped after 6 s, no request would ever succeed.
  @Test(arguments: [7.4, 9, 12], [false, true]) func aVerySlowFirstByteIsWaitedFor(delay: Double, hedged: Bool) async throws {
    transport.respond { [original, clock] call in
      Task {
        try await clock.sleep(for: .seconds(delay))
        call.answer(original)
      }
    }
    let file = try begun()
    let fetcher = fetcher(file)
    await fetcher.start()
    for _ in 0..<60 where fetcher.state != .complete {
      await clock.advance(by: .milliseconds(500))
      if hedged { await fetcher.hedge() }
    }
    #expect(fetcher.state == .complete)
    #expect(clock.time <= .seconds(delay + 1))
    #expect(try content(of: file) == original)
  }

  @Test func onlyOneRequestIsPatientAndForFifteenSeconds() async throws {
    let fetcher = fetcher(try begun())
    network.set(TestNetwork.none)  // no stall counts, so no verdict ends it
    await fetcher.start()
    await clock.advance(by: .seconds(6.5))
    #expect(transport.running.map(\.time) == [.zero, .seconds(6.5)], "the next attempt comes as ever")
    await clock.advance(by: .seconds(6.2))
    #expect(transport.running.map(\.time) == [.zero], "the second one had its 6 s")
    await clock.advance(by: .seconds(2.4))
    #expect(!transport.calls[0].isRunning)
  }

  /// A request that brought bytes and fell silent is not slow to begin: its place is needed.
  @Test func aRequestThatHadBytesIsNotWaitedFor() async throws {
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await clock.settle()
    transport.calls[0].answer(original, limit: 70_000)
    await clock.advance(by: .seconds(6))
    #expect(transport.running.isEmpty)
  }

  @Test func aSleptAppAsksAgainAndBlamesNobody() async throws {
    let fetcher = fetcher(try begun())
    await fetcher.start()
    for round in 1...3 {
      await clock.jump(by: .seconds(600))
      #expect(transport.running.count == 1)
      #expect(transport.calls.count == round + 1)
    }
    #expect(await policy.mode(for: "feed.example.com") == .normal)
    #expect(fetcher.state == .running)
  }

  @Test func errorsOfTheAnswerAreNoStalls() async throws {
    let errors: [TransportError] = [.unknownLength, .encodedBody, .invalidContentRange, .notHTTP]
    transport.respond { call in call.finish(errors[Int.random(in: 0..<4)]) }
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await clock.advance(by: .seconds(4))
    #expect(transport.calls.map(\.time) == [0, 0.5, 1.5, 3.5].map { .seconds($0) })
    #expect(await policy.mode(for: "feed.example.com") == .normal)
  }

  @Test func stallsWithoutANetworkAreNotCounted() async throws {
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await clock.settle()
    network.set(TestNetwork.none)
    await clock.advance(by: .seconds(13))  // silent until 6 and 12.5
    #expect(transport.calls.count == 2)
    #expect(await policy.mode(for: "feed.example.com") == .normal)
  }

  @Test func twoFetchersSeeOneOutage() async throws {
    let other = Folder()
    let second = try other.file()
    try second.begin(
      RemoteInfo(total: Int64(Self.size), validator: "v1", mimeType: "audio/mpeg", acceptsRanges: true))
    let fetchers = [fetcher(try begun()), fetcher(second)]
    for fetcher in fetchers { await fetcher.start() }
    await clock.advance(by: .seconds(6))
    #expect(transport.calls.count == 2)
    #expect(await policy.mode(for: "feed.example.com") == .normal)
    await clock.advance(by: .milliseconds(500))
    #expect(transport.calls.map(\.range) == Array(repeating: 0..<2_000_000, count: 4))
  }

  @Test func seeksDoNotHideASilencedHost() async throws {
    let fetcher = fetcher(try begun())
    transport.respond { answerUnlessSilenced($0) }
    await fetcher.start()
    for seek in 1...2 {
      await clock.advance(by: .seconds(5))
      await fetcher.setDemands(demand(Int64(seek) * 500_000, seq: seek))
    }
    #expect(await policy.mode(for: "feed.example.com") == .smallPieces)
  }

  @Test func quickSeeksAreNoStalls() async throws {
    let fetcher = fetcher(try begun())
    await fetcher.start()
    for seek in 1...5 {
      await clock.advance(by: .milliseconds(2_900))
      await fetcher.setDemands(demand(Int64(seek) * 300_000, seq: seek))
    }
    #expect(await policy.mode(for: "feed.example.com") == .normal)
  }

  /// Every connection is silent, but the system still reports a network.
  @Test func aLiftCostsAGoodHostTenSeconds() async throws {
    let fetcher = fetcher(try begun([0..<1_100_000]))
    await fetcher.start()
    await clock.advance(by: .seconds(13.5))
    #expect(await policy.mode(for: "feed.example.com") == .smallPieces)
    transport.running.first?.answer(original)
    await clock.settle()
    transport.respond { [original] in if $0.range.count > 8_192 { $0.answer(original) } }
    later.add(8)
    await clock.advance(by: .seconds(1))
    #expect(await policy.mode(for: "feed.example.com") == .smallPieces && transport.running.count == 4)
    await clock.advance(by: .seconds(1))
    #expect(fetcher.state == .complete)
    #expect(await policy.mode(for: "feed.example.com") == .normal)
  }

  /// 1 MB ahead would never come on a line that is hardly faster than the sound.
  /// Without a known speed it does need that.
  @Test(arguments: [(150_000, 16_000.0, false), (170_000, 16_000, true), (1_000_000, nil, false), (1 << 20, nil, true)])
  func aWeakVerdictNeedsTenSecondsOfSoundForItsTrial(
    ahead: Int, bytesPerSecond: Double?, isTried: Bool
  ) async throws {
    policy.suspect("feed.example.com")
    policy.record(host: "feed.example.com", mode: .smallPieces, outcome: .succeeded, received: 8_192, sent: policy.date)
    later.add(11)
    let fetcher = fetcher(try begun([0..<ahead]))
    await fetcher.setPlayhead(0, bytesPerSecond: bytesPerSecond)
    await fetcher.start()
    await clock.settle()
    #expect(transport.running.contains { $0.range.count > 8_192 } == isTried)
    #expect(transport.running.count == (isTried ? 1 : 4))
  }

  /// Seen with the real player: the next outage reset the trial, and small pieces stayed until the end of the run.
  @Test func aTrialEndedByAnErrorIsRepeatedSoon() async throws {
    let (fetcher, trial) = try await onTrial(try begun([0..<170_000]))
    give(trial, 23_808)
    trial.fail()
    await clock.settle()

    await clock.advance(by: .seconds(1))
    #expect(transport.running.count == 4 && transport.running.allSatisfy { $0.range.count <= 8_192 }, "not at once")
    let asked = transport.calls.count
    later.add(11)
    transport.respond { [original] in $0.answer(original) }
    for piece in transport.running { piece.answer(original) }
    await clock.settle()
    #expect(transport.calls.dropFirst(asked).contains { $0.range.count > 8_192 })
    #expect(await policy.mode(for: "feed.example.com") == .normal)
    #expect(fetcher.state == .complete)
  }

  private func onTrial(_ file: EpisodeFile) async throws -> (Fetcher, ScriptedTransport.Call) {
    policy.suspect("feed.example.com")
    policy.record(host: "feed.example.com", mode: .smallPieces, outcome: .succeeded, received: 8_192, sent: policy.date)
    later.add(11)
    let fetcher = await shortOfSound(file)
    return (fetcher, try #require(transport.running.first { $0.range.count > 8_192 }))
  }

  /// It would hold the player for minutes: bytes come, so it is no stall, and the pieces wait for it.
  @Test func aTrialThatCrawlsEndsWhenSoundIsShort() async throws {
    let (fetcher, trial) = try await onTrial(try begun([0..<170_000]))
    await fetcher.setDemands(demand(170_000))
    await fetcher.setPlayhead(100_000)
    await play(fetcher, for: 4) { _ in 2_000 }
    #expect(trial.isRunning && transport.running.count == 1)
    await play(fetcher, for: 0.5) { _ in 2_000 }
    #expect(!trial.isRunning && transport.running.count == 4)
    #expect(transport.running.allSatisfy { $0.range.count <= 8_192 })
    #expect(policy.isWeak("feed.example.com") && !policy.isTrialDue(for: "feed.example.com"))
  }

  /// We end them ourselves, and nobody cut them, wherever they stood: not to be taken for a network that cuts with an error.
  @Test func trialsThatCrawlDoNotCloseTheHost() async throws {
    let (fetcher, _) = try await onTrial(try begun([0..<170_000]))
    for round in 1...2 {
      await fetcher.setPlayhead(100_000)
      let trial = try #require(transport.running.first { $0.range.count > 8_192 }, "round \(round)")
      await play(fetcher, for: 4.5) { _ in 2_000 }
      #expect(!trial.isRunning && HostPolicy.cut.contains(Int64(trial.given)))
      #expect(policy.isWeak("feed.example.com"))
      later.add(11)
      await fetcher.setPlayhead(0)
      await clock.settle()
    }
  }

  /// A trial of a proven verdict brought more than 64 KB and still did not end the small pieces. After it come several connections
  /// a second, and none may be of the usual kind.
  @Test(arguments: [false, true]) func afterATrialThatDidNotPassNoneIsOfTheUsualKind(jumps: Bool) async throws {
    let host = "feed.example.com"
    for _ in 0..<2 { policy.record(host: host, mode: .normal, outcome: .stalled, received: 14_000, sent: policy.date) }
    policy.record(host: host, mode: .smallPieces, outcome: .succeeded, received: 8_192, sent: policy.date)
    later.add(61)
    let fetcher = await shortOfSound(try begun([0..<1_100_000]))
    let trial = try #require(transport.running.first { $0.range.count > 8_192 })
    #expect(!policy.isWeak(host))
    give(trial, 100_000)
    await clock.settle()
    if jumps { await jump(fetcher, to: 1_600_000) } else { await clock.advance(by: .seconds(7)) }
    transport.respond { answerUnlessSilenced($0) }
    for piece in transport.running { answerUnlessSilenced(piece) }
    await clock.settle()
    #expect(!trial.isRunning && transport.calls.count > 40)
    #expect(await policy.mode(for: host) == .smallPieces)
    #expect(usual.isEmpty)
  }

  /// That is what a silencing network does, so it has to count as a stall also while sound is short.
  @Test func aTrialThatFallsSilentStillClosesTheHost() async throws {
    let (fetcher, _) = try await onTrial(try begun([0..<170_000]))
    await fetcher.setPlayhead(100_000)
    await play(fetcher, for: 7) { $0.range.count > 8_192 && $0.given == 0 ? 14_000 : 0 }
    #expect(!policy.isWeak("feed.example.com"))
    #expect(await policy.mode(for: "feed.example.com") == .smallPieces)
  }

  /// A jump ends a trial. What that has brought by then counts.
  @Test(arguments: [(20_000, false), (65_536, true)]) func aJumpDuringATrial(received: Int, hasPassed: Bool) async throws {
    let (fetcher, trial) = try await onTrial(try begun([0..<170_000]))
    give(trial, received)
    await clock.settle()
    #expect(await policy.mode(for: "feed.example.com") == (hasPassed ? .normal : .smallPieces), "at once")
    await fetcher.setDemands(demand(1_500_000))
    await clock.settle()
    #expect(!trial.isRunning && transport.running.count == (hasPassed ? 1 : 4))
    #expect(starts.first == 1_500_000 && policy.isWeak("feed.example.com") == !hasPassed)
  }

  // MARK: A slow connection beside fast ones

  /// Every half second each running request gets so many bytes, and the controller asks for help.
  private func play(_ fetcher: Fetcher, for seconds: Double, _ bytes: (ScriptedTransport.Call) -> Int) async {
    for _ in 0..<Int(seconds * 2) {
      await clock.advance(by: .milliseconds(500))
      for call in transport.running { give(call, bytes(call)) }
      await clock.settle()
      await fetcher.hedge()
    }
    await clock.settle()
  }

  private func give(_ call: ScriptedTransport.Call, _ count: Int) {
    let from = Int(call.range.lowerBound) + call.given, count = min(count, Int(call.range.upperBound) - from)
    guard count > 0 else { return }
    if call.given == 0 { call.head(total: Self.size) }
    call.data(original[from..<from + count])
    call.given += count
    if from + count == Int(call.range.upperBound) { call.finish() }
  }

  private func shortOfSound(_ file: EpisodeFile) async -> Fetcher {
    let fetcher = fetcher(file)
    await fetcher.setPlayhead(0, bytesPerSecond: 16_000)
    await fetcher.start()
    await clock.settle()
    return fetcher
  }

  @Test func aSlowRequestGetsARivalAndLosesAgainstAFasterOne() async throws {
    let file = try begun()
    let fetcher = await shortOfSound(file)
    let old = transport.calls[0]
    await play(fetcher, for: 4) { _ in 500 }
    #expect(transport.calls.count == 1)
    await play(fetcher, for: 1) { _ in 500 }
    #expect(transport.calls.count == 2, "after 4 s of a sixteenth of what the sound needs")
    let rival = transport.calls[1]
    #expect(rival.range.lowerBound == 4_500, "where the old one stood then")

    // Its first bytes prove nothing. Both go on.
    give(rival, 100)
    give(old, 500)
    await clock.settle()
    #expect(old.isRunning && rival.isRunning)
    #expect(file.ranges.contiguous(from: 0) == Int64(old.given))
    give(rival, 3_400)
    await clock.settle()
    #expect(old.isRunning, "not enough to tell")
    give(rival, 200)
    await clock.settle()
    #expect(!old.isRunning && rival.isRunning)
    #expect(await policy.mode(for: "feed.example.com") == .normal)
    give(rival, Self.size)
    try await eventually("complete") { fetcher.state == .complete }
    #expect(try content(of: file) == original)
  }

  /// It crawled and then fell silent, as on a slow line of a silencing network. The rival must not hide that.
  @Test func aRivalThatWinsAgainstASilentRequestCountsItsStall() async throws {
    let fetcher = await shortOfSound(try begun())
    await play(fetcher, for: 5) { _ in 2_000 }
    #expect(transport.calls.count == 2)
    let old = transport.calls[0], rival = transport.calls[1]
    await play(fetcher, for: 3) { _ in 0 }
    #expect(old.isRunning && rival.isRunning)
    give(rival, 14_000)
    await clock.settle()
    #expect(!old.isRunning && rival.isRunning)
    // So the next one is the second.
    policy.record(host: "feed.example.com", mode: .normal, outcome: .stalled, received: 14_000, sent: policy.date)
    #expect(await policy.mode(for: "feed.example.com") == .smallPieces)
  }

  /// The line itself is slow, and all share it: no try helps. They become rare, and the old request keeps what it has.
  @Test func onASlowLineRivalsGiveUpAndComeSeldom() async throws {
    let file = try begun()
    let fetcher = await shortOfSound(file)
    await play(fetcher, for: 130) { _ in 2_000 / self.transport.running.count }
    #expect(transport.calls[0].isRunning)
    let tries = transport.calls.dropFirst().map { $0.time / .seconds(1) }
    #expect(tries.count == 4, "\(tries)")
    #expect(zip(tries, tries.dropFirst()).map { $1 - $0 }.elementsEqual([15, 30, 60]) { $0 >= $1 && $0 < $1 + 5 }, "\(tries)")
    #expect(transport.peak == 2 && transport.running.count == 1)
    // A rival takes half of the line for 5 s at most.
    #expect(file.ranges.contiguous(from: 0) > 130 * 4_000 * 9 / 10)
  }

  @Test(arguments: [4_000, 8_000]) func aRequestThatBringsHalfOfWhatIsNeededHasNoRival(bytes: Int) async throws {
    let fetcher = await shortOfSound(try begun())
    await play(fetcher, for: 40) { _ in bytes + 100 }
    #expect(transport.calls.count == 1)
  }

  /// The pause begins at 15 s again, also if the line brings only two thirds of what the sound needs afterwards.
  @Test func aRivalThatHelpedIsNotHeldAgainstTheNext() async throws {
    let fetcher = await shortOfSound(try begun())
    for round in 1...3 {
      let slow = transport.running[0], start = clock.time
      await play(fetcher, for: 21) { $0 === slow ? 500 : 5_000 }
      #expect(transport.calls.count == round + 1 && !slow.isRunning)
      #expect(transport.calls[round].time - start < .seconds(9), "round \(round)")
    }
  }

  /// It fails, is refused, or never begins: nothing changes for the old one.
  @Test(arguments: [false, true]) func aRivalThatFailsChangesNothing(refused: Bool) async throws {
    let fetcher = await shortOfSound(try begun())
    await play(fetcher, for: 5) { _ in 500 }
    if refused { transport.calls[1].head(503, total: 0, retryAfter: 60) } else { transport.calls[1].fail() }
    await play(fetcher, for: 10) { _ in 500 }
    #expect(transport.calls.count == 2 && transport.calls[0].isRunning)
    transport.calls[0].fail()
    await clock.advance(by: .milliseconds(500))
    #expect(transport.calls.count == 3, "the first pause, not a longer one")
  }

  /// One small piece crawls and the three beside it are done: the listener waits for the one.
  @Test func aSlowPieceGetsARivalWithinTheLimit() async throws {
    useSmallPieces()
    let file = try begun([0..<100_000])
    let fetcher = await shortOfSound(file)
    let slow = transport.calls[0]
    await play(fetcher, for: 5) { slow.range.contains($0.range.lowerBound) ? 50 : 1_000 }
    #expect(slow.isRunning && transport.peak <= 6)
    let rival = try #require(transport.calls.dropFirst(4).first { slow.range.contains($0.range.lowerBound) })
    #expect(rival.range.count <= 8_192)
    give(rival, 8_192)
    await clock.settle()
    #expect(!slow.isRunning)
    #expect(file.ranges.contains(108_191))
    #expect(await policy.mode(for: "feed.example.com") == .smallPieces)
  }

  /// What follows is asked for by the next piece. Less than 4 KB may be left.
  @Test func aRivalAsksForNoMoreThanTheSlowPiece() async throws {
    useSmallPieces()
    let file = try begun([0..<100_000])
    let fetcher = await shortOfSound(file)
    let slow = transport.calls[0]
    // The piece behind it has no byte yet, so the hole is longer than the slow one.
    await play(fetcher, for: 5) {
      $0 === slow ? $0.given == 0 ? 5_000 : 50 : $0.range.lowerBound == slow.range.upperBound ? 0 : 1_000
    }
    let rival = try #require(transport.calls.dropFirst(4).first { slow.range.contains($0.range.lowerBound) })
    #expect(rival.range == 105_400..<108_192 && rival.request.isHostSuspected)
    give(rival, 2_792)
    await clock.settle()
    #expect(!slow.isRunning, "nothing is left for it")
    #expect(file.ranges.contains(108_191))
  }

  /// Dropped within 2.5 s of its last byte: a stall only where a silencing network cuts. Else it is a line with rare packets.
  @Test(arguments: [(2_000, true), (500, false)]) func aRivalThatWinsSoonCountsOnlyACut(bytes: Int, isStall: Bool) async throws {
    let fetcher = await shortOfSound(try begun())
    await play(fetcher, for: 4.5) { _ in bytes }
    #expect(transport.calls.count == 2 && transport.calls[1].request.isHostSuspected)
    await play(fetcher, for: 1) { [old = transport.calls[0]] in $0 === old ? 0 : 3_000 }
    #expect(!transport.calls[0].isRunning && transport.calls[1].isRunning)
    policy.record(host: "feed.example.com", mode: .normal, outcome: .stalled, received: 14_000, sent: policy.date)
    #expect(await policy.mode(for: "feed.example.com") == (isStall ? .smallPieces : .normal))
  }

  /// One node of the server knows no ranges. The old one is worth more than the whole file from 0.
  @Test func aWholeAnswerToARivalIsLeft() async throws {
    let file = try begun([0..<500_000])
    let fetcher = await shortOfSound(file)
    await play(fetcher, for: 5) { _ in 500 }
    transport.calls[1].head(200, total: Self.size)
    await clock.settle()
    #expect(transport.calls[0].isRunning && !transport.calls[1].isRunning)
    #expect(file.info?.acceptsRanges == true)

    // With the old one gone it is taken, and is then no rival with a time limit.
    let other = FetcherClockTests()
    let alone = await other.shortOfSound(try other.begun([0..<500_000]))
    await other.play(alone, for: 5) { _ in 500 }
    let rival = other.transport.calls[1]
    other.transport.calls[0].fail()
    await other.clock.settle()
    rival.head(200, total: Self.size)
    for part in 0..<10 {
      rival.data(original[part * 1_000..<(part + 1) * 1_000])
      await other.clock.advance(by: .seconds(1))
    }
    #expect(rival.isRunning && other.transport.running.count == 1)
  }

  /// A server under load takes over 7 s for the handshake. The rival waits as the patient one does: no stall, and no place taken.
  @Test func aRivalMayNeedLongToBegin() async throws {
    let fetcher = await shortOfSound(try begun())
    let old = transport.calls[0]
    await play(fetcher, for: 13) { $0 === old ? 500 : self.clock.time - $0.time >= .seconds(7.4) ? 9_000 : 0 }
    #expect(transport.calls.count == 2 && !old.isRunning && transport.calls[1].isRunning)
    policy.record(host: "feed.example.com", mode: .normal, outcome: .stalled, received: 14_000, sent: policy.date)
    #expect(await policy.mode(for: "feed.example.com") == .normal, "the first one")

    let other = FetcherClockTests()
    let never = await other.shortOfSound(try other.begun())
    await other.play(never, for: 10) { [calls = other.transport.calls] in $0 === calls[0] ? 500 : 0 }
    #expect(other.transport.running.count == 2)
    await other.hedge(never, for: 5.5)
    #expect(other.transport.running.count == 4, "and two more when all are silent")
    await other.hedge(never, for: 4)
    #expect(!other.transport.calls[1].isRunning, "15 s at most")
  }

  @Test(arguments: [false, true]) func theOldRequestIsOverFirst(fails: Bool) async throws {
    let file = try begun()
    let fetcher = await shortOfSound(file)
    await play(fetcher, for: 5) { _ in 500 }
    let old = transport.calls[0], rival = transport.calls[1]
    guard fails else {
      give(old, Self.size)
      try await eventually("complete") { fetcher.state == .complete }
      await clock.settle()
      #expect(!rival.isRunning)
      return #expect(try content(of: file) == original)
    }
    old.fail()
    await clock.settle()
    give(rival, 100)
    await clock.settle()
    await play(fetcher, for: 7) { _ in 9_000 }
    #expect(rival.isRunning && transport.calls.count == 2, "it is the regular one now, without a limit")
  }

  /// What one server asked for does not hold on the next network.
  @Test func anotherNetworkEndsThePauseOfSecondRequests() async throws {
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await hedge(fetcher, for: 2.5)
    transport.calls[1].head(503, total: 0, retryAfter: 60)
    await clock.settle()
    await hedge(fetcher, for: 3)
    #expect(transport.calls.count == 2)
    network.set(TestNetwork.cellular)
    await clock.settle()
    #expect(transport.calls.count == 3)
    await hedge(fetcher, for: 2.5)
    #expect(transport.calls.count == 4 && transport.running.count == 2)
  }

  private func jump(_ fetcher: Fetcher, to place: Int64, seq: Int = 1) async {
    await fetcher.setDemands(demand(place, seq: seq))
    await fetcher.setPlayhead(place)
    await clock.settle()
  }

  @Test func aJumpOrAnotherNetworkEndsBoth() async throws {
    let fetcher = await shortOfSound(try begun())
    await play(fetcher, for: 5) { _ in 500 }
    await jump(fetcher, to: 1_000_000)
    #expect(starts == [1_000_000])
    await play(fetcher, for: 16) { _ in 500 }
    #expect(transport.running.count == 2)
    network.set(TestNetwork.cellular)
    await clock.settle()
    #expect(transport.running.count == 1)
    #expect(await policy.mode(for: "feed.example.com") == .normal)
  }

  enum Relief: CaseIterable { case fullSpeed, enoughSound, otherNetwork }

  /// The long pause belongs to the bad time before.
  @Test(arguments: Relief.allCases) func afterAGoodTimeRivalsComeSoonAgain(relief: Relief) async throws {
    let fetcher = await shortOfSound(try begun())
    await play(fetcher, for: 59) { _ in 2_000 / self.transport.running.count }
    #expect(transport.calls.count == 4 && transport.running.count == 1, "the next one would come at 112 s")
    if relief == .otherNetwork { network.set(TestNetwork.cellular) }
    if relief == .fullSpeed { await play(fetcher, for: 16) { _ in 9_000 } }
    if relief == .enoughSound {
      // The controller does not ask then.
      for _ in 0..<16 {
        await clock.advance(by: .seconds(1))
        for call in transport.running { give(call, 9_000) }
      }
    }
    await clock.settle()
    let start = clock.time, before = transport.calls.count
    await play(fetcher, for: 9) { _ in 500 }
    let next = try #require(transport.calls.dropFirst(before).first)
    #expect(next.time - start < .seconds(9))
  }

  /// Else the time without calls, or the way back, would pass for slow.
  @Test func theMeasurementBeginsAnew() async throws {
    let fetcher = await shortOfSound(try begun())
    await play(fetcher, for: 2) { _ in 8_000 }
    for _ in 0..<10 {
      await clock.advance(by: .seconds(1))
      give(transport.calls[0], 100)
    }
    await clock.settle()
    await play(fetcher, for: 5) { _ in 8_000 }
    #expect(transport.calls.count == 1)

    await jump(fetcher, to: 1_500_000)
    await play(fetcher, for: 5) { _ in 8_000 }
    await jump(fetcher, to: 500_000, seq: 2)
    await play(fetcher, for: 5) { _ in 8_000 }
    #expect(transport.calls.count == 3)
  }

  // MARK: Final URL

  @Test(arguments: [false, true]) func aDeadFinalURLSendsBackToTheSource(small: Bool) async throws {
    if small { useSmallPieces() }
    let file = try begun()
    let fetcher = fetcher(file)
    await fetcher.start()
    await clock.settle()
    transport.calls[0].answer(original, limit: 1_000, finalURL: Self.final)
    await clock.settle()
    let node = URL(string: "https://node.example.com/b.mp3")!
    transport.respond { [original] call in
      if call.request.url == Self.final { call.fail(.cannotConnectToHost) } else { call.answer(original, finalURL: node) }
    }
    for call in transport.running { call.fail() }
    await clock.advance(by: .seconds(10))
    try await eventually("complete") { fetcher.state == .complete }
    #expect(try content(of: file) == original)
    if small {
      #expect(transport.calls.last?.request.url == node, "the head from the source names the new one")
    } else {
      #expect(transport.calls.map(\.request.url) == [Self.url, Self.final, Self.url])
    }
  }

  @Test func aSilentFinalURLSendsBackToTheSource() async throws {
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await clock.settle()
    transport.calls[0].answer(original, limit: 100_000, finalURL: Self.final)
    await clock.advance(by: .seconds(6.5))
    #expect(transport.running.map(\.request.url) == [Self.final])
    await clock.advance(by: .seconds(7))
    #expect(transport.running.map(\.request.url) == [Self.final, Self.url], "the final one may still be slow")
    await clock.advance(by: .seconds(9))
    #expect(!transport.calls[1].isRunning)
  }

  /// What an earlier run of the app has left: 100 KB that came from the final URL.
  private func fromEarlierRun() throws -> EpisodeFile {
    do {
      let file = try begun([0..<100_000])
      file.finalURL = Self.final
      try file.flush()
    }
    return try folder.file()
  }

  @Test func afterARestartTheFinalURLGoesFirst() async throws {
    do {
      let file = try begun()
      let fetcher = fetcher(file)
      await fetcher.start()
      await clock.settle()
      transport.calls[0].answer(original, limit: 100_000, finalURL: Self.final)
      await clock.settle()
      await fetcher.stop()
      try file.flush()
      try folder.withMap { #expect($0.contains("cdn.example.com")) }
    }
    let file = try folder.file()
    let fetcher = fetcher(file, Source { _ in throw URLError(.unknown) })
    await fetcher.start()
    await clock.settle()
    #expect(transport.calls.map(\.request.url) == [Self.url, Self.final])
    #expect(starts == [100_000])
    transport.calls[1].answer(original)
    try await eventually("complete") { fetcher.state == .complete }
    #expect(try content(of: file) == original)
  }

  @Test func withoutBytesTheSourceGoesFirst() async throws {
    let file = try begun()
    file.finalURL = Self.final
    let fetcher = fetcher(file)
    await fetcher.start()
    await clock.settle()
    #expect(transport.calls.map(\.request.url) == [Self.url])
  }

  /// The final URL of the last run has expired: one more trip, and nothing is lost.
  @Test func aRefusedFinalURLOfAnEarlierRunSendsToTheSource() async throws {
    let file = try fromEarlierRun()
    transport.respond { [original] call in
      if call.request.url == Self.final { call.head(403, total: 0) } else { call.answer(original) }
    }
    let fetcher = fetcher(file)
    await fetcher.start()
    await clock.settle()
    try await eventually("complete") { fetcher.state == .complete }
    #expect(transport.calls.map(\.request.url) == [Self.final, Self.url] && transport.calls[1].time == .zero)
    #expect(try content(of: file) == original && file.version == 0 && file.finalURL == nil)
  }

  @Test func aSilentFinalURLCostsTheListenerASecond() async throws {
    let file = try fromEarlierRun()
    let node = URL(string: "https://node.example.com/b.mp3")!
    transport.respond { [original] call in
      if call.request.url == Self.url { call.answer(original, limit: 50_000, finalURL: node) }
    }
    let fetcher = fetcher(file)
    await fetcher.start()
    await hedge(fetcher, for: 1)
    #expect(transport.calls.map(\.request.url) == [Self.final, Self.url])
    #expect(transport.calls.map(\.time) == [.zero, .seconds(1)])
    #expect(transport.running.map(\.request.url) == [Self.url], "the first byte has won")
    #expect(file.ranges.ranges == [0..<150_000] && file.version == 0 && file.finalURL == node)
    #expect(await policy.mode(for: "cdn.example.com") == .normal)
  }

  @Test func aSilentSourceIsNotWaitedForWhereTheFinalURLIsKnown() async throws {
    let file = try fromEarlierRun()
    let fetcher = fetcher(file)
    await fetcher.start()
    await clock.settle()
    transport.calls[0].fail()
    await hedge(fetcher, for: 0.5)
    #expect(transport.calls.map(\.request.url) == [Self.final, Self.url])
    transport.respond { [original] in $0.answer(original, limit: 50_000) }
    await hedge(fetcher, for: 1)
    #expect(transport.calls.map(\.time) == [0, 0.5, 1.5].map { .seconds($0) })
    #expect(transport.running.map(\.request.url) == [Self.final] && file.ranges.ranges == [0..<150_000])
  }

  /// In an outage both are silent: the other way gets one request beside each regular one, and the limit holds.
  @Test func theOtherWayIsAskedOnceForEachAttempt() async throws {
    let fetcher = fetcher(try fromEarlierRun())
    await fetcher.start()
    await hedge(fetcher, for: 6)
    #expect(transport.calls.map(\.time) == [0, 1, 3.5].map { .seconds($0) })
    #expect(transport.calls.map(\.request.url) == [Self.final, Self.url, Self.final])
    await hedge(fetcher, for: 6)
    #expect(transport.peak == 4, "three and the patient one")
  }

  @Test func theFirstPlayAsksNobodyElse() async throws {
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await hedge(fetcher, for: 2)
    #expect(transport.calls.count == 1)
  }

  /// A listener with enough sound costs the source nothing.
  @Test func withoutNeedTheOtherWayIsNotAsked() async throws {
    let asked = Room(false)
    let fetcher = fetcher(
      try fromEarlierRun(),
      Source { _ in
        asked.isFull = true
        return Self.url
      })
    await fetcher.start()
    await clock.advance(by: .seconds(5))
    #expect(transport.calls.count == 1 && !asked.isFull)
  }

  @Test func piecesDoNotAskTheOtherWay() async throws {
    useSmallPieces("cdn.example.com")
    let fetcher = fetcher(try fromEarlierRun())
    await fetcher.start()
    await hedge(fetcher, for: 2)
    #expect(transport.calls.count == 4)
    #expect(transport.calls.allSatisfy { $0.request.url == Self.final && $0.range.count == 8_192 })
  }

  /// The source leads to a mirror with another version: the question stays with the regular request.
  @Test(arguments: [200, 206, 404, 503]) func anotherAnswerOfTheOtherWayChangesNothing(status: Int) async throws {
    let file = try fromEarlierRun()
    let fetcher = fetcher(file)
    await fetcher.start()
    await hedge(fetcher, for: 1)
    let (first, second) = (transport.calls[0], transport.calls[1])
    second.head(status, total: Self.size, validator: "v2", finalURL: URL(string: "https://node.example.com/b.mp3")!)
    second.data(Data(repeating: 0xEE, count: 5_000))
    await clock.settle()
    #expect(first.isRunning && !second.isRunning)
    #expect(file.version == 0 && file.ranges.ranges == [0..<100_000] && file.finalURL == Self.final)
    await hedge(fetcher, for: 2)
    #expect(transport.calls.count == 2)
    first.answer(original)
    try await eventually("complete") { fetcher.state == .complete }
    #expect(try content(of: file) == original)
  }

  /// A source that cannot name its URL costs no pause and no attempt.
  @Test(arguments: [false, true]) func aSourceWithoutAURLDoesNotCount(hangs: Bool) async throws {
    let source = Source { _ in
      if hangs { try await Task.sleep(for: .seconds(600)) }
      throw URLError(.unknown)
    }
    let file = try fromEarlierRun()
    let fetcher = fetcher(file, source)
    await fetcher.start()
    await hedge(fetcher, for: 3)
    #expect(transport.calls.map(\.time) == [0, 2.5].map { .seconds($0) })
    #expect(transport.calls.allSatisfy { $0.request.url == Self.final })
    transport.calls[1].answer(original)
    try await eventually("complete") { fetcher.state == .complete }
    #expect(try content(of: file) == original)
  }

  /// Both ways lead to a host that is silenced: the verdict must not wait much longer than without the other way.
  @Test func theOtherWayDoesNotHideASilencedHost() async throws {
    let file = try fromEarlierRun()
    transport.respond { [original] call in
      call.answer(original, limit: call.range.count > 14_000 ? 14_000 : nil, finalURL: Self.final)
    }
    let fetcher = fetcher(file)
    await fetcher.start()
    await hedge(fetcher, for: 10)
    let piece = try #require(transport.calls.first { $0.range.count == 8_192 })
    #expect(piece.time <= .seconds(9))
    print("silenced host behind a known redirect: first small piece after \(piece.time)")
  }

  /// The host is known to be silenced on this network, but the system names the network only after the first request.
  @Test func aRecalledVerdictTurnsARunningRequestIntoPieces() async throws {
    let hosts = folder.url.appending(path: "hosts.json")
    do {
      let policy = HostPolicyStore(file: hosts, saveDelay: 0) { Date() }
      policy.observe(TestNetwork.home)
      for _ in 0..<2 {
        policy.record(host: "feed.example.com", mode: .normal, outcome: .stalled, received: 14_000, sent: policy.date)
      }
      policy.record(host: "feed.example.com", mode: .smallPieces, outcome: .succeeded, received: 8_192, sent: policy.date)
      try await eventually("saved") { FileManager.default.fileExists(atPath: hosts.path) }
    }
    let network = TestNetwork(NetworkPath(isSatisfied: true, interfaces: ["wifi"]))
    let file = try begun()
    let fetcher = clock.watch(
      Fetcher(
        file: file, source: FeedAudioSource(id: id, url: Self.url), transport: transport, policy: HostPolicyStore(file: hosts),
        network: network, clock: clock))
    await fetcher.start()
    await clock.settle()
    #expect(transport.running.map(\.range.count) == [Self.size])
    network.set(TestNetwork.home)
    await clock.settle()
    #expect(transport.running.map(\.range.count) == [8_192, 8_192, 8_192, 8_192])
    #expect(transport.running.allSatisfy { $0.request.isHostSuspected })
  }

  /// Two mirrors with validators of their own, and a source that sends to them in turn. Each answer brings 200 KB at most and
  /// then stays open.
  private final class Mirrors: Sendable {
    struct State {
      var trips = 0
      var isDown = false
      var refusals = 0
      var isDead = false
      var content: Data
      var tag = ""
    }
    let state: Mutex<State>
    init(_ content: Data) { state = Mutex(State(content: content)) }

    func set(_ change: (inout sending State) -> Void) { state.withLock { change(&$0) } }

    func answer(_ call: ScriptedTransport.Call) {
      let isSource = call.request.url == FetcherClockTests.url
      let (now, refuses) = state.withLock { state -> (State, Bool) in
        if state.isDown { return (state, false) }
        if isSource { state.trips += 1 }
        let refuses = !isSource && state.refusals > 0
        if refuses { state.refusals -= 1 }
        return (state, refuses)
      }
      if now.isDown || (now.isDead && !isSource) { return call.fail(.cannotConnectToHost) }
      if refuses { return call.head(403, total: 0) }
      let host = isSource ? "m\(now.trips % 2).example.com" : call.request.url.host()!
      let tag = host + now.tag
      let url = URL(string: "https://\(host)/a.mp3")!
      if let asked = call.request.ifRange, asked != tag {
        call.head(200, total: now.content.count, validator: tag, finalURL: url)
        call.data(now.content.prefix(200_000))
      } else {
        call.answer(now.content, limit: 200_000, validator: tag, finalURL: url)
        if call.range.count <= 200_000 { call.finish() }
      }
    }
  }

  @Test(arguments: [0.3, 2, 20], [false, true])
  func outagesWithTwoMirrorsDoNotWipeTheEpisode(outage: Double, reported: Bool) async throws {
    let mirrors = Mirrors(original)
    transport.respond { mirrors.answer($0) }
    let file = try folder.file()
    let fetcher = fetcher(file)
    await fetcher.start()
    await clock.settle()
    for _ in 0..<6 {
      mirrors.set { $0.isDown = true }
      if reported { network.set(TestNetwork.none) }
      for call in transport.running { call.fail() }
      await clock.advance(by: .seconds(outage))
      mirrors.set { $0.isDown = false }
      if reported { network.set(TestNetwork.home) }
      await clock.advance(by: .seconds(16))
      #expect(file.version == 0)
    }
    for _ in 0..<12 where fetcher.state != .complete {
      for call in transport.running { call.fail() }
      await clock.advance(by: .seconds(1))
    }
    #expect(fetcher.state == .complete && file.version == 0)
    #expect(try content(of: file) == original)
  }

  /// The outage begins right after the source has named the other mirror, and ends before the source is asked again.
  @Test func anOutageDuringTheQuestionDoesNotWipeTheEpisode() async throws {
    let mirrors = Mirrors(original)
    transport.respond { mirrors.answer($0) }
    let file = try folder.file()
    let fetcher = fetcher(file)
    await fetcher.start()
    await clock.settle()
    let there = file.ranges.byteCount
    let failures = Mutex(2)  // the retry, and the question after the answer of the source
    transport.respond { call in
      if call.request.url == Self.url {
        mirrors.set { $0.trips = 1 }  // always the other mirror
      } else if failures.withLock({ $0 -= 1; return $0 >= 0 }) {
        return call.fail()
      }
      mirrors.answer(call)
    }
    for call in transport.running { call.fail() }
    await clock.advance(by: .seconds(5))
    #expect(failures.withLock { $0 } < 0)
    #expect(file.version == 0 && file.ranges.byteCount > there)
  }

  @Test func oneRefusalOfTheFinalURLDoesNotWipeTheEpisode() async throws {
    let mirrors = Mirrors(original)
    transport.respond { mirrors.answer($0) }
    let file = try folder.file()
    let fetcher = fetcher(file)
    await fetcher.start()
    await clock.settle()
    for seek in 1...6 {
      mirrors.set { $0.refusals = 1 }
      await fetcher.setDemands(demand(Int64(seek) * 300_000, seq: seek))
      await clock.advance(by: .seconds(1))
    }
    #expect(file.version == 0)
    #expect(file.ranges.byteCount > 1_000_000)
  }

  /// The URL has expired for good; the source names a fresh one of the same file.
  @Test func anExpiredFinalURLIsReplaced() async throws {
    let file = try begun()
    let fetcher = fetcher(file)
    let fresh = URL(string: "https://cdn.example.com/b.mp3?token=3")!
    await fetcher.start()
    await clock.settle()
    transport.calls[0].answer(original, limit: 100_000, finalURL: Self.final)
    await clock.settle()
    transport.respond { [original] call in
      if call.request.url == Self.final { return call.head(403, total: 0) }
      call.answer(original, limit: 100_000, finalURL: fresh)
    }
    for round in 1...3 {
      for call in transport.running { call.fail() }
      await clock.advance(by: .milliseconds(500))
      #expect(file.ranges == ByteRanges([0..<Int64(round + 1) * 100_000]))
    }
    #expect(file.version == 0)
    #expect(transport.calls.map(\.request.url) == [Self.url, Self.final, Self.url, fresh, fresh])
  }

  @Test(arguments: [false, true]) func aDeadSourceDoesNotBlockTheFinalURL(refuses: Bool) async throws {
    let file = try begun()
    let fetcher = fetcher(file)
    await fetcher.start()
    await clock.settle()
    transport.calls[0].answer(original, limit: 100_000, finalURL: Self.final)
    await clock.settle()
    let isAlive = Room(false)
    transport.respond { [original] call in
      if call.request.url == Self.final, isAlive.isFull { return call.answer(original) }
      if call.request.url == Self.url, refuses { call.head(404, total: 0) } else { call.fail(.cannotConnectToHost) }
    }
    transport.running[0].fail()
    await clock.advance(by: .milliseconds(600))  // the final URL has failed once
    #expect(transport.calls.last?.request.url == Self.final)
    await fetcher.stop()
    isAlive.isFull = true
    await fetcher.start()
    await clock.advance(by: .seconds(5))
    #expect(fetcher.state == .complete)
    #expect(try content(of: file) == original)
  }

  @Test func goneOnlyAfterTheFinalURLHadItsTurn() async throws {
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await clock.settle()
    transport.calls[0].answer(original, limit: 1_000, finalURL: Self.final)
    await clock.settle()
    transport.respond { $0.head(404, total: 0) }
    transport.running[0].fail()
    await clock.advance(by: .seconds(1))
    #expect(fetcher.state == .gone)
    #expect(transport.calls.map(\.request.url) == [Self.url, Self.final, Self.url, Self.final, Self.url])
  }

  /// All mirrors have a new file. The old final URL says so itself, or it is dead and the source is believed.
  @Test(arguments: [false, true]) func aChangeIsNoticedThroughTheMirrors(finalIsDead: Bool) async throws {
    let new = bytes(900_000, seed: 9)
    let mirrors = Mirrors(original)
    transport.respond { mirrors.answer($0) }
    let file = try folder.file()
    let fetcher = fetcher(file)
    await fetcher.start()
    await clock.settle()
    mirrors.set {
      $0.content = new
      $0.tag = "-new"
      $0.isDead = finalIsDead
    }
    for call in transport.running { call.fail() }
    await clock.advance(by: .seconds(8))  // dead: asked at 0.5, 1.5 and 3.5 s, and the source once more at 7.5
    #expect(file.version == 1)
    mirrors.set { $0.isDead = false }
    for _ in 0..<12 where fetcher.state != .complete {
      for call in transport.running { call.fail() }
      await clock.advance(by: .seconds(2))
    }
    // With the final URL dead, the one byte of the question came from one new mirror and the rest from the other.
    #expect(fetcher.state == .complete && file.version == (finalIsDead ? 2 : 1))
    #expect(try content(of: file) == new)
  }

  /// Each trip through the source gives a final URL that never works alone, and a validator of its own.
  @Test(arguments: [false, true], [false, true])
  func finalURLsForOneUseStillDownload(small: Bool, isCut: Bool) async throws {
    if small {
      useSmallPieces()
      useSmallPieces("cdn.example.com")
    }
    let trips = Mutex(0)
    let stopsHalfway = Room(isCut)
    transport.respond { [original] call in
      guard call.request.url == Self.url else { return call.head(403, total: 0) }
      let trip = trips.withLock { trips -> Int in
        trips += 1
        return trips
      }
      let url = URL(string: "https://cdn.example.com/\(trip)")!
      // Nobody has the validator of another trip, so `If-Range` never matches.
      guard call.request.ifRange != nil else {
        return call.answer(original, validator: "t\(trip)", finalURL: url)
      }
      call.head(200, total: original.count, validator: "t\(trip)", finalURL: url)
      if stopsHalfway.isFull { return call.data(original.prefix(500_000)) }
      call.data(original)
      call.finish()
    }
    let file = try folder.file()
    let fetcher = fetcher(file)
    await fetcher.start()
    if isCut {
      await clock.advance(by: .seconds(3))
      #expect(file.ranges == ByteRanges([0..<500_000]))
      stopsHalfway.isFull = false
      for call in transport.running { call.fail() }
    }
    await clock.advance(by: .seconds(30))
    #expect(fetcher.state == .complete)
    #expect(try content(of: file) == original)
    #expect(transport.calls.count < 40)
  }

  @Test func anotherNodeDoesNotInheritTheModeOfTheDeadOne() async throws {
    useSmallPieces("cdn.example.com")
    let node = URL(string: "https://node.example.com/b.mp3")!
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await clock.settle()
    transport.calls[0].answer(original, limit: 100, finalURL: Self.final)
    await clock.settle()
    transport.respond { [original] call in
      if call.request.url == Self.final { return call.fail(.cannotConnectToHost) }
      call.answer(original, limit: 100, finalURL: node)
    }
    for call in transport.running { call.fail() }
    await clock.advance(by: .seconds(2))
    #expect(await fetcher.policyHost == "node.example.com")
    #expect(await policy.mode(for: "node.example.com") == .normal)
    #expect(transport.running.count == 1)
  }

  /// The source sends big requests to a silenced host and pieces to a good one, and the final URLs refuse.
  @Test func headsWithoutBytesArePaused() async throws {
    policy.useSmallPieces("b.example.com")
    policy.record(host: "c.example.com", mode: .normal, outcome: .succeeded, received: 70_000, sent: policy.date)
    let made = Mutex(0)
    transport.respond { call in
      let number = made.withLock { count -> Int in
        count += 1
        return count
      }
      guard number < 500 else { return }
      guard call.request.url == Self.url else { return call.head(403, total: 0) }
      let host = call.range.count > 8_192 ? "b" : "c"
      call.head(total: Self.size, finalURL: URL(string: "https://\(host).example.com/x.mp3")!)
    }
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await clock.advance(by: .seconds(3))
    #expect(transport.calls.count < 200)
  }

  // MARK: Small pieces

  @Test func aPieceThatEndsMakesRoomAndAStalledOneHoldsNobody() async throws {
    useSmallPieces()
    let file = try begun()
    let fetcher = fetcher(file)
    await fetcher.start()
    await clock.settle()
    #expect(starts == [0, 8_192, 16_384, 24_576])
    for step in 1...5 {
      transport.running[1].answer(original)
      await clock.advance(by: .milliseconds(500))
      #expect(starts.count == 4 && starts.first == 0)
      #expect(starts.last == Int64(3 + step) * 8_192)
    }
    // 2.5 s of silence of the first, while newer ones keep coming.
    transport.running[1].answer(original)
    await clock.settle()
    #expect(!transport.calls[0].isRunning)
    #expect(starts.contains(0), "asked again at once")
    #expect(fetcher.state == .running, "one silent piece is no wait for the network")
    #expect(transport.peak == 4)
    #expect(await policy.mode(for: "feed.example.com") == .smallPieces)
  }

  @Test func theBytesOfAPieceAreWrittenAsTheyCome() async throws {
    useSmallPieces()
    let file = try begun()
    let fetcher = fetcher(file)
    await fetcher.start()
    await clock.settle()
    transport.calls[0].answer(original, limit: 100)
    await clock.settle()
    #expect(file.ranges == ByteRanges([0..<100]))
  }

  @Test func aDemandTakesTheSlotsAtOnce() async throws {
    useSmallPieces()
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await clock.settle()
    await fetcher.setDemands(demand(1_000_000))
    await clock.settle()
    #expect(starts == [1_000_000, 1_008_192, 1_016_384, 1_024_576])
    // A demand that a piece is already bringing changes nothing.
    let made = transport.calls.count
    await fetcher.setDemands(demand(1_010_000, seq: 2))
    await clock.settle()
    #expect(transport.calls.count == made)
  }

  @Test func piecesGoStraightToTheFinalURLUntilItRefuses() async throws {
    useSmallPieces()
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await clock.settle()
    transport.calls[0].answer(original, finalURL: Self.final)
    await clock.settle()
    #expect(await fetcher.policyHost == "cdn.example.com")
    #expect(await policy.mode(for: "cdn.example.com") == .smallPieces, "learned under the first host")
    let direct = try #require(transport.running.last)
    #expect(direct.request.url == Self.final)
    direct.head(403, total: 0)
    await clock.settle()
    #expect(transport.running.last?.request.url == Self.url)
    #expect(transport.running.last?.range == direct.range)
    #expect(transport.running.count == 4)
  }

  @Test func theTrialRunsAloneAndEndsTheSmallPieces() async throws {
    useSmallPieces()
    later.add(700)
    let fetcher = fetcher(try begun([0..<1_048_570]))
    await fetcher.start()
    await clock.settle()
    #expect(transport.running.count == 4, "less than 1 MB ahead")
    transport.running[0].answer(original)
    await clock.settle()
    #expect(transport.running.map(\.range) == [1_056_762..<2_000_000])
    transport.running[0].answer(original, limit: 262_144)
    await clock.settle()
    #expect(await policy.mode(for: "feed.example.com") == .normal)
    #expect(transport.running.count == 1)
  }

  /// The player reads far ahead: it waits at the edge of the download long before the sound gets there.
  @Test func aReadAtTheEdgeNeitherPreventsNorEndsATrial() async throws {
    useSmallPieces()
    later.add(700)
    let fetcher = fetcher(try begun([0..<1_200_000]))
    await fetcher.setPlayhead(100_000)
    await fetcher.setDemands(demand(1_200_000))
    await fetcher.start()
    await clock.settle()
    #expect(transport.running.map(\.range) == [1_200_000..<2_000_000])
    transport.calls[0].answer(original, limit: 10_000)
    await clock.settle()
    await fetcher.setPlayhead(200_000)
    await fetcher.setDemands(demand(1_210_000, seq: 2))
    await clock.settle()
    #expect(transport.calls.count == 1 && transport.calls[0].isRunning)
  }

  @Test func aDemandWithoutSoundUpToItEndsATrial() async throws {
    useSmallPieces()
    later.add(700)
    let fetcher = fetcher(try begun([0..<1_100_000]))
    await fetcher.start()
    await clock.settle()
    #expect(transport.running.map(\.range) == [1_100_000..<2_000_000])
    await fetcher.setPlayhead(1_150_000)
    await fetcher.setDemands(demand(1_150_000))
    await clock.settle()
    #expect(starts == [1_150_000, 1_158_192, 1_166_384, 1_174_576])
  }

  @Test func lessThanAMegabyteOfSoundIsTooLittleForATrial() async throws {
    useSmallPieces()
    later.add(700)
    let fetcher = fetcher(try begun([0..<1_200_000]))
    await fetcher.setPlayhead(200_000)
    await fetcher.setDemands(demand(1_200_000))
    await fetcher.start()
    await clock.settle()
    #expect(transport.running.count == 4)
  }

  // A server without ranges starts from 0 again.
  @Test func aTrialDoesNotEndAWholeAnswer() async throws {
    useSmallPieces()
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await clock.settle()
    transport.calls[0].head(200, total: Self.size)
    transport.calls[0].data(original.prefix(1_400_000))
    await clock.settle()
    let made = transport.calls.count
    later.add(700)
    await clock.advance(by: .seconds(1))
    #expect(transport.calls[0].isRunning && transport.calls.count == made)
  }

  /// The player reports its next read only after the bytes of the last one: for a moment nobody seems to wait.
  @Test func aDueTrialDoesNotSilenceASeek() async throws {
    useSmallPieces()
    later.add(700)
    let file = try begun([0..<100_000])
    let fetcher = fetcher(file)
    await fetcher.setPlayhead(500_000)
    await fetcher.setDemands(demand(500_000))
    await fetcher.start()
    var answered: Set<Int> = []
    for seq in 2...110 {
      await clock.advance(by: .milliseconds(100))
      for (number, call) in transport.calls.enumerated()
      where call.isRunning && clock.time - call.time >= .milliseconds(300) && answered.insert(number).inserted {
        answerUnlessSilenced(call)
      }
      await clock.settle()
      await fetcher.setDemands(demand(500_000 + file.ranges.contiguous(from: 500_000), seq: seq))
      if seq == 11 { #expect(file.ranges.contiguous(from: 500_000) >= 65_536, "4 s of audio within 1 s") }
    }
    #expect(transport.calls.allSatisfy { $0.range.count <= 8_192 || $0.range.lowerBound >= 500_000 + 1_048_576 })
  }

  @Test func noTrialWhileThePlayerWaits() async throws {
    useSmallPieces()
    let fetcher = fetcher(try begun())
    await fetcher.setDemands(demand(500_000))
    later.add(700)
    await fetcher.start()
    await clock.settle()
    #expect(transport.running.count == 4)
  }

  @Test func fourSilentPiecesAreOneAttempt() async throws {
    policy.suspect("feed.example.com")
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await clock.advance(by: .seconds(6))
    #expect(await policy.mode(for: "feed.example.com") == .normal, "it was an outage")
    await clock.advance(by: .milliseconds(500))
    #expect(transport.running.map(\.range) == [0..<2_000_000])
    #expect(transport.calls.last?.time == .seconds(6.5))
  }

  // MARK: Demands

  @Test func aNearDemandWaitsAndAFarOneDoesNot() async throws {
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await clock.settle()
    transport.calls[0].answer(original, limit: 1_000)
    await clock.settle()
    await fetcher.setDemands(demand(1_000 + 262_144, seq: 1))
    await clock.settle()
    #expect(transport.calls.count == 1)
    await fetcher.setDemands(demand(1_001 + 262_144, seq: 2))
    await clock.settle()
    #expect(starts == [263_145] && transport.running.count == 1)
    await fetcher.setDemands(demand(5_000, seq: 3))
    await clock.settle()
    #expect(transport.running.map(\.range) == [5_000..<2_000_000])
  }

  @Test func aWholeAnswerIsKeptForAnyDemand() async throws {
    let fetcher = fetcher(try folder.file())
    await fetcher.start()
    await clock.settle()
    transport.calls[0].head(200, total: Self.size)
    transport.calls[0].data(original.prefix(1_000))
    await clock.settle()
    await fetcher.setDemands(demand(1_500_000))
    await clock.settle()
    #expect(transport.calls.count == 1 && transport.calls[0].isRunning)
  }

  @Test(arguments: [false, true]) func aChangedFileIsLeftOnceForAFarDemand(small: Bool) async throws {
    if small { useSmallPieces() }
    let new = bytes(Self.size, seed: 9)
    let file = try begun([0..<100_000])
    let fetcher = fetcher(file)
    transport.respond { call in
      if call.request.ifRange == "v2" { return call.answer(new, validator: "v2") }
      call.head(200, total: Self.size, validator: "v2")
      call.data(new.prefix(10_000))
    }
    await fetcher.setDemands(demand(1_500_000))
    await fetcher.start()
    await clock.settle()
    let first = try #require(transport.calls.first { $0.request.ifRange == "v2" })
    #expect(first.range.lowerBound == 1_500_000 && first.time == .zero)
    try await eventually("complete") { fetcher.state == .complete }
    #expect(file.version == 1)
    #expect(try content(of: file) == new)
    #expect(transport.peak <= 4)
  }

  @Test(arguments: [false, true]) func aNewVersionInEveryAnswerIsNotLeftForEver(small: Bool) async throws {
    if small { useSmallPieces() }
    let made = Mutex(0)
    transport.respond { [original] call in
      let number = made.withLock { count -> Int in
        count += 1
        return count
      }
      guard number < 500 else { return }
      call.head(200, total: Self.size, validator: "t\(number)")
      call.data(original.prefix(100_000))
    }
    let file = try begun([0..<100_000])
    let fetcher = fetcher(file)
    await fetcher.setDemands(demand(1_500_000))
    await fetcher.start()
    await clock.settle()
    #expect(file.version == 2)
    #expect(transport.running.count == 1)
  }

  @Test func aStray200DoesNotEndTheSmallPieces() async throws {
    useSmallPieces()
    let file = try begun()
    let fetcher = fetcher(file)
    await fetcher.start()
    await clock.settle()
    transport.calls[0].head(200, total: Self.size)
    transport.calls[0].data(original.prefix(14_000))
    await clock.settle()
    #expect(file.info?.acceptsRanges == false && transport.running.count == 1)
    transport.respond { [original] in if $0.range.count <= 14_000 { $0.answer(original) } }
    await clock.advance(by: .seconds(7))
    try await eventually("complete") { fetcher.state == .complete }
    #expect(try content(of: file) == original)
  }

  @Test func aServerKnownToHaveNoRangesIsNotAskedTwice() async throws {
    let file = try begun([0..<1_000])
    try file.begin(
      RemoteInfo(total: Int64(Self.size), validator: "v1", mimeType: "audio/mpeg", acceptsRanges: false))
    let fetcher = fetcher(file)
    await fetcher.start()
    await clock.settle()
    await fetcher.setDemands(demand(1_500_000))
    await clock.settle()
    #expect(transport.calls.count == 1 && transport.calls[0].isRunning, "no head yet")
  }

  @Test func anOlderReportIsIgnored() async throws {
    let fetcher = fetcher(try begun())
    await fetcher.start()
    await fetcher.setDemands(demand(1_000_000, seq: 1, load: 2))
    await fetcher.setDemands(demand(500_000, seq: 9, load: 1))
    await fetcher.setDemands(Demands(id: EpisodeID(rawValue: "other"), load: 3, seq: 1, offsets: [700_000]))
    await clock.settle()
    #expect(starts == [1_000_000])
  }

  @Test func aCancelledRequestNeverWrites() async throws {
    let file = try begun()
    let fetcher = fetcher(file)
    await fetcher.start()
    await clock.settle()
    let old = transport.calls[0]
    await fetcher.setDemands(demand(1_000_000))
    old.answer(original, limit: 5_000)
    await clock.settle()
    #expect(file.ranges == ByteRanges())
  }

  // MARK: Answers

  @Test func aFileThatIsNotTheStoredOneIsAskedForAgain() async throws {
    let new = bytes(Self.size, seed: 9)
    let file = try begun([0..<100_000])
    let fetcher = fetcher(file)
    await fetcher.start()
    await clock.settle()
    transport.calls[0].answer(new, limit: 1_000, validator: "v2")
    await clock.settle()
    #expect(file.version == 0 && file.ranges.byteCount == 100_000, "not written, nothing thrown away yet")
    transport.respond { $0.answer(new, validator: "v2") }
    await clock.advance(by: .seconds(1))
    #expect(transport.calls[1].range == 0..<1 && transport.calls[1].request.ifRange == nil)
    try await eventually("complete") { fetcher.state == .complete }
    #expect(file.version == 1)
    #expect(try content(of: file) == new)
  }

  @Test func a416AsksWhatTheFileIsNow() async throws {
    let short = original.prefix(50_000)
    let file = try begun([0..<100_000])
    let fetcher = fetcher(file)
    await fetcher.start()
    await clock.settle()
    transport.calls[0].head(416, total: 50_000)
    transport.respond { $0.answer(Data(short), validator: "v2") }
    await clock.advance(by: .seconds(1))
    try await eventually("complete") { fetcher.state == .complete }
    #expect(try content(of: file) == short)
  }

  @Test func aRefusedURLIsRefreshedOnceThenGone() async throws {
    let asked = Room(false)
    let fresh = URL(string: "https://feed.example.com/fresh.mp3")!
    let source = Source { refresh in
      if refresh { asked.isFull = true }
      return refresh ? fresh : Self.url
    }
    let fetcher = fetcher(try begun(), source)
    await fetcher.start()
    await clock.settle()
    transport.calls[0].head(403, total: 0)
    await clock.settle()
    #expect(asked.isFull)
    #expect(transport.running.map(\.request.url) == [fresh])
    transport.running[0].head(404, total: 0)
    await clock.settle()
    #expect(fetcher.state == .gone && transport.running.isEmpty)

    network.set(TestNetwork.none)
    network.set(TestNetwork.home)
    await clock.advance(by: .seconds(60))
    #expect(fetcher.state == .gone, "the same network says the same")
    network.set(TestNetwork.cellular)
    await clock.settle()
    #expect(fetcher.state == .running && transport.running.count == 1)
  }

  /// The key to the server of the listener may run out many times before a byte comes for the episode.
  @Test func aKeyThatRanOutTakesNoEpisodeAway() async throws {
    let url = URL(string: "audiobookshelf://file/item/1")!
    let hasKey = Room(true)
    let source = Source { refresh in
      if refresh, !hasKey.isFull { throw URLError(.userAuthenticationRequired) }
      return url
    }
    let original = bytes(50_000)
    let file = try folder.file()
    let fetcher = fetcher(file, source)
    transport.respond { $0.head(401, total: 0) }
    await fetcher.start()
    await clock.settle()
    #expect(transport.calls.count == 2, "the first refusal is worth a new key at once")
    await clock.advance(by: .seconds(120))
    #expect(fetcher.state == .waitingForNetwork)
    #expect((5...30).contains(transport.calls.count), "with pauses: \(transport.calls.count)")

    // Without a login there is nothing to ask with.
    hasKey.isFull = false
    await clock.advance(by: .seconds(30))
    let made = transport.calls.count
    await clock.advance(by: .seconds(120))
    #expect(fetcher.state == .waitingForNetwork && transport.calls.count == made)

    hasKey.isFull = true
    transport.respond { $0.answer(original) }
    await clock.advance(by: .seconds(20))
    try await eventually("complete") { fetcher.state == .complete }
    #expect(try content(of: file) == original && file.finalURL == nil)
  }

  /// But what the server does not have, or not for this listener, is gone.
  @Test(arguments: [403, 404]) func whatTheServerDoesNotGiveIsGone(status: Int) async throws {
    let url = URL(string: "audiobookshelf://file/item/1")!
    let fetcher = fetcher(try folder.file(), Source { _ in url })
    transport.respond { $0.head(status, total: 0) }
    await fetcher.start()
    await clock.settle()
    #expect(fetcher.state == .gone && transport.calls.count == 2)
  }

  @Test func startLeavesGone() async throws {
    let fetcher = fetcher(try begun())
    transport.respond { $0.head(410, total: 0) }
    await fetcher.start()
    await clock.settle()
    #expect(fetcher.state == .gone)
    transport.respond(nil)
    await fetcher.start()
    await clock.settle()
    #expect(fetcher.state == .running && transport.running.count == 1)
  }

  // MARK: Life cycle

  @Test func stopThenStartLeavesOneRun() async throws {
    let fetcher = fetcher(try begun())
    for _ in 0..<5 {
      await fetcher.start()
      await fetcher.stop()
    }
    await fetcher.start()
    await fetcher.start()
    await clock.settle()
    #expect(transport.running.count == 1)
    transport.running[0].fail()
    await clock.advance(by: .seconds(1))
    #expect(transport.running.count == 1)
    await fetcher.stop()
    let made = transport.calls.count
    await clock.advance(by: .seconds(60))
    #expect(transport.running.isEmpty && transport.calls.count == made && fetcher.state == .idle)
  }

  @Test func droppingTheFetcherEndsItsRequests() async throws {
    var fetcher: Fetcher? = fetcher(try begun())
    await fetcher?.start()
    await clock.settle()
    #expect(transport.running.count == 1)
    fetcher = nil
    try await eventually("the request ends") { transport.running.isEmpty }
  }

  @Test func everySubscriberGetsTheCurrentStateAndTheLastOne() async throws {
    let fetcher = fetcher(try begun([0..<1_990_000]))
    let early = fetcher.states()
    await fetcher.start()
    let late = fetcher.states()
    await clock.settle()
    transport.calls[0].answer(original)
    try await eventually("complete") { fetcher.state == .complete }
    var seen: [Fetcher.State] = []
    for await state in early {
      seen.append(state)
      if state == .complete { break }
    }
    #expect(seen == [.idle, .running, .complete])
    var first = late.makeAsyncIterator()
    #expect(await first.next() == .running)
    #expect(await first.next() == .complete)
    var after = fetcher.states().makeAsyncIterator()
    #expect(await after.next() == .complete)
  }

  @Test func bytesTheDiskLostAreFetchedAgainAfterAPause() async throws {
    let sick = Room(false)
    var ops = FileOps()
    ops.sync = { target, fd in
      if target == .data, sick.isFull {
        errno = EIO
        return -1
      }
      return fcntl(fd, F_BARRIERFSYNC)
    }
    let file = try begun([0..<1_900_000], ops: ops)
    try file.flush()
    let fetcher = fetcher(file)
    await fetcher.start()
    await clock.settle()
    sick.isFull = true
    transport.calls[0].answer(original)
    try await eventually("lost") { file.ranges.byteCount == 1_900_000 && transport.running.isEmpty }
    await clock.settle()
    await fetcher.hurry()
    await clock.settle()
    #expect(fetcher.state != .complete && transport.calls.count == 1, "not at once")
    sick.isFull = false
    await clock.advance(by: .milliseconds(500))
    #expect(transport.calls.count == 2)
    transport.calls.last?.answer(original)
    try await eventually("complete") { fetcher.state == .complete }
    #expect(try content(of: file) == original)
  }
}
