import AVFAudio
import AudioCore
import CryptoKit
import Foundation
import Library
import Synchronization
import Testing

@testable import Transcription

private struct Net: NetworkStatus {
  func paths() -> AsyncStream<NetworkPath> { AsyncStream { $0.yield(NetworkPath(isSatisfied: true, interfaces: ["wifi"])) } }
}
/// Serves from memory; silent for what it does not have.
private final class Shelf: Transport {
  let files: [String: Data]
  let asked = Mutex<[String]>([])
  init(_ files: [String: Data] = [:]) { self.files = files }
  func send(_ request: RangeRequest) -> AsyncThrowingStream<TransportEvent, any Error> {
    let name = request.url.lastPathComponent
    asked.withLock { $0.append(name) }
    return AsyncThrowingStream { stream in
      guard let data = files[name] else { return }
      let range = (request.range ?? 0..<Int64(data.count)).clamped(to: 0..<Int64(data.count))
      let info = RemoteInfo(total: Int64(data.count), validator: "\"1\"", mimeType: "application/octet-stream", acceptsRanges: true)
      stream.yield(.head(ResponseHead(status: 206, info: info, rangeStart: range.lowerBound, finalURL: request.url)))
      stream.yield(.data(data[Int(range.lowerBound)..<Int(range.upperBound)]))
      stream.finish()
    }
  }
}
private struct Good: SpeechRecognizing {
  func recognize(_ samples: [Float], language: String, tries: Int) async throws -> [HeardText] { [HeardText(start: 0, end: 3, text: "Да.")] }
}
/// The app "dies" in the second piece of every run: it hangs, and the test goes on with a new center.
private final class DiesInSecond: SpeechRecognizing {
  let calls = Mutex(0)
  func recognize(_ samples: [Float], language: String, tries: Int) async throws -> [HeardText] {
    if calls.withLock({ $0 += 1; return $0 }) > 1 { try await Task.sleep(for: .seconds(10000)) }
    return [HeardText(start: 0, end: 3, text: "Да.")]
  }
}
private struct HangingVoices: VoiceFinding {
  func block(_ samples: [Float], from start: TimeInterval) async throws -> VoiceBlock {
    try await Task.sleep(for: .seconds(10000))
    return VoiceBlock(spans: [], prints: [:])
  }
}
private struct FailingVoices: VoiceFinding {
  let calls: Counter
  func block(_ samples: [Float], from start: TimeInterval) async throws -> VoiceBlock {
    calls.n.withLock { $0 += 1 }
    throw CocoaError(.coderInvalidValue)
  }
}
private final class Counter: Sendable { let n = Mutex(0) }
/// A block works 400 ms on the processor, or until cancelled.
private final class TimedVoices: VoiceFinding {
  let log = Mutex<[(ContinuousClock.Instant, ContinuousClock.Instant)]>([])
  func block(_ samples: [Float], from start: TimeInterval) async throws -> VoiceBlock {
    let begun = ContinuousClock.now
    defer { log.withLock { $0.append((begun, .now)) } }
    try await Task.sleep(for: .milliseconds(400))
    return VoiceBlock(spans: [], prints: [:])
  }
}
@MainActor private final class Eps: EpisodeSupply {
  var url: URL?
  func audio(of id: EpisodeID) async -> (url: URL, mimeType: String?)? { url.map { ($0, nil) } }
  func load(_ id: EpisodeID) {}
  func stop(_ id: EpisodeID) {}
  func state(of id: EpisodeID) -> EpisodeSupplyState { .loading(0.5) }
}

@MainActor private final class World {
  let folder = FileManager.default.temporaryDirectory.appending(path: "deaths-\(UUID().uuidString)")
  let library: Library
  let ids: [EpisodeID]
  let eps = Eps()
  var net = Shelf()
  let free = Mutex<Int64>(.max)
  var speech: URL { folder.appending(path: "Speech") }

