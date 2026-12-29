import Foundation

/// Why the system took the audio away.
public enum InterruptionReason: Equatable, Sendable {
  /// A call, Siri, an alarm, another app.
  case other
  /// The device that played was disconnected.
  case routeDisconnected
}

/// Something from outside the screens: the audio session, the lock screen, headphones. The screens send their play and pause
/// here too, so that a pause during an interruption is known.
public enum SessionEvent: Equatable, Sendable {
  case interruptionBegan(InterruptionReason)
  case interruptionEnded(shouldResume: Bool)
  /// Headphones pulled out, Bluetooth gone.
  case outputLost
  /// Any other change of the route: a new device, another category.
  case routeChanged
  case mediaServicesReset
  case play, pause, toggle, skipBackward, skipForward
  /// `showFlag`: `.always` marks the place that is left, however short the way.
  case seek(TimeInterval, showFlag: FlagRule = .overAMinute)
  case rate(Float)
}

public enum ControllerCall: Equatable, Sendable {
  case play, pause, toggle
  case skip(TimeInterval)
  case seek(TimeInterval, showFlag: FlagRule = .overAMinute)
  case setRate(Float)
  case configureSession
  case rebuild
  /// Nothing is open: open the episode of the last time and play it.
  case openSaved
}

/// Opens episodes. While one is on its way into the player, commands are for that one and not for the one that is still there.
@MainActor public protocol EpisodeOpening: AnyObject {
  /// Whether the episode on its way is to play; `nil`: there is none.
  var wantsSoundOnTheWay: Bool? { get }
  /// `false`: not a matter of the episode, the player gets it.
  func takeOnTheWay(_ call: ControllerCall) -> Bool
}

extension SessionEvent {
  /// A command that makes sense with nothing open.
  var startsSound: Bool { self == .play || self == .toggle }
}

/// How far the buttons «назад» and «вперёд» go, in seconds; the listener chooses them in the settings.
public struct SkipSteps: Equatable, Codable, Sendable {
  public var back: Int
  public var forward: Int

  /// What the settings offer, as in Apple Podcasts. Each ends in 0 or 5: «секунд» fits all of them.
  public static let choices = [10, 15, 30, 45, 60]
  public static let standard = SkipSteps(back: 15, forward: 30)

  /// A number that is none of the `choices` becomes the nearest one.
  public init(back: Int, forward: Int) {
    self.back = Self.nearest(back)
    self.forward = Self.nearest(forward)
  }

  /// What a file of an older or a newer version says is made one of the `choices` too.
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    self.init(back: try values.decode(Int.self, forKey: .back), forward: try values.decode(Int.self, forKey: .forward))
  }

  private static func nearest(_ seconds: Int) -> Int { choices.min { abs($0 - seconds) < abs($1 - seconds) } ?? 15 }
}

public struct SessionMapping: Sendable {
  public var steps = SkipSteps.standard

  /// The end of an interruption may come hours later, or with a later interruption: nobody waits for the sound by then.
  static let resumeIsOwedFor: TimeInterval = 3600

  /// When the interruption began that paused sound that was wanted, if the listener has said nothing since.
  private var owedSince: TimeInterval?

  public init() {}

  /// `wantsSound`: the listener asked for sound and has not paused, whether or not it comes. `isOpen`: there is an episode in the
  /// player. `now`: seconds on a clock that runs on while the device sleeps.
  public mutating func calls(
    for event: SessionEvent, wantsSound: Bool, isOpen: Bool = true, at now: TimeInterval
  ) -> [ControllerCall] {
    if !isOpen, event.startsSound {
      owedSince = nil
      return [.openSaved]
    }
    switch event {
    case .interruptionBegan(.other):
      // A second interruption finds the player paused by the first: the debt stays, and keeps its age.
      if wantsSound { owedSince = now }
      return wantsSound ? [.pause] : []
    case .interruptionBegan(.routeDisconnected), .outputLost:
      // Never back on the speaker by itself.
      owedSince = nil
      return wantsSound ? [.pause] : []
    case .interruptionEnded(let shouldResume):
      let play = shouldResume && owedSince.map { now - $0 < Self.resumeIsOwedFor } == true
      owedSince = nil
      return play ? [.play] : []
    case .routeChanged:
      return []
    case .mediaServicesReset:
      // The category first: a rebuild activates the session.
      return [.configureSession, .rebuild]
    case .play:
      owedSince = nil
      return [.play]
    case .pause:
      owedSince = nil
      return [.pause]
    case .toggle:
      owedSince = nil
      return [.toggle]
    case .skipBackward:
      return [.skip(-TimeInterval(steps.back))]
    case .skipForward:
      return [.skip(TimeInterval(steps.forward))]
    case .seek(let time, let showFlag):
      return [.seek(time, showFlag: showFlag)]
    case .rate(let rate):
      return [.setRate(rate)]
    }
  }
}
