import AVFoundation
import Foundation
import Synchronization
import Testing

@testable import AudioCore

private let second = AudioFixtures.toneBytesPerSecond

private final class Recorder: Sendable {
  private let list = Mutex<[Demands]>([])
  func add(_ demands: Demands) { list.withLock { $0.append(demands) } }
  var all: [Demands] { list.withLock { $0 } }
  var last: [Int64] { all.last?.offsets ?? [] }
}

/// The real AVPlayer, muted.
@MainActor @Suite(.serialized) struct AVPlayerEngineTests {
  private let engine = AVPlayerEngine(muted: true)
  private let demands = Recorder()

  init() {
    engine.onDemands = { [demands] in demands.add($0) }
  }

  private var now: EngineSnapshot { engine.snapshot }

  private func load(_ episode: PartlyFilled, at time: TimeInterval = 0, playing: Bool = true, rate: Float = 1) {
    engine.load(episode.file, id: episode.id, at: time, playing: playing, rate: rate)
  }

  /// Bytes on disk from where the player waits.
  private func onDisk(_ episode: PartlyFilled) -> Int64? {
    now.needFrom.map { episode.file.ranges.contiguous(from: $0) }
  }

  /// Plays from `time` until the engine waits for bytes; returns the place where it waits.
  private func stall(_ episode: PartlyFilled, from time: TimeInterval) async -> TimeInterval {
    load(episode, at: time)
    await start()
    #expect(await eventually { now.status == .waiting && engine.repairs.returnSeeks == 1 })
    return now.time
  }

  /// With a few seconds on disk AVPlayer does not start by itself.
  private func start() async {
    #expect(await eventually { now.loadedAhead >= 1 })
    if now.status != .playing { engine.playNow() }
    #expect(await eventually(within: 2) { now.status == .playing })
  }

  // MARK: playing what is there

  @Test func playsACompleteFile() async throws {
    let episode = try PartlyFilled(AudioFixtures.tone, ranges: [0..<AudioFixtures.tone.count])
    load(episode)
    #expect(now.status == .waiting)
    #expect(now.duration == nil)
    #expect(await eventually { now.status == .playing })
    #expect(await eventually { now.time > 1 })
    #expect(abs(try #require(now.duration) - 600) < 1)
    #expect(now.loadedAhead > 5)
    #expect(await eventually { demands.all.last?.offsets == [] })
  }

  /// With the real fetcher. The index lies at the end, so the first reads are the head, the tail and then the sound. In the first
  /// file AVPlayer wants about 1 MB before it starts, in the second 100 KB.
  @Test func anM4AWithTheIndexAtTheEndStartsOnASlowLine() async throws {
    let files = [(AudioFixtures.toneMoovEnd, 40_000), (try AudioFixtures.longM4A(minutes: 10), 12_000)]
    let runs = files.map { data, speed in
      Task {
        let server = try await LocalAudioServer(data: data) { @Sendable in
          $0.contentType = "audio/mp4"
          $0.bytesPerSecond = speed
        }
        let episode = try PartlyFilled(data, begun: false)
        let fetcher = Fetcher(
          file: episode.file, source: FeedAudioSource(id: episode.id, url: server.url), transport: URLSessionTransport(),
          policy: HostPolicyStore(), network: TestNetwork(), clock: ContinuousClock())
        let engine = AVPlayerEngine(muted: true)
        engine.onDemands = { demands in Task { await fetcher.setDemands(demands) } }
        engine.load(episode.file, id: episode.id, at: 0, playing: true, rate: 1)
        await fetcher.start()
        #expect(await eventually(within: 60) { engine.snapshot.time > 1 && engine.snapshot.status == .playing })
        #expect(server.requests.count <= 4, "\(server.requests.map { $0.range ?? "-" })")
        engine.unload()
        await fetcher.stop()
      }
    }
    for run in runs { try await run.value }
  }

  @Test func seeksExactly() async throws {
    let episode = try PartlyFilled(AudioFixtures.tone, ranges: [0..<AudioFixtures.tone.count])
    load(episode)
    #expect(await eventually { now.status == .playing })
    engine.seek(to: 300)
    #expect(now.time == 300)
    #expect(now.isSeeking)
    #expect(now.status == .waiting)
    #expect(await eventually { !now.isSeeking })
    #expect(abs(now.time - 300) < 0.1)
    #expect(await eventually(within: 1) { now.status == .playing })
    #expect(now.time >= 300)
  }

