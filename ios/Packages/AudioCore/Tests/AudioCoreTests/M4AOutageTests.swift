import Foundation
import Testing

@testable import AudioCore

/// The whole player with an M4A in small chunks. The other tests of outages with a real fetcher play MP3 only.
@MainActor @Suite struct M4AOutageTests {
  /// AVPlayer gives up a pending seek after 9 s and then runs its clock through seconds that are not on disk; and while the engine
  /// waits, it opens another read behind the hole.
  @Test func aJumpIntoALongOutageLosesNothing() async throws {
    let data = try AudioFixtures.longM4A(minutes: 10)
    let perSecond = Double(data.count) / 600, target = 200.0
    let server = try await LocalAudioServer(data: data) { @Sendable in
      $0.contentType = "audio/mp4"
      $0.bytesPerSecond = Int(5 * perSecond)
    }
    let folder = FileManager.default.temporaryDirectory.appending(path: "M4AOutage-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let (engine, probe, network, id) = (AVPlayerEngine(), SoundProbe(), TestNetwork(), EpisodeID(rawValue: "m4a"))
    let (library, policy, transport) = (EpisodeFiles(directory: folder), HostPolicyStore(), OutageTransport(URLSessionTransport()))
    engine.volume = 0  // a muted player stops decoding
    probe.listen(to: engine)
    let controller = PlayerController(
      engine: engine, library: library,
      makeFetcher: { Fetcher(file: $0, source: $1, transport: transport, policy: policy, network: network, clock: ContinuousClock()) },
      listening: MemoryStore(), clock: ContinuousClock(), policy: policy)
    let file = try await library.file(for: id)
    await controller.open(FeedAudioSource(id: id, url: server.url), durationHint: nil, play: true)
    #expect(await eventually(within: 30) { engine.snapshot.status == .playing && engine.snapshot.time > 3 })

    server.update { $0.bytesPerSecond = Int(2 * perSecond) }
    transport.setOutage(.cut)
    network.set(TestNetwork.none)
    controller.seek(to: target)
    try await Task.sleep(for: .seconds(14))
    #expect(abs(engine.snapshot.time - target) < 0.1, "nothing of it is on disk")
    let before = file.ranges.byteCount
    transport.setOutage(nil)
    network.set(TestNetwork.home)
    #expect(await eventually(within: 20) { Double(file.ranges.byteCount - before) >= 4 * perSecond })
    #expect(await eventually(within: 5) { engine.snapshot.status == .playing && engine.snapshot.time > target + 0.3 })
    #expect(await eventually(within: 10) { engine.snapshot.time > target + 4 })
    #expect(controller.diagnostics.rebuilds == 0)
    #expect(probe.unheard(in: target + 0.2...target + 4).isEmpty, "\(probe.unheard(in: target...target + 4))")
    controller.pause()
    engine.unload()
  }

  /// AVPlayer opens a file whose sound it cannot find, "arrives" at 0 and says that it has played to the end.
  @Test func aFileThatCannotPlayKeepsTheSavedPlace() async throws {
    var data = AudioFixtures.indexFirst
    data.replaceSubrange(try #require(data.range(of: Data("stco".utf8))), with: Data("free".utf8))
    let server = try await LocalAudioServer(data: data) { @Sendable in $0.contentType = "audio/mp4" }
    let folder = FileManager.default.temporaryDirectory.appending(path: "M4ABroken-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let (engine, id, store) = (AVPlayerEngine(muted: true), EpisodeID(rawValue: "broken"), MemoryStore())
    await store.set(ListeningState(position: 190, heard: [HeardRange(from: 0, to: 190)]), id)
    let policy = HostPolicyStore()
    let controller = PlayerController(
      engine: engine, library: EpisodeFiles(directory: folder),
      makeFetcher: {
        Fetcher(file: $0, source: $1, transport: URLSessionTransport(), policy: policy, network: TestNetwork(), clock: ContinuousClock())
      }, listening: store, clock: ContinuousClock(), policy: policy)
    await controller.open(FeedAudioSource(id: id, url: server.url), durationHint: nil, play: true)
    #expect(await eventually(within: 10) { engine.player?.currentItem?.status == .readyToPlay })
    // Longer than the 3 s after which the watchdog rebuilds.
    #expect(await !eventually(within: 5) { controller.position != 190 || controller.status == .playing })
    controller.pause()
    #expect(await store.saves.allSatisfy { $0.state.position == 190 })
    #expect(try await store.load(id)?.position == 190)
    engine.unload()
  }

  /// Size 1 says that the size follows in 8 bytes, so a box is never smaller than its 16 bytes of head.
  @Test(arguments: [8, 10, 15] as [UInt8]) func aBoxSmallerThanItsHeadIsNoBox(size: UInt8) throws {
    let clean = AudioFixtures.indexFirst
    let moov = try #require(clean.range(of: Data("moov".utf8))).lowerBound - 4
    let end = moov + clean[moov..<moov + 4].reduce(0) { $0 << 8 | Int($1) }
    let bad = Data([0, 0, 0, 1]) + Data("moov".utf8) + Data([0, 0, 0, 0, 0, 0, 0, size])
    for place in [moov, end] {
      let data = clean[..<place] + bad + clean[place...]
      let episode = try PartlyFilled(Data(data), mimeType: "audio/mp4", ranges: [0..<data.count])
      // Behind the index it changes nothing, before it there is no index.
      let isExact = SeekPrecision.isExact(episode.file, version: episode.file.version, second: 200, offset: 1_100_000, late: 1)
      #expect(isExact == (place == moov))
    }
  }
}
