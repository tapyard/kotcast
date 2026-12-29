import Foundation
import Testing

@testable import AudioCore

/// Runs events one after another, the way the bridge does: whether sound is wanted follows from the calls made before.
private final class Player {
  var mapping = SessionMapping()
  var wantsSound: Bool
  /// Seconds on the clock of the bridge.
  var now: TimeInterval = 0

  init(wantsSound: Bool = true) { self.wantsSound = wantsSound }

  func take(_ event: SessionEvent) -> [ControllerCall] {
    let calls = mapping.calls(for: event, wantsSound: wantsSound, at: now)
    for call in calls {
      switch call {
      case .play: wantsSound = true
      case .pause: wantsSound = false
      case .toggle: wantsSound.toggle()
      default: break
      }
    }
    return calls
  }
}

private let call = SessionEvent.interruptionBegan(.other)
private let callEnded = SessionEvent.interruptionEnded(shouldResume: true)

struct SessionMappingTests {
  @Test func aCallPausesAndItsEndPlaysAgain() {
    let player = Player()
    #expect(player.take(call) == [.pause])
    #expect(player.take(callEnded) == [.play])
  }

  @Test func theEndOfACallWithoutShouldResumeStaysPaused() {
    let player = Player()
    #expect(player.take(call) == [.pause])
    #expect(player.take(.interruptionEnded(shouldResume: false)) == [])
    #expect(player.take(callEnded) == [])
  }

  @Test func aPausedPlayerStaysPausedAfterACall() {
    let player = Player(wantsSound: false)
    #expect(player.take(call) == [])
    #expect(player.take(callEnded) == [])
  }

  @Test func anEndWithoutABeginningDoesNothing() {
    let player = Player(wantsSound: false)
    #expect(player.take(callEnded) == [])
  }

  /// The second one begins when we are paused already: it must not forget that sound was wanted before the first.
  @Test func twoInterruptionsInARow() {
    let player = Player()
    #expect(player.take(call) == [.pause])
    #expect(player.take(call) == [])
    #expect(player.take(callEnded) == [.play])
    #expect(player.take(callEnded) == [])
  }

  @Test(arguments: [SessionEvent.pause, .play, .toggle])
  func aCommandDuringACallTakesTheDecisionAway(command: SessionEvent) {
    let player = Player()
    _ = player.take(call)
    _ = player.take(command)
    #expect(player.take(callEnded) == [])
  }

  @Test func pauseDuringACallThenPlayAndPauseAgainStaysPaused() {
    let player = Player()
    _ = player.take(call)
    #expect(player.take(.play) == [.play])
    #expect(player.take(.pause) == [.pause])
    #expect(player.take(callEnded) == [])
  }

  @Test func skippingDuringACallKeepsTheResume() {
    let player = Player()
    _ = player.take(call)
    #expect(player.take(.skipForward) == [.skip(30)])
    #expect(player.take(.skipBackward) == [.skip(-15)])
    #expect(player.take(.seek(100)) == [.seek(100)])
    #expect(player.take(.seek(100, showFlag: .always)) == [.seek(100, showFlag: .always)])
    #expect(player.take(.rate(1.5)) == [.setRate(1.5)])
    #expect(player.take(callEnded) == [.play])
  }

  /// The steps of the settings; a number that is none of the choices becomes the nearest.
  @Test func theStepsAreThoseOfTheSettings() {
    var mapping = SessionMapping()
    mapping.steps = SkipSteps(back: 10, forward: 60)
    #expect(mapping.calls(for: .skipBackward, wantsSound: true, at: 0) == [.skip(-10)])
    #expect(mapping.calls(for: .skipForward, wantsSound: true, at: 0) == [.skip(60)])
    #expect(SkipSteps(back: 14, forward: 1000) == SkipSteps(back: 15, forward: 60))
    #expect(SkipSteps(back: -5, forward: 37) == SkipSteps(back: 10, forward: 30))
  }

