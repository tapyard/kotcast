import Foundation
import Synchronization
import Testing

@testable import AudioCore

/// iOS, as far as `Downloads` sees it.
private final class ScriptedBackground: BackgroundLoading {
  let news: AsyncStream<BackgroundLoader.News>
  private let teller: AsyncStream<BackgroundLoader.News>.Continuation
  private let state = Mutex((started: [EpisodeID](), before: [EpisodeID](), cancelled: [EpisodeID]()))
  /// Says nothing after a cancel.
  let isDeaf: Bool

  init(before: [EpisodeID] = [], isDeaf: Bool = false) {
    (news, teller) = AsyncStream.makeStream()
    self.isDeaf = isDeaf
    state.withLock { $0.before = before }
  }

  var started: [EpisodeID] { state.withLock { $0.started } }
  var cancelled: [EpisodeID] { state.withLock { $0.cancelled } }
  func start(_ order: BackgroundLoader.Order) { state.withLock { $0.started.append(order.id) } }
  func running() async -> [EpisodeID] { state.withLock { $0.before } }
  func cancel(_ id: EpisodeID) async {
    state.withLock { $0.cancelled.append(id) }
    if !isDeaf { tell(.ended(id, hasArrived: false)) }
  }
  func setResting(_ isResting: Bool) async {}
  func tell(_ news: BackgroundLoader.News) { teller.yield(news) }
}

/// Everything at once, or 16 KB and then nothing.
private struct InstantLine: Transport {
  var total: Int64
  var isSilenced: Bool

