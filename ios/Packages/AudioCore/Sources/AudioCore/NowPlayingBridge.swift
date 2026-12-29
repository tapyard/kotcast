import Foundation

/// What the lock screen is told about time. It moves the elapsed time on by itself, at `rate`.
struct NowPlayingTimes: Equatable, Sendable {
  var duration: TimeInterval?
  var elapsed: TimeInterval
  /// 0 while no sound comes.
  var rate: Double
  /// The speed the listener chose.
  var defaultRate: Double
}

/// Says whether the lock screen has to be told again: not while it works out the right place by itself.
struct NowPlayingClock: Sendable {
  /// Of the episode. Larger than what the position lags behind between two ticks, far smaller than any jump of a listener.
  private static let tolerated: TimeInterval = 1

  private var told: (times: NowPlayingTimes, at: TimeInterval)?

  /// `true` also remembers `times` as told at `now`.
  mutating func isDue(_ times: NowPlayingTimes, at now: TimeInterval) -> Bool {
    if let told,
      times.duration == told.times.duration, times.rate == told.times.rate, times.defaultRate == told.times.defaultRate,
      abs(times.elapsed - (told.times.elapsed + told.times.rate * (now - told.at))) <= Self.tolerated
    {
      return false
    }
    told = (times, now)
    return true
  }
}

/// Under the title of the episode. The system has fields for the number of a chapter, but none for its title.
func nowPlayingLine(show: String, chapter: String?) -> String {
  [show, chapter ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
}

#if os(iOS)
  import MediaPlayer
  import Observation
  import UIKit

  /// The lock screen, Control Center, headphones and the car. Its commands go through `AudioSessionBridge`.
  @MainActor public final class NowPlayingBridge {
    /// What the system offers for the speed, if it offers a choice.
    private static let rates: [NSNumber] = [0.5, 0.8, 1, 1.2, 1.5, 1.8, 2, 2.5, 3]

    private let controller: PlayerController
    private let session: AudioSessionBridge
    private var clock = NowPlayingClock()
    private let start = ContinuousClock.now
    private var title = ""
    private var show = ""
    private var artwork: MPMediaItemArtwork?
    /// The title of the chapter that plays.
    public var chapter: String? {
      didSet { if chapter != oldValue { publish(always: true) } }
    }
    /// Shown while nothing is open, with the title of the last `update`: where the episode of the last time was left. `openSaved` of
    /// `AudioSessionBridge` opens it.
    public var savedPlace: (position: TimeInterval, duration: TimeInterval?)? {
      didSet { publish(always: true) }
    }

    public init(controller: PlayerController, session: AudioSessionBridge) {
      self.controller = controller
      self.session = session
      register()
      showSteps(session.skipSteps)
      session.onSkipSteps = { [weak self] in self?.showSteps($0) }
      watch()
      _ = NotificationCenter.default.addObserver(
        forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main
      ) { [weak self] _ in
        // After the session bridge has rebuilt the player.
        DispatchQueue.main.async { MainActor.assumeIsolated { self?.publish(always: true) } }
      }
    }

    /// The chapter of the episode before is forgotten.
    public func update(title: String, show: String, artwork: UIImage?) {
      self.title = title
      self.show = show
      self.artwork = artwork.map(Self.wrapped)
      chapter = nil
      publish(always: true)
    }

    /// The system asks for the picture on a queue of its own: the closure must not belong to the main actor.
    private nonisolated static func wrapped(_ image: UIImage) -> MPMediaItemArtwork {
      MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    // MARK: - Commands

    private func showSteps(_ steps: SkipSteps) {
      let center = MPRemoteCommandCenter.shared()
      center.skipBackwardCommand.preferredIntervals = [NSNumber(value: steps.back)]
      center.skipForwardCommand.preferredIntervals = [NSNumber(value: steps.forward)]
    }

    private func register() {
      let center = MPRemoteCommandCenter.shared()
      center.changePlaybackRateCommand.supportedPlaybackRates = Self.rates
      add(center.playCommand) { _ in .play }
      add(center.pauseCommand) { _ in .pause }
      add(center.togglePlayPauseCommand) { _ in .toggle }
      add(center.skipBackwardCommand) { _ in .skipBackward }
      add(center.skipForwardCommand) { _ in .skipForward }
      add(center.changePlaybackPositionCommand) {
        ($0 as? MPChangePlaybackPositionCommandEvent).map { .seek($0.positionTime) }
      }
      add(center.changePlaybackRateCommand) {
        ($0 as? MPChangePlaybackRateCommandEvent).map { .rate($0.playbackRate) }
      }
    }

    private func add(_ command: MPRemoteCommand, _ event: @escaping @Sendable (MPRemoteCommandEvent) -> SessionEvent?) {
      command.addTarget { @Sendable [weak self] raw in
        guard let event = event(raw) else { return .commandFailed }
        // The system calls on the main thread; do not count on it. Elsewhere the answer cannot wait for the main thread.
        if Thread.isMainThread { return MainActor.assumeIsolated { self?.handle(event) ?? .commandFailed } }
        DispatchQueue.main.async { MainActor.assumeIsolated { _ = self?.handle(event) } }
        return .success
      }
    }

    private func handle(_ event: SessionEvent) -> MPRemoteCommandHandlerStatus {
      guard session.hasEpisode || event.startsSound && session.openSaved != nil else {
        return .noActionableNowPlayingItem
      }
      session.send(event)
      publish(always: true)
      return .success
    }

    // MARK: - What is shown

    private func watch() {
      withObservationTracking {
        _ = (controller.current, controller.status, controller.position, controller.duration, controller.rate)
      } onChange: { [weak self] in
        // Called before the change: look on the next turn.
        Task { @MainActor in
          self?.publish()
          self?.watch()
        }
      }
    }

    private func times() -> NowPlayingTimes? {
      let chosen = Double(controller.rate)
      if controller.current != nil {
        return NowPlayingTimes(
          duration: controller.duration, elapsed: controller.position,
          rate: controller.status == .playing ? chosen : 0, defaultRate: chosen)
      }
      return savedPlace.map {
        NowPlayingTimes(duration: $0.duration, elapsed: $0.position, rate: 0, defaultRate: chosen)
      }
    }

    private func publish(always: Bool = false) {
      let center = MPNowPlayingInfoCenter.default()
      guard let times = times() else {
        center.nowPlayingInfo = nil
        clock = NowPlayingClock()
        return
      }
      if always { clock = NowPlayingClock() }
      guard clock.isDue(times, at: (ContinuousClock.now - start) / .seconds(1)) else { return }

      var info: [String: Any] = [
        MPMediaItemPropertyTitle: title,
        MPMediaItemPropertyArtist: nowPlayingLine(show: show, chapter: chapter),
        MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        MPNowPlayingInfoPropertyElapsedPlaybackTime: times.elapsed,
        MPNowPlayingInfoPropertyPlaybackRate: times.rate,
        MPNowPlayingInfoPropertyDefaultPlaybackRate: times.defaultRate,
      ]
      info[MPMediaItemPropertyPlaybackDuration] = times.duration
      info[MPMediaItemPropertyArtwork] = artwork
      center.nowPlayingInfo = info
    }
  }
#endif
