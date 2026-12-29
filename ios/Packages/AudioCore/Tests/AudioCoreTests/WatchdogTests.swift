import Foundation
import Testing
import AudioCore

private struct Scene {
  var wantsPlay = true
  var status = EngineStatus.waiting
  var time: TimeInterval = 100
  var onDisk: TimeInterval = 68
  var loaded: TimeInterval = 68
  var reachesEnd = false
}

private struct Fired: Equatable, CustomStringConvertible {
  var at: TimeInterval
  var action: Watchdog.Action
  var description: String { "\(at): \(action)" }
}

private func play(_ at: TimeInterval) -> Fired { Fired(at: at, action: .playNow) }
private func rebuild(_ at: TimeInterval) -> Fired { Fired(at: at, action: .rebuild) }

/// Steps the watchdog every 0.5 s over `from...to` and returns what it asked for.
private func run(
  _ dog: inout Watchdog, from: TimeInterval = 0, to: TimeInterval, _ scene: (TimeInterval) -> Scene
) -> [Fired] {
  stride(from: from, through: to, by: 0.5).compactMap { now in
    let s = scene(now)
    let action = dog.step(.init(
      wantsPlay: s.wantsPlay, status: s.status, time: s.time, secondsOnDisk: s.onDisk,
      loadedAhead: s.loaded, reachesEnd: s.reachesEnd, now: now))
    return action == .none ? nil : Fired(at: now, action: action)
  }
}

private func run(to: TimeInterval, _ scene: (TimeInterval) -> Scene) -> [Fired] {
  var dog = Watchdog()
  return run(&dog, to: to, scene)
}

@Suite struct WatchdogTests {
  @Test(arguments: [EngineStatus.idle, .ended])
  func doesNothingWithoutAnEpisodeToPlay(status: EngineStatus) {
    #expect(run(to: 60) { _ in Scene(status: status, reachesEnd: true) } == [])
  }

  @Test(arguments: [EngineStatus.waiting, .paused, .playing, .broken])
  func doesNothingWhenTheListenerDoesNotWantSound(status: EngineStatus) {
    #expect(run(to: 60) { _ in Scene(wantsPlay: false, status: status) } == [])
  }

