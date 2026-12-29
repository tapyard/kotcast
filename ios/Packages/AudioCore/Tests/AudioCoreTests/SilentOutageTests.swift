import Foundation
import Testing

@testable import AudioCore

/// The controller and the fetcher in a lift: packets vanish, no connection breaks. The line is healthy before and after.
@MainActor @Suite struct SilentOutageTests {
  struct Case: Sendable {
    /// Seconds.
    var outage, onDisk: Double
    /// The system reports that the network is gone and is back.
    var isReported: Bool
    var host: Host
  }

  enum Host: CaseIterable {
    /// The request under way had brought less than the policy needs to trust it.
    case new
    case trusted
    /// Silences every connection after 16 KB, and is known for it.
    case smallPieces
  }

  /// All in seconds after the network is back.
  struct Outcome {
    var firstByte, sound, smallPieces, normal: Double?
    /// From the beginning of the outage.
    var silence = 0.0
    var onDiskAfter30 = 0.0
    var requests = 0
    var calls: [ScriptedEngine.Call] = []
  }

  @Test func theSoundComesBackByItself() async throws {
    var runs: [(Case, Task<Outcome, any Error>)] = []
    for isReported in [false, true] {
      for outage in [3.0, 8, 20] {
        for onDisk in [2.0, 5, 10] {
          for host in Host.allCases {
            let one = Case(outage: outage, onDisk: onDisk, isReported: isReported, host: host)
            runs.append((one, Task { try await Self.run(one) }))
          }
        }
      }
    }
    for (one, run) in runs {
      let result = try await run.value
      func text(_ value: Double?) -> String { value.map { String(format: "%.1f", $0) } ?? "-" }
      let line = """
        silent outage \(one.outage) s, on disk \(one.onDisk) s, \(one.isReported ? "reported" : "unreported"), \
        \(one.host) host | first byte \(text(result.firstByte)), sound \(text(result.sound)), \
        silence \(text(result.silence)) | small pieces \(text(result.smallPieces)) to \(text(result.normal)), \
        on disk 30 s later \(text(result.onDiskAfter30)), requests \(result.requests)
        """
      print(line)
      let comment = Comment(rawValue: line)
      #expect(result.sound != nil, comment)
      // Every 2.5 s a new request goes out; small pieces that hang are given up after 6 s.
      #expect(result.firstByte ?? .infinity <= (one.isReported ? 0.5 : 5), comment)
      if one.host == .smallPieces {
        #expect(result.normal == nil, comment)
      } else {
        if one.isReported { #expect(result.smallPieces == nil, comment) }
        if result.smallPieces != nil { #expect(result.normal ?? .infinity < 5, comment) }
      }
      #expect(result.calls.allSatisfy { $0 == .playNow }, comment)
    }
  }

  private static func run(_ one: Case) async throws -> Outcome {
    let perSecond = 16_000.0, length = 600.0
    let total = Int64(length * perSecond)
    let clock = ManualClock()
    let ticks = TickClock(clock)
    let engine = ScriptedEngine(clock)
    let player = FilePlayer(engine, bytesPerSecond: perSecond, duration: length)
    let folder = FileManager.default.temporaryDirectory.appending(path: "SilentOutage-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = EpisodeFiles(directory: folder)
    let policy = HostPolicyStore(now: { Date(timeIntervalSince1970: 1_000_000 + clock.time / .seconds(1)) })
    let latency = 0.3
    // As fast as the sound, so that the stock stays what it is. The speed is that of one connection.
    let isSmall = one.host == .smallPieces
    let speed = isSmall ? 8_192 / (4 * 8_192 / perSecond - latency) : perSecond
    let line = LineTransport(
      total: total, latency: .seconds(latency), bytesPerSecond: speed, clock: clock, silentAfter: isSmall ? 16_000 : nil)
    if isSmall {
      for mode in [HostPolicy.Mode.normal, .normal, .smallPieces] {
        policy.record(
          host: "host", mode: mode, outcome: mode == .normal ? .stalled : .succeeded, received: 8_192, sent: policy.date)
      }
    }
    let transport = OutageTransport(line)
    let network = TestNetwork()
    let store = MemoryStore()
    let id = EpisodeID(rawValue: "a")

    let file = try await library.file(for: id)
    try file.begin(RemoteInfo(total: total, validator: "1", mimeType: "audio/mpeg", acceptsRanges: true))
    try file.write(Data(count: Int((100.5 + one.onDisk) * perSecond)), at: 0, version: 0)
    await store.set(ListeningState(position: 100), id)
    let controller = PlayerController(
      engine: engine, library: library,
      makeFetcher: {
        clock.watch(Fetcher(file: $0, source: $1, transport: transport, policy: policy, network: network, clock: clock))
      },
      listening: store, clock: ticks, policy: policy)
    await controller.open(
      FeedAudioSource(id: id, url: URL(string: "http://host/a")!), durationHint: length, play: true)
    player.step()

    var result = Outcome()
    func tick() async {
      await ticks.advance(by: .milliseconds(250))
      player.step()
    }
    func watchSilence() async {
      await tick()
      if engine.snapshot.status != .playing { result.silence += 0.25 }
    }
    for _ in 0..<(one.host == .new ? 4 : 24) { await tick() }
    engine.forgetCalls()

    transport.setOutage(.silent)
    if one.isReported { network.set(TestNetwork.none) }
    for _ in 0..<Int(one.outage * 4) { await watchSilence() }
    transport.setOutage(nil)
    line.setSpeed(perSecond * 10)
    let (bytes, sent) = (file.ranges.byteCount, line.sent.count)
    if one.isReported { network.set(TestNetwork.home) }

    for quarter in 1...(isSmall ? 121 : 400) {
      await watchSilence()
      let time = Double(quarter) / 4
      if result.firstByte == nil, file.ranges.byteCount > bytes { result.firstByte = time }
      if result.sound == nil, result.firstByte != nil, engine.snapshot.status == .playing { result.sound = time }
      let mode = await policy.mode(for: "host")
      if mode == .smallPieces { result.smallPieces = result.smallPieces ?? time }
      if mode == .normal, result.smallPieces != nil { result.normal = result.normal ?? time }
      if quarter == 120 {
        let place = Int64(engine.snapshot.time * perSecond)
        result.onDiskAfter30 = Double(file.ranges.contiguous(from: place)) / perSecond
      }
      if quarter > 120, result.sound != nil, result.smallPieces == nil || result.normal != nil { break }
    }
    result.requests = line.sent.count - sent
    result.calls = engine.calls
    return result
  }
}