  init(seconds: Int, episodes: Int = 2) async throws {
    library = try Library(directory: folder.appending(path: "Library"))
    var feed = ParsedFeed()
    feed.title = "П"
    feed.episodes = (1...episodes).map {
      var e = ParsedEpisode(title: "\($0)", audioURL: URL(string: "https://example.com/\($0).mp3")!)
      e.guid = "\($0)"; e.publishedAt = .now + 1000 * Double($0)
      return e
    }
    let url = URL(string: "https://example.com/feed")!
    let show = try await library.merge(feed, from: url)
    try await library.subscribe(show)
    ids = (1...episodes).map { EpisodeID(hashing: "\(url.absoluteString)\n\($0)") }
    let sound = folder.appending(path: "s.wav")
    let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
    let file = try AVAudioFile(forWriting: sound, settings: format.settings)
    let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000)!
    b.frameLength = 16_000
    for i in 0..<16_000 { b.floatChannelData![0][i] = 0.3 * sin(Float(i) / 10) }
    for _ in 0..<seconds { try file.write(from: b) }
    eps.url = sound
  }
  func model(_ id: String, _ data: Data = Data([1, 2, 3, 4])) -> SpeechModel {
    SpeechModel(id: id, title: id, files: [.init(path: "a.bin", url: URL(string: "https://example.com/\(id).bin")!, bytes: Int64(data.count),
      sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())])
  }
  func place(_ id: String) throws {
    let f = speech.appending(path: id)
    try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
    try Data([1, 2, 3, 4]).write(to: f.appending(path: "a.bin"))
  }
  func complete(_ id: EpisodeID) async throws {
    let info = TranscriptInfo(id: id, language: "ru", model: "big")
    try await library.beginTranscript(info)
    try await library.append([Phrase(number: 0, start: 0, end: 3, text: "Да.")], to: id, startedAt: info.startedAt, doneUntil: 60, duration: 60)
    try await library.setState(.complete, ofTranscript: id)
  }
  func center(
    big: Data = Data([1, 2, 3, 4]), _ make: @escaping @Sendable (URL) async throws -> any SpeechRecognizing = { _ in Good() },
    voices: @escaping @Sendable (URL) async throws -> any VoiceFinding = { _ in HangingVoices() }
  ) -> TranscriptionCenter {
    let net = net
    let store = SpeechModelStore(models: [model("big", big), model("small")], folder: speech, makeFetcher: {
      Fetcher(file: $0, source: $1, transport: net, policy: HostPolicyStore(), network: Net(), clock: ContinuousClock(), isAudio: false)
    }, freeSpace: { [self] _ in free.withLock { $0 } })
    return TranscriptionCenter(library: library, episodes: eps, model: store, makeRecognizer: make, makeVoices: voices, heat: { .nominal }, poll: .milliseconds(20))
  }
  func start(_ c: TranscriptionCenter, full: Bool = true) async { c.hasFullPower = full; c.mayWork = true; await c.readStored() }
  var files: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: speech.path)) ?? []).sorted() }
  var mark: String { (try? String(contentsOf: speech.appending(path: files.first { $0.hasPrefix("Working") } ?? "-"), encoding: .utf8)) ?? "none" }
  var asked: [String] { net.asked.withLock { $0 } }
}
@MainActor private func until(_ s: Double = 10, _ condition: () -> Bool) async throws {
  for _ in 0..<Int(s * 200) where !condition() { try await Task.sleep(for: .milliseconds(5)) }
}

@Suite(.serialized) @MainActor struct RepeatedDeathTests {
  @Test func aDeathAfterTheFirstPieceCounts() async throws {
    let w = try await World(seconds: 300)
    try w.place("big")
    var keep: [TranscriptionCenter] = []
    for run in 1...3 {
      let whisper = DiesInSecond()
      let c = w.center { _ in whisper }
      keep.append(c)
      await w.start(c)
      if run == 1 { c.start(w.ids[0], language: "ru") }
      if run == 3 { break }
      try await until { whisper.calls.withLock { $0 } == 2 }
      await c.settled()
    }
    if case .paused = keep.last!.state(of: w.ids[0]) {} else { Issue.record("\(keep.last!.state(of: w.ids[0]))") }
  }

  @Test func threeDeathsForTheVoicesOfEachEpisode() async throws {
    for episodes in [1, 2] {
      var results: [Int] = []
      for _ in 0..<2 {
        let w = try await World(seconds: 60, episodes: episodes)
        try w.place("big")
        for id in w.ids { try await w.complete(id) }
        var keep: [TranscriptionCenter] = []
        var deaths = 0
        while deaths < 20 {
          let c = w.center()
          keep.append(c)
          await w.start(c)
          try await until(0.5) { w.mark != "none" && c.current != nil }
          if c.current == nil { break }
          try await Task.sleep(for: .milliseconds(15))
          deaths += 1
        }
        results.append(deaths)
      }
      #expect(results == [3 * episodes, 3 * episodes])
    }
  }

  @Test func voicesThatFailAreNotTriedAgain() async throws {
    let w = try await World(seconds: 60)
    try w.place("big")
    try await w.complete(w.ids[0])
    let calls = Counter()
    var runs: [Int] = []
    for _ in 0..<3 {
      let c = w.center(voices: { _ in FailingVoices(calls: calls) })
      await w.start(c)
      try await Task.sleep(for: .milliseconds(300))
      runs.append(calls.n.withLock { $0 })
    }
    #expect(runs == [1, 1, 1])
  }

  @Test func nothingIsStartedInTheBackground() async throws {
    let w = try await World(seconds: 60)
    try w.place("big")
    let starts = Counter()
    let c = w.center({ _ in starts.n.withLock { $0 += 1 }; return Good() }, voices: { _ in starts.n.withLock { $0 += 1 }; return TimedVoices() })
    await w.start(c, full: false)
    c.start(w.ids[0], language: "ru")
    try await Task.sleep(for: .milliseconds(300))
    #expect(c.state(of: w.ids[0]) == .waiting(.screen, 0) && starts.n.withLock { $0 } == 0)
    c.hasFullPower = true
    try await until { c.state(of: w.ids[0]) == .complete && c.isIdle }
    #expect(c.state(of: w.ids[0]) == .complete && starts.n.withLock { $0 } == 2)
  }