  /// "1 of 9": after an hour on pause the player waits on 68 s of audio and never moves.
  @Test func nudgesThenRebuildsAStuckPlayer() {
    var dog = Watchdog()
    #expect(run(&dog, to: 3600) { _ in Scene(wantsPlay: false, status: .paused) } == [])
    let fired = run(&dog, from: 3600.5, to: 3624.5) { _ in Scene() }
    #expect(fired == [
      play(3600.5), play(3602.5), rebuild(3603.5),
      play(3604.5), play(3606.5), play(3608.5), play(3610.5), play(3612.5), rebuild(3613.5),
      play(3614.5), play(3616.5), play(3618.5), play(3620.5), play(3622.5), rebuild(3623.5),
      play(3624.5),
    ])
  }

  /// The system pauses the player a moment before it says why.
  @Test func aPauseOfTheSystemIsActedOnOnlyWhenItLasts() {
    #expect(run(to: 5) { _ in Scene(status: .paused) } == [play(0.5), play(2.5), rebuild(3), play(4.5)])
    #expect(run(to: 2.5) { Scene(status: $0 == 1 ? .paused : .playing, time: 100 + $0) } == [])
    #expect(run(to: 2.5) { Scene(status: $0 < 1 ? .playing : .paused, time: 100 + $0) } == [play(1.5)])
    #expect(run(to: 2) { Scene(wantsPlay: $0 < 1, status: $0 < 0.5 ? .playing : .paused, time: 100 + $0) } == [])
    // A look in between does not count.
    var dog = Watchdog()
    #expect([0, 0.1, 0.3].allSatisfy { now in
      let s = Scene(status: .paused)
      return dog.step(.init(
        wantsPlay: true, status: s.status, time: s.time, secondsOnDisk: s.onDisk, loadedAhead: s.loaded, reachesEnd: false,
        now: now)) == .none
    })
  }

  /// The app was held up. What the system has to say about the pause waits in the same queue.
  @Test(arguments: [1.5, 2, 4.9]) func aLateLookAtAPauseIsAFirstLook(gap: Double) {
    var dog = Watchdog()
    #expect(run(&dog, to: 1) { Scene(status: $0 < 1 ? .playing : .paused, time: 100 + $0) } == [])
    #expect(run(&dog, from: 1 + gap, to: 1.5 + gap) { _ in Scene(status: .paused, time: 101) } == [play(1.5 + gap)])
  }

  @Test func neverNudgesAnEmptyBuffer() {
    #expect(run(to: 25) { _ in Scene(loaded: 0) } == [rebuild(3), rebuild(13), rebuild(23)])
    #expect(run(to: 2.5) { _ in Scene(loaded: 0.9) } == [])
    #expect(run(to: 2.5) { _ in Scene(loaded: 1) } == [play(0), play(2)])
  }

  @Test func theLastSecondsOfTheFileAreEnough() {
    #expect(run(to: 2.5) { _ in Scene(onDisk: 0.3, loaded: 0.3, reachesEnd: true) } == [play(0), play(2)])
    #expect(run(to: 4) { _ in Scene(onDisk: 0, loaded: 0, reachesEnd: true) } == [rebuild(3)])
    #expect(run(to: 60) { _ in Scene(onDisk: 3.9, loaded: 3.9) } == [])
  }

  @Test func waitsForDataAsLongAsItTakes() {
    var dog = Watchdog()
    #expect(run(&dog, to: 900) { _ in Scene(onDisk: 0, loaded: 0) } == [])
    #expect(run(&dog, from: 900.5, to: 904) { _ in Scene(loaded: 0) } == [rebuild(903.5)])
  }

  @Test(arguments: [0.5, 1, 3])
  func leavesAPlayingPlayerAlone(rate: Double) {
    #expect(run(to: 60) { Scene(status: .playing, time: 100 + $0 * rate) } == [])
  }

  @Test func rebuildsAPlayerThatSaysPlayingButStandsStill() {
    #expect(run(to: 14) { _ in Scene(status: .playing) } == [rebuild(3), rebuild(13)])
  }

  @Test func jitterIsNotMovement() {
    let fired = run(to: 4) { Scene(status: .playing, time: $0.truncatingRemainder(dividingBy: 1) == 0 ? 100 : 100.01) }
    #expect(fired == [rebuild(3)])
  }

  @Test func movingBackIsMovement() {
    let fired = run(to: 6) { Scene(status: .playing, time: $0 < 2.5 ? 100 : 98) }
    #expect(fired == [rebuild(5.5)])
  }

  @Test func rebuildsABrokenPlayerAtOnceThenBacksOff() {
    let fired = run(to: 40) { _ in Scene(status: .broken, onDisk: 0, loaded: 0) }
    #expect(fired == [rebuild(0), rebuild(2), rebuild(6), rebuild(14), rebuild(24), rebuild(34)])
  }

  @Test func aPlayerThatBreaksSoonAfterEveryRebuildStillBacksOff() {
    // Loading for half a second between the breaks must not start the backoff again.
    let fired = run(to: 15) {
      Scene(status: $0.truncatingRemainder(dividingBy: 1) == 0 ? .broken : .waiting, onDisk: 0, loaded: 0)
    }
    #expect(fired == [rebuild(0), rebuild(2), rebuild(6), rebuild(14)])
  }

  @Test func aBreakLongAfterTheLastOneIsRebuiltAtOnce() {
    let fired = run(to: 16) { Scene(status: [0, 2, 13, 15].contains($0) ? .broken : .waiting, onDisk: 0, loaded: 0) }
    #expect(fired == [rebuild(0), rebuild(2), rebuild(13), rebuild(15)])
  }

  @Test func aRebuildMadeWithoutDataDoesNotDelayTheOneAfterTheDataCameBack() {
    let fired = run(to: 4) {
      Scene(status: $0 == 0 ? .broken : .waiting, onDisk: $0 < 1 ? 0 : 68, loaded: 0)
    }
    #expect(fired == [rebuild(0), rebuild(4)])
  }

  @Test func aBrokenPlayerIsRebuiltAsSoonAsTheDataComesBack() {
    let fired = run(to: 14.5) { Scene(status: .broken, onDisk: $0 < 14.5 ? 0 : 68, loaded: 0) }
    #expect(fired == [rebuild(0), rebuild(2), rebuild(6), rebuild(14), rebuild(14.5)])
  }

  @Test func aPlayerNoLongerBrokenGetsItsThreeSecondsAfterTheDataCameBack() {
    let fired = run(to: 12) {
      Scene(status: $0 < 9 ? .broken : .waiting, onDisk: $0 < 9 ? 0 : 68, loaded: 0)
    }
    #expect(fired == [rebuild(0), rebuild(2), rebuild(6), rebuild(12)])
  }

  @Test func aTimeThatIsNotANumberDoesNotHideMovement() {
    #expect(run(to: 10) { Scene(status: .playing, time: $0 == 0 ? .nan : 100 + $0) } == [])
    #expect(run(to: 4) { _ in Scene(status: .playing, time: .nan) } == [rebuild(3)])
  }

  @Test func aSleepRestartsTheTimers() {
    var dog = Watchdog()
    #expect(run(&dog, to: 4) { _ in Scene(loaded: 0) } == [rebuild(3)])
    // Without the restart the next rebuild would be at 13.
    #expect(run(&dog, from: 9.5, to: 13) { _ in Scene(loaded: 0) } == [rebuild(12.5)])
    // A still time seen before the sleep does not count after it.
    var other = Watchdog()
    #expect(run(&other, to: 2.5) { _ in Scene(loaded: 0) } == [])
    #expect(run(&other, from: 60, to: 63) { _ in Scene(loaded: 0) } == [rebuild(63)])
  }

  @Test func aShortGapIsNotASleep() {
    var dog = Watchdog()
    #expect(run(&dog, to: 0) { _ in Scene(loaded: 0) } == [])
    #expect(run(&dog, from: 5, to: 5) { _ in Scene(loaded: 0) } == [rebuild(5)])
  }

  @Test func pausingRestartsTheTimers() {
    let fired = run(to: 8) { Scene(wantsPlay: $0 != 2.5, loaded: 0) }
    #expect(fired == [rebuild(6)])
  }
}
