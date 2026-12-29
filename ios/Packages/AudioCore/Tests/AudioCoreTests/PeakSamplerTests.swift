import AVFAudio
import Foundation
import Testing

@testable import AudioCore

/// 100 s of a tone at 0.5, 100 s of silence, 100 s of the tone, 4,000 and 3,981 bytes a second.
private let mp3: Data = {
  let tone = AudioFixtures.tone.prefix(100 * AudioFixtures.toneBytesPerSecond)
  var silent = Data(tone.prefix(4)) + Data(count: 100)
  silent[2] &= ~2  // no padding
  return tone + (0..<3828).reduce(into: Data()) { data, _ in data.append(silent) } + tone
}()

/// 60 s of AAC: 20 s of a tone at each amplitude. The index is at the end.
private func m4a(_ amplitudes: [Float]) throws -> Data {
  let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).m4a")
  defer { try? FileManager.default.removeItem(at: url) }
  do {
    let settings: [String: Any] = [
      AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 22_050, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 48_000,
    ]
    let file = try AVAudioFile(forWriting: url, settings: settings)
    let sound = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 20 * 22_050)!
    sound.frameLength = sound.frameCapacity
    for amplitude in amplitudes {
      for index in 0..<Int(sound.frameLength) { sound.floatChannelData![0][index] = amplitude * sin(Float(index % 22_050) * 0.125) }
      try file.write(from: sound)
    }
  }
  return try Data(contentsOf: url)
}

/// The first levels that satisfy the condition; `nil` when the stream ends before, or after 20 s.
private func levels(_ sampler: PeakSampler, until condition: @escaping @Sendable ([Float?]) -> Bool) async -> [Float?]? {
  let stream = await sampler.levels()
  let search = Task { () -> [Float?]? in
    for await levels in stream where condition(levels) { return levels }
    return nil
  }
  let limit = Task {
    try await Task.sleep(for: .seconds(20))
    search.cancel()
  }
  defer { limit.cancel() }
  return await search.value
}

private func isFull(_ levels: [Float?]) -> Bool { !levels.contains(nil) }

