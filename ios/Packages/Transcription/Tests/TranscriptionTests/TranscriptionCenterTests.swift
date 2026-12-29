import AVFAudio
import AudioCore
import Foundation
import Library
import Synchronization
import Testing

@testable import Transcription

private let feedURL = URL(string: "https://example.com/feed")!

/// Says where it was: one phrase for every piece.
private final class FakeWhisper: SpeechRecognizing {
  let pieces = Mutex<[Int]>([])
  /// Pieces that may pass; the next one waits for more, or for a cancel.
  let allowed: Mutex<Int>
  init(allowed: Int = .max) { self.allowed = Mutex(allowed) }

  func recognize(_ samples: [Float], language: String, tries: Int) async throws -> [HeardText] {
    let number = pieces.withLock {
      $0.append(samples.count)
      return $0.count
    }
    while allowed.withLock({ $0 }) < number { try await Task.sleep(for: .milliseconds(5)) }
    return [HeardText(start: 0, end: 5, text: "Кусок номер \(number) на языке \(language).")]
  }
}

/// Two people who take turns every 10 s; their numbers are different ones in every block.
private struct FakeVoices: VoiceFinding {
  func block(_ samples: [Float], from start: TimeInterval) async throws -> VoiceBlock {
    let isTurned = Int(start / Double(VoiceJoiner.blockLength)) % 2 == 1
    let spans = stride(from: 0, to: Double(samples.count) / 16_000, by: 10).map {
      VoiceSpan(start: start + $0, end: start + $0 + 10, speaker: Int((start + $0) / 10) % 2 == (isTurned ? 1 : 0) ? 0 : 1)
    }
    return VoiceBlock(spans: spans, prints: isTurned ? [1: [1, 0.1], 0: [0.1, 1]] : [0: [1, 0], 1: [0, 1]])
  }
}

@MainActor private final class FakeEpisodes: EpisodeSupply {
  var url: URL?
  var now = EpisodeSupplyState.loading(0.5)
  var loaded: [EpisodeID] = []
  init(_ url: URL?) { self.url = url }
  func audio(of id: EpisodeID) async -> (url: URL, mimeType: String?)? { url.map { ($0, nil) } }
  func load(_ id: EpisodeID) { loaded.append(id) }
  func stop(_ id: EpisodeID) { loaded.removeAll { $0 == id } }
  func state(of id: EpisodeID) -> EpisodeSupplyState { now }
}

@MainActor struct TranscriptionCenterTests {
  let folder = FileManager.default.temporaryDirectory.appending(path: "center-\(UUID().uuidString)")
  let library: Library
  let show: ShowID
  let ids: [EpisodeID]
  fileprivate let episodes: FakeEpisodes

  init() async throws {
    library = try Library(directory: folder.appending(path: "Library"))
    var feed = ParsedFeed()
    feed.title = "Подкаст"
    feed.episodes = (1...2).map {
      var episode = ParsedEpisode(title: "Выпуск \($0)", audioURL: URL(string: "https://example.com/\($0).mp3")!)
      episode.guid = "\($0)"
      episode.publishedAt = .now + 1000 * Double($0)
      return episode
    }
    show = try await library.merge(feed, from: feedURL)
    try await library.subscribe(show)
    ids = (1...2).map { EpisodeID(hashing: "\(feedURL.absoluteString)\n\($0)") }
    let sound = folder.appending(path: "sound.wav")
    try Self.write(seconds: 100, to: sound)
    episodes = FakeEpisodes(sound)
  }