  /// Headphones pulled out during a call: the speaker must stay silent afterwards.
  @Test func losingTheOutputDuringACallCancelsTheResume() {
    let player = Player()
    #expect(player.take(call) == [.pause])
    #expect(player.take(.outputLost) == [])
    #expect(player.take(callEnded) == [])
  }

  @Test func losingTheOutputPauses() {
    let player = Player()
    #expect(player.take(.outputLost) == [.pause])
    #expect(player.take(.outputLost) == [])
  }

  /// The interruption of a disconnected route comes with the route change, in either order, and is not to be resumed.
  @Test(arguments: [false, true])
  func aDisconnectedRouteNeverResumes(routeChangeFirst: Bool) {
    let player = Player()
    let interruption = SessionEvent.interruptionBegan(.routeDisconnected)
    let events = routeChangeFirst ? [.outputLost, interruption] : [interruption, .outputLost]
    #expect(events.flatMap { player.take($0) } == [.pause])
    #expect(player.take(callEnded) == [])
  }

  @Test func otherRouteChangesDoNothing() {
    let player = Player()
    #expect(player.take(.routeChanged) == [])
    let paused = Player(wantsSound: false)
    #expect(paused.take(.routeChanged) == [])
  }

  @Test func aResetOfTheMediaServicesConfiguresAgainThenRebuilds() {
    let player = Player()
    #expect(player.take(.mediaServicesReset) == [.configureSession, .rebuild])
    let paused = Player(wantsSound: false)
    #expect(paused.take(.mediaServicesReset) == [.configureSession, .rebuild])
  }

  /// iOS may send the end hours later, or never and then a later interruption sends one.
  @Test(arguments: [(59.0, [ControllerCall.play]), (61.0, [])])
  func aResumeIsOwedForAnHour(minutes: Double, calls: [ControllerCall]) {
    let player = Player()
    player.now = 1000
    _ = player.take(call)
    player.now += minutes * 60
    #expect(player.take(callEnded) == calls)
  }

  /// The hour runs from the first interruption: a second one while paused does not start it anew.
  @Test func aSecondInterruptionDoesNotProlongTheDebt() {
    let player = Player()
    _ = player.take(call)
    player.now = 50 * 60
    _ = player.take(call)
    player.now = 61 * 60
    #expect(player.take(callEnded) == [])
  }

  /// Sound that the screens started without the bridge, then another call: the hour runs from this one.
  @Test func aCallDuringNewSoundStartsTheHourAnew() {
    let player = Player()
    _ = player.take(call)
    player.wantsSound = true
    player.now = 2 * 3600
    _ = player.take(call)
    player.now += 60
    #expect(player.take(callEnded) == [.play])
  }

  @Test func theCommandsGoThrough() {
    let player = Player(wantsSound: false)
    #expect(player.take(.play) == [.play])
    #expect(player.take(.pause) == [.pause])
    #expect(player.take(.toggle) == [.toggle])
  }

  /// A button of headphones during a call that paused us means play.
  @Test func toggleDuringACallPlays() {
    let player = Player()
    _ = player.take(call)
    #expect(player.take(.toggle) == [.toggle])
    #expect(player.wantsSound)
    #expect(player.take(callEnded) == [])
  }

  /// The app was started anew and nobody has opened anything.
  @Test(arguments: [
    (SessionEvent.play, [ControllerCall.openSaved]), (.toggle, [.openSaved]), (.pause, [.pause]), (.rate(2), [.setRate(2)]),
    (.interruptionBegan(.other), []), (.mediaServicesReset, [.configureSession, .rebuild]),
  ])
  func withNothingOpenAPlayCommandOpensTheSavedEpisode(event: SessionEvent, calls: [ControllerCall]) {
    var mapping = SessionMapping()
    #expect(mapping.calls(for: event, wantsSound: false, isOpen: false, at: 0) == calls)
  }
}
