import AudioCore
import Foundation
import MetricKit
import Observation
import Transcription
import UIKit

/// «Журнал»: switches the log in a file, writes the state of the phone and of the app into it twice a minute, and what iOS says about the ends
/// of the app. All of that only while it is on.
@MainActor @Observable final class JournalKeeper: NSObject {
  static let shared = JournalKeeper()
  /// Not in the library: it must be known before that is opened.
  private static let key = "isJournalOn"

  private(set) var isOn = false
  private(set) var size: Int64 = 0

  @ObservationIgnored private let folder = URL.applicationSupportDirectory.appending(path: "Journal")
  @ObservationIgnored private weak var app: AppModel?
  @ObservationIgnored private var pulse: Task<Void, Never>?
  @ObservationIgnored private var observers: [any NSObjectProtocol] = []
  @ObservationIgnored private let log = Log("app")

  /// The first thing of every launch. `options`: why iOS has started the app.
  func begin(options: [String] = []) {
    size = Journal.size(in: folder)
    guard UserDefaults.standard.bool(forKey: Self.key) else { return }
    turnOn()
    log.info("launch, state \(UIApplication.shared.applicationState.rawValue), for \(options.joined(separator: ","), privacy: .public)")
  }

  func watch(_ app: AppModel) { self.app = app }

  func set(_ isOn: Bool) {
    guard isOn != self.isOn else { return }
    UserDefaults.standard.set(isOn, forKey: Self.key)
    if isOn { turnOn() } else { turnOff() }
  }

  private func turnOn() {
    isOn = true
    Journal.shared.open(folder)
    // A copy of the phone needs it as little as the phone itself.
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    var folder = folder
    try? folder.setResourceValues(values)
    log.info("---- \(Self.about, privacy: .public)")
    MXMetricManager.shared.add(self)
    let center = NotificationCenter.default
    for (name, text) in [
      (UIApplication.willTerminateNotification, "iOS ends the app in order"), (UIApplication.didReceiveMemoryWarningNotification, "memory warning"),
      (UIApplication.didEnterBackgroundNotification, "in the background"), (UIApplication.willEnterForegroundNotification, "to the front"),
      (ProcessInfo.thermalStateDidChangeNotification, "heat changed"),
    ] {
      observers.append(
        center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated {
            self?.log.info("\(text, privacy: .public)")
            self?.beat()
          }
        })
    }
    pulse = Task { [weak self] in
      while !Task.isCancelled {
        self?.beat()
        try? await Task.sleep(for: .seconds(30))
      }
    }
  }

  private func turnOff() {
    log.info("switched off")
    pulse?.cancel()
    observers.forEach(NotificationCenter.default.removeObserver)
    observers = []
    MXMetricManager.shared.remove(self)
    Journal.shared.close()
    isOn = false
    size = Journal.size(in: folder)
  }

  func clear() {
    Journal.shared.clear(folder)
    if isOn { log.info("---- \(Self.about, privacy: .public)") }
    size = Journal.size(in: folder)
  }

  func measure() { size = Journal.size(in: folder) }

  /// One text file: what is known of the phone and the settings, then the journal.
  func makeFile(in place: URL) throws -> URL {
    beat()
    var text = Self.about + "\n"
    if let app {
      let (settings, model) = (app.settings, app.transcription.model)
      text += """
        transcripts: all \(settings.transcribesAll), on the charger only \(settings.transcribesOnCharger), model \(model.title) \(model.state)
        network: offline \(settings.isOffline), mobile \(settings.usesMobileData), new \(settings.loadsNew), proxy \(settings.proxy?.isOn == true)
        audio: limit \(settings.audioLimit.name), here \(app.downloads.stored.count), complete \(app.completeDownloads.count)

        """
    }
    var data = Data((text + "\n").utf8)
    for file in Journal.files(in: folder) { data += try Data(contentsOf: file) }
    let day = Date.now.formatted(.iso8601.year().month().day())
    let file = place.appending(path: "kotcast journal \(day).txt")
    try data.write(to: file)
    return file
  }

  private static var about: String {
    let info = Bundle.main.infoDictionary
    var system = utsname()
    uname(&system)
    let machine = withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    return "Kotcast \(info?["CFBundleShortVersionString"] ?? "") (\(info?["CFBundleVersion"] ?? "")), iOS \(ProcessInfo.processInfo.operatingSystemVersionString), \(machine)"
  }

  private func beat() {
    guard isOn else { return }
    let device = UIDevice.current
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    let used = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    let left = UIApplication.shared.applicationState == .background ? min(UIApplication.shared.backgroundTimeRemaining, 9999) : -1
    var line = "state \(UIApplication.shared.applicationState.rawValue), time left \(Int(left)) s, battery \(Int(device.batteryLevel * 100))% \(device.batteryState.rawValue)"
    line += ", saving \(ProcessInfo.processInfo.isLowPowerModeEnabled), heat \(ProcessInfo.processInfo.thermalState.rawValue), processor \(Int(used)) s"
    line += ", memory \(Self.memory / 1_000_000) MB, free \(os_proc_available_memory() / 1_000_000) MB"
    if let app {
      line += ", player \(app.player.status), network \(app.network.isOnline)"
      if let id = app.transcription.current { line += ", transcript \(id.rawValue.prefix(6)) \(app.transcription.state(of: id))" }
      line += ", waiting \(app.transcription.unfinished.count)+\(app.transcription.waitingByThemselves.count)"
    }
    log.info("\(line, privacy: .public)")
  }

  /// As iOS counts it for its limit.
  private static var memory: UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return result == KERN_SUCCESS ? info.phys_footprint : 0
  }
}

/// iOS tells once a day, or at the next start after a crash, how the app has ended.
extension JournalKeeper: MXMetricManagerSubscriber {
  nonisolated func didReceive(_ payloads: [MXMetricPayload]) {
    let log = Log("system")
    for payload in payloads {
      guard let exits = payload.applicationExitMetrics else { continue }
      log.info("ends of the app until \(payload.timeStampEnd.formatted(.iso8601), privacy: .public): \(String(decoding: exits.jsonRepresentation(), as: UTF8.self), privacy: .public)")
    }
  }

  nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
    let log = Log("system")
    for payload in payloads {
      for crash in payload.crashDiagnostics ?? [] {
        log.info("crash: signal \(crash.signal?.intValue ?? 0), exception \(crash.exceptionType?.intValue ?? 0), \(crash.terminationReason ?? "-", privacy: .public)")
      }
      for heavy in payload.cpuExceptionDiagnostics ?? [] {
        log.info("too much processor: \(heavy.totalCPUTime.description, privacy: .public) of \(heavy.totalSampledTime.description, privacy: .public)")
      }
      if let hangs = payload.hangDiagnostics?.count { log.info("hangs: \(hangs)") }
    }
  }
}