  func send(_ request: RangeRequest) -> AsyncThrowingStream<TransportEvent, any Error> {
    let mailbox = Mailbox()
    let range = (request.range ?? 0..<total).clamped(to: 0..<total)
    let info = RemoteInfo(total: total, validator: "1", mimeType: "audio/mpeg", acceptsRanges: true)
    mailbox.push(.head(ResponseHead(status: 206, info: info, rangeStart: range.lowerBound, finalURL: request.url)))
    mailbox.push(.data(Data(count: isSilenced ? min(range.count, 16_384) : range.count)))
    if !isSilenced || range.count <= 16_384 { mailbox.finish() }
    return mailbox.stream()
  }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct BackgroundDownloadsTests {
  private static let total: Int64 = 400_000
  private let clock = ManualClock()
  private let engine: ScriptedEngine
  private let files = EpisodeFiles(directory: .temporaryDirectory.appending(path: "Background-\(UUID().uuidString)"))
  private let a = EpisodeID(rawValue: "a"), b = EpisodeID(rawValue: "b")

  init() { engine = ScriptedEngine(clock) }

  private func make(
    _ background: ScriptedBackground, isSilenced: Bool = false, at place: String = "http://host"
  ) async -> (Downloads, PlayerController) {
    let line = InstantLine(total: Self.total, isSilenced: isSilenced)
    let (policy, network) = (HostPolicyStore(), TestNetwork())
    let makeFetcher: @Sendable (EpisodeFile, any AudioSource) -> Fetcher = {
      Fetcher(file: $0, source: $1, transport: line, policy: policy, network: network, clock: ContinuousClock())
    }
    let controller = PlayerController(
      engine: engine, library: files, makeFetcher: makeFetcher, listening: MemoryStore(), clock: ContinuousClock())
    let downloads = Downloads(
      files: files, controller: controller, makeFetcher: makeFetcher,
      source: { FeedAudioSource(id: $0, url: URL(string: "\(place)/\($0.rawValue)")!) }, clock: QuickClock(10), keeper: nil,
      background: background, check: HostCheck(transport: line, policy: policy))
    await downloads.readStored()
    return (downloads, controller)
  }

  private func arrive(_ id: EpisodeID, _ background: ScriptedBackground) throws {
    let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(count: Int(Self.total)).write(to: file)
    try files.receive(file, for: id, RemoteInfo(total: Self.total, validator: "1", mimeType: "audio/mpeg", acceptsRanges: true))
    background.tell(.ended(id, hasArrived: true))
  }

  @Test func newEpisodesGoToIOSAndArrive() async throws {
    let background = ScriptedBackground()
    let (downloads, _) = await make(background)
    downloads.loadByItself([a, b])
    #expect(await eventually { Set(background.started) == [a, b] })
    background.tell(.progress(a, bytes: 100_000, total: Self.total))
    #expect(await eventually { downloads.state(of: a, hasNetwork: true) == .loading(0.25) })
    try arrive(a, background)
    #expect(await eventually { downloads.state(of: a, hasNetwork: true) == .complete })
    // Given up by iOS: the app loads it by itself.
    background.tell(.ended(b, hasArrived: false))
    #expect(await eventually { downloads.stored[b]?.isComplete == true })
    #expect(background.started.count == 2 && downloads.queue.lent == [])
  }

  @Test func whatIOSHadBeforeTheStartIsNotLoadedAgain() async throws {
    let background = ScriptedBackground(before: [a])
    let (downloads, _) = await make(background)
    // In the same moment, before iOS was asked.
    downloads.loadByItself([a, b])
    #expect(await eventually { background.started == [b] })
    try arrive(a, background)
    #expect(await eventually { downloads.stored[a]?.isComplete == true })
    #expect(background.started == [b] && background.cancelled == [])
  }

  @Test func whatWasDeletedDoesNotArrive() async throws {
    let background = ScriptedBackground(before: [a], isDeaf: true)
    let (downloads, _) = await make(background)
    #expect(await eventually { downloads.queue.lent == [a] })
    downloads.delete(a)
    try arrive(a, background)
    #expect(await eventually { downloads.queue.lent == [] })
    #expect(downloads.stored[a] == nil && downloads.queue.loading == nil)
  }

  @Test func onAnotherNetworkIOSIsAskedAgain() async {
    let background = ScriptedBackground()
    let (downloads, _) = await make(background)
    downloads.networkChanged(isOnline: false)
    downloads.mayLoadAutomatic = false
    downloads.loadByItself([a])
    #expect(downloads.queue.lent == [])
    downloads.networkChanged(isOnline: true)
    downloads.mayLoadAutomatic = true
    #expect(await eventually { background.started == [a] })
  }

  /// Not hundreds at once: the next go when iOS has brought these.
  @Test func ofManyOnlyAFewGoToIOSAtATime() async throws {
    let background = ScriptedBackground()
    let (downloads, _) = await make(background)
    let ids = (0..<25).map { EpisodeID(rawValue: "many \($0)") }
    downloads.mayLoadMany = false
    downloads.loadMany(ids)
    #expect(downloads.queue.bulk == ids && downloads.queue.loading == nil && background.started == [])
    downloads.mayLoadMany = true
    #expect(downloads.queue.loading == ids[0])
    downloads.isAppInFront = false
    await downloads.offersSettled()
    #expect(background.started.count <= Downloads.mostOffered)
    #expect(await eventually { background.started.count >= Downloads.mostOffered - 1 })
    downloads.stopMany(ids)
    #expect(await eventually { downloads.queue.bulk.isEmpty && downloads.queue.lent.isEmpty && downloads.queue.loading == nil })
  }

  /// «Офлайн-режим»: also what iOS had from before the start.
  @Test func switchedOffIOSLoadsNothing() async throws {
    let background = ScriptedBackground(before: [a])
    let (downloads, _) = await make(background)
    #expect(await eventually { downloads.queue.lent == [a] })
    downloads.isNetworkOff = true
    #expect(await eventually { background.cancelled == [a] && downloads.queue.lent == [] })
    downloads.loadByItself([b])
    #expect(downloads.queue.lent == [] && background.started == [])
    downloads.isNetworkOff = false
    downloads.networkChanged(isOnline: true)
    downloads.loadByItself([b])
    #expect(await eventually { background.started == [b] || downloads.stored[b]?.isComplete == true })
  }

  @Test(arguments: [false, true]) func anEpisodeThatIsPlayedComesBackAtOnce(isDeaf: Bool) async throws {
    let background = ScriptedBackground(before: [a], isDeaf: isDeaf)
    let (downloads, controller) = await make(background)
    #expect(await eventually { downloads.queue.lent == [a] })
    #expect(await downloads.handOver(a))
    #expect(background.cancelled == [a] && downloads.queue.lent == [])
    await controller.open(FeedAudioSource(id: a, url: URL(string: "http://host/a")!), durationHint: 100, play: true)
    #expect(await eventually { downloads.stored[a]?.isComplete == true })
  }

  /// It takes the check 6 s of silence to say so.
  @Test func aSilencedHostIsNotForIOS() async {
    let background = ScriptedBackground()
    let (downloads, _) = await make(background, isSilenced: true)
    downloads.loadByItself([a])
    #expect(await eventually { downloads.queue.lent == [a] })
    #expect(await eventually(within: 12) { downloads.queue.lent == [] && downloads.queue.loading == a })
    #expect(background.started == [])
  }

  /// iOS can neither find the server of the listener nor renew the key to it.
  @Test func whatLiesOnTheServerOfTheListenerIsNotForIOS() async {
    let background = ScriptedBackground()
    let (downloads, _) = await make(background, at: "audiobookshelf://file/item")
    downloads.loadByItself([a])
    await downloads.offersSettled()
    #expect(await eventually { downloads.stored[a]?.isComplete == true })
    #expect(background.started == [] && downloads.queue.lent == [])
  }

  @Test func whatLoadsAlreadyStaysHereAndTheRestGoesBeforeSleep() async throws {
    let background = ScriptedBackground()
    let (downloads, _) = await make(background)
    let file = try await files.file(for: a)
    try file.begin(RemoteInfo(total: Self.total, validator: "1", mimeType: "audio/mpeg", acceptsRanges: true))
    try file.write(Data(count: 10), at: 0, version: file.version)
    await downloads.readStored()
    downloads.isAppInFront = false
    #expect(background.started == [])
    downloads.load(a)
    downloads.load(b)
    downloads.isAppInFront = true
    downloads.isAppInFront = false
    #expect(await eventually { background.started == [b] || downloads.stored[b]?.isComplete == true })
    #expect(!background.started.contains(a))
  }
}

@MainActor @Suite struct AddressScoutTests {
  /// Sends on to a host of its own, and counts.
  private final class Redirect: Transport {
    let asked = Mutex<[URL]>([])
    func send(_ request: RangeRequest) -> AsyncThrowingStream<TransportEvent, any Error> {
      asked.withLock { $0.append(request.url) }
      let mailbox = Mailbox()
      let info = RemoteInfo(total: 1000, validator: "1", mimeType: "audio/mpeg", acceptsRanges: true)
      let final = URL(string: "https://file\(request.url.path)")!
      mailbox.push(.head(ResponseHead(status: 206, info: info, rangeStart: 0, finalURL: final)))
      mailbox.finish()
      return mailbox.stream()
    }
  }

  @Test func asksOnceForEachAndStopsWhenSomethingPlays() async {
    let redirect = Redirect()
    let scout = AddressScout(transport: redirect, policy: HostPolicyStore())
    let ids = ["a", "b", "c"].map { EpisodeID(rawValue: $0) }
    let source: (EpisodeID) -> any AudioSource = { FeedAudioSource(id: $0, url: URL(string: "https://feed/\($0.rawValue)")!) }
    for _ in 0..<2 { await scout.look(for: ids, source: source) { redirect.asked.withLock { $0.count } < 2 } }
    #expect(redirect.asked.withLock { $0.count } == 2)
    #expect(scout.address(of: ids[0]) == URL(string: "https://file/a") && scout.address(of: ids[2]) == nil)
    // The server of the listener sends nobody on.
    await scout.look(for: [ids[2]], source: { FeedAudioSource(id: $0, url: URL(string: "audiobookshelf://file/item/1")!) }) { true }
    #expect(redirect.asked.withLock { $0.count } == 2)
  }
}