  @Test func startsAtTheGivenPlace() async throws {
    let episode = try PartlyFilled(AudioFixtures.tone, ranges: [0..<AudioFixtures.tone.count])
    load(episode, at: 200)
    var places = [now.time]
    #expect(await eventually {
      places.append(now.time)
      return now.status == .playing
    })
    #expect(places.allSatisfy { $0 >= 200 && $0 < 201.5 })
  }

  @Test func doublesTheDurationOfADoubledTone() async throws {
    let data = AudioFixtures.longTone(2)
    let episode = try PartlyFilled(data, ranges: [0..<data.count])
    load(episode, at: 1000, playing: false)
    #expect(await eventually { !now.isSeeking })
    #expect(abs(try #require(now.duration) - 1200) < 1)
    #expect(now.time == 1000)
  }

  // MARK: missing bytes

  @Test func waitsAtTheEndOfTheDataAndGoesOnFromThere() async throws {
    let episode = try PartlyFilled(AudioFixtures.tone, ranges: [0..<60 * second])
    let place = await stall(episode, from: 56)
    // The last unfinished portion before the hole does not sound.
    #expect(abs(place - 57.8) < 0.15)
    // Paused, it would let iOS put the app to sleep.
    #expect(engine.player?.timeControlStatus != .paused)
    #expect(!now.isSeeking)
    #expect(await eventually { now.needFrom == Int64(60 * second) })
    #expect(await eventually { demands.last == [Int64(60 * second)] })

    try episode.fill(60 * second..<90 * second)
    #expect(try #require(onDisk(episode)) == Int64(30 * second))
    // The bytes alone do not start it: a start with too little would only stop again.
    #expect(await !eventually(within: 1) { now.time != place || now.status != .waiting })
    #expect(now.loadedAhead >= 1)
    engine.playNow()
    #expect(await eventually(within: 2) { now.time != place })
    #expect(now.time - place < 0.3)
    #expect(await eventually(within: 2) { now.status == .playing })
  }

  @Test func aCoverPictureIsNotAudio() async throws {
    let tag = AudioFixtures.id3Tag(size: 1_000_000)
    let end = tag.count + 10 * second
    let episode = try PartlyFilled(tag + AudioFixtures.tone, ranges: [0..<end])
    let place = await stall(episode, from: 0)
    #expect(abs(place - 7.8) < 0.15)
    #expect(await eventually { onDisk(episode) == 0 })
    // A push without bytes changes nothing.
    engine.playNow()
    engine.rate = 2
    engine.play()
    #expect(await !eventually(within: 0.7) { now.time != place || now.status != .waiting })
    try episode.fill(end..<end + 2 * second)
    #expect(onDisk(episode) == Int64(2 * second))
  }

  /// AVPlayer gives up a pending seek after 9 s without bytes. In a long outage nothing may move by that.
  @Test func aLongOutageMovesNothing() async throws {
    let episode = try PartlyFilled(AudioFixtures.tone, ranges: [0..<20 * second])
    let line = SlowLine(episode, bytesPerSecond: Double(second), from: 12, speed: 3)
    await line.begin()
    await line.runDry()
    let place = line.time
    #expect(await !line.watch(22) { abs(line.time - place) > 0.01 || line.engine.snapshot.status != .waiting })
    #expect(line.engine.player?.timeControlStatus != .paused)
    line.feed.run()
    #expect(await line.watch(8) { line.time > place + 4 })
    check(line, returns: 1...1)
    #expect(line.nudges <= 3)
  }

  /// Where the engine does not go back, a push in a stall must not run the clock through silence, as `playImmediately` does.
  @Test func playNowWithAnEmptyBufferIsNoPush() async throws {
    let data = AudioFixtures.variableRate
    let episode = try PartlyFilled(data, ranges: [0..<12_000])
    load(episode)
    await start()
    // It may run past the data first and be brought back.
    #expect(await eventually(within: 25) {
      engine.player?.timeControlStatus == .waitingToPlayAtSpecifiedRate && now.loadedAhead < 0.3
    })
    let place = now.time
    // The run does not come every time, but some movement always does.
    for _ in 0..<2 {
      engine.playNow()
      #expect(await !eventually(within: 0.7) { now.time != place || engine.player?.timeControlStatus == .playing })
    }
    #expect(engine.repairs.returnSeeks == 0)
  }

  /// "4 s on disk" is not enough here: AVPlayer starts an `.m4a` only with its index and up to about the first megabyte,
  /// whatever its length (measured: 0.4 MB for this file, 1 MB for others).
  @Test func anM4ANeedsItsIndexAndUpToAMegabyteToStart() async throws {
    let data = try AudioFixtures.longM4A(minutes: 20)
    #expect(data.count > 8_000_000)
    let episode = try PartlyFilled(data, mimeType: "audio/mp4", ranges: [0..<100_000])
    load(episode)
    #expect(await eventually { demands.last.contains { $0 > data.count - 1_000_000 } })
    // The body grows, but not a second of it can sound.
    try episode.fill(100_000..<300_000)
    #expect(await !eventually(within: 0.5) { onDisk(episode) != 0 || now.status != .waiting })
    #expect(now.duration == nil)

    #expect(try await eventually {
      // As a fetcher would, 100 KB at a time.
      for offset in demands.last.map({ Int($0) }) where !episode.file.ranges.contains(Int64(offset)) {
        try episode.fill(offset..<offset + 100_000)
      }
      return now.loadedAhead >= 1
    })
    await start()
    #expect(abs(try #require(now.duration) - 1200) < 1)
    #expect(episode.file.ranges.byteCount < 1_500_000)
  }

  @Test(arguments: ["application/octet-stream", "audio/mpeg", nil]) func aMislabelledM4APlays(mimeType: String?) async throws {
    let data = AudioFixtures.toneMoovEnd
    let episode = try PartlyFilled(data, mimeType: mimeType, ranges: [0..<data.count])
    load(episode)
    #expect(await eventually { now.status == .playing })
  }

  @Test func waitsWhileNothingIsKnownAboutTheFile() async throws {
    let episode = try PartlyFilled(AudioFixtures.tone, begun: false)
    load(episode)
    #expect(await eventually { demands.last == [0] })
    #expect(now.needFrom == 0)
    #expect(await !eventually(within: 0.5) { now.status != .waiting })
    try episode.begin()
    try episode.fill(0..<30 * second)
    await start()
  }

  /// The app was closed offline and opens again at the last byte it has.
  @Test func aLoadAtTheEdgeOfTheDataHasNothingOnDisk() async throws {
    let episode = try PartlyFilled(AudioFixtures.tone, ranges: [0..<60 * second])
    load(episode, at: 60)
    #expect(await eventually { engine.player?.currentItem?.status == .readyToPlay && onDisk(episode) == 0 })
    #expect(await !eventually(within: 1) { onDisk(episode) != 0 || now.status != .waiting || now.time != 60 })
    try episode.fill(60 * second..<70 * second)
    #expect(onDisk(episode) == Int64(10 * second))
    await start()
    #expect(now.time >= 60 && now.time < 62)
  }

  /// The newest read begins at the edge, but the buffer holds what is needed: "nothing on disk" would keep a dead player dead.
  @Test func withEnoughInTheBufferNoByteIsWaitedFor() async throws {
    let episode = try PartlyFilled(AudioFixtures.tone, ranges: [0..<60 * second])
    load(episode, playing: false)
    #expect(await eventually { !now.isSeeking })
    engine.seek(to: 300)
    #expect(await eventually { onDisk(episode) == 0 })
    engine.seek(to: 30)
    #expect(await eventually { now.loadedAhead > 20 })
    #expect(await eventually { engine.loader?.needFrom == Int64(60 * second) })
    #expect(now.needFrom == nil)
  }

  /// Half a second before the edge, longer than AVPlayer keeps a seek pending: the engine must not seek again and again.
  @Test func aLoadJustBeforeTheEdgeStaysQuiet() async throws {
    let episode = try PartlyFilled(AudioFixtures.tone, ranges: [0..<60 * second])
    load(episode, at: 59.5)
    #expect(await !eventually(within: 14) { now.status == .broken || now.status == .ended || engine.repairs.returnSeeks > 1 })
    #expect(now.time >= 59.4 && now.time < 60.9)
    try episode.fill(60 * second..<70 * second)
    #expect(await eventually {
      if now.loadedAhead >= 1, now.status == .waiting { engine.playNow() }
      return now.status == .playing
    })
    #expect(now.time < 62)
  }

  /// Nothing has sounded yet, so there is nothing to go back to, and a wait for 4 s behind the hole would only delay the start.
  @Test func aStartWithLittleOnDiskIsNoStall() async throws {
    let episode = try PartlyFilled(AudioFixtures.tone, ranges: [0..<second])
    load(episode)
    #expect(await eventually { now.loadedAhead > 0.5 })
    #expect(await !eventually(within: 2.5) { engine.repairs.returnSeeks > 0 })
    try episode.fill(second..<20 * second)
    #expect(await eventually {
      if now.loadedAhead >= 1, now.status == .waiting { engine.playNow() }
      return now.status == .playing
    })
    #expect(engine.repairs.returnSeeks == 0)
  }

  @Test func aSeekIntoAHoleWaitsAndTheNextOneDoesNotHang() async throws {
    let episode = try PartlyFilled(AudioFixtures.tone, ranges: [0..<60 * second])
    load(episode)
    #expect(await eventually { now.status == .playing })
    engine.seek(to: 300)
    #expect(await !eventually(within: 1.5) { now.status != .waiting || now.time != 300 || !now.isSeeking })
    #expect(onDisk(episode) == 0)
    let wanted = Int64(300 * second)
    #expect(demands.last.contains { $0 <= wanted && $0 > wanted - 300_000 })

    engine.seek(to: 30)
    // Normally after 0.2 s. Now and then the player is dead after such a seek, and the engine revives it after a second.
    #expect(await eventually(within: 3) { now.status == .playing })
    #expect(now.time >= 30 && now.time < 31.5)
  }

  /// Without the repeated seek 7 to 45 of 100 players stay dead here. Many at once, because load makes it likely.
  @Test func aSeekOutOfAHoleNeverLeavesTheSoundDead() async throws {
    let episode = try PartlyFilled(AudioFixtures.tone, ranges: [0..<60 * second])
    let engines = (0..<16).map { _ in AVPlayerEngine(muted: true) }
    for engine in engines { engine.load(episode.file, id: episode.id, at: 0, playing: true, rate: 1) }
    #expect(await eventually { engines.allSatisfy { $0.snapshot.status == .playing } })
    for engine in engines { engine.seek(to: 300) }
    #expect(await !eventually(within: 0.4) { engines.contains { $0.snapshot.status == .playing } })
    for engine in engines { engine.seek(to: 30) }
    var played: Set<Int> = []
    #expect(await eventually(within: 10) {
      for (index, engine) in engines.enumerated() where engine.snapshot.status == .playing { played.insert(index) }
      return played.count == engines.count
    }, "\(engines.count - played.count) dead")
  }

  @Test func theLastOfTwoSeeksIntoHolesWins() async throws {
    let episode = try PartlyFilled(AudioFixtures.tone, ranges: [0..<60 * second])
    load(episode)
    #expect(await eventually { now.status == .playing })
    engine.seek(to: 200)
    engine.seek(to: 400)
    #expect(await eventually { demands.last.contains { $0 > Int64(300 * second) } })
    try episode.fill(100 * second..<250 * second)
    #expect(await !eventually(within: 0.5) { now.time != 400 || !now.isSeeking })
    try episode.fill(300 * second..<450 * second)
    #expect(await eventually { !now.isSeeking })
    #expect(abs(now.time - 400) < 0.1)
    await start()
  }

  @Test func aNewVersionOrARemovedFileIsWaitingNotAnError() async throws {
    let episode = try PartlyFilled(AudioFixtures.tone, ranges: [0..<10 * second])
    let place = await stall(episode, from: 8)
    let reports = demands.all.count
    let newer = RemoteInfo(total: 2_000_000, validator: "2", mimeType: "audio/mpeg", acceptsRanges: true)
    try episode.file.begin(newer)
    try episode.file.write(Data(count: 1_000_000), at: 0, version: 1)
    #expect(await !eventually(within: 1) { now.status != .waiting || abs(now.time - place) > 0.05 })
    try episode.file.remove()
    #expect(await !eventually(within: 1) { now.status != .waiting || abs(now.time - place) > 0.05 })
    #expect(engine.player?.currentItem?.status == .readyToPlay)
    #expect(demands.all.count <= reports + 1)
  }

  // MARK: holes, judged by what was decoded

  /// `lossPerReturn`: nothing in nearly every return (measured), a few packets of rounding now and then.
  private func check(
    _ line: SlowLine, returns: ClosedRange<Int>, lossPerReturn: TimeInterval = 0.2, _ location: SourceLocation = #_sourceLocation) {
    let repairs = line.engine.repairs
    // A rebuild starts the count anew.
    let isRebuilt = line.rebuilds > 0
    #expect(isRebuilt || returns.contains(repairs.returnSeeks), "\(repairs)", sourceLocation: location)
    #expect(repairs.correctiveSeeks == 0, sourceLocation: location)
    // The tap comes late by the clock on the wall: 0.1 s, on a busy Mac 3 s (measured).
    #expect(line.unjudged <= 5 * Double(line.rate), sourceLocation: location)
    // 2.5 s for each return. At each seek, two for a return, the probe may count 0.3 s of the wall too much.
    let count = Double(max(1, repairs.returnSeeks + line.rebuilds))
    #expect(line.skipped <= count * lossPerReturn, "\(line.unheard), \(repairs)", sourceLocation: location)
    #expect(line.repeated <= 2.5 * count + 0.3 * Double(line.rate) * 2 * (count + 1), "\(repairs)", sourceLocation: location)
    #expect(line.back > -3.1, sourceLocation: location)
    #expect(line.rebuilds <= 1, sourceLocation: location)
  }

  /// The judge itself: a player that was dropped before its tap came must not blind it to what comes after.
  @Test func aDroppedPlayerDoesNotBlindTheProbe() async throws {
    let episode = try PartlyFilled(AudioFixtures.tone, ranges: [0..<AudioFixtures.tone.count])
    let (engine, probe) = (AVPlayerEngine(), SoundProbe())
    engine.volume = 0
    probe.listen(to: engine)
    for _ in 0..<2 { engine.load(episode.file, id: episode.id, at: 10, playing: true, rate: 1) }
    #expect(await eventually { engine.snapshot.time > 14 })
    engine.seek(to: 17)
    #expect(await eventually { engine.snapshot.time > 18 })
    let unheard = probe.unheard(in: 14...18).reduce(0) { $0 + $1.upperBound - $1.lowerBound }
    #expect(unheard > 1.5, "\(probe.unheard(in: 10...18)), not judged \(probe.unjudged(in: 10...18))")
    engine.unload()
  }

  @Test func quickOutagesSkipNothing() async throws {
    let lines = try (0..<8).map { number in
      let edge = 7 * second + number * 1400
      return SlowLine(
        try PartlyFilled(AudioFixtures.tone, ranges: [0..<edge]), bytesPerSecond: Double(second), from: 0,
        speed: number.isMultiple(of: 3) ? 2 : 1.3)
    }
    let runs = lines.map { line in
      Task {
        await line.begin()
        await line.runDry()
        for _ in 0..<6 {
          let from = line.time
          line.feed.run()
          #expect(await line.watch(20) { line.time > from + 0.5 && line.engine.snapshot.status == .playing })
          line.feed.stop()
          await line.runDry()
          // Every outage brings the listener forward.
          #expect(line.time > from + 1)
        }
      }
    }
    for run in runs { await run.value }
    for line in lines { check(line, returns: 7...7) }
  }

  /// Without the return seek 5 to 8 s of every 40 s stay silent while everything says it plays.
  @Test(arguments: [1, 2, 3] as [Float]) func aSlowLineSkipsNothing(rate: Float) async throws {
    let m4a = try AudioFixtures.longM4A(minutes: 10)
    // The list of loaded ranges is late on the clock on the wall, so at speed 3 it is late by three times as much of the episode.
    let speed = 0.8 * Double(rate)
    let lines = try (0..<3).map { number in
      SlowLine(
        try PartlyFilled(AudioFixtures.tone, ranges: [0..<(5 + number) * second]), bytesPerSecond: Double(second), from: 0,
        speed: speed, rate: rate)
    } + (0..<2).map { number in
      SlowLine(
        try PartlyFilled(m4a, mimeType: "audio/mp4", ranges: [0..<(190 + number) * 8120, m4a.count - 200_000..<m4a.count]),
        bytesPerSecond: 8120, from: 182, speed: speed, rate: rate)
    }
    let runs = lines.map { line in
      Task {
        line.feed.run()
        await line.begin()
        let from = line.time
        await line.watch(40) { false }
        // 0.8 s of sound for a second of the line, less what is heard twice.
        #expect(line.time > from + 20 * Double(rate))
      }
    }
    for run in runs { await run.value }
    // Here a portion may be late before the engine can know that it will be.
    for line in lines { check(line, returns: 1...8, lossPerReturn: 0.4) }
  }

  /// ffmpeg writes an MP4 in chunks of 1 MB, here one ends at 202.3 s. AVPlayer has the next one only in part, and a seek into it
  /// may load nothing: so the engine makes none, and the sound comes back.
  ///
  /// Known limits: it stops at the end of what AVPlayer has taken, with up to 28 s on disk here that do not sound before the
  /// outage ends; and a new player (a restart, a jump, a rebuild) starts inside such a chunk only when all of it is there.
  @Test(arguments: [1, 2, 3] as [Float]) func anOutageInsideABlockOfAnM4AEnds(rate: Float) async throws {
    let holes: [(byte: Int, second: Double)] = [(1_130_900, 208), (1_151_600, 212), (1_244_700, 230)]
    let lines = try holes.map { hole in
      SlowLine(
        try PartlyFilled(AudioFixtures.indexFirst, mimeType: "audio/mp4", ranges: [0..<hole.byte]), bytesPerSecond: 5177, from: 190,
        speed: 1.3 * Double(rate), rate: rate)
    }
    let runs = zip(lines, holes).map { line, hole in
      Task {
        await line.begin()
        await line.runDry(for: 10)
        let from = line.time
        #expect(from > 202, "hole at \(hole.second)")
        line.feed.run()
        // 4 s on disk come within 3.1 s, then 5 s are allowed.
        #expect(await line.watch(4 / 1.3 / Double(rate) + 5) { line.engine.snapshot.status == .playing && line.time > from + 0.3 })
        await line.watch(5) { false }
        #expect(line.rebuilds == 0, "hole at \(hole.second)")
        #expect(line.repeated <= 2.5, "\(line.repeated) s heard twice, hole at \(hole.second)")
        #expect(line.skipped < 0.4, "\(line.unheard)")
      }
    }
    for run in runs { await run.value }
  }

  /// An advert with its own header in front: AVPlayer takes the whole file for 30 s long, ends its list there, and plays on.
  /// The engine must not take that for a run past the data and go back again and again.
  @Test func aLengthThatIsTooShortRepeatsNothing() async throws {
    let line = SlowLine(
      try PartlyFilled(AudioFixtures.gluedAdvert, ranges: [0..<60 * second]), bytesPerSecond: Double(second), from: 20, speed: 1.3)
    line.feed.run()
    await line.begin()
    #expect(abs(try #require(line.engine.snapshot.duration) - 30) < 1)
    await line.watch(30) { line.time > 45 }
    #expect(line.time > 45)
    #expect(line.engine.repairs == AVPlayerEngine.Repairs())
    #expect(line.repeated < 0.05 && line.back > -0.02 && line.skipped < 0.05, "\(line.unheard)")
  }

  /// A seek in such a file goes by the average, to a byte that is not there yet, and then on with another passage: worse than
  /// what it repairs. So the engine leaves it alone.
  @Test func aVariableRateIsNotCorrected() async throws {
    let data = AudioFixtures.variableRate
    let average = Double(data.count) / 80
    let lines = try (0..<4).map {
      SlowLine(
        try PartlyFilled(data, ranges: [0..<Int((8 + Double($0) * 0.5) * average)]), bytesPerSecond: average, from: 0, speed: 0.8)
    }
    let runs = lines.map { line in
      Task {
        line.feed.run()
        await line.begin()
        #expect(await line.watch(75) { line.time > 60 })
      }
    }
    for run in runs { await run.value }
    for line in lines {
      #expect(line.engine.repairs.returnSeeks == 0 && line.engine.repairs.correctiveSeeks == 0)
      #expect(line.longestSilence < 5)
      #expect(line.back > -0.1)
    }
  }

  /// Many outages of half a second with little in stock: the list of loaded ranges is late, and nothing is wrong. Only when
  /// less than the last portion is left does the engine wait.
  @Test func tinyStocksDoNotFoolTheEngine() async throws {
    let lines = try (0..<6).map { number in
      SlowLine(
        try PartlyFilled(AudioFixtures.tone, ranges: [0..<6 * second]), bytesPerSecond: Double(second), from: 0,
        speed: number.isMultiple(of: 2) ? 1.3 : 2)
    }
    let runs = lines.map { line in
      Task {
        line.feed.run()
        await line.begin()
        for number in 0..<8 {
          let place = line.time
          await line.watch(10) { line.time > place + 1.5 }
          line.feed.stop()
          await line.watch(0.3 + Double(number) * 0.05) { false }
          line.feed.run()
        }
        await line.watch(3) { false }
      }
    }
    for run in runs { await run.value }
    for line in lines { check(line, returns: 0...2) }
  }

  @Test func undisturbedPlaybackIsNeverCorrected() async throws {
    let complete = AudioFixtures.tone.prefix(12 * second)
    let growing = AudioFixtures.tone.prefix(24 * second)
    let long = try AudioFixtures.longM4A(minutes: 20)
    var engines: [AVPlayerEngine] = []
    var endless: [AVPlayerEngine] = []
    for rate: Float in [1, 3] {
      for (data, mimeType, place) in [(complete, "audio/mpeg", 0.0), (AudioFixtures.toneMoovEnd[...], "audio/mp4", 288)] {
        let episode = try PartlyFilled(Data(data), mimeType: mimeType, ranges: [0..<data.count])
        engines.append(AVPlayerEngine(muted: true))
        engines.last?.load(episode.file, id: episode.id, at: place, playing: true, rate: rate)
      }
      // The end of the data is always near, but the sound never meets it.
      for (data, mimeType, ranges, place, second) in [
        (Data(growing), "audio/mpeg", [0..<6 * second], 0.0, second),
        (long, "audio/mp4", [0..<1_500_000, long.count - 400_000..<long.count], 176, 8000),
      ] {
        let episode = try PartlyFilled(data, mimeType: mimeType, ranges: ranges)
        let engine = AVPlayerEngine(muted: true)
        engine.load(episode.file, id: episode.id, at: place, playing: true, rate: rate)
        #expect(await eventually { engine.snapshot.loadedAhead > 4 })
        engine.playNow()
        SlowFeed(episode, bytesPerSecond: Double(rate) * 1.15 * Double(second)).run()
        if place == 0 { engines.append(engine) } else { endless.append(engine) }
      }
    }
    #expect(await eventually(within: 40) { engines.allSatisfy { $0.snapshot.status == .ended } })
    #expect(endless.allSatisfy { $0.snapshot.status == .playing && $0.snapshot.time > 190 })
    #expect((engines + endless).allSatisfy { $0.repairs.correctiveSeeks == 0 && $0.repairs.returnSeeks == 0 })
    for engine in endless { engine.unload() }
  }

  // MARK: intent

  @Test func getsReadyInSilenceAndStartsQuickly() async throws {
    let episode = try PartlyFilled(AudioFixtures.tone, ranges: [0..<AudioFixtures.tone.count])
    load(episode, at: 100, playing: false, rate: 1.5)
    #expect(now.status == .paused)
    #expect(await eventually { !now.isSeeking && now.loadedAhead > 5 })
    #expect(now.duration != nil)
    engine.rate = 2
    engine.volume = 0.5
    #expect(await !eventually(within: 0.7) { now.status != .paused || now.time != 100 })
    engine.play()
    #expect(await eventually(within: 1) { now.status == .playing })
    #expect(engine.player?.rate == 2)
    engine.pause()
    #expect(now.status == .paused)
  }

  @Test(arguments: [true, false]) func theLastIntentBeforeTheItemIsReadyCounts(plays: Bool) async throws {
    let episode = try PartlyFilled(AudioFixtures.tone, begun: false)
    load(episode, at: 20, playing: !plays)
    if plays {
      engine.play()
      engine.pause()
      engine.playNow()
    } else {
      engine.playNow()
      engine.pause()
    }
    engine.rate = 1.5
    engine.seek(to: 40)
    #expect(now.status == (plays ? .waiting : .paused))
    try episode.begin()
    try episode.fillAll()
    #expect(await eventually { !now.isSeeking })
    if plays {
      #expect(await eventually { now.status == .playing })
      #expect(engine.player?.rate == 1.5)
      #expect(now.time >= 40 && now.time < 42)
    } else {
      #expect(await !eventually(within: 0.7) { now.status != .paused || now.time != 40 })
    }
  }

  @Test func playsThreeTimesFasterWithTheVoiceAlgorithm() async throws {
    let episode = try PartlyFilled(AudioFixtures.tone, ranges: [0..<AudioFixtures.tone.count])
    load(episode, rate: 3)
    #expect(await eventually { now.status == .playing })
    let (from, start) = (now.time, ContinuousClock.now)
    #expect(await eventually { now.time > from + 6 })
    let speed = (now.time - from) / ((ContinuousClock.now - start) / .seconds(1))
    #expect(speed > 2.6 && speed < 3.4)
    #expect(engine.player?.currentItem?.audioTimePitchAlgorithm == .timeDomain)
  }

  // MARK: the end and failures

  @Test func endsOnlyAtTheEndAndASeekBackLeavesIt() async throws {
    let episode = try PartlyFilled(AudioFixtures.tone, ranges: [0..<AudioFixtures.tone.count])
    var seen: [EngineStatus] = []
    engine.onChange = { [weak engine] in engine.map { seen.append($0.snapshot.status) } }
    load(episode, at: 598)
    #expect(await eventually { now.status == .ended })
    #expect(abs(now.time - 600) < 0.5)
    #expect(await !eventually(within: 0.5) { now.status != .ended })
    #expect(seen.last == .ended)
    #expect(!seen.contains(.idle) && !seen.contains(.broken))

    engine.seek(to: 590)
    #expect(now.status == .paused)
    engine.play()
    #expect(await eventually { now.status == .playing })
    #expect(now.time >= 590 && now.time < 592)
  }

  @Test(arguments: [true, false]) func aSeekPastTheEndEnds(playing: Bool) async throws {
    let episode = try PartlyFilled(AudioFixtures.tone, ranges: [0..<AudioFixtures.tone.count])
    load(episode, playing: playing)
    #expect(await eventually { now.duration != nil && !now.isSeeking })
    engine.seek(to: 10_000)
    #expect(abs(now.time - 600) < 1)
    #expect(await eventually { !now.isSeeking })
    engine.play()
    #expect(await eventually(within: 3) { now.status == .ended })
  }

  /// The end notification then comes just before the arrival. Many at once: one alone does not show it.
  @Test func aLoadJustBeforeTheEndEnds() async throws {
    let data = AudioFixtures.toneMoovEnd
    let episode = try PartlyFilled(data, mimeType: "audio/mp4", ranges: [0..<data.count])
    let engines = (0..<12).map { _ in AVPlayerEngine(muted: true) }
    for engine in engines { engine.load(episode.file, id: episode.id, at: 299.9, playing: true, rate: 1) }
    #expect(await eventually(within: 5) { engines.allSatisfy { $0.snapshot.status == .ended } })
  }

  /// AVPlayer's length can be far too short: an advert at another rate in front. What stands in a hole is not at the end.
  @Test func theLengthIsNoEndWhileBytesAreMissing() async throws {
    let episode = try PartlyFilled(AudioFixtures.tone, ranges: [0..<AudioFixtures.tone.count - 400])
    load(episode, at: 597)
    await start()
    #expect(await !eventually(within: 6) { now.status == .ended })
    #expect(now.status == .waiting)
    try episode.fillAll()
    #expect(await eventually(within: 6) {
      if now.status == .waiting { engine.playNow() }
      return now.status == .ended
    })
  }

  private func post(_ name: Notification.Name, _ object: Any?, reason: AVPlayer.RateDidChangeReason? = nil) {
    NotificationCenter.default.post(
      name: name, object: object, userInfo: reason.map { [AVPlayer.rateDidChangeReasonKey: $0] })
  }

  /// The player pauses itself at an end that is none. Only when iOS paused it for a call does it stay so.
  @Test(arguments: [false, true]) func aFalseEndDuringASeekGoesOn(interrupted: Bool) async throws {
    let episode = try PartlyFilled(AudioFixtures.tone, ranges: [0..<60 * second])
    load(episode)
    #expect(await eventually { now.status == .playing })
    engine.seek(to: 300)
    if interrupted { post(AVPlayer.rateDidChangeNotification, engine.player, reason: .audioSessionInterrupted) }
    engine.player?.pause()
    post(AVPlayerItem.didPlayToEndTimeNotification, engine.player?.currentItem)
    if interrupted {
      #expect(await !eventually(within: 0.5) { now.status != .paused })
      engine.play()
    } else {
      #expect(await eventually(within: 1) { engine.player?.timeControlStatus != .paused })
    }
    try episode.fillAll()
    #expect(await eventually { now.status == .playing })
  }

  @Test func anEndDuringASeekIsJudgedAtTheArrival() async throws {
    let episode = try PartlyFilled(AudioFixtures.tone, ranges: [0..<AudioFixtures.tone.count])
    load(episode, at: 300, playing: false)
    #expect(await eventually { !now.isSeeking })
    for (place, ends) in [(599.9, true), (100, false)] {
      engine.seek(to: place)
      NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: engine.player?.currentItem)
      #expect(await eventually { !now.isSeeking })
      #expect(await !eventually(within: 0.3) { now.status != (ends ? .ended : .paused) })
    }
  }

  @Test func playNowPlaysTheLastBit() async throws {
    let episode = try PartlyFilled(AudioFixtures.tone, ranges: [0..<AudioFixtures.tone.count])
    load(episode, at: 599.5, playing: false)
    #expect(await eventually { !now.isSeeking && now.loadedAhead > 0 })
    engine.playNow()
    #expect(await eventually(within: 3) { now.status == .ended })
  }

  @Test func aReadThatBreaksOffIsNotTheEnd() async throws {
    let episode = try PartlyFilled(AudioFixtures.tone, ranges: [0..<20 * second])
    load(episode, at: 17)
    await start()
    engine.loader?.stop()  // finishes the open read with an error, which the loader itself never does
    #expect(await eventually { engine.player?.timeControlStatus == .paused })
    #expect(await !eventually(within: 0.5) { now.status == .ended || now.status == .idle })
    #expect(now.time > 17 && now.time < 20.1)
  }

  @Test func garbageIsBrokenAndKeepsItsPlace() async throws {
    let garbage = try PartlyFilled(Data(repeating: 7, count: 500_000), ranges: [0..<500_000])
    load(garbage, at: 100)
    #expect(await eventually { now.status == .broken })
    #expect(await !eventually(within: 0.5) { now.status != .broken || now.time != 100 })
    engine.pause()
    #expect(now.status == .broken)

    let episode = try PartlyFilled(AudioFixtures.tone, ranges: [0..<AudioFixtures.tone.count])
    load(episode, at: now.time)
    #expect(now.status == .waiting)
    #expect(await eventually { now.status == .playing })
    #expect(now.time >= 100 && now.time < 102)
  }

  /// A read that fails for a moment costs a pause at most.
  @Test func aFailingDiskIsWaitingNotAnError() async throws {
    let broken = Mutex(true)
    let base = FileOps()
    var ops = FileOps()
    ops.pread = { fd, bytes, offset in
      guard broken.withLock({ $0 }) else { return base.pread(fd, bytes, offset) }
      errno = EIO
      return -1
    }
    let episode = try PartlyFilled(AudioFixtures.tone, ranges: [0..<AudioFixtures.tone.count], ops: ops)
    load(episode)
    #expect(await !eventually(within: 1.2) { now.status != .waiting })
    broken.withLock { $0 = false }
    #expect(await eventually(within: 3) { now.status == .playing })
  }

  // MARK: old loads

  @Test func anOldLoadChangesNothing() async throws {
    let first = try PartlyFilled(AudioFixtures.tone, ranges: [0..<60 * second])
    let next = try PartlyFilled(AudioFixtures.tone, ranges: [0..<AudioFixtures.tone.count])
    load(first)
    #expect(await eventually { now.status == .playing })
    engine.seek(to: 300)
    #expect(await eventually { demands.last.contains { $0 > Int64(200 * second) } })
    engine.seek(to: 500)
    let before = demands.all.count
    usleep(200_000)  // blocks the main thread: a report of the old load waits for it now
    load(next, at: 100, playing: false)
    try first.fillAll()
    #expect(await !eventually(within: 1) { now.time != 100 || now.status != .paused })
    #expect(demands.all.dropFirst(before).allSatisfy { $0.id == next.id && $0.load == 2 })
    #expect(Set(demands.all.map(\.load)) == [1, 2])
    for load in [1, 2] {
      let seqs = demands.all.filter { $0.load == load }.map(\.seq)
      #expect(seqs == Array(1...seqs.count))
    }
    #expect(first.file.subscriberCount == 0)
  }

  @Test func isSilentAfterUnload() async throws {
    let episode = try PartlyFilled(AudioFixtures.tone, ranges: [0..<60 * second])
    load(episode)
    #expect(await eventually { now.status == .playing })
    engine.seek(to: 300)
    var changes = 0
    engine.onChange = { changes += 1 }
    engine.unload()
    #expect(changes == 1)
    #expect(now == EngineSnapshot())
    let before = demands.all.count
    try episode.fillAll()
    #expect(await !eventually(within: 1) { changes != 1 || demands.all.count != before || now != EngineSnapshot() })
  }

  @Test func fiftyLoadsLeaveNothingBehind() async throws {
    struct Weak {
      weak var player: AVPlayer?
      weak var item: AVPlayerItem?
      weak var loader: ResourceLoader?
      var isGone: Bool { player == nil && item == nil && loader == nil }
    }
    let episode = try PartlyFilled(AudioFixtures.tone, ranges: [0..<60 * second])
    var old: [Weak] = []
    for number in 0..<50 {
      load(episode, at: number.isMultiple(of: 2) ? 10 : 300, playing: number.isMultiple(of: 3))
      old.append(Weak(player: engine.player, item: engine.player?.currentItem, loader: engine.loader))
      if number.isMultiple(of: 5) { #expect(await eventually { !demands.last.isEmpty && demands.all.last?.load == number + 1 }) }
      if number.isMultiple(of: 7) { engine.seek(to: 400) }
    }
    #expect(await eventually { old.dropLast().allSatisfy(\.isGone) })
    #expect(await eventually { episode.file.subscriberCount == 1 })
    engine.unload()
    #expect(await eventually { old.allSatisfy(\.isGone) })
    #expect(await eventually { episode.file.subscriberCount == 0 })
  }

  @Test func anEngineThatIsDroppedStops() async throws {
    let episode = try PartlyFilled(AudioFixtures.tone, ranges: [0..<60 * second])
    var other: AVPlayerEngine? = AVPlayerEngine(muted: true)
    weak let engine = other
    other?.load(episode.file, id: episode.id, at: 0, playing: true, rate: 1)
    weak let player = other?.player
    #expect(await eventually { other?.snapshot.status == .playing })
    other = nil
    #expect(engine == nil)
    #expect(await eventually { player == nil && episode.file.subscriberCount == 0 })
  }
}

