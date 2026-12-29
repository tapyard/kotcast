import AudioCore
import Foundation
import Testing

@testable import Library

@MainActor @Suite(.timeLimit(.minutes(2))) struct BookPlaybackTests {
  private let base: TestLibrary
  private let bench: PlayerBench
  private var library: Library { base.library }
  private var playback: PlaybackCoordinator { bench.playback }

  init() async throws {
    base = try await PlayerBench.library()
    try await base.library.take(serverBook(parts: 3))
    bench = PlayerBench(base)
    bench.engine.fileDuration = 100
  }

  private func plays(_ id: EpisodeID) async -> Bool {
    await eventually { playback.isOpen && playback.item?.id == id && playback.status == .playing && playback.settings.lastEpisode == id }
  }

  // MARK: file after file

  @Test func aBookFromTheQueueGoesOnToItsEndAndThenTheQueue() async throws {
    try await library.updateSettings { $0.endRule = .stop }
    // Somebody was in the middle of the second file once.
    try await library.listening.save(ListeningState(position: 70), for: partID(2))
    try await library.enqueue(partID(1))
    try await library.enqueue(episodeID(4))
    playback.play(partID(1))
    #expect(await plays(partID(1)))
    #expect(await eventually { playback.next?.id == partID(2) })
    #expect(await bench.queue() == [episodeID(4)])
    bench.engine.end()
    #expect(await plays(partID(2)))
    #expect(bench.engine.loads.last?.place == 0)
    #expect(await eventually { playback.next?.id == partID(3) })
    bench.engine.end()
    #expect(await plays(partID(3)))
    // After the book the usual rule counts again.
    #expect(await eventually { playback.next == nil })
    try await library.updateSettings { $0.endRule = .queue }
    #expect(await eventually { playback.next?.id == episodeID(4) })
    bench.engine.end()
    #expect(await plays(episodeID(4)))
    #expect(await library.book(serverBook().item.showID).current?.isFinished == true)
  }

  @Test func afterABookNothingOfItIsPlayedAgain() async throws {
    try await library.updateSettings { $0.endRule = .nextInShow }
    playback.play(partID(3))
    #expect(await plays(partID(3)))
    #expect(await eventually { playback.next?.id == nil })
    bench.engine.end()
    #expect(await eventually { bench.notices.contains(.episodeEnded) })
    #expect(bench.engine.loads.count == 1)
  }

  @Test func onlyAChoiceForThisOnceStopsABook() async throws {
    playback.play(partID(1))
    #expect(await plays(partID(1)))
    playback.setOnceRule(.stop)
    #expect(await eventually { playback.next == nil && playback.onceRule == .stop })
    bench.engine.end()
    #expect(await eventually { bench.notices.contains(.episodeEnded) })
    // The next time it goes on with the next file.
    #expect(await eventually { await library.book(serverBook().item.showID).current?.partID == partID(2) })
  }

  @Test func withoutANetworkOnlyWhatIsOnDiskFollows() async throws {
    playback.hasNetwork = false
    try await bench.fill(partID(1))
    try await bench.fill(episodeID(2))
    try await library.enqueue(episodeID(2))
    playback.play(partID(1))
    #expect(await plays(partID(1)))
    #expect(await eventually { playback.next?.id == episodeID(2) })
    bench.engine.end()
    #expect(await plays(episodeID(2)))
    #expect(await library.book(serverBook().item.showID).current?.partID == partID(2))
  }

  // MARK: the server hears of it

  @MainActor private final class Now {
    var date = Date(timeIntervalSinceReferenceDate: 800_000_000)
  }

  @Test func oneSessionFollowsTheBookThroughItsFiles() async throws {
    let (server, now) = (FakeServer(books: [serverBook(parts: 3)]), Now())
    try await library.updateSettings { $0.server = ServerSettings(address: url("https://books.example"), userName: "u") }
    let sync = ServerSync(library: library, playback: playback, server: { server }, now: { now.date })
    playback.play(partID(1), at: 40)
    #expect(await plays(partID(1)))
    try await Task.sleep(for: .milliseconds(300))
    now.date += 20
    bench.engine.seek(to: 95)
    try await Task.sleep(for: .milliseconds(100))
    bench.engine.end()
    #expect(await plays(partID(2)))
    #expect(await eventually { server.sessions.count == 1 })
    #expect(try #require(server.place("b1")).position >= 95)
    now.date += 20
    bench.engine.seek(to: 30)
    playback.pause()
    #expect(await eventually { (server.place("b1")?.position ?? 0) >= 129 })
    let session = try #require(server.sessions.first)
    #expect(server.sessions.count == 1 && session.listened == 40 && session.duration == 300 && abs(session.from - 40) < 1)
    #expect(try await library.unsentSessions().isEmpty)

    // Not reached: it waits, and goes along the next time.
    server.error = .offline
    playback.toggle()
    #expect(await plays(partID(2)))
    try await Task.sleep(for: .milliseconds(200))
    now.date += 30
    bench.engine.seek(to: 60)
    try await Task.sleep(for: .milliseconds(100))
    await sync.leave()
    #expect(try await library.unsentSessions().count == 1)
    await sync.refresh()
    #expect(sync.error == .offline)
    server.error = nil
    await sync.refresh()
    #expect(sync.error == nil)
    #expect(try await library.unsentSessions().isEmpty)
    #expect((server.place("b1")?.position ?? 0) >= 160)
    #expect(await library.serverLibraries().current.count == 2)
  }

  @Test func whatStandsStillGoesWhereTheListenerWasElsewhere() async throws {
    let (server, now) = (FakeServer(books: [serverBook(parts: 3)]), Now())
    let sync = ServerSync(library: library, playback: playback, server: { server }, now: { now.date })
    playback.play(partID(1), at: 10)
    #expect(await plays(partID(1)))
    server.put(ServerPlace(item: "b1", position: 250, duration: 300, updatedAt: now.date + 3600))
    now.date += 60
    await sync.refresh()
    #expect(playback.item?.id == partID(1) && playback.position < 20)

    playback.pause()
    #expect(await eventually { !playback.isPlaying })
    try await Task.sleep(for: .milliseconds(200))
    server.put(ServerPlace(item: "b1", position: 250, duration: 300, updatedAt: now.date + 7200))
    await sync.refresh()
    #expect(await eventually { playback.item?.id == partID(3) && playback.isOpen && abs(playback.position - 50) < 1 })
    #expect(!playback.isPlaying)

    // One that is only shown opens nothing.
    let other = PlayerBench(base)
    await other.playback.restore()
    #expect(other.playback.item?.id == partID(3))
    let second = ServerSync(library: library, playback: other.playback, server: { server }, now: { now.date })
    server.put(ServerPlace(item: "b1", position: 130, duration: 300, updatedAt: now.date + 9000))
    await second.refresh()
    #expect(await eventually { other.playback.item?.id == partID(2) && abs(other.playback.position - 30) < 1 })
    #expect(!other.playback.isOpen && other.engine.loads.isEmpty)
  }

  @Test func anEpisodeOfTheServerIsAnEpisodeLikeOthers() async throws {
    let (server, now) = (FakeServer(), Now())
    let sync = ServerSync(library: library, playback: playback, server: { server }, now: { now.date })
    #expect(try await sync.open(serverPodcast().item) == serverPodcast().item.showID)
    playback.play(serverEpisodeID(1))
    #expect(await plays(serverEpisodeID(1)))
    try await Task.sleep(for: .milliseconds(200))
    now.date += 20
    bench.engine.seek(to: 50)
    playback.pause()
    #expect(await eventually { (server.place("p1", "e1")?.position ?? 0) >= 50 })
    await sync.marked(serverEpisodeID(2), true)
    #expect(server.place("p1", "e2")?.isFinished == true)
    await sync.setBookFinished(serverBook().item.showID, true)
    #expect(server.place("b1")?.isFinished == true)
    // A feed that everybody can read is nothing to the server.
    await sync.marked(episodeID(1), true)
    #expect(server.sessions.count == 3)
    // Without an answer what was opened before opens still.
    server.error = .offline
    #expect(try await sync.open(serverPodcast().item) == serverPodcast().item.showID)
    await #expect(throws: ServerError.offline) { try await sync.open(serverBook("new").item) }
  }

  // MARK: addresses

  @Test func aRefusedKeyIsRenewedBeforeTheAddressIsGivenAgain() async throws {
    let server = FakeServer(books: [serverBook(parts: 5)])
    let updates = FeedUpdates(library: library, refresher: FeedRefresher(library: library, bodies: FakeBodies([:]), server: { server }))
    let source = LibraryAudioSource(id: partID(2), library: library, refresher: updates)
    #expect(try await source.url(refresh: false).absoluteString == "audiobookshelf://file/b1/1002")
    #expect(server.renewed == 0)
    var moved = serverBook(parts: 5)
    moved.parts[1].file = "9"
    server.put(moved)
    #expect(try await source.url(refresh: true).absoluteString == "audiobookshelf://file/b1/9")
    #expect(server.renewed == 1)
    server.error = .needsLogin
    await #expect(throws: ServerError.needsLogin) { try await source.url(refresh: true) }
    #expect(await updates.refresh(serverBook().item.showID) == .failed)
  }
}