  /// A press of pause and play must not begin the whole search anew.
  @Test func theVoicesGoOnAfterABreak() async throws {
    let w = try await World(seconds: 1300)
    try w.place("big")
    try await w.complete(w.ids[0])
    let voices = TimedVoices()
    let c = w.center(voices: { _ in voices })
    await w.start(c)
    try await until { voices.log.withLock { $0.count } == 1 }
    try await Task.sleep(for: .milliseconds(100))
    c.mayWork = false
    try await until { c.isIdle }
    c.mayWork = true
    try await until(20) { c.isIdle }
    let blocks = Int((1300.0 / Double(VoiceJoiner.blockLength)).rounded(.up))
    // The one that was stopped is done once more.
    #expect(voices.log.withLock { $0.count } <= blocks + 1)
  }

  @Test(arguments: [0, 10, 20, 40]) func deleteWhileTheLastFileIsChecked(delay: Int) async throws {
    let w = try await World(seconds: 60)
    let big = Data(count: 100_000_000)
    w.net = Shelf(["big.bin": big])
    let c = w.center(big: big) { url in
      guard FileManager.default.fileExists(atPath: url.appending(path: "a.bin").path) else { throw CocoaError(.fileNoSuchFile) }
      return Good()
    }
    await w.start(c)
    c.model.load()
    let loading = w.speech.appending(path: "Loading")
    while c.model.state != .ready {
      let parts = (try? FileManager.default.contentsOfDirectory(at: loading, includingPropertiesForKeys: nil)) ?? []
      if parts.contains(where: { ((try? FileManager.default.attributesOfItem(atPath: $0.path)[.size]) as? Int64) == Int64(big.count) }) { break }
      try await Task.sleep(for: .milliseconds(2))
    }
    try await Task.sleep(for: .milliseconds(delay))
    c.model.delete()
    try await Task.sleep(for: .seconds(1))
    #expect(c.model.state == .absent)
    c.start(w.ids[0], language: "ru")
    try await Task.sleep(for: .seconds(1))
    #expect(c.model.model.id == "big" && !w.files.contains("Unfit big"))
    c.model.delete()
    try await Task.sleep(for: .seconds(1))
    try? FileManager.default.removeItem(at: w.folder)
  }

  @Test func noRoomAndAPauseAtOnceSayNothingAboutTheModel() async throws {
    let w = try await World(seconds: 60)
    try w.place("big")
    w.free.withLock { $0 = 5_000_000_000 }
    let c = w.center { url in
      // Core ML cannot be stopped: it ends when it ends.
      let end = ContinuousClock.now + .milliseconds(1500)
      while ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(20)); if Task.isCancelled { await Task.yield() } }
      guard FileManager.default.fileExists(atPath: url.appending(path: "a.bin").path) else { throw CocoaError(.fileNoSuchFile) }
      return Good()
    }
    await w.start(c)
    c.start(w.ids[0], language: "ru")
    try await Task.sleep(for: .milliseconds(300))
    w.free.withLock { $0 = 550_000_000 }
    try await Task.sleep(for: .milliseconds(500))
    c.pause(w.ids[0])
    try await until { c.isIdle }
    w.free.withLock { $0 = 5_000_000_000 }
    #expect(c.model.state == .noSpace(0))
    c.start(w.ids[0], language: "ru")
    try await Task.sleep(for: .seconds(1))
    #expect(c.model.model.id == "big" && !w.files.contains("Unfit big"))
  }

  @Test func swipedAwayTwiceWhileItStarts() async throws {
    let w = try await World(seconds: 60)
    try w.place("big")
    var keep: [TranscriptionCenter] = []
    for run in 0..<3 {
      let c = w.center { _ in if run < 2 { try await Task.sleep(for: .seconds(10000)) }; return Good() }
      keep.append(c)
      await w.start(c)
      if run == 0 { c.start(w.ids[0], language: "ru") }
      try await Task.sleep(for: .milliseconds(400))
      if run < 2 { c.appEnds() }
    }
    #expect(keep.last!.model.model.id == "big" && keep.last!.state(of: w.ids[0]) == .complete)
  }

  @Test func aFullPhoneSaysSoAndKeepsTheModel() async throws {
    let w = try await World(seconds: 60)
    try w.place("big")
    w.free.withLock { $0 = 90_000_000 }
    let c = w.center { _ in throw CocoaError(.fileWriteOutOfSpace) }
    await w.start(c)
    c.start(w.ids[0], language: "ru")
    try await Task.sleep(for: .milliseconds(800))
    #expect(c.state(of: w.ids[0]) == .failed(.noSpace, 0) && c.model.state == .ready && w.files.contains("big"))
  }

}