/// The limit is for streams that should end and do not.
@Suite(.timeLimit(.minutes(1))) struct PeakSamplerTests {
  @Test func tellsSoundFromSilence() async throws {
    let episode = try PartlyFilled(mp3, ranges: [0..<mp3.count])
    let found = try #require(await levels(PeakSampler(file: episode.file, duration: 300, bars: 30), until: isFull))
    // A tone at 0.5 has an RMS of 0.354.
    #expect(found[1..<9].allSatisfy { $0! > 0.95 })
    #expect(found[11..<19].allSatisfy { $0! < 0.01 })
    #expect(found[21..<30].allSatisfy { $0! > 0.95 })
  }

  @Test func skipsTheTag() async throws {
    // As long as the audio: without the tag the bars would sit in the wrong half.
    let data = AudioFixtures.id3Tag(size: mp3.count) + mp3
    let episode = try PartlyFilled(data, ranges: [0..<data.count])
    let found = try #require(await levels(PeakSampler(file: episode.file, duration: 300, bars: 3), until: isFull))
    #expect(found[0]! > 0.95 && found[1]! < 0.01 && found[2]! > 0.95)
  }

  @Test func fillsInWhatArrives() async throws {
    let episode = try PartlyFilled(mp3, ranges: [0..<4096, mp3.count - 100_000..<mp3.count])
    let sampler = PeakSampler(file: episode.file, duration: 300, bars: 30)
    // The last 25 s: the seconds around 285 and 295 s are there, the one around 275 s is cut.
    let first = try #require(await levels(sampler) { $0.contains { $0 != nil } })
    #expect(first.map { $0 != nil } == Array(repeating: false, count: 28) + [true, true])

    async let next = levels(sampler) { $0[0] != nil }
    try episode.fill(0..<60_000)
    let second = try #require(await next)
    #expect(second[0]! > 0.95)
    #expect(second[1] == nil, "its second is there only in part")
    #expect(second[28...] == first[28...])
  }

  @Test func waitsForTheHeadOfTheFile() async throws {
    let episode = try PartlyFilled(mp3, ranges: [100_000..<mp3.count])
    let sampler = PeakSampler(file: episode.file, duration: 300, bars: 3)
    async let found = levels(sampler) { $0[2] != nil }
    try episode.fill(0..<100)
    #expect(try #require(await found)[2]! > 0.95)
  }

  @Test func keepsWhatWasDecoded() async throws {
    let episode = try PartlyFilled(mp3, ranges: [0..<mp3.count])
    let sampler = PeakSampler(file: episode.file, duration: 300, bars: 30)
    let found = try #require(await levels(sampler, until: isFull))
    // The very first element, before anything can be decoded.
    let again = await levels(sampler) { _ in true }
    #expect(again == found)
  }

  @Test func readsAnM4AOnlyWhenComplete() async throws {
    let data = try m4a([0.05, 0.4, 0.2])
    let episode = try PartlyFilled(data, mimeType: "audio/mp4", ranges: [0..<data.count - 1000])
    let sampler = PeakSampler(file: episode.file, duration: 60, bars: 3)
    await sampler.sample(episode.file.snapshot())
    #expect(await levels(sampler) { _ in true } == [nil, nil, nil])

    async let full = levels(sampler, until: isFull)
    try episode.fillAll()
    let found = try #require(await full)
    for (level, amplitude) in zip(found, [0.05, 0.4, 0.2] as [Float]) {
      #expect(abs(level! - PeakSampler.level(amplitude * Float(0.5).squareRoot())) < 0.02)
    }
  }

  @Test func anotherVersionEndsIt() async throws {
    let episode = try PartlyFilled(mp3, ranges: [0..<mp3.count])
    let sampler = PeakSampler(file: episode.file, duration: 300, bars: 3)
    let stream = await sampler.levels()
    var isReplaced = false
    for await levels in stream where isFull(levels) && !isReplaced {
      isReplaced = true
      try episode.file.begin(RemoteInfo(total: 5, validator: "2", mimeType: nil, acceptsRanges: true))
    }
    #expect(isReplaced)
    let after = await levels(sampler) { _ in true }
    #expect(after == nil, "levels of the old file are not told as those of the new one")
  }

  @Test func removalEndsIt() async throws {
    let episode = try PartlyFilled(mp3, ranges: [0..<4096])
    for await _ in await PeakSampler(file: episode.file, duration: 300, bars: 3).levels() { try episode.file.remove() }
  }

  @Test func removalWhileSamplingMakesNoFalseSilence() async throws {
    let data = try m4a([0.4, 0.4, 0.4])
    let episode = try PartlyFilled(data, mimeType: "audio/mp4", ranges: [0..<data.count])
    let sampler = PeakSampler(file: episode.file, duration: 60, bars: 2000)
    let sampling = Task { await sampler.sample(episode.file.snapshot()) }
    while await levels(sampler, until: { _ in true })?.contains(where: { $0 != nil }) != true { await Task.yield() }
    try episode.file.remove()
    await sampling.value
    let found = try #require(await levels(sampler) { _ in true })
    #expect(found.contains(nil), "removed too late to prove anything")
    #expect(found.allSatisfy { $0 != 0 })
  }

  @Test func leavesTheFileWhenNobodyListens() async throws {
    let episode = try PartlyFilled(mp3, ranges: [0..<4096])
    let sampler = PeakSampler(file: episode.file, duration: 300, bars: 3)
    let listener = Task { for await _ in await sampler.levels() {} }
    #expect(await eventually { episode.file.subscriberCount == 1 })
    listener.cancel()
    #expect(await eventually { episode.file.subscriberCount == 0 })
  }

  @Test func whatIsNoAudioIsFlat() async throws {
    let noise = Data((0..<500_000).map { UInt8(truncatingIfNeeded: $0 &* 2_654_435_761 >> 13) })
    for data in [noise, Data(count: 500_000), Data([0, 0, 0, 24]) + Data("ftypM4A ".utf8) + noise] {
      let episode = try PartlyFilled(data, ranges: [0..<data.count])
      let found = await levels(PeakSampler(file: episode.file, duration: 100, bars: 3), until: isFull)
      #expect(found == [0, 0, 0])
    }
  }

  @Test(arguments: [0, -1, .nan, .infinity, 1e9]) func survivesAWrongDuration(_ duration: TimeInterval) async throws {
    let episode = try PartlyFilled(mp3, ranges: [0..<mp3.count])
    #expect(await levels(PeakSampler(file: episode.file, duration: duration, bars: 3), until: isFull) != nil)
  }

  @Test func scaleLeavesRoomForSpeech() {
    #expect(PeakSampler.level(0) == 0)
    #expect((0.35...0.5).contains(PeakSampler.level(0.106)), "a quiet second of a talk show, -19.5 dB")
    #expect((0.7...0.85).contains(PeakSampler.level(0.25)), "a loud one, -12 dB")
    #expect(PeakSampler.level(1) == 1)
  }
}
