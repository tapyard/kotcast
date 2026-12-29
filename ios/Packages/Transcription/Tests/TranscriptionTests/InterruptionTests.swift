import AVFAudio
import AudioCore
import Foundation
import Library
import Synchronization
import Testing

@testable import Transcription

private struct Net: NetworkStatus {
  func paths() -> AsyncStream<NetworkPath> { AsyncStream { $0.yield(NetworkPath(isSatisfied: true, interfaces: ["wifi"])) } }
}
private final class Counter: Transport {
  let asked = Mutex<[String]>([])
  func send(_ request: RangeRequest) -> AsyncThrowingStream<TransportEvent, any Error> {
    asked.withLock { $0.append(request.url.lastPathComponent) }
    return AsyncThrowingStream { _ in }
  }
}
private struct NoVoices: VoiceFinding {
  func block(_ samples: [Float], from start: TimeInterval) async throws -> VoiceBlock { try await Task.sleep(for: .seconds(100)); return VoiceBlock(spans: [], prints: [:]) }
}
private struct Slow: SpeechRecognizing {
  func recognize(_ samples: [Float], language: String, tries: Int) async throws -> [HeardText] { try await Task.sleep(for: .milliseconds(300)); return [HeardText(start: 0, end: 3, text: "Да.")] }
}
@MainActor private final class Eps: EpisodeSupply {
  var url: URL?
  var now = EpisodeSupplyState.loading(0.5)
  func audio(of id: EpisodeID) async -> (url: URL, mimeType: String?)? { url.map { ($0, nil) } }
  func load(_ id: EpisodeID) {}
  func stop(_ id: EpisodeID) {}
  func state(of id: EpisodeID) -> EpisodeSupplyState { now }
}

@Suite(.serialized) @MainActor struct InterruptionTests {
  let folder = FileManager.default.temporaryDirectory.appending(path: "interruption-\(UUID().uuidString)")
  let library: Library
  let ids: [EpisodeID]
  let show: ShowID
  fileprivate let eps = Eps()
  fileprivate let net = Counter()

