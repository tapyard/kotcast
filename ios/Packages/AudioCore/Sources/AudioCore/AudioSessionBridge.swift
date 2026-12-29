#if os(iOS)
  import AVFAudio
  import UIKit
  import os

  /// The audio session of the app and what happens to it: interruptions, a lost output, a reset of the media services. Also the
  /// one door for commands (lock screen, headphones, the screens), so that `SessionMapping` knows of every pause.
  ///
  /// The session is activated by the controller before playback and never deactivated: a session given up takes the lock screen
  /// with it, and taking it back from the background may fail.
  @MainActor public final class AudioSessionBridge {
    private let controller: PlayerController
    private var mapping = SessionMapping()
    private let start = ContinuousClock.now
    private var isConfigured = false
    /// Known to be active since the last thing that may have taken it away. The controller asks before every nudge, so that
    /// a second ask must cost nothing.
    private var isActive = false
    private let log = Log("session")

    /// For the log of the lab.
    public var onEvent: (@MainActor (SessionEvent, [ControllerCall]) -> Void)?

    /// Opens the episode of the last time and plays it: what `play` and `toggle` do while nothing is open. `nil`: there is none.
    public var openSaved: (@MainActor () -> Void)?

    public weak var opening: (any EpisodeOpening)?

    /// Of the buttons «назад» and «вперёд», here and on the lock screen.
    public var skipSteps: SkipSteps {
      get { mapping.steps }
      set {
        guard newValue != mapping.steps else { return }
        mapping.steps = newValue
        onSkipSteps?(newValue)
      }
    }
    /// For `NowPlayingBridge`, which shows them.
    var onSkipSteps: (@MainActor (SkipSteps) -> Void)?

    public init(controller: PlayerController) {
      self.controller = controller
      configure()
      controller.activateSession = { [weak self] in try self?.activate() }
      let session = AVAudioSession.sharedInstance()
      observe(AVAudioSession.interruptionNotification, session) { Self.interruption($0) }
      observe(AVAudioSession.routeChangeNotification, session) { Self.routeChange($0) }
      observe(AVAudioSession.mediaServicesWereResetNotification, session) { _ in .mediaServicesReset }
      // A suspended app may have lost its session without a word.
      _ = NotificationCenter.default.addObserver(
        forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
      ) { [weak self] _ in MainActor.assumeIsolated { self?.isActive = false } }
    }

    public func send(_ event: SessionEvent) {
      switch event {
      case .interruptionBegan: isActive = false
      case .mediaServicesReset: (isConfigured, isActive) = (false, false)
      case .play, .toggle: isActive = false  // a press of the listener always activates anew
      default: break
      }
      let onTheWay = opening?.wantsSoundOnTheWay
      let isWanted =
        switch controller.status {
        case .playing, .starting, .waitingForNetwork: true
        case .paused, .empty: false
        }
      let calls = mapping.calls(
        for: event, wantsSound: onTheWay ?? isWanted, isOpen: onTheWay != nil || controller.current != nil,
        at: (ContinuousClock.now - start) / .seconds(1))
      onEvent?(event, calls)
      for call in calls where onTheWay == nil || opening?.takeOnTheWay(call) != true { perform(call) }
    }

    /// There is something for every command, not only for `play`.
    var hasEpisode: Bool { controller.current != nil || opening?.wantsSoundOnTheWay != nil }

    private func perform(_ call: ControllerCall) {
      switch call {
      case .play: controller.play()
      case .pause: controller.pause()
      case .toggle: controller.toggle()
      case .skip(let seconds): controller.skip(seconds)
      case .seek(let time, let showFlag): controller.seek(to: time, showFlag: showFlag)
      case .setRate(let rate): controller.rate = rate
      case .configureSession: configure()
      case .rebuild: controller.rebuild()
      case .openSaved: openSaved?()
      }
    }

    private func configure() {
      do {
        try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        isConfigured = true
      } catch {
        log.error("cannot set the audio category: \(String(describing: error), privacy: .public)")
      }
    }

    /// May block for a moment the first time; fails during a call.
    private func activate() throws {
      guard !isActive else { return }
      if !isConfigured { configure() }
      try AVAudioSession.sharedInstance().setActive(true)
      isActive = true
    }

    private func observe(
      _ name: Notification.Name, _ session: AVAudioSession,
      _ event: @escaping @Sendable (Notification) -> SessionEvent?
    ) {
      // Posted on any thread; the main queue keeps their order. The bridge lives as long as the app.
      _ = NotificationCenter.default.addObserver(forName: name, object: session, queue: .main) { [weak self] note in
        guard let event = event(note) else { return }
        MainActor.assumeIsolated { self?.send(event) }
      }
    }

    private nonisolated static func interruption(_ note: Notification) -> SessionEvent? {
      let info = note.userInfo
      guard let raw = info?[AVAudioSessionInterruptionTypeKey] as? UInt,
        let type = AVAudioSession.InterruptionType(rawValue: raw)
      else { return nil }
      switch type {
      case .began:
        let reason = info?[AVAudioSessionInterruptionReasonKey] as? UInt
        if reason == AVAudioSession.InterruptionReason.routeDisconnected.rawValue {
          return .interruptionBegan(.routeDisconnected)
        }
        return .interruptionBegan(.other)
      case .ended:
        let options = AVAudioSession.InterruptionOptions(
          rawValue: info?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
        return .interruptionEnded(shouldResume: options.contains(.shouldResume))
      @unknown default:
        return nil
      }
    }

    private nonisolated static func routeChange(_ note: Notification) -> SessionEvent? {
      let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
        .flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
      return reason == .oldDeviceUnavailable ? .outputLost : .routeChanged
    }
  }
#endif
