import AudioCore
import Foundation
import Testing

@testable import Library

private func id(_ number: Int) -> EpisodeID {
  number > 10 ? episodeID(number, otherURL) : episodeID(number)
}

@MainActor @Suite(.timeLimit(.minutes(2))) struct PlaybackCoordinatorTests {
  private func bench(_ clock: any Clock<Duration> = ContinuousClock()) async throws -> PlayerBench {
    PlayerBench(try await PlayerBench.library(), clock: clock)
  }

  // MARK: a start of the app

  @Test func aStartShowsTheLastEpisodeAndOpensNothing() async throws {
    let base = try await PlayerBench.library()
    try await base.library.listening.save(ListeningState(position: 100), for: id(3))
    try await base.library.updateListedPosition(of: id(3))
    try await base.library.updateSettings { $0.lastEpisode = id(3) }
    let bench = PlayerBench(base)
    await bench.playback.restore()
    #expect(bench.playback.item?.id == id(3))
    #expect(await eventually { bench.playback.next != nil })
    try await Task.sleep(for: .milliseconds(500))
    #expect(bench.playback.position == 100 && !bench.playback.isOpen && bench.playback.status == .paused)
    #expect(bench.playback.nowPlaying?.savedPlace == 100)
    #expect(bench.player.current == nil && bench.engine.loads.isEmpty)
    #expect(bench.transport.asked.isEmpty && bench.downloads.queue.loading == nil)
    #expect(!FileManager.default.fileExists(atPath: base.directory.appending(path: "Episodes").path))

    // The lock screen, headphones or the mini player.
    bench.take(.toggle)
    #expect(await eventually { bench.playback.status == .playing })
    #expect(bench.engine.loads.map(\.place) == [100] && bench.engine.loads[0].playing)
    #expect(bench.playback.nowPlaying?.savedPlace == nil)
  }

  @Test func showingThePlayerOpensPausedAndAPlayMeanwhileCounts() async throws {
    let base = try await PlayerBench.library()
    try await base.library.updateSettings { $0.lastEpisode = id(3) }
    let bench = PlayerBench(base)
    await bench.playback.restore()
    bench.playback.showPlayer()
    #expect(await eventually { bench.playback.isOpen })
    #expect(bench.playback.status == .paused && bench.engine.loads.map(\.playing) == [false])

    let other = PlayerBench(base)
    await other.playback.restore()
    other.playback.showPlayer()
    other.take(.play)
    #expect(await eventually { other.playback.status == .playing })
  }

  /// Headphones have started the app.
  @Test func aPlayCommandMayComeFirstOfAll() async throws {
    let base = try await PlayerBench.library()
    try await base.library.updateSettings { $0.lastEpisode = id(3) }
    let bench = PlayerBench(base)
    bench.take(.play)
    await bench.playback.restore()
    #expect(await eventually { bench.playback.isOpen && bench.playback.status == .playing })
    #expect(bench.playback.item?.id == id(3) && bench.engine.loads.count == 1)
  }

  /// The press on an episode also shows the player, and that opens the episode of the last time.
  @Test(arguments: [2, 3]) func thePressThatShowsThePlayerPlaysWhatWasPressed(number: Int) async throws {
    let base = try await PlayerBench.library()
    try await base.library.updateSettings { $0.lastEpisode = id(3) }
    let bench = PlayerBench(base)
    await bench.playback.restore()
    bench.playback.play(id(number))
    bench.playback.showPlayer()
    #expect(await eventually { bench.playback.isOpen && bench.playback.status == .playing })
    #expect(bench.playback.item?.id == id(number) && bench.engine.loads.map(\.id) == [id(number)])
  }

  /// In the metro: what follows is known although nobody has read the disk yet.
  @Test func aStartWithoutANetworkFindsWhatIsOnDisk() async throws {
    let base = try await PlayerBench.library()
    try await base.library.updateSettings { $0.lastEpisode = id(3) }
    try await PlayerBench(base).fill(id(5))
    let bench = PlayerBench(base)
    bench.playback.hasNetwork = false
    await bench.playback.restore()
    #expect(await eventually { bench.playback.next?.id == id(5) })
    #expect(bench.downloads.stored.isEmpty)
  }

  @Test func withoutALastEpisodePlayTakesTheQueue() async throws {
    let bench = try await bench()
    try await bench.library.enqueue(id(4))
    await bench.playback.restore()
    #expect(bench.playback.item == nil && bench.playback.status == .empty)
    #expect(await eventually { bench.playback.next?.id == id(4) })
    bench.take(.play)
    #expect(await eventually { bench.playback.isOpen && bench.playback.item?.id == id(4) })
    #expect(await eventually { await bench.queue().isEmpty })
  }

  // MARK: opening

  @Test func anEpisodeThatStartsLeavesTheQueueAndTheOneBeforeKeepsItsPlace() async throws {
    let bench = try await bench()
    try await bench.library.listening.save(ListeningState(position: 50), for: id(2))
    try await bench.library.enqueue(id(2))
    try await bench.library.enqueue(id(4))
    #expect(await bench.play(1, at: 300))
    #expect(bench.engine.snapshot.time >= 300)
    #expect(await bench.play(2))
    #expect(bench.engine.loads.last?.place == 50)
    #expect(await eventually { await bench.queue() == [id(4)] })
    // At once, not after a minute.
    #expect(await eventually { await bench.row(id(1))?.listedPosition ?? 0 >= 300 })
    #expect(try bench.library.currentSettings().lastEpisode == id(2))
  }

  @Test func ofQuickTapsTheLastOneCounts() async throws {
    let bench = try await bench()
    for number in 1...4 { bench.playback.play(id(number)) }
    #expect(await eventually { bench.playback.isOpen && bench.playback.item?.id == id(4) })
    try await Task.sleep(for: .milliseconds(300))
    #expect(bench.player.current == id(4) && bench.playback.item?.id == id(4))
    #expect(await eventually { bench.playback.settings.lastEpisode == id(4) })
  }

  @Test(arguments: [false, true]) func anUnknownEpisodeStopsNothing(first: Bool) async throws {
    let bench = try await bench()
    let unknown = EpisodeID(rawValue: "unknown")
    if first { bench.playback.play(unknown) }
    bench.playback.play(id(1))
    if !first { bench.playback.play(unknown) }
    #expect(await eventually { bench.playback.isOpen && bench.playback.status == .playing })
    #expect(bench.playback.item?.id == id(1))
    bench.playback.play(unknown)
    try await Task.sleep(for: .milliseconds(200))
    #expect(bench.playback.isOpen && bench.playback.status == .playing)
  }

  @Test func playingTheOpenEpisodeGoesThroughTheSession() async throws {
    let bench = try await bench()
    #expect(await bench.play(1))
    bench.playback.pause()
    #expect(bench.playback.status == .paused)
    #expect(await bench.play(1, at: 200))
    #expect(await eventually { bench.playback.status == .playing && bench.playback.position >= 200 })
    #expect(bench.sent == [.pause, .seek(200), .play] && bench.engine.loads.count == 1)
  }

  /// A press on a phrase of the transcript, a few seconds back.
  @Test func aShortJumpFromTheTranscriptLeavesAFlag() async throws {
    let bench = try await bench()
    #expect(await bench.play(1, at: 200))
    #expect(await eventually { bench.playback.isOpen && bench.playback.position >= 200 })
    bench.playback.pause()
    bench.playback.play(id(1), at: 190, showFlag: .always)
    #expect(await eventually { (bench.playback.listening.flag ?? 0) >= 200 })
  }

  /// Review Focus 4.
  @Test func anEpisodeThatLeavesItsFeedPlaysOn() async throws {
    let bench = try await bench()
    #expect(await bench.play(3, at: 100))
    try await bench.library.merge(feed("Подкаст 1", [item(4), item(5)]), from: mainURL)
    try await bench.library.unsubscribe(ShowID(feedURL: mainURL))
    #expect(await eventually { bench.playback.item?.episode.isGone == true })
    #expect(bench.playback.isOpen && bench.playback.status == .playing && bench.engine.loads.count == 1)
    bench.playback.pause()
    #expect(await eventually { await bench.row(id(3))?.listedPosition ?? 0 >= 100 })
  }

  // MARK: commands while an episode opens

  private struct Wish: CustomTestStringConvertible {
    var testDescription: String
    var commands: [SessionEvent]
    var plays: Bool
    var place: Double
  }

  /// Said in the same turn, or when the episode is already half in the player.
  @Test(
    arguments: [
      Wish(testDescription: "pause", commands: [.pause], plays: false, place: 50),
      Wish(testDescription: "pause and play", commands: [.pause, .play], plays: true, place: 50),
      Wish(testDescription: "toggle", commands: [.toggle], plays: false, place: 50),
      Wish(testDescription: "seek", commands: [.seek(200)], plays: true, place: 200),
      Wish(testDescription: "seek and skip", commands: [.seek(200), .skipForward, .skipBackward], plays: true, place: 215),
      Wish(testDescription: "skip", commands: [.skipForward], plays: true, place: 80),
      Wish(testDescription: "a call", commands: [.interruptionBegan(.other)], plays: false, place: 50),
      Wish(
        testDescription: "a call that is over", commands: [.interruptionBegan(.other), .interruptionEnded(shouldResume: true)],
        plays: true, place: 50),
    ], [0, 1, 2, 5])
  private func theLastWishCounts(wish: Wish, milliseconds: Int) async throws {
    let bench = try await bench()
    try await bench.library.listening.save(ListeningState(position: 50), for: id(2))
    #expect(await bench.play(1))
    bench.playback.play(id(2))
    if milliseconds > 0 { try await Task.sleep(for: .milliseconds(milliseconds)) }
    for command in wish.commands { bench.take(command) }
    #expect(await eventually { bench.playback.isOpen && bench.playback.item?.id == id(2) })
    #expect(await eventually { bench.playback.status == (wish.plays ? .playing : .paused) })
    #expect((wish.place...wish.place + 5).contains(bench.playback.position), "\(bench.playback.position)")
    try await Task.sleep(for: .milliseconds(100))
    #expect(bench.playback.isPlaying == wish.plays)
  }

  @Test func aCallWhileAnEpisodeOpensStillOwesTheResume() async throws {
    let bench = try await bench()
    #expect(await bench.play(1))
    bench.playback.play(id(2))
    bench.take(.interruptionBegan(.other))
    #expect(await eventually { bench.playback.isOpen && bench.playback.item?.id == id(2) })
    #expect(bench.playback.status == .paused)
    bench.take(.interruptionEnded(shouldResume: true))
    #expect(await eventually { bench.playback.status == .playing })
  }

  @Test func aMarkWhileAnEpisodeOpensIsItsEnd() async throws {
    let bench = try await bench()
    bench.playback.play(id(3))
    #expect(await eventually { bench.playback.item?.id == id(3) })
    bench.playback.setFinished(id(3), true)
    #expect(await eventually { bench.playback.isOpen && bench.playback.item?.id == id(4) })
    #expect(await eventually { await bench.row(id(3))?.isFinished == true })
  }

  // MARK: what follows

  private enum Rules { case common(EndRule), show(EndRule), once(EndRule) }

  @Test(arguments: [
    (Rules.common(.queue), 12), (.common(.nextInShow), 4), (.common(.newest), 13), (.common(.stop), nil),
    (.show(.nextInShow), 4), (.once(.newest), 13), (.once(.stop), nil),
  ] as [(Rules, Int?)])
  private func theRuleChoosesWhatFollows(rules: Rules, next: Int?) async throws {
    let bench = try await bench()
    try await bench.library.enqueue(id(12))
    #expect(await bench.play(3))
    #expect(await eventually { bench.playback.next?.id == id(12) })
    switch rules {
    case .common(let rule): bench.playback.change { $0.endRule = rule }
    case .show(let rule): try await bench.library.setEndRule(rule, for: ShowID(feedURL: mainURL))
    case .once(let rule): bench.playback.setOnceRule(rule)
    }
    #expect(await eventually { bench.playback.next?.id == next.map(id) })
    bench.engine.end()
    if let next {
      #expect(await eventually { bench.playback.isOpen && bench.playback.item?.id == id(next) })
      #expect(bench.notices.isEmpty && bench.playback.status == .playing)
    } else {
      #expect(await eventually { bench.notices == [.episodeEnded] })
      #expect(bench.playback.item?.id == id(3) && bench.playback.status == .paused)
    }
    #expect(await eventually { await bench.row(id(3))?.isFinished == true })
    // Only for the episode it was chosen for.
    #expect(await eventually { bench.playback.settings.onceRule == nil })
  }

  /// The press is still being read from the library when the open one ends.
  @Test func aPressAsTheOpenEpisodeEndsCounts() async throws {
    let bench = try await bench()
    #expect(await bench.play(1))
    #expect(await eventually { bench.playback.next?.id == id(2) })
    bench.playback.play(id(12))
    bench.engine.end()
    #expect(await eventually { bench.playback.isOpen && bench.playback.item?.id == id(12) })
    try await Task.sleep(for: .milliseconds(200))
    #expect(bench.playback.item?.id == id(12) && bench.playback.status == .playing)
    #expect(await eventually { await bench.row(id(1))?.isFinished == true })
  }

  @Test func theOnceRuleEndsWithAnotherEpisode() async throws {
    let bench = try await bench()
    #expect(await bench.play(1))
    bench.playback.setOnceRule(.stop)
    #expect(await eventually { bench.playback.onceRule == .stop && bench.playback.next == nil })
    #expect(await bench.play(2))
    #expect(bench.playback.onceRule == nil)
    #expect(await eventually { bench.playback.next?.id == id(3) })
  }

  /// The end comes before anybody has worked out what follows.
  @Test func anEndRightAfterTheStartIsFollowedToo() async throws {
    let bench = try await bench()
    bench.playback.play(id(3))
    #expect(await eventually { bench.playback.isOpen })
    bench.playback.setFinished(id(3), true)
    #expect(await eventually { bench.playback.isOpen && bench.playback.item?.id == id(4) })
  }

  @Test func withoutANetworkOnlyWhatIsOnDiskFollows() async throws {
    let bench = try await bench()
    try await bench.fill(id(5))
    try await bench.fill(id(4), upTo: 0.5)
    try await bench.library.setDuration(100, for: id(4))
    try await bench.library.listening.save(ListeningState(position: 80), for: id(4))
    try await bench.library.updateListedPosition(of: id(4))
    await bench.downloads.readStored()
    #expect(await bench.play(3))
    #expect(await eventually { bench.playback.next?.id == id(4) })
    bench.playback.hasNetwork = false
    // The bytes of 4 end before its place.
    #expect(await eventually { bench.playback.next?.id == id(5) })
    bench.playback.hasNetwork = true
    #expect(await eventually { bench.playback.next?.id == id(4) })
  }

  @Test func theNextOneLoadsOnceTheOpenOneIsComplete() async throws {
    let bench = try await bench()
    #expect(await bench.play(3))
    #expect(await eventually { bench.playback.next?.id == id(4) })
    try await Task.sleep(for: .milliseconds(300))
    #expect(bench.downloads.queue.loading == nil)
    try await bench.fill(id(3))
    #expect(await eventually { bench.downloads.queue.loading == id(4) })
  }

  // MARK: marks

  @Test func aMarkOnTheOpenEpisodeIsItsEndAndCanBeTakenBack() async throws {
    let bench = try await bench()
    #expect(await bench.play(3, at: 100))
    #expect(await eventually { bench.playback.next?.id == id(4) })
    bench.playback.setFinished(id(3), true)
    #expect(await eventually { bench.playback.isOpen && bench.playback.item?.id == id(4) })
    #expect(await eventually { await bench.row(id(3))?.isFinished == true })
    // Nobody wants the rest of it.
    #expect(await eventually { bench.player.downloading == [id(4)] })

    bench.playback.change { $0.endRule = .stop }
    #expect(await eventually { bench.playback.next == nil })
    bench.playback.setFinished(id(4), true)
    #expect(await eventually { await bench.row(id(4))?.isFinished == true })
    // Through the player alone: what it saves later must not bring the mark back.
    bench.playback.setFinished(id(4), false)
    #expect(await eventually { await bench.row(id(4))?.isFinished == false })
    bench.playback.toggle()
    try await Task.sleep(for: .milliseconds(1200))
    #expect(await bench.row(id(4))?.isFinished == false)
    #expect(try await bench.library.listening.load(id(4))?.finished == false)
  }

  @Test func aMarkOnAnotherEpisodeDoesNotTouchThePlayer() async throws {
    let bench = try await bench()
    #expect(await bench.play(3))
    bench.playback.setFinished(id(4), true)
    #expect(await eventually { await bench.row(id(4))?.isFinished == true })
    #expect(await eventually { bench.playback.next?.id == id(5) })
    #expect(bench.playback.status == .playing && bench.engine.loads.count == 1)
  }

  @Test func aMarkDuringACallIsNotUndoneByItsEnd() async throws {
    let bench = try await bench()
    bench.playback.change { $0.endRule = .stop }
    #expect(await bench.play(3, at: 100))
    #expect(await eventually { bench.playback.settings.endRule == .stop && bench.playback.next == nil })
    bench.take(.interruptionBegan(.other))
    bench.playback.setFinished(id(3), true)
    #expect(await eventually { bench.notices == [.episodeEnded] })
    bench.take(.interruptionEnded(shouldResume: true))
    try await Task.sleep(for: .milliseconds(300))
    #expect(bench.playback.status == .paused && bench.playback.listening.finished)
  }

  // MARK: sleep timer, Review Focus 5

  @Test func theTimerFadesStopsAndGivesTheVolumeBack() async throws {
    let bench = try await bench(FastClock(speed: 25))
    #expect(!bench.playback.startSleepTimer(.minutes(15)))
    #expect(await bench.play(3, at: 500))
    #expect(!bench.playback.startSleepTimer(.minutes(0)))
    #expect(bench.playback.startSleepTimer(.minutes(1)))
    #expect(bench.playback.sleep.isRunning && bench.playback.sleep.secondsLeft == 60)
    // A stall and another episode in between change nothing.
    bench.engine.stall(true)
    #expect(await eventually { bench.playback.sleep.secondsLeft ?? 60 < 50 })
    bench.engine.stall(false)
    #expect(await bench.play(4))
    #expect(await eventually { bench.notices == [.sleepTimerStopped] })
    #expect(bench.sent.last == .pause && bench.playback.status == .paused)
    #expect(await eventually { bench.engine.volume == 1 })
    let volumes = bench.engine.volumes.dropLast()
    #expect(volumes.count > 3 && volumes.last! < 0.2 && Array(volumes) == volumes.sorted(by: >))
    #expect(!bench.playback.sleep.isRunning && bench.playback.sleep.secondsLeft == nil)

    // In the morning the app is gone.
    #expect(await eventually { bench.playback.settings.sleepBookmark?.episode == id(3) })
    let morning = PlayerBench(bench.base)
    await morning.playback.restore()
    #expect(morning.playback.item?.id == id(4))
    #expect(await eventually { morning.playback.sleep.bookmarkTitle == "Выпуск 3" })
    morning.playback.returnToSleepBookmark()
    #expect(await eventually { morning.playback.isOpen && morning.playback.item?.id == id(3) })
    #expect(await eventually { (500..<505).contains(morning.playback.position) })
    #expect(await eventually { morning.playback.settings.sleepBookmark == nil })
    #expect(morning.playback.sleep.bookmark == nil)
  }

  @Test func aTimerForTheEndOfTheEpisodeGoesBeforeTheRule() async throws {
    let bench = try await bench()
    #expect(await bench.play(3))
    #expect(await eventually { bench.playback.next?.id == id(4) })
    #expect(bench.playback.startSleepTimer(.endOfEpisode))
    bench.engine.end()
    #expect(await eventually { bench.notices == [.sleepTimerEndedWithEpisode] })
    try await Task.sleep(for: .milliseconds(300))
    #expect(bench.playback.item?.id == id(3) && !bench.playback.sleep.isRunning)
  }

  @Test func moreTimeWhileItFadesBringsTheVolumeBack() async throws {
    let bench = try await bench(FastClock(speed: 25))
    #expect(await bench.play(3))
    #expect(bench.playback.startSleepTimer(.minutes(1)))
    #expect(await eventually { bench.engine.volume < 1 })
    bench.playback.extendSleepTimer()
    #expect(await eventually { bench.engine.volume == 1 })
    #expect(bench.playback.sleep.secondsLeft ?? 0 > 800 && bench.playback.status == .playing)
    bench.playback.turnOffSleepTimer()
    #expect(!bench.playback.sleep.isRunning && bench.playback.sleep.bookmark != nil)
  }

  // MARK: what is remembered

  @Test func theSpeedIsKept() async throws {
    let base = try await PlayerBench.library()
    let bench = PlayerBench(base)
    bench.playback.setRate(1.7)
    #expect(await eventually { (try? base.library.currentSettings().rate) == 1.7 })
    let again = PlayerBench(base)
    #expect(again.player.rate == 1.7 && again.playback.settings.rate == 1.7)
  }

  /// «Запомнить»: the episodes of the show play at its own speed and pitch, the others at the common ones, which go back to those before.
  @Test func aShowKeepsItsOwnSpeedAndPitch() async throws {
    let bench = try await bench()
    #expect(await bench.play(1))
    let show = try #require(bench.playback.item?.episode.showID)
    bench.playback.setRate(1.5)
    #expect(await eventually { bench.playback.settings.rate == 1.5 })
    bench.playback.tryOutPitch(1)
    #expect(bench.sounds.last?.pitch == 1)
    bench.playback.setPitch(1)
    #expect(await eventually { bench.playback.settings.pitch == 1 })

    bench.playback.rememberSpeed(ShowSpeed(rate: 1.5, pitch: 1), common: ShowSpeed(rate: 1, pitch: 0))
    #expect(bench.playback.showSpeed == ShowSpeed(rate: 1.5, pitch: 1))
    #expect(await eventually { bench.playback.settings.rate == 1 && bench.playback.settings.pitch == 0 })
    #expect(await eventually { await self.speed(of: show, in: bench) == ShowSpeed(rate: 1.5, pitch: 1) })
    #expect(bench.player.rate == 1.5 && bench.sounds.last?.pitch == 1)

    // Changes while it plays are its own.
    bench.playback.setRate(1.8)
    bench.playback.setPitch(0.5)
    #expect(await eventually { await self.speed(of: show, in: bench) == ShowSpeed(rate: 1.8, pitch: 0.5) })
    #expect(bench.playback.settings.rate == 1 && bench.playback.settings.pitch == 0)

    #expect(await bench.play(11, of: otherURL))
    #expect(bench.player.rate == 1 && bench.sounds.last?.pitch == 0 && bench.playback.showSpeed == nil)
    #expect(await bench.play(2))
    #expect(bench.player.rate == 1.8 && bench.sounds.last?.pitch == 0.5)

    // «Забыть»: at once the common ones.
    bench.playback.setSpeed(nil, of: show)
    #expect(bench.player.rate == 1 && bench.sounds.last?.pitch == 0)
    #expect(await eventually { await self.speed(of: show, in: bench) == nil })
    bench.playback.setRate(1.2)
    #expect(await eventually { bench.playback.settings.rate == 1.2 })
  }

  /// «Удалить из кэша» of the open episode: it is closed as after a start, its audio goes and stays away, and a play opens it anew.
  @Test func theAudioOfTheOpenEpisodeIsDeleted() async throws {
    let bench = try await bench()
    try await bench.fill(id(1))
    #expect(await bench.play(1, at: 100))
    #expect(await bench.files.stored(id(1)) != nil)
    bench.playback.deleteAudio(of: id(1))
    #expect(bench.player.current == nil && !bench.playback.isOpen && bench.playback.item?.id == id(1))
    #expect(await eventually { await bench.files.stored(id(1)) == nil && bench.playback.status == .paused })
    #expect(await eventually { await bench.row(id(1))?.listedPosition ?? 0 >= 100 })
    try await Task.sleep(for: .milliseconds(300))
    #expect(bench.downloads.queue.loading != id(1))
    bench.take(.toggle)
    #expect(await eventually { bench.playback.isOpen && bench.playback.status == .playing })
    #expect(bench.engine.loads.last?.place ?? 0 >= 100)
  }

  private func speed(of show: ShowID, in bench: PlayerBench) async -> ShowSpeed? {
    for await shows in bench.library.speedShows() { return shows.first { $0.id == show }?.speed }
    return nil
  }

  @Test func theSoundIsSetAtTheStartAndWithEveryChange() async throws {
    let base = try await PlayerBench.library()
    try await base.library.updateSettings { ($0.equalizer, $0.deesser) = (.loudness, .light) }
    let bench = PlayerBench(base)
    let first = SoundShape(gains: [5, 2, -1, 0, -1, 4], deesser: .light)
    // Before anything has answered: an episode that is opened at once sounds right from its first second.
    #expect(bench.sounds == [first])

    bench.playback.change { ($0.equalizer, $0.equalizerGains) = (.manual, [1, 0, 0, 0, 0, 0]) }
    let own = SoundShape(gains: [1, 0, 0, 0, 0, 0], deesser: .light)
    #expect(await eventually { bench.sounds == [first, own] })
    // Another setting does not touch it.
    bench.playback.change { $0.rate = 1.5 }
    #expect(await eventually { bench.playback.settings.rate == 1.5 })
    #expect(bench.sounds == [first, own])

    bench.playback.tryOut(.flat)
    #expect(bench.sounds == [first, own, .flat])
    #expect(try base.library.currentSettings().sound == own)
  }

  @Test func aPauseAndTheBackgroundShowThePlaceInTheLists() async throws {
    let bench = try await bench()
    #expect(await bench.play(1, at: 100))
    bench.playback.pause()
    #expect(await eventually { await bench.row(id(1))?.listedPosition ?? 0 >= 100 })
    #expect(await bench.play(1, at: 400))
    #expect(await eventually { bench.playback.position >= 400 })
    await bench.playback.appEnteredBackground()
    #expect(await bench.row(id(1))?.listedPosition ?? 0 >= 400)
  }

  @Test func theLengthIsLearnedFromTheFileAndNotFromTheHint() async throws {
    let bench = try await bench()
    var known = item(1)
    known.duration = 600
    try await bench.library.merge(feed([known, item(2)]), from: mainURL)
    // The player guesses while a part is missing: the feed knows better.
    bench.engine.fileDuration = 222
    #expect(await bench.play(1))
    #expect(bench.playback.duration == 222)
    try await Task.sleep(for: .milliseconds(300))
    #expect(await bench.row(id(1))?.duration == 600)
    // Nothing is known: better a guess.
    #expect(await bench.play(2))
    #expect(await eventually { await bench.row(id(2))?.duration == 222 })
    // The whole file is right.
    try await bench.fill(id(1))
    #expect(await bench.play(1))
    #expect(await eventually { await bench.row(id(1))?.duration == 222 })
  }

  // MARK: chapters

  @Test func theChaptersOfTheFileWinWhenItsTagArrives() async throws {
    let bench = try await bench()
    var first = item(1)
    first.chapters = [Chapter(start: 0, title: "Из фида"), Chapter(start: 60, title: "Дальше")]
    try await bench.library.merge(feed([first]), from: mainURL)
    let data = fixture("chapters-v3.mp3")
    try await bench.fill(id(1), data, upTo: 0.001)
    #expect(await bench.play(1))
    #expect(bench.playback.chapters.map(\.title) == ["Из фида", "Дальше"])
    try await bench.fill(id(1), data)
    guard case .chapters(let expected) = ChapterFile.read({ data.dropFirst(Int($0)).prefix($1) }) else {
      Issue.record("the fixture has no chapters")
      return
    }
    #expect(await eventually { bench.playback.chapters == expected })
    bench.playback.seek(to: expected[1].start)
    #expect(await eventually { bench.playback.chapter == expected[1] })
    // Known the next time before the file is open.
    #expect(try await bench.library.currentEpisode(id(1))?.chapters == expected)
  }

  /// Of an episode that was never opened: known at the start, for its page, and as soon as it is loaded.
  @Test func theChaptersOfAFileAreReadWithoutOpeningIt() async throws {
    let base = try await PlayerBench.library()
    let data = fixture("chapters-v3.mp3")
    try await base.library.updateSettings { $0.lastEpisode = id(3) }
    let before = PlayerBench(base)
    for number in [3, 4, 5] { try await before.fill(id(number), data) }
    func chapters(_ number: Int) async throws -> Int { try await base.library.currentEpisode(id(number))?.chapters.count ?? 0 }

    let bench = PlayerBench(base)
    await bench.playback.restore()
    #expect(try await chapters(3) >= 2)
    #expect(await eventually { bench.playback.chapters.count >= 2 })
    #expect(try await chapters(4) == 0)
    await bench.playback.readChapters(of: id(4))
    #expect(try await chapters(4) >= 2)
    bench.downloads.load(id(5))
    #expect(await eventually { (try? await chapters(5)) ?? 0 >= 2 })
    #expect(bench.player.current == nil && bench.engine.loads.isEmpty && bench.transport.asked.isEmpty)
  }

  @Test func aFileIsReadUntilItHasAnswered() async throws {
    let bench = try await bench()
    let data = fixture("chapters-v3.mp3")
    func chapters() async throws -> Int { try await bench.library.currentEpisode(id(1))?.chapters.count ?? 0 }
    // Nothing there: no file is made for it.
    await bench.playback.readChapters(of: id(1))
    #expect(await bench.files.usedBytes() == 0)
    try await bench.fill(id(1), data, upTo: 0.001)
    await bench.playback.readChapters(of: id(1))
    #expect(try await chapters() == 0)
    try await bench.fill(id(1), data)
    await bench.playback.readChapters(of: id(1))
    #expect(try await chapters() >= 2)
    // Not again, also not when it is opened.
    try await bench.library.setChapters([], for: id(1))
    await bench.playback.readChapters(of: id(1))
    #expect(await bench.play(1))
    try await Task.sleep(for: .milliseconds(200))
    #expect(try await chapters() == 0)
  }

  @Test func aChapterFileIsLoadedWhenNothingElseHasChapters() async throws {
    let base = try await PlayerBench.library()
    var first = item(1)
    first.chaptersURL = url("https://example.com/chapters.json")
    try await base.library.merge(feed([first]), from: mainURL)
    let json = #"{"chapters":[{"startTime":0,"title":"Начало"},{"startTime":100,"title":"Середина"},{"startTime":200,"title":"Конец"}]}"#
    let bodies = FakeBodies(["https://example.com/chapters.json": .body(Data(json.utf8))])
    let bench = PlayerBench(base, bodies: bodies)
    #expect(await bench.play(1, at: 150))
    #expect(await eventually { bench.playback.chapter?.title == "Середина" })
    #expect(bench.playback.nowPlaying?.chapter == "Середина")
    bench.playback.nextChapter()
    #expect(await eventually { bench.playback.chapterIndex == 2 })
    bench.playback.previousChapter()
    #expect(await eventually { bench.playback.chapterIndex == 1 })
    #expect(bodies.calls.count == 1)
  }
}
