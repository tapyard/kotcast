import AudioCore
import Foundation
import Synchronization

@testable import Library

/// Sounds as soon as it is asked to; its time runs with the clock on the wall. A test moves it, stalls it and ends it.
@MainActor final class SoundingEngine: PlaybackEngine {
  /// Every episode started, with the place.
  private(set) var loads: [(id: EpisodeID, place: TimeInterval, playing: Bool)] = []
  /// What the file says; 0: nothing.
  var fileDuration: TimeInterval = 0
  private(set) var volumes: [Float] = []
  var volume: Float = 1 { didSet { volumes.append(volume) } }
  var rate: Float = 1
  var onChange: (@MainActor () -> Void)?
  var onDemands: (@Sendable (Demands) -> Void)?

  private var base = EngineSnapshot()
  private var since = ContinuousClock.now
  private var isStalled = false

  var snapshot: EngineSnapshot {
    var now = base
    if now.status == .playing { now.time += (ContinuousClock.now - since) / .seconds(1) }
    return now
  }

  private func become(_ change: (inout EngineSnapshot) -> Void) {
    base = snapshot
    since = .now
    change(&base)
    onChange?()
  }

  func load(_ file: EpisodeFile, id: EpisodeID, at time: TimeInterval, playing: Bool, rate: Float) {
    loads.append((id, time, playing))
    self.rate = rate
    become {
      $0 = EngineSnapshot(status: .paused, time: time, duration: fileDuration > 0 ? fileDuration : nil, loadedAhead: 30)
    }
    if playing { play() }
  }

  func play() { become { $0.status = isStalled ? .waiting : .playing } }
  func playNow() { play() }
  func pause() { become { $0.status = .paused } }
  func seek(to time: TimeInterval) { become { $0.time = time } }
  func unload() { become { $0 = EngineSnapshot() } }

  func stall(_ isStalled: Bool) {
    self.isStalled = isStalled
    become {
      $0.status = isStalled ? .waiting : .playing
      $0.loadedAhead = isStalled ? 0 : 30
      $0.needFrom = isStalled ? 0 : nil
    }
  }

  func end() { become { $0.status = .ended } }
}

/// Never answers; remembers who asked.
final class SilentTransport: Transport {
  private let state = Mutex<[URL]>([])
  var asked: [URL] { state.withLock { $0 } }
  func send(_ request: RangeRequest) -> AsyncThrowingStream<TransportEvent, any Error> {
    state.withLock { $0.append(request.url) }
    return AsyncThrowingStream { _ in }
  }
}

private struct Online: NetworkStatus {
  func paths() -> AsyncStream<NetworkPath> { AsyncStream { $0.yield(NetworkPath(isSatisfied: true, interfaces: ["wifi"])) } }
}

/// So many times faster than the clock on the wall.
struct FastClock: Clock {
  var speed = 100
  private let start = ContinuousClock.now
  init(speed: Int = 100) { self.speed = speed }
  var now: ContinuousClock.Instant { start + start.duration(to: .now) * speed }
  var minimumResolution: Duration { .zero }
  func sleep(until deadline: ContinuousClock.Instant, tolerance: Duration?) async throws {
    try await Task.sleep(for: max(.zero, now.duration(to: deadline)) / speed)
  }
}

let otherURL = url("https://example.com/other")

/// The library, the player, the downloads and the coordinator as the app has them; only the engine, the network and the audio session
/// are not real.
@MainActor final class PlayerBench {
  let base: TestLibrary
  var library: Library { base.library }
  let engine = SoundingEngine()
  let transport = SilentTransport()
  let files: EpisodeFiles
  let player: PlayerController
  let downloads: Downloads
  let playback: PlaybackCoordinator
  private(set) var sent: [SessionEvent] = []
  private(set) var notices: [PlaybackCoordinator.Notice] = []
  /// What the engine was told, the first one by `init`.
  var sounds: [SoundShape] { door.sounds }