  init() async throws {
    library = try Library(directory: folder.appending(path: "Library"))
    var feed = ParsedFeed()
    feed.title = "П"
    feed.episodes = (1...2).map {
      var e = ParsedEpisode(title: "\($0)", audioURL: URL(string: "https://example.com/\($0).mp3")!)
      e.guid = "\($0)"; e.publishedAt = .now + 1000 * Double($0)
      return e
    }
    let url = URL(string: "https://example.com/feed")!
    show = try await library.merge(feed, from: url)
    try await library.subscribe(show)
    ids = (1...2).map { EpisodeID(hashing: "\(url.absoluteString)\n\($0)") }
    let sound = folder.appending(path: "s.wav")
    let format = AVAudioFormat(standardFormatWithSampleRate: 22_050, channels: 2)!
    let file = try AVAudioFile(forWriting: sound, settings: format.settings)
    let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 22_050)!
    b.frameLength = 22_050
    for c in 0..<2 { for i in 0..<22_050 { b.floatChannelData![c][i] = 0.3 * sin(Float(i) / 10) } }
    for _ in 0..<60 { try file.write(from: b) }
    eps.url = sound
  }
  private func model(_ id: String) -> SpeechModel {
    SpeechModel(id: id, title: id, files: [.init(path: "a.bin", url: URL(string: "https://example.com/\(id).bin")!, bytes: 4, sha256: "x")])
  }
  private func place(_ id: String) throws {
    let f = folder.appending(path: "Speech/\(id)")
    try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
    try Data([1, 2, 3, 4]).write(to: f.appending(path: "a.bin"))
  }
  private func center(_ make: @escaping @Sendable (URL) async throws -> any SpeechRecognizing) -> TranscriptionCenter {
    let net = net
    let store = SpeechModelStore(models: [model("big"), model("small")], folder: folder.appending(path: "Speech"), makeFetcher: {
      Fetcher(file: $0, source: $1, transport: net, policy: HostPolicyStore(), network: Net(), clock: ContinuousClock())
    }, freeSpace: { _ in .max })
    return TranscriptionCenter(library: library, episodes: eps, model: store, makeRecognizer: make, makeVoices: { _ in throw CocoaError(.fileNoSuchFile) }, heat: { .nominal }, poll: .milliseconds(20))
  }

  @Test func deletingTheModelWithTwoWanted() async throws {
    try place("big")
    let c = center { _ in Slow() }
    c.hasFullPower = true
    c.mayWork = true
    await c.readStored()
    c.start(ids[0], language: "ru"); c.start(ids[1], language: "ru")
    try await Task.sleep(for: .milliseconds(200))
    c.model.delete()
    try await Task.sleep(for: .seconds(4))
    #expect(c.model.state == .absent && net.asked.withLock { $0.isEmpty })
    #expect(ids.allSatisfy { if case .paused = c.state(of: $0) { true } else { false } })
  }

  @Test func deletingTheModelWhileItLoads() async throws {
    let c = center { _ in Slow() }
    c.hasFullPower = true
    c.mayWork = true
    await c.readStored()
    c.start(ids[0], language: "ru")
    try await Task.sleep(for: .milliseconds(500))
    let before = net.asked.withLock { $0.count }
    c.model.delete()
    try await Task.sleep(for: .milliseconds(1500))
    #expect(c.model.state == .absent && net.asked.withLock { $0.count } == before)
  }

  @Test func deletingTheModelWhileItStarts() async throws {
    try place("big")
    let c = center { url in
      try await Task.sleep(for: .milliseconds(500))
      guard FileManager.default.fileExists(atPath: url.appending(path: "a.bin").path) else { throw CocoaError(.fileNoSuchFile) }
      return Slow()
    }
    c.hasFullPower = true
    c.mayWork = true
    await c.readStored()
    c.start(ids[0], language: "ru")
    try await Task.sleep(for: .milliseconds(200))
    c.model.delete()
    try await Task.sleep(for: .seconds(2))
    #expect(c.model.model.id == "big" && c.model.state == .absent && net.asked.withLock { $0.isEmpty })
  }

  @Test func theLoadOfTheModelAfterAKill() async throws {
    try FileManager.default.createDirectory(at: folder.appending(path: "Speech/big"), withIntermediateDirectories: true)
    try await library.beginTranscript(TranscriptInfo(id: ids[0], language: "ru", model: "big"))
    let c = center { _ in Slow() }
    c.hasFullPower = true
    c.mayWork = true
    try await Task.sleep(for: .milliseconds(100))
    await c.readStored()
    try await Task.sleep(for: .milliseconds(500))
    if case .loadingModel = c.state(of: ids[0]) {} else { Issue.record("\(c.state(of: ids[0]))") }
    #expect(net.asked.withLock { !$0.isEmpty })
  }

  @Test func voicesOfAnAutomaticOneWithoutTheCharger() async throws {
    try place("big")
    try await library.setSpeechLanguage("ru", for: show)
    try await library.setTranscribesNew(true, for: show)
    let c = center { _ in Slow() }
    c.isCharging = true
    c.hasFullPower = true
    c.mayWork = true
    await c.readStored()
    for _ in 0..<300 where c.state(of: ids[0]) != .complete { try await Task.sleep(for: .milliseconds(20)) }
    try await Task.sleep(for: .milliseconds(200))
    c.isCharging = false
    try await Task.sleep(for: .seconds(1))
    #expect(c.state(of: ids[0]) == .complete && c.current != ids[0])
  }

  @Test func aPartlyLoadedEpisodeWithoutANetwork() async throws {
    try place("big")
    eps.url = nil
    let c = center { _ in Slow() }
    c.hasFullPower = true
    c.mayWork = true
    await c.readStored()
    c.start(ids[0], language: "ru")
    try await Task.sleep(for: .milliseconds(200))
    eps.now = .waitingForNetwork
    try await Task.sleep(for: .milliseconds(200))
    eps.now = .loading(0.6)
    try await Task.sleep(for: .milliseconds(200))
    #expect(c.state(of: ids[0]) == .loadingEpisode(0.6))
  }

  @Test func anErrorAtTheStartIsTriedOnceMore() async throws {
    try place("big")
    let starts = Mutex(0)
    let c = center { _ in
      if starts.withLock({ $0 += 1; return $0 }) == 1 { throw CocoaError(.fileReadUnknown) }
      return Slow()
    }
    c.hasFullPower = true
    c.mayWork = true
    await c.readStored()
    c.start(ids[0], language: "ru")
    for _ in 0..<300 where c.state(of: ids[0]) != .complete { try await Task.sleep(for: .milliseconds(20)) }
    #expect(c.state(of: ids[0]) == .complete && c.model.model.id == "big")
  }

  @Test func whatEndsTheAppTwiceIsNotTriedAgain() async throws {
    try place("big")
    for _ in 0..<2 {
      let c = center { _ in Hanging() }
      c.hasFullPower = true
      c.mayWork = true
      await c.readStored()
      c.start(ids[0], language: "ru")
      try await Task.sleep(for: .milliseconds(200))
      if case .recognizing = c.state(of: ids[0]) {} else { Issue.record("\(c.state(of: ids[0]))") }
      await c.settled()
    }
    let c = center { _ in Slow() }
    c.mayWork = true
    await c.readStored()
    #expect(c.state(of: ids[0]) == .paused(0))
  }
}

private struct Hanging: SpeechRecognizing {
  func recognize(_ samples: [Float], language: String, tries: Int) async throws -> [HeardText] {
    try await Task.sleep(for: .seconds(1000))
    return []
  }
}
