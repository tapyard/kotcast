#if DEBUG
  import Foundation
  import Transcription
  import UIKit

  /// `-speech-try <model folder> [-audio <file>] [-workers <n>] [-language ru]`: how fast, hot and big a speech model is on this phone. The files stand in
  /// `Application Support/SpeechTry`, put there by `devicectl device copy to`. `-speech-try-clean` deletes them.
  @MainActor enum SpeechTry {
    static let folder = URL.applicationSupportDirectory.appending(path: "SpeechTry")

    static func begin(_ arguments: [String]) -> Bool {
      func value(_ name: String) -> String? {
        arguments.firstIndex(of: name).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
      }
      if arguments.contains("-speech-try-clean") {
        let log = LabLog()
        try? FileManager.default.removeItem(at: folder)
        if arguments.contains("-caches") {
          for item in (try? FileManager.default.contentsOfDirectory(at: .cachesDirectory, includingPropertiesForKeys: nil)) ?? [] {
            log.write("CACHE \(item.lastPathComponent) \(size(item))")
            if item.lastPathComponent.contains("e5rt") || item.lastPathComponent == Bundle.main.bundleIdentifier {
              try? FileManager.default.removeItem(at: item)
            }
          }
        }
        log.write("CLEAN \(state())")
        return true
      }
      guard let model = value("-speech-try") else { return false }
      let log = LabLog()
      UIApplication.shared.isIdleTimerDisabled = true
      UIDevice.current.isBatteryMonitoringEnabled = true
      Task {
        log.write("START \(model) \(state())")
        // Core ML needs up to 2.5 times the model for a moment, measured with the big one.
        let files = FileManager.default.enumerator(at: folder.appending(path: model), includingPropertiesForKeys: nil)
        guard free() > 1_050_000_000 + 5 * (size(folder.appending(path: model)) << 20) / 2, files != nil else {
          return log.write("FAILED: no room to begin, model \(size(folder.appending(path: model))) MB \(state())")
        }
        let beat = Task {
          while !Task.isCancelled {
            log.write("STATE \(state())")
            if free() < 1_050_000_000 {
              // At least 1 GB stays free on the test phones, whatever Core ML takes for a moment.
              log.write("FAILED: OUT OF ROOM \(state())")
              try? FileManager.default.removeItem(at: folder)
              exit(0)
            }
            try? await Task.sleep(for: .seconds(1))
          }
        }
        let (lines, writer) = AsyncStream<String>.makeStream()
        Task { for await line in lines { log.write(line) } }
        do {
          let text = try await SpeechTrial.run(
            model: folder.appending(path: model), audio: folder.appending(path: value("-audio") ?? "radiot10.mp3"),
            language: value("-language") ?? "ru", workers: value("-workers").flatMap(Int.init) ?? 1) { writer.yield($0) }
          try? await Task.sleep(for: .milliseconds(200))
          for line in text.split(separator: "\n") { log.write("TEXT \(line)") }
          log.write("DONE \(state())")
        } catch {
          log.write("FAILED \(error)")
        }
        beat.cancel()
        for item in (try? FileManager.default.contentsOfDirectory(at: .cachesDirectory, includingPropertiesForKeys: nil)) ?? [] {
          log.write("CACHE \(item.lastPathComponent) \(size(item))")
        }
        log.write("PLAN DONE \(state())")
      }
      return true
    }

    static func state() -> String {
      var info = task_vm_info_data_t()
      var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
      _ = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
          task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
      }
      let cpu = processorSample().used
      return "cpu \(String(format: "%.1f", cpu)) s, footprint \(info.phys_footprint >> 20) MB, left \(os_proc_available_memory() >> 20) MB, thermal \(ProcessInfo.processInfo.thermalState.rawValue), battery \(UIDevice.current.batteryLevel), free \(free() >> 20) MB, purgeable too \(freeForImportant() >> 20) MB, app \(UIApplication.shared.applicationState.rawValue)"
    }

    /// Seconds of the processor that the app has used, and when.
    static func processorSample() -> (at: Double, used: Double) {
      var usage = rusage()
      getrusage(RUSAGE_SELF, &usage)
      let used = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
      return (Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9, used)
    }

    static func free() -> Int {
      (try? URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity ?? 0
    }

    private static func freeForImportant() -> Int64 {
      (try? URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
        .volumeAvailableCapacityForImportantUsage ?? 0
    }

    private static func size(_ folder: URL) -> Int {
      let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.totalFileAllocatedSizeKey])
      return (files?.reduce(0) { $0 + ((try? ($1 as? URL)?.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0) } ?? 0) >> 20
    }
  }
#endif
