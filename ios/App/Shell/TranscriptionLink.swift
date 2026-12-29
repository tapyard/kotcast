import AudioCore
import Foundation
import Library
import SwiftUI
import Transcription

/// Joins the transcripts with the rest: when they may work, and what they are made of.
extension AppModel {
  static func makeTranscription(
    folder: URL, library: Library, files: EpisodeFiles, downloads: Downloads,
    network: AppNetwork, policy: HostPolicyStore, hasNetwork: @escaping () -> Bool
  ) -> TranscriptionCenter {
    // The limit of the audio does not count the model.
    let makeFetcher: @Sendable (EpisodeFile, any AudioSource) -> Fetcher = {
      Fetcher(
        file: $0, source: $1, transport: network.episodes, policy: policy, network: network.episodesStatus,
        clock: ContinuousClock(), isAudio: false)
    }
    var models = SpeechModel.forThisPhone
    #if DEBUG
      if CommandLine.arguments.contains(where: { $0.contains("speechbase") }) { models = [.smallest] }
      if CommandLine.arguments.contains(where: { $0.contains("speechsmall") }) { models = [.middle] }
      if CommandLine.arguments.contains("-demo-models") { models = SpeechModel.everyOne }
    #endif
    return TranscriptionCenter(
      library: library, episodes: DownloadedEpisodes(files: files, downloads: downloads, hasNetwork: hasNetwork),
      model: SpeechModelStore(models: models, folder: folder, makeFetcher: makeFetcher))
  }

  /// The player comes first: its waiting stops the download of the model, a warning about memory gives back what the model takes.
  func watchTranscription() {
    UIDevice.current.isBatteryMonitoringEnabled = true
    readBattery()
    let center = NotificationCenter.default
    for name in [UIDevice.batteryStateDidChangeNotification] {
      _ = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.readBattery() }
      }
    }
    _ = center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) {
      [weak self] _ in MainActor.assumeIsolated { self?.transcription.memoryIsShort() }
    }
    _ = center.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.transcription.appEnds() }
    }
    let power = Notification.Name.NSProcessInfoPowerStateDidChange
    _ = center.addObserver(forName: power, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.readPower() } }
    readPower()
    watchAutomatic()
    watchSound()
    watchPreparing()
  }

  /// It may take minutes, and an app that sleeps does not go on with it: the screen stays on.
  private func watchPreparing() {
    let isPreparing = withObservationTracking { transcription.isPreparing } onChange: { [weak self] in
      Task { @MainActor in self?.watchPreparing() }
    }
    if UIApplication.shared.isIdleTimerDisabled != isPreparing { UIApplication.shared.isIdleTimerDisabled = isPreparing }
  }

  private func readPower() { transcription.isSavingPower = ProcessInfo.processInfo.isLowPowerModeEnabled }

  /// «Автоматическая расшифровка» and what is on the phone.
  private func watchAutomatic() {
    let (offCharger, stored) = withObservationTracking {
      (!settings.transcribesOnCharger, settings.transcribesAll ? completeDownloads : nil)
    } onChange: { [weak self] in
      Task { @MainActor in self?.watchAutomatic() }
    }
    transcription.worksOffCharger = offCharger
    transcription.storedEpisodes = stored
  }

  private func readBattery() {
    transcription.isCharging = [.charging, .full].contains(UIDevice.current.batteryState)
  }

  private func watchSound() {
    let isWaiting = withObservationTracking {
      // Also for a while after it: a weak line would lose the sound again.
      player.status == .waitingForNetwork || downloads.isResting
    } onChange: { [weak self] in
      Task { @MainActor in self?.watchSound() }
    }
    transcription.isSoundWaiting = isWaiting
  }
}