  /// Episodes 1 to 5 of one show, each a day after the one before, and 11 to 13 of another one, newer than those. Both followed.
  static func library() async throws -> TestLibrary {
    let base = try TestLibrary()
    for (address, numbers) in [(mainURL, 1...5), (otherURL, 11...13)] {
      let show = try await base.library.merge(feed("Подкаст \(numbers.lowerBound)", numbers.map { item($0) }), from: address)
      try await base.library.subscribe(show)
    }
    return base
  }
  /// On a library that an earlier bench may have used: the app started anew.
  init(_ base: TestLibrary, bodies: any BodyLoading = FakeBodies([:]), clock: any Clock<Duration> = ContinuousClock()) {
    self.base = base
    files = EpisodeFiles(directory: base.directory.appending(path: "Episodes"))
    let (transport, policy) = (transport, HostPolicyStore())
    let makeFetcher: @Sendable (EpisodeFile, any AudioSource) -> Fetcher = {
      Fetcher(file: $0, source: $1, transport: transport, policy: policy, network: Online(), clock: ContinuousClock())
    }
    player = PlayerController(
      engine: engine, library: files, makeFetcher: makeFetcher, listening: base.library.listening, clock: ContinuousClock())
    let source: @MainActor (EpisodeID) -> any AudioSource = {
      FeedAudioSource(id: $0, url: url("https://cdn.example.com/\($0.rawValue)"))
    }
    downloads = Downloads(files: files, controller: player, makeFetcher: makeFetcher, source: source, clock: FastClock())
    var send: @MainActor (SessionEvent) -> Void = { _ in }
    let door = door
    send = { door.open?($0) }
    let engine = engine
    playback = PlaybackCoordinator(
      library: base.library, files: files, player: player, downloads: downloads, bodies: bodies, source: source, send: send,
      setVolume: { engine.volume = $0 }, setSound: { door.sounds.append($0) }, clock: clock)
    door.open = { [weak self] in self?.take($0) }
    playback.onNotice = { [weak self] in self?.notices.append($0) }
  }

  private final class Door {
    var open: (@MainActor (SessionEvent) -> Void)?
    var sounds: [SoundShape] = []
  }
  private let door = Door()
  private var mapping = SessionMapping()

  /// As `AudioSessionBridge` does it.
  func take(_ event: SessionEvent) {
    sent.append(event)
    let onTheWay = playback.wantsSoundOnTheWay
    let wantsSound = onTheWay ?? (player.status != .paused && player.status != .empty)
    for call in mapping.calls(for: event, wantsSound: wantsSound, isOpen: onTheWay != nil || player.current != nil, at: 0) {
      if onTheWay != nil, playback.takeOnTheWay(call) { continue }
      switch call {
      case .play: player.play()
      case .pause: player.pause()
      case .toggle: player.toggle()
      case .skip(let seconds): player.skip(seconds)
      case .seek(let place, let showFlag): player.seek(to: place, showFlag: showFlag)
      case .setRate(let rate): player.rate = rate
      case .openSaved: playback.openSaved()
      case .configureSession, .rebuild: break
      }
    }
  }

  /// Plays an episode and waits until it is there and what follows is known.
  func play(_ number: Int, of show: URL = mainURL, at place: TimeInterval? = nil) async -> Bool {
    let id = episodeID(number, show)
    playback.play(id, at: place)
    return await eventually { playback.isOpen && playback.item?.id == id && playback.settings.lastEpisode == id }
  }

  /// All of it on disk: 100 KB of silence, or `data`.
  func fill(_ id: EpisodeID, _ data: Data = Data(count: 100_000), upTo share: Double = 1) async throws {
    let file = try await files.file(for: id)
    try file.begin(RemoteInfo(total: Int64(data.count), validator: "1", mimeType: "audio/mpeg", acceptsRanges: true))
    try file.write(data.prefix(Int(Double(data.count) * share)), at: 0, version: file.version)
    try file.flush()
  }

  func row(_ id: EpisodeID) async -> EpisodeRow? { await library.row(id).current }
  func queue() async -> [EpisodeID] { await library.queue().current.map(\.id) }
}

@MainActor func eventually(within seconds: Double = 10, _ condition: () async -> Bool) async -> Bool {
  let end = ContinuousClock.now + .seconds(seconds)
  while ContinuousClock.now < end {
    if await condition() { return true }
    try? await Task.sleep(for: .milliseconds(5))
  }
  return await condition()
}