/// One player on a line of a given speed, watched every few milliseconds and judged by what was decoded. The watchdog helps as
/// in the app. Volume 0 instead of `muted`: a muted player stops decoding.
@MainActor private final class SlowLine {
  let engine = AVPlayerEngine()
  let probe = SoundProbe()
  let episode: PartlyFilled
  let feed: SlowFeed
  /// The biggest step back of the reported place.
  private(set) var back = 0.0
  private(set) var longestSilence = 0.0
  private var longestGap = 0.0
  private var lastLook: ContinuousClock.Instant?
  private(set) var nudges = 0
  private(set) var rebuilds = 0

  /// Every second one plays through the equalizer: that must change nothing here.
  private static var made = 0
  private let start: TimeInterval
  let rate: Float
  private let bytesPerSecond: Double
  private var watchdog = Watchdog()
  private var lastStep = ContinuousClock.now
  private var last: TimeInterval?
  private var movedAt = ContinuousClock.now

  /// Plays from `start`; `speed` is that of the line, in seconds of the episode per second.
  init(_ episode: PartlyFilled, bytesPerSecond: Double, from start: TimeInterval, speed: Double, rate: Float = 1) {
    self.episode = episode
    self.start = start
    self.rate = rate
    self.bytesPerSecond = bytesPerSecond
    feed = SlowFeed(episode, bytesPerSecond: speed * bytesPerSecond)
    engine.volume = 0
    probe.listen(to: engine)
    Self.made += 1
    if Self.made.isMultiple(of: 2) { engine.sound = SoundShape(gains: [6, 3, 0, -3, 3, 6], deesser: .strong) }
    engine.load(episode.file, id: episode.id, at: start, playing: true, rate: rate)
  }

