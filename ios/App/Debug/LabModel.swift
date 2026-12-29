#if DEBUG
  import AVFoundation
  import MediaPlayer
  import Network
  import Observation
  import SwiftUI
  // The display state, see `screen`.
  import notify
  // For `AVPlayerEngine.player`: the lab logs `timeControlStatus`, which the engine does not publish.
  @testable import AudioCore

  /// The player of the lab: one `PlayerController` with its bridges, the log, and what the launch arguments ask for.
  @MainActor @Observable final class LabModel {
    /// One per process: a view's initial value is built again with every new view struct, and a second player must not exist.
    static let shared = LabModel()

    /// Kept free on the device on top of the episode.
    static let keptFree: Int64 = 1_000_000_000

    private static var folder: URL { URL.applicationSupportDirectory.appending(path: "lab") }
    private static var episodes: URL { folder.appending(path: "episodes") }
    private static var positions: URL { folder.appending(path: "listening") }

    /// What the audio file of the episode takes on disk. The file is sparse, so this is what has been downloaded.
    static func bytesOnDisk(_ episode: LabEpisode) -> Int64 {
      let url = episodes.appending(path: "\(episode.episodeID.rawValue).audio")
      return Int64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
    }

    static func freeBytes() -> Int64 {
      let values = try? URL(filePath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityKey])
      return Int64(values?.volumeAvailableCapacity ?? 0)
    }

    @ObservationIgnored let arguments = LabArguments()
    @ObservationIgnored let log: LabLog
    @ObservationIgnored let engine = AVPlayerEngine()
    /// Hears what the player really decodes; the judge of "it sounds".
    @ObservationIgnored let probe = SoundProbe()
    /// The place up to which the probe has judged; `nil` after a seek.
    @ObservationIgnored var judgedUpTo: Double?
    /// The `1s` lines of the last quarter of an hour, to show whether the app ran during a long stall.
    @ObservationIgnored private(set) var secondLines: [(at: ContinuousClock.Instant, time: Date, app: String, screen: String)] = []
    @ObservationIgnored private var blankToken = NOTIFY_TOKEN_INVALID
    @ObservationIgnored let transport: OutageTransport
    @ObservationIgnored private let connections: URLSessionTransport
    @ObservationIgnored let limit: SpeedLimitedTransport.Limit?
    let controller: PlayerController
    @ObservationIgnored private(set) var session: AudioSessionBridge!
    @ObservationIgnored private var nowPlaying: NowPlayingBridge!
    @ObservationIgnored private let library = EpisodeFiles(directory: LabModel.episodes)
    @ObservationIgnored private let store = FileListeningStore(directory: LabModel.positions)
    /// Of the open episode; holding it keeps the one live instance of the library.
    @ObservationIgnored private(set) var file: EpisodeFile?
    @ObservationIgnored private var monitor: NWPathMonitor?

    private(set) var episode: LabEpisode?
    private(set) var hostMode = HostPolicy.Mode.normal
    private(set) var free: Int64 = 0
    private(set) var refusal: String?
    private(set) var recentLines: [String] = []
    var isOffline = false {
      didSet {
        guard isOffline != oldValue else { return }
        transport.setOffline(isOffline)
        write("switch no network \(isOffline ? "on" : "off")")
      }
    }

    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var path = "?"
    @ObservationIgnored private(set) var appState = "active"
    @ObservationIgnored private var lastFetchState = Fetcher.State.idle
    @ObservationIgnored private var lastStatus = PlayerController.Status.empty
    @ObservationIgnored private var lastPosition = -1.0
    @ObservationIgnored private var pauseTimer: Task<Void, Never>?
    @ObservationIgnored private var isPausedByTimer = false

    private init() {
      let arguments = LabArguments()
      if let token = arguments.clean { Self.cleanAndExit(token) }
      if let token = arguments.freeReport { Self.reportFreeAndExit(token) }
      log = LabLog()

      let choice: URLSessionTransport.Choice =
        switch arguments.tls {
        case "standard": { _ in false }
        case "always": { _ in true }
        default: { $0.isHostSuspected }
        }
      var connections = URLSessionTransport(requestTimeout: URLSessionTransport.requestTimeout, requiresTLS13: choice)
      connections.onFinished = { finished in
        let line = Self.describe(finished)
        Task { @MainActor in LabModel.shared.log.write(line) }
      }
      self.connections = connections
      var base: any Transport = connections
      var limit: SpeedLimitedTransport.Limit?
      if let speed = arguments.speed {
        limit = SpeedLimitedTransport.Limit(bytesPerSecond: speed * 16_000)
        base = SpeedLimitedTransport(base: base, limit: limit!)
      }
      self.limit = limit
      let transport = OutageTransport(base)
      self.transport = transport

      let network = SystemNetworkStatus()
      let policy = HostPolicyStore()
      engine.volume = arguments.volume
      if !arguments.noProbe { probe.listen(to: engine) }  // before the first `load`
      controller = PlayerController(
        engine: engine, library: library,
        makeFetcher: {
          Fetcher(
            file: $0, source: $1, transport: transport, policy: policy, network: network, clock: ContinuousClock())
        }, listening: store, clock: ContinuousClock(), policy: policy)
      session = AudioSessionBridge(controller: controller)
      nowPlaying = NowPlayingBridge(controller: controller, session: session)
      session.onEvent = { [weak self] event, calls in self?.write("session \(event) -> \(calls)") }
    }

    /// Once, when the screen appears.
    func start() async {
      guard !isStarted else { return }
      isStarted = true
      // Started in the background, the screen never reports a change of phase.
      if UIApplication.shared.applicationState == .background { appState = "background" }
      // Of SpringBoard, not in the SDK: only in this debug screen, only read.
      notify_register_check("com.apple.springboard.hasBlankedScreen", &blankToken)
      write(
        "LAUNCH \(Self.machine()) iOS \(UIDevice.current.systemVersion) app \(appState) screen \(screen) arguments: "
          + CommandLine.arguments.dropFirst().joined(separator: " "))
      watchNetwork()
      watch()
      Task { await everySecond() }

      var wanted = arguments.episode
      if wanted == nil, arguments.resume {
        wanted = LabEpisode.all.first { $0.name == UserDefaults.standard.string(forKey: "lab-episode") }
      }
      guard let wanted else {
        // Also how iOS starts an audio app again that was killed while it played: nothing may sound or move then.
        return write("no episode asked for: none is opened, nothing sounds, the saved positions stay")
      }
      if wanted == .radiot { await probe(wanted.url) }
      guard await open(wanted, at: arguments.at) else { return reportUnrun() }
      await run()
    }

    /// Opens and plays. `false`: not enough room, or a later `open` took over.
    @discardableResult func open(_ wanted: LabEpisode, at place: Double? = nil) async -> Bool {
      free = Self.freeBytes()
      let onDisk = Self.bytesOnDisk(wanted)
      let needed = Self.keptFree + max(0, wanted.bytes - onDisk)
      guard free >= needed else {
        refusal = "Мало свободного места: \(Self.gigabytes(free))"
        write("REFUSED \(wanted.name): free \(free), needed \(needed), on disk \(onDisk); nothing is deleted")
        return false
      }
      refusal = nil
      episode = wanted
      judgedUpTo = nil
      UserDefaults.standard.set(wanted.name, forKey: "lab-episode")
      nowPlaying.update(title: wanted.title, show: wanted.show, artwork: Self.picture())
      file = try? await library.file(for: wanted.episodeID)
      // Only what is still missing of the start of the file: else the free bytes would become a long buffer elsewhere.
      limit?.letThrough(max(0, wanted.head - Int(file?.ranges.contiguous(from: 0) ?? 0)))
      let stored = try? await store.load(wanted.episodeID)
      write("open \(wanted.name), stored position \(stored.map { Self.seconds($0.position) } ?? "none")")
      await controller.open(FeedAudioSource(id: wanted.episodeID, url: wanted.url), durationHint: nil, play: false)
      guard episode == wanted else { return false }
      write("RESTORED position \(Self.seconds(controller.position))")
      if let place { controller.seek(to: place) }
      await playAndListen("start")
      logProtection()
      return true
    }

    /// Sends play and says how long the sound took, from before the command: activating the session may take a while.
    func playAndListen(_ label: String) async {
      let since = ContinuousClock.now
      let from = engine.snapshot.time
      let before = controller.diagnostics
      session.send(.play)
      await sound(label, since: since, from: from, before: (before.nudges, before.rebuilds))
    }

    /// `dark` or `lit`, as SpringBoard says; `?` when that cannot be read.
    var screen: String {
      var state: UInt64 = 0
      guard notify_get_state(blankToken, &state) == NOTIFY_STATUS_OK else { return "?" }
      return state == 0 ? "lit" : "dark"
    }

    // MARK: - App life

    func scenePhaseChanged(to phase: ScenePhase) {
      switch phase {
      case .active:
        appState = "active"
        write("app active")
        pauseTimer?.cancel()
        controller.appBecameActive()
        if arguments.resumeOnActive, isPausedByTimer {
          isPausedByTimer = false
          Task { await playAndListen("resume-on-active") }
        }
      case .background:
        appState = "background"
        write("app background")
        controller.appEnteredBackground()
        guard let delay = arguments.pauseAfterBackground else { return }
        pauseTimer = Task {
          try? await Task.sleep(for: .seconds(delay))
          guard !Task.isCancelled else { return }
          isPausedByTimer = true
          write("pause after \(Self.seconds(delay)) s in the background")
          session.send(.pause)
        }
      default: break
      }
    }

    // MARK: - Buttons

    func deleteAll() {
      session.send(.pause)
      Task {
        for episode in LabEpisode.all { try? await library.remove(episode.episodeID) }
        try? FileManager.default.removeItem(at: Self.positions)
        let logs = (try? FileManager.default.contentsOfDirectory(at: .documentsDirectory, includingPropertiesForKeys: nil)) ?? []
        for url in logs where url.lastPathComponent != log.url.lastPathComponent { try? FileManager.default.removeItem(at: url) }
        file = nil
        episode = nil
        write("deleted episodes, positions and old logs")
      }
    }

    // MARK: - The log

    func write(_ line: String) {
      log.write(line)
      recentLines = log.recent
    }

    static func seconds(_ value: Double) -> String { String(format: "%.2f", value) }

    static func gigabytes(_ bytes: Int64) -> String { String(format: "%.2f ГБ", Double(bytes) / 1e9) }

    /// Position, status and fetch state, at every change: the position changes with every tick of the controller.
    private func watch() {
      withObservationTracking {
        _ = (controller.position, controller.status, controller.fetchState)
      } onChange: { [weak self] in
        Task { @MainActor in
          self?.noticed()
          self?.watch()
        }
      }
    }

    private func noticed() {
      if controller.status != lastStatus {
        lastStatus = controller.status
        write("status \(lastStatus)")
      }
      if controller.fetchState != lastFetchState {
        lastFetchState = controller.fetchState
        write("fetch \(lastFetchState)")
      }
      if controller.position != lastPosition {
        let now = engine.snapshot
        if now.isSeeking {
          judgedUpTo = nil
        } else if controller.position < lastPosition - 0.05 {
          // By the engine itself: a seek of the listener would show as seeking.
          write(
            "BACK from \(Self.seconds(lastPosition)) to \(Self.seconds(controller.position)),"
              + " returnSeeks \(engine.repairs.returnSeeks)")
        }
        lastPosition = controller.position
        log.write("tick \(String(format: "%.3f", lastPosition))")
      }
    }

    private func everySecond() async {
      var ticks = 0
      var rebuilds = 0
      while !Task.isCancelled {
        let now = controller.diagnostics
        if now.hostMode != hostMode { hostMode = now.hostMode }
        if now.rebuilds > rebuilds {
          rebuilds = now.rebuilds
          write("REBUILD \(rebuilds) at \(Self.seconds(controller.position))")
        }
        ticks += 1
        if ticks % 5 == 1 { free = Self.freeBytes() }
        updateLimit()
        if episode != nil {
          let player = engine.player
          let control =
            switch player?.timeControlStatus {
            case .playing: "playing"
            case .paused: "paused"
            case .waitingToPlayAtSpecifiedRate:
              "waiting(\(player?.reasonForWaitingToPlay?.rawValue.replacingOccurrences(of: "AVPlayerWaiting", with: "") ?? "-"))"
            default: "-"
            }
          write(
            "1s pos \(Self.seconds(controller.position)) status \(controller.status) engine \(now.engine.status) tcs \(control)"
              + " disk \(Self.seconds(now.secondsOnDisk)) ahead \(Self.seconds(now.engine.loadedAhead)) fetch \(now.fetchState)"
              + " host \(now.hostMode) bytes \(file?.ranges.byteCount ?? 0) free \(Self.freeBytes() / 1_000_000)MB"
              + " nudges \(now.nudges) rebuilds \(now.rebuilds) repairs repeated \(now.repairs.repeatedSeeks)"
              + " return \(now.repairs.returnSeeks) corrective \(now.repairs.correctiveSeeks)"
              + " app \(appState) screen \(screen) net \(path) lockscreen \(Self.lockScreen())")
          secondLines.append((.now, .now, appState, screen))
          if secondLines.count > 900 { secondLines.removeFirst() }
        }
        try? await Task.sleep(for: .seconds(1))
      }
    }

    /// `-speed` is times real time: bytes per second of the file, once its length is known.
    private func updateLimit() {
      guard let limit, let speed = arguments.speed, let total = file?.info?.total, let duration = controller.duration,
        duration > 0
      else { return }
      limit.set(bytesPerSecond: speed * Double(total) / duration)
    }

    private func watchNetwork() {
      let monitor = NWPathMonitor()
      monitor.pathUpdateHandler = { [weak self] new in
        // Interface names: a VPN shows as `utun`.
        let names = new.availableInterfaces.map { "\($0.name):\($0.type)" }.joined(separator: ",")
        let text = "\(new.status == .satisfied ? "" : "unsatisfied ")\(names.isEmpty ? "none" : names)"
        Task { @MainActor in
          self?.path = text
          self?.write("path \(text)")
        }
      }
      monitor.start(queue: DispatchQueue(label: "lab-path"))
      self.monitor = monitor
    }

    /// One request for 30,000 bytes past the player and the fetcher: a silenced host shows as a stall.
    private func probe(_ url: URL) async {
      let start = ContinuousClock.now
      var bytes = 0
      var lastByte = start
      var isOver = false
      let request = Task {
        do {
          for try await event in connections.send(RangeRequest(url: url, range: 0..<30_000)) {
            guard case .data(let data) = event else { continue }
            bytes += data.count
            lastByte = .now
          }
        } catch {
          write("probe error \((error as? URLError)?.errorCode ?? 0)")
        }
        isOver = true
      }
      while !isOver, .now - lastByte < .seconds(6), .now - start < .seconds(30) {
        try? await Task.sleep(for: .milliseconds(100))
      }
      request.cancel()
      // A stall is silence. An error or a refusal is something else, and proves nothing about a silenced host.
      let isStalled = !isOver
      write(
        "PROBE \(url.host() ?? "-") \(bytes) of 30000 bytes in \(Self.seconds((ContinuousClock.now - start) / .seconds(1))) s,"
          + " stalled \(isStalled), failed \(!isStalled && bytes < 30_000)")
    }

    /// One connection attempt: times in ms from the start of the attempt, `-` for what never happened.
    private nonisolated static func describe(_ finished: URLSessionTransport.Finished) -> String {
      let first = finished.metrics?.transactionMetrics.first, last = finished.metrics?.transactionMetrics.last
      let start = first?.fetchStartDate
      func time(_ date: Date?) -> String {
        guard let date, let start else { return "-" }
        return String(Int(date.timeIntervalSince(start) * 1000))
      }
      let tls = last?.negotiatedTLSProtocolVersion.map { String($0.rawValue, radix: 16) } ?? "-"
      let cipher = last?.negotiatedTLSCipherSuite.map { String($0.rawValue, radix: 16) } ?? "-"
      let range = finished.request.range.map { "\($0.lowerBound)+\($0.count)" } ?? "all"
      let error = finished.error as NSError?
      let end = error.map { "error \($0.code)/\($0.userInfo["_kCFStreamErrorCodeKey"] ?? "-")" } ?? "ok"
      return
        "REQ \(finished.request.url.host() ?? "-")->\(last?.request.url?.host() ?? "-") \(range)"
        + " \(finished.requiresTLS13 ? "tls13only" : "standard") \(last?.networkProtocolName ?? "-") tls \(tls) cipher \(cipher)"
        + " hops \(finished.metrics?.transactionMetrics.count ?? 0) dns \(time(last?.domainLookupStartDate))..\(time(last?.domainLookupEndDate))"
        + " connect \(time(last?.connectStartDate)) tls \(time(last?.secureConnectionStartDate))..\(time(last?.secureConnectionEndDate))"
        + " sent \(time(last?.requestStartDate)) first \(time(last?.responseStartDate)) end \(time(finished.metrics?.taskInterval.end))"
        + " bytes \(last?.countOfResponseBodyBytesReceived ?? 0) v6 \(last?.remoteAddress?.contains(":") ?? false) \(end)"
    }

    /// What the lock screen was last told: elapsed time and rate.
    private static func lockScreen() -> String {
      guard let info = MPNowPlayingInfoCenter.default().nowPlayingInfo,
        let elapsed = info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double,
        let rate = info[MPNowPlayingInfoPropertyPlaybackRate] as? Double
      else { return "-" }
      return "\(seconds(elapsed))x\(rate)"
    }

    private func logProtection() {
      guard let id = episode?.episodeID.rawValue else { return }
      func protection(_ url: URL) -> String {
        let value = try? FileManager.default.attributesOfItem(atPath: url.path)[.protectionKey] as? FileProtectionType
        return value?.rawValue ?? "-"
      }
      write(
        "protection audio \(protection(Self.episodes.appending(path: "\(id).audio")))"
          + " map \(protection(Self.episodes.appending(path: "\(id).map")))"
          + " position \(protection(Self.positions.appending(path: "\(id).json")))")
    }

    private static func machine() -> String {
      if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return "simulator \(simulated)" }
      var info = utsname()
      uname(&info)
      return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    /// For the lock screen: something to see, and the path of the artwork is exercised.
    private static func picture() -> UIImage {
      UIGraphicsImageRenderer(size: CGSize(width: 300, height: 300)).image {
        UIColor.systemPurple.setFill()
        $0.fill(CGRect(x: 0, y: 0, width: 300, height: 300))
      }
    }

    // MARK: - For the script

    private static func reportFreeAndExit(_ token: String) -> Never {
      let text = "token=\(token) free=\(freeBytes()) radiot=\(bytesOnDisk(.radiot)) zavtra=\(bytesOnDisk(.zavtra))\n"
      try? Data(text.utf8).write(to: .documentsDirectory.appending(path: "free.txt"), options: .atomic)
      exit(0)
    }

    private static func cleanAndExit(_ token: String) -> Never {
      var errors = 0
      let documents = (try? FileManager.default.contentsOfDirectory(at: .documentsDirectory, includingPropertiesForKeys: nil)) ?? []
      for url in documents + [folder] where FileManager.default.fileExists(atPath: url.path) {
        do { try FileManager.default.removeItem(at: url) } catch { errors += 1 }
      }
      let text = "token=\(token) errors=\(errors) free=\(freeBytes())\n"
      try? Data(text.utf8).write(to: .documentsDirectory.appending(path: "clean.txt"), options: .atomic)
      exit(0)
    }
  }
#endif