  private static func write(seconds: Int, to url: URL) throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: 22_050, channels: 2)!
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 22_050)!
    buffer.frameLength = 22_050
    for channel in 0..<2 { for index in 0..<22_050 { buffer.floatChannelData![channel][index] = 0.3 * sin(Float(index) / 10) } }
    for _ in 0..<seconds { try file.write(from: buffer) }
  }

  private func center(_ whisper: FakeWhisper, heat: ProcessInfo.ThermalState = .nominal) async -> TranscriptionCenter {
    let model = SpeechModelStore(models: [SpeechModel(id: "test", title: "Test", files: [])], folder: folder.appending(path: "Speech")) {
      _, _ in fatalError("nothing to load")
    }
    let center = TranscriptionCenter(
      library: library, episodes: episodes, model: model, makeRecognizer: { _ in whisper }, makeVoices: { _ in FakeVoices() }, heat: { heat }, poll: .milliseconds(5))
    center.hasFullPower = true
    center.mayWork = true
    await center.readStored()
    return center
  }

  private func text(_ id: EpisodeID) async -> [Phrase] {
    for await phrases in library.phrases(of: id) { return phrases }
    return []
  }

  private func until(_ condition: () -> Bool) async throws {
    for _ in 0..<1000 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
    try #require(condition())
  }

  @Test func makesTheWholeText() async throws {
    let whisper = FakeWhisper()
    let center = await center(whisper)
    center.start(ids[0], language: "ru")
    try await until { center.state(of: ids[0]) == .complete }
    let phrases = await text(ids[0])
    #expect(phrases.count == whisper.pieces.withLock { $0.count } && phrases.count >= 4)
    #expect(phrases.map(\.number) == Array(phrases.indices) && phrases[1].start > 15)
    #expect(whisper.pieces.withLock { $0.reduce(0, +) } / 16_000 == 100)
    try await until { center.isIdle }
    #expect(await text(ids[0]).allSatisfy { $0.voice != nil })
  }

  @Test func oneVoiceKeepsItsNumberOverTheBlocks() async throws {
    let long = folder.appending(path: "long.wav")
    try Self.write(seconds: 1300, to: long)
    let phrases = (0..<130).map { Phrase(number: $0, start: Double($0) * 10 + 1, end: Double($0) * 10 + 9, text: "") }
    let voices = try await FakeVoices().voices(of: phrases, audio: long, mimeType: nil, rest: {})
    #expect((0..<130).allSatisfy { voices[$0] == $0 % 2 + 1 })
  }

  @Test func oneVoiceAloneIsNotNamed() {
    let block = VoiceBlock(spans: [VoiceSpan(start: 0, end: 100, speaker: 0), VoiceSpan(start: 100, end: 103, speaker: 1)], prints: [0: [1, 0], 1: [0, 1]])
    #expect(VoiceJoiner.voices(of: [Phrase(number: 0, start: 0, end: 5, text: "")], in: [block]).isEmpty)
  }

  @Test func goesOnWhereItWasStopped() async throws {
    let whisper = FakeWhisper(allowed: 2)
    var center = await center(whisper)
    center.start(ids[0], language: "en")
    try await until { whisper.pieces.withLock { $0.count } == 3 }
    center.pause(ids[0])
    guard case .paused(let share) = center.state(of: ids[0]) else { return #expect(Bool(false)) }
    #expect(share > 0.3 && share < 0.7)
    #expect(await text(ids[0]).count == 2)

    await center.settled()

    // As after a kill: another center with the same library.
    let second = FakeWhisper()
    center = await self.center(second)
    #expect(center.state(of: ids[0]) == .paused(share))
    center.start(ids[0], language: "ru")
    try await until { center.state(of: ids[0]) == .complete }
    let phrases = await text(ids[0])
    #expect(phrases.map(\.number) == Array(phrases.indices) && phrases[2].text.contains("номер 1 на языке en"))
    #expect(zip(phrases, phrases.dropFirst()).allSatisfy { $0.start < $1.start })
  }

  @Test func theNextOneWaitsInLine() async throws {
    let whisper = FakeWhisper(allowed: 0)
    let center = await center(whisper)
    center.start(ids[0], language: "ru")
    center.start(ids[1], language: "ru")
    try await until { center.current == ids[0] }
    #expect(center.state(of: ids[1]) == .waiting(.line, 0))
    whisper.allowed.withLock { $0 = .max }
    try await until { center.state(of: ids[1]) == .complete }
    #expect(center.state(of: ids[0]) == .complete)
  }

  @Test func deletingEndsTheWork() async throws {
    let whisper = FakeWhisper(allowed: 1)
    let center = await center(whisper)
    center.start(ids[0], language: "ru")
    try await until { whisper.pieces.withLock { $0.count } == 2 }
    center.delete(ids[0])
    #expect(center.state(of: ids[0]) == .none)
    try await until { center.isIdle }
    whisper.allowed.withLock { $0 = .max }
    try await Task.sleep(for: .milliseconds(50))
    #expect(await text(ids[0]).isEmpty)
  }

  @Test func newEpisodesOnlyOnTheCharger() async throws {
    try await library.setSpeechLanguage("ru", for: show)
    try await library.setTranscribesNew(true, for: show)
    let center = await center(FakeWhisper())
    try await until { center.hasWork }
    #expect(center.state(of: ids[0]) == .none)
    center.isCharging = true
    try await until { ids.allSatisfy { center.state(of: $0) == .complete } }
  }

  @Test func newEpisodesWithoutTheCharger() async throws {
    try await library.setSpeechLanguage("ru", for: show)
    try await library.setTranscribesNew(true, for: show)
    let whisper = FakeWhisper(allowed: 1)
    let center = await center(whisper)
    center.isSavingPower = true
    center.worksOffCharger = true
    try await until { center.hasWork }
    #expect(center.isIdle && center.state(of: ids[0]) == .none)
    center.isSavingPower = false
    try await until { whisper.pieces.withLock { $0.count } == 2 }
    // Stopped in the middle, and it says why.
    center.isSavingPower = true
    try await until { center.isIdle }
    guard case .waiting(.power, let share) = center.state(of: ids[0]), share > 0 else { return #expect(Bool(false)) }
    center.worksOffCharger = false
    #expect(center.state(of: ids[0]) == .waiting(.charger, share))
    whisper.allowed.withLock { $0 = .max }
    center.isCharging = true
    try await until { ids.allSatisfy { center.state(of: $0) == .complete } }
  }

  /// «Все загруженные выпуски»: switched off it stops in the middle, on again it goes on from there.
  @Test func everythingOnThePhone() async throws {
    try await library.setSpeechLanguage("ru", for: show)
    let whisper = FakeWhisper(allowed: 1)
    let center = await center(whisper)
    center.isCharging = true
    #expect(center.isIdle && !center.hasWork)
    center.storedEpisodes = [ids[1]]
    try await until { whisper.pieces.withLock { $0.count } == 2 }
    #expect(center.current == ids[1] && center.waitingByThemselves.isEmpty && center.unfinished == [ids[1]])
    center.storedEpisodes = nil
    try await until { center.isIdle }
    guard case .paused(let share) = center.state(of: ids[1]), share > 0 else { return #expect(Bool(false)) }
    #expect(!center.hasWork)
    whisper.allowed.withLock { $0 = .max }
    center.storedEpisodes = Set(ids)
    try await until { ids.allSatisfy { center.state(of: $0) == .complete } }
    #expect(await text(ids[1]).map(\.number) == Array(await text(ids[1]).indices))
  }

  @Test func aLostEpisodeSaysSo() async throws {
    episodes.url = nil
    let center = await center(FakeWhisper())
    center.start(ids[0], language: "ru")
    try await until { center.state(of: ids[0]) == .loadingEpisode(0.5) }
    #expect(episodes.loaded == [ids[0]])
    episodes.now = .gone
    try await until { center.state(of: ids[0]) == .failed(.episodeGone, 0) }
  }
}