  var time: TimeInterval { engine.snapshot.time }

  /// What was skipped, and what played before the tap was there: with many players that takes seconds.
  var unheard: [ClosedRange<TimeInterval>] { probe.unheard(in: played) }
  var unjudged: TimeInterval { probe.unjudged(in: played).reduce(0) { $0 + $1.upperBound - $1.lowerBound } }
  /// Heard twice, all returns together.
  var repeated: TimeInterval { probe.repeated(since: began, rate: rate) }
  /// Not further than the place it will go on from.
  private var played: ClosedRange<TimeInterval> { start...max(start, time) }
  private let began = ContinuousClock.now
  var skipped: TimeInterval { unheard.reduce(0) { $0 + $1.upperBound - $1.lowerBound } }

  func begin() async {
    #expect(await watch(10) { self.engine.snapshot.loadedAhead > 1 })
    if engine.snapshot.status != .playing { engine.playNow() }
    #expect(await watch(10) { self.engine.snapshot.status == .playing }, "\(state)")
  }

  /// Until the player has waited for `seconds`.
  func runDry(for seconds: Double = 2.5) async {
    #expect(await watch(40) { self.engine.snapshot.status == .waiting && ContinuousClock.now - self.movedAt > .seconds(1) })
    _ = await watch(seconds - 1) { false }
  }

