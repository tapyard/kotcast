#if DEBUG
  import DesignSystem
  import Library
  import SwiftUI
  import notify
  // For `SoundProbe.pieces` and what `URLSessionTransport` says of its connections.
  @testable import AudioCore

  /// `-app-run <steps>`: the app itself, its screens and the real network, led through steps by `scripts/device.sh <phone> app-run`.
  /// It has a library of its own, not the listener's. The log is that of the lab: every step ends in one line "RUN <step> ok|FAILED".
  @MainActor final class AppRun {
    enum Step: String { case feeds, play, theme, follow, outages, background, end, timer, restart, proxy, speech, speechbase, speechsmall, limit, auto, equalizer, server }

    static let keptFree: Int64 = 1_000_000_000
    #if targetEnvironment(simulator)
      static let volume: Float = 0  // it would sound on the Mac
    #else
      static let volume: Float = 0.03
    #endif
    private static let folder = URL.applicationSupportDirectory.appending(path: "KotcastRun")

    /// Of the background step.
    let minutes: Int
    private let steps: [String]
    private let log: LabLog
    let probe = SoundProbe()
    let outage: OutageTransport
    let paced: PacedTransport
    let asked: CountingTransport
    /// One entry for each audio connection that is over: whether it went through a proxy.
    private(set) var audioWasProxied: [Bool] = []
    private(set) var app: AppModel!
    private(set) var engine: AVPlayerEngine!
    private(set) var network: AppNetwork!
    /// Less than 1 GB was left: the network is off for good.
    private(set) var isOutOfRoom = false

    private var blankToken = NOTIFY_TOKEN_INVALID
    private var lastPosition = -1.0
    private var lastStatus = PlayerController.Status.empty
    private var lastFetchState = Fetcher.State.idle
    private var lastAppState = ""

    init?(_ arguments: [String]) {
      func value(_ name: String) -> String? {
        arguments.firstIndex(of: name).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
      }
      if let token = value("-app-run-clean") { Self.cleanAndExit(token) }
      if let token = value("-app-run-free") { Self.reportFreeAndExit(token) }
      guard let steps = value("-app-run") else { return nil }
      self.steps = steps.split(separator: ",").map(String.init)
      minutes = value("-minutes").flatMap(Int.init).map { max(1, $0) } ?? 30
      let log = LabLog()
      self.log = log

      let (lines, writer) = AsyncStream<(String, Bool?)>.makeStream()
      var connections = URLSessionTransport()
      connections.onFinished = { finished in
        let isProxied = finished.metrics?.transactionMetrics.last?.isProxyConnection
        writer.yield((Self.describe(finished), finished.request.isWholeBody ? nil : isProxied))
      }
      paced = PacedTransport(connections)
      outage = OutageTransport(paced)
      asked = CountingTransport(outage) { writer.yield(($0, nil)) }
      Task {
        for await (line, isProxied) in lines {
          write(line)
          if let isProxied { audioWasProxied.append(isProxied) }
        }
      }
    }

    func makeApp() throws -> AppModel {
      let app = try AppModel(folder: Self.folder, transport: asked, baseVolume: Self.volume, background: "com.tapyard.kotcast.run", mayWelcome: false)
      self.app = app
      // Both are private in `AppModel`, and nothing but this run needs them.
      let parts = Mirror(reflecting: app)
      engine = parts.descendant("engine") as? AVPlayerEngine
      network = parts.descendant("appNetwork") as? AppNetwork
      guard engine != nil, network != nil else {
        write("RUN start FAILED: AppModel has no engine or appNetwork any more")
        throw CocoaError(.featureUnsupported)
      }
      probe.listen(to: engine)  // before the first `load`
      return app
    }

    /// The app has read its library and shows its screens.
    func start() async {
      notify_register_check("com.apple.springboard.hasBlankedScreen", &blankToken)
      write(
        "LAUNCH app-run iOS \(UIDevice.current.systemVersion) app \(appState) screen \(screen) theme \(app.theme.rawValue)"
          + " free \(Self.freeBytes()) arguments: " + CommandLine.arguments.dropFirst().joined(separator: " "))
      // A locked phone suspends the app while nothing plays yet: a run stood still for 25 minutes in `feeds`.
      UIApplication.shared.isIdleTimerDisabled = true
      watch()
      Task { await everySecond() }
      for name in steps {
        guard let step = Step(rawValue: name) else {
          write("RUN \(name) FAILED: no such step")
          continue
        }
        write("STEP \(name) begins")
        let start = ContinuousClock.now
        var result = await perform(step)
        if isOutOfRoom { result.faults.append("under 1 GB free, the network was taken away") }
        let verdict =
          result.faults.isEmpty ? (result.isSkipped ? "skipped" : "ok") : "FAILED: " + result.faults.joined(separator: "; ")
        write("RUN \(name) \(verdict) | \(result.text) | took \(Self.seconds(since: start)) s")
        if isOutOfRoom { break }
      }
      write("PLAN DONE")
    }

    // MARK: - The log

    func write(_ line: String) { log.write(line) }

    nonisolated static func seconds(_ value: Double) -> String { String(format: "%.2f", value) }
    nonisolated static func seconds(since start: ContinuousClock.Instant) -> String { seconds((ContinuousClock.now - start) / .seconds(1)) }

    var appState: String {
      switch UIApplication.shared.applicationState {
      case .active: "active"
      case .background: "background"
      default: "inactive"
      }
    }

    /// `dark` or `lit`, as SpringBoard says; `?` when that cannot be read.
    var screen: String {
      var state: UInt64 = 0
      guard notify_get_state(blankToken, &state) == NOTIFY_STATUS_OK else { return "?" }
      return state == 0 ? "lit" : "dark"
    }

    private func watch() {
      withObservationTracking {
        _ = (app.player.position, app.player.status, app.player.fetchState)
      } onChange: { [weak self] in
        Task { @MainActor in
          self?.noticed()
          self?.watch()
        }
      }
    }

    private func noticed() {
      let player = app.player
      if player.status != lastStatus {
        lastStatus = player.status
        write("status \(lastStatus)")
      }
      if player.fetchState != lastFetchState {
        lastFetchState = player.fetchState
        write("fetch \(lastFetchState)")
      }
      if player.current != nil, player.position != lastPosition {
        lastPosition = player.position
        write("tick \(String(format: "%.3f", lastPosition))")
      }
    }

    private func everySecond() async {
      while !Task.isCancelled {
        let now = app.player.diagnostics
        let free = Self.freeBytes()
        if appState != lastAppState {
          lastAppState = appState
          write("app \(lastAppState)")
        }
        if let id = app.player.current {
          write(
            "1s \(id.rawValue.prefix(6)) pos \(Self.seconds(app.player.position)) status \(app.player.status) engine \(now.engine.status)"
              + " disk \(Self.seconds(now.secondsOnDisk)) ahead \(Self.seconds(now.engine.loadedAhead)) fetch \(now.fetchState)"
              + " host \(now.hostMode) bytes \(app.downloads.stored[id]?.bytes ?? 0) free \(free / 1_000_000)MB"
              + " nudges \(now.nudges) rebuilds \(now.rebuilds) volume \(engine.volume) app \(appState) screen \(screen)")
          if let total = app.downloads.stored[id]?.total, let duration = app.player.duration, duration > 0 {
            paced.limit.set(bytesPerSecond: 1.5 * Double(total) / duration)
          }
        }
        // Also what the app loads by itself: the next episode.
        if free < Self.keptFree + 50_000_000, !isOutOfRoom {
          isOutOfRoom = true
          outage.setOffline(true)
          app.playback.pause()
          if let id = app.transcription.current { app.transcription.pause(id) }
          app.transcription.model.delete()
          write("OUT OF ROOM: free \(free); the network is taken away, nothing is deleted")
        }
        try? await Task.sleep(for: .seconds(1))
      }
    }

    /// One connection. Never an address besides the name of the host asked: the other end may be the proxy.
    private nonisolated static func describe(_ finished: URLSessionTransport.Finished) -> String {
      let last = finished.metrics?.transactionMetrics.last
      let tls = last?.negotiatedTLSProtocolVersion.map { String($0.rawValue, radix: 16) } ?? "-"
      let time = finished.metrics.map { seconds($0.taskInterval.duration) } ?? "-"
      let end = (finished.error as NSError?).map { "error \($0.code)" } ?? "ok"
      return
        "REQ \(finished.request.url.host() ?? "-")->\(last?.request.url?.host() ?? "-") \(finished.requiresTLS13 ? "tls13only" : "standard")"
        + " \(last?.networkProtocolName ?? "-") tls \(tls) proxied \(last?.isProxyConnection ?? false)"
        + " bytes \(last?.countOfResponseBodyBytesReceived ?? 0) in \(time) s \(end)"
    }

    /// Where the run before this one was when it was killed.
    func lastTickBefore() -> Double? {
      let files = (try? FileManager.default.contentsOfDirectory(at: .documentsDirectory, includingPropertiesForKeys: nil)) ?? []
      let older = files.filter { $0.lastPathComponent.hasPrefix("lab-") && $0.lastPathComponent < log.url.lastPathComponent }
      for file in older.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }) {
        guard let text = try? String(contentsOf: file, encoding: .utf8), text.contains("LAUNCH app-run") else { continue }
        return text.split(separator: "\n").last { $0.contains(" tick ") }?.split(separator: " ").last.flatMap { Double($0) }
      }
      return nil
    }

    // MARK: - For the script

    static func freeBytes() -> Int64 {
      let values = try? URL(filePath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityKey])
      return Int64(values?.volumeAvailableCapacity ?? 0)
    }

    private static func reportFreeAndExit(_ token: String) -> Never {
      let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.totalFileAllocatedSizeKey])
      var bytes = 0
      while let file = files?.nextObject() as? URL {
        bytes += (try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0
      }
      answer("token=\(token) free=\(freeBytes()) run=\(bytes)", in: "app-free.txt")
    }

    /// The library, sound and covers of the run, and all logs. Nothing of the listener.
    private static func cleanAndExit(_ token: String) -> Never {
      let documents = (try? FileManager.default.contentsOfDirectory(at: .documentsDirectory, includingPropertiesForKeys: nil)) ?? []
      var errors = 0
      for url in documents.filter({ $0.lastPathComponent.hasPrefix("lab-") }) + [folder]
      where FileManager.default.fileExists(atPath: url.path) {
        do { try FileManager.default.removeItem(at: url) } catch { errors += 1 }
      }
      answer("token=\(token) errors=\(errors) free=\(freeBytes())", in: "app-clean.txt")
    }

    private static func answer(_ text: String, in name: String) -> Never {
      try? Data((text + "\n").utf8).write(to: .documentsDirectory.appending(path: name), options: .atomic)
      exit(0)
    }
  }
#endif
