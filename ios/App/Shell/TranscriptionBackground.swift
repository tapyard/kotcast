import AudioCore
import BackgroundTasks
import Library
import SwiftUI
import Transcription

/// Time for transcripts while the app is not on the screen. iOS gives it: as long as an episode sounds, on the charger when it likes
/// (`BGProcessingTask`), and since iOS 26 right after a press (`BGContinuedProcessingTask`, with a progress the listener sees and can stop).
@MainActor final class TranscriptionBackground {
  /// As in `project.yml`.
  static let onCharger = "com.tapyard.kotcast.transcribe"
  static let afterPress = "com.tapyard.kotcast.transcribing"

  private let center: TranscriptionCenter
  private let isSounding: () -> Bool
  var isOnScreen = false { didSet { update() } }
  /// Given by iOS and not over: on the charger, where it does not count the processor, and after a press, where it says nothing about that.
  private var tasks = 0 { didSet { update() } }
  private var pressTasks = 0 { didSet { update() } }
  private var isFollowed = false
  private let log = Log("transcription")

  init(center: TranscriptionCenter, isSounding: @escaping () -> Bool) {
    self.center = center
    self.isSounding = isSounding
    watchSound()
  }

  private func update() {
    center.hasFullPower = isOnScreen || tasks > 0
    center.mayWork = isOnScreen || tasks > 0 || pressTasks > 0 || isSounding()
  }

  private func watchSound() {
    withObservationTracking {
      _ = isSounding()
    } onChange: { [weak self] in
      Task { @MainActor in self?.watchSound() }
    }
    update()
  }

  // MARK: - On the charger

  /// Before the app has finished launching.
  static func register(_ run: @escaping @MainActor (BGTask) -> Void) {
    BGTaskScheduler.shared.register(forTaskWithIdentifier: onCharger, using: .main) { task in
      nonisolated(unsafe) let task = task
      MainActor.assumeIsolated { run(task) }
    }
  }

  /// The newest wish replaces the one before. Without a model nothing goes by itself.
  func ask() {
    guard center.model.state == .ready || center.hasWork else { return }
    let request = BGProcessingTaskRequest(identifier: Self.onCharger)
    request.requiresExternalPower = true
    request.requiresNetworkConnectivity = true
    do {
      try BGTaskScheduler.shared.submit(request)
      log.info("asked iOS for time on the charger")
    } catch { log.error("iOS gives no time on the charger: \(String(describing: error), privacy: .public)") }
  }

  /// `prepare`: looks for new episodes.
  func run(_ task: BGTask, prepare: @escaping @MainActor () async -> Void) {
    tasks += 1
    log.info("iOS gives time on the charger")
    let work = Task {
      await prepare()
      await untilIdle()
      return !Task.isCancelled
    }
    task.expirationHandler = { [log] in
      log.info("the time on the charger is over")
      work.cancel()
    }
    Task {
      let isDone = await work.value
      log.info("time on the charger ends, done \(isDone)")
      tasks -= 1
      ask()
      task.setTaskCompleted(success: isDone)
    }
  }

  /// Between two episodes, and before the first one, nothing is being done for a moment.
  private func untilIdle() async {
    var idle = 0
    while idle < 5, !Task.isCancelled {
      idle = center.isIdle ? idle + 1 : 0
      try? await Task.sleep(for: .seconds(1))
    }
  }

  // MARK: - After a press

  /// Right after «Расшифровать», while the app is on the screen. If iOS has no room for it, the work waits for the app as before.
  func follow(_ id: EpisodeID, title: String) {
    guard #available(iOS 26, *), !isFollowed else { return }
    let name = "\(Self.afterPress).\(UUID().uuidString)"
    let isRegistered = BGTaskScheduler.shared.register(forTaskWithIdentifier: name, using: .main) { [weak self] task in
      nonisolated(unsafe) let task = task
      MainActor.assumeIsolated {
        guard let self, let task = task as? BGContinuedProcessingTask else { return task.setTaskCompleted(success: false) }
        self.show(task, id, title)
      }
    }
    guard isRegistered else { return log.error("iOS does not take the task after a press") }
    let request = BGContinuedProcessingTaskRequest(identifier: name, title: String(localized: "Расшифровка"), subtitle: title)
    request.strategy = .fail
    do {
      try BGTaskScheduler.shared.submit(request)
      isFollowed = true
      log.info("asked iOS to go on in the background after a press")
    } catch { log.error("iOS does not go on in the background: \(String(describing: error), privacy: .public)") }
  }

  @available(iOS 26, *)
  private func show(_ task: BGContinuedProcessingTask, _ id: EpisodeID, _ title: String) {
    pressTasks += 1
    log.info("iOS goes on in the background after a press")
    task.progress.totalUnitCount = 1000
    let work = Task {
      while !Task.isCancelled {
        let state = center.state(of: id)
        guard let share = state.shareOfAll else { return state == .complete }
        task.progress.completedUnitCount = max(task.progress.completedUnitCount, Int64(share * 1000))
        try? await Task.sleep(for: .seconds(1))
      }
      return false
    }
    task.expirationHandler = { [log] in
      log.info("iOS ends the work after a press, at \(task.progress.completedUnitCount) of 1000")
      work.cancel()
    }
    Task {
      let isDone = await work.value
      log.info("the task after a press ends, done \(isDone)")
      pressTasks -= 1
      isFollowed = false
      task.setTaskCompleted(success: isDone)
    }
  }
}

extension TranscriptionCenter.State {
  /// Loading and work in one bar, 0...1; `nil` when nothing goes on. The loads are given a third.
  fileprivate var shareOfAll: Double? {
    switch self {
    case .loadingModel(let share): 0.2 * share
    case .loadingEpisode(let share): 0.2 + 0.1 * share
    case .preparing: 0.3
    case .recognizing(let share), .waiting(_, let share): 0.3 + 0.7 * share
    case .none, .paused, .failed, .complete: nil
    }
  }
}