  @discardableResult func watch(_ seconds: Double, until done: () -> Bool) async -> Bool {
    await eventually(within: seconds) {
      look()
      return done()
    }
  }

  /// For the message of a failure: other tests may hold the main thread, and with it every look.
  private var state: String {
    "\(engine.snapshot), \(engine.repairs), nudges \(nudges), rebuilds \(rebuilds), longest time between two looks \(longestGap) s"
  }

  private func look() {
    let (state, now) = (engine.snapshot, ContinuousClock.now)
    if let lastLook { longestGap = max(longestGap, (now - lastLook) / .seconds(1)) }
    lastLook = now
    if let last { back = min(back, state.time - last) }
    if state.time != last { movedAt = now }
    last = state.time
    longestSilence = max(longestSilence, (now - movedAt) / .seconds(1))
    guard now - lastStep >= .milliseconds(500) else { return }
    lastStep = now
    let place = state.needFrom ?? Int64(state.time * bytesPerSecond)
    let bytes = episode.file.ranges.contiguous(from: place)
    let action = watchdog.step(
      .init(
        wantsPlay: true, status: state.status, time: state.time, secondsOnDisk: max(state.loadedAhead, Double(bytes) / bytesPerSecond),
        loadedAhead: state.loadedAhead, reachesEnd: place + bytes >= episode.data.count, now: ProcessInfo.processInfo.systemUptime))
    switch action {
    case .none: break
    case .playNow:
      nudges += 1
      engine.playNow()
    case .rebuild:
      rebuilds += 1
      engine.load(episode.file, id: episode.id, at: state.time, playing: true, rate: rate)
    }
  }
}
