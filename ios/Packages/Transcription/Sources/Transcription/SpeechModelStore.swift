import AudioCore
import CryptoKit
import Foundation
import Observation

/// The one speech model this phone uses: whether it is here, how far its download is. Which one, the listener says, or the chip and the free
/// space decide when it is loaded; one that is here, or begun, stays. Its files go through the same fetchers as the
/// episodes: proxy, silenced hosts, and going on after any break.
@MainActor @Observable public final class SpeechModelStore {
  public enum State: Equatable, Sendable {
    case absent
    /// A share, 0...1.
    case loading(Double)
    /// Stopped by the listener, or by the end of the app.
    case paused(Double)
    case waitingForNetwork(Double)
    case noSpace(Double)
    /// The server does not give it, or gives something else.
    case failed(Double)
    /// Checked and usable.
    case ready
  }

  public private(set) var state = State.absent
  /// For the screens: «Whisper large-v3 turbo».
  public var title: String { model.title }
  /// What is loaded, and what it takes.
  public var byteCount: Int64 { model.byteCount }
  /// What Core ML keeps of the model after it was fitted to the chip.
  private var fittedByteCount: Int64 = 0
  /// What is here of it, also what Core ML made of it.
  public var loadedByteCount: Int64 {
    switch state {
    case .absent: 0
    case .ready: byteCount + fittedByteCount
    case .loading(let share), .paused(let share), .waitingForNetwork(let share), .noSpace(let share), .failed(let share):
      Int64(share * Double(byteCount))
    }
  }

  private(set) var model: SpeechModel
  /// Of the ready model.
  var folder: URL { root.appending(path: model.id) }
  /// Without those that this phone could not start.
  private var models: [SpeechModel]
  /// Those the listener may choose from, best first.
  public var options: [SpeechModel] { models }
  /// The model chosen by the listener; `nil`: «Автоматически».
  public private(set) var choice: String?
  @ObservationIgnored let root: URL
  @ObservationIgnored private let freeSpace: @Sendable (URL) -> Int64
  @ObservationIgnored var onChange: (() -> Void)?
  @ObservationIgnored private let makeFetcher: @Sendable (EpisodeFile, any AudioSource) -> Fetcher
  @ObservationIgnored private let files: EpisodeFiles
  @ObservationIgnored private let loading: URL
  @ObservationIgnored private var work: Task<Void, Never>?
  @ObservationIgnored private var isHeld = false
  @ObservationIgnored private var isWanted = false
  @ObservationIgnored private var isDeleting = false
  @ObservationIgnored private let log = Log("speech model")

  private static let atOnce = 3

  /// `models`: best first; `folder`: of all models. Reads the disk, loads nothing.
  public convenience init(
    models: [SpeechModel], folder: URL, makeFetcher: @escaping @Sendable (EpisodeFile, any AudioSource) -> Fetcher
  ) {
    self.init(models: models, folder: folder, makeFetcher: makeFetcher) {
      // Not «for important usage»: that promises what iOS would have to delete elsewhere first, and Core ML does not wait for it.
      (try? $0.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity).map(Int64.init) ?? .max
    }
  }

  init(
    models: [SpeechModel], folder: URL, makeFetcher: @escaping @Sendable (EpisodeFile, any AudioSource) -> Fetcher,
    freeSpace: @escaping @Sendable (URL) -> Int64
  ) {
    let usable = models.filter { !FileManager.default.fileExists(atPath: folder.appending(path: Self.unfitPrefix + $0.id).path) }
    let models = usable.isEmpty ? [models.last!] : usable
    self.models = models
    self.freeSpace = freeSpace
    root = folder
    self.makeFetcher = makeFetcher
    loading = folder.appending(path: "Loading")
    files = EpisodeFiles(directory: loading)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var (shared, values) = (folder, URLResourceValues())
    values.isExcludedFromBackup = true
    try? shared.setResourceValues(values)
    func isBegun(_ model: SpeechModel) -> Bool { FileManager.default.fileExists(atPath: folder.appending(path: model.id).path) }
    isWanted = FileManager.default.fileExists(atPath: folder.appending(path: Self.wantedMark).path)
    let chosen = (try? String(contentsOf: folder.appending(path: Self.choiceMark), encoding: .utf8)).flatMap { id in models.first { $0.id == id } }
    let begun = models.first(where: isBegun)
    // It was taken by itself before: it stays, as if it had been chosen, until the listener takes another one.
    choice = chosen?.id ?? (begun?.id == SpeechModel.large ? SpeechModel.large : nil)
    model = begun ?? chosen ?? Self.automatic(of: models, free: freeSpace(folder))
    if model.files.allSatisfy({ Self.isInPlace($0, self.folder) }) {
      state = .ready
      countFitted()
    } else if begun != nil {
      Task {
        let bytes = await loadedBytes()
        if state == .absent { state = .paused(share(bytes)) }
      }
    }
  }

  /// «Загрузить», «Продолжить»
  public func load() {
    guard state != .ready else { return }
    setWanted(true)
    if state == .absent { model = best }
    // At once: who asked must not take the state of before for an answer.
    state = isHeld ? .waitingForNetwork(share) : .loading(share)
    guard work == nil, !isHeld, !isDeleting else { return }
    work = Task {
      await run()
      let isCut = Task.isCancelled
      work = nil
      // Asked for again while it was stopping.
      if isCut, isWanted, !isHeld { load() }
      onChange?()
    }
  }

  /// The next one to load.
  private var best: SpeechModel { models.first { $0.id == choice } ?? automatic }

  /// What «Автоматически» takes: never the big one, which needs minutes to be fitted and twice the time for every episode.
  public var automatic: SpeechModel { Self.automatic(of: models, free: freeSpace(root)) }

  private static func automatic(of models: [SpeechModel], free: Int64) -> SpeechModel {
    let quick = models.filter { $0.id != SpeechModel.large }
    return SpeechModel.choose(from: quick.isEmpty ? models : quick, free: free)
  }

  /// `nil`: «Автоматически». Only one is kept: if there is another one, it goes, and the chosen one is loaded in its place.
  public func choose(_ id: String?) {
    guard id != choice, id == nil || models.contains(where: { $0.id == id }) else { return }
    setChoice(id)
    let old = model
    // By itself the app does not change one that is here, but for the big one.
    let new = id == nil && state != .absent && old.id != SpeechModel.large ? old : best
    guard state != .absent else { return model = new }
    guard new.id != old.id else { return }
    setWanted(true)
    let running = work
    running?.cancel()
    isDeleting = true
    (state, fittedByteCount) = (.loading(0), 0)
    Task {
      await running?.value
      remove(old)
      for file in old.files { try? await files.remove(file.id) }
      try? FileManager.default.removeItem(at: loading)
      // Perhaps another choice since.
      model = best
      isDeleting = false
      onChange?()
      if isWanted { load() } else { state = .absent }
    }
  }

  private func setChoice(_ id: String?) {
    choice = id
    let mark = root.appending(path: Self.choiceMark)
    if let id { try? Data(id.utf8).write(to: mark) } else { try? FileManager.default.removeItem(at: mark) }
  }

  /// Also what Core ML made of it: it must be fitted anew after that. How long that took is remembered.
  private func remove(_ model: SpeechModel) {
    try? FileManager.default.removeItem(at: root.appending(path: model.id))
    try? FileManager.default.removeItem(at: Self.fittedCache)
    var times = times(of: model)
    times.system = nil
    save(times, of: model)
  }

  /// «Приостановить»
  public func pause() {
    setWanted(false)
    if work == nil, state != .ready, state != .absent { state = .paused(share) }
    work?.cancel()
  }

  /// At the start of the app: the listener has asked for the model, and it is not all here.
  func goOn() { if isWanted { load() } }

  private func setWanted(_ isWanted: Bool) {
    self.isWanted = isWanted
    let mark = root.appending(path: Self.wantedMark)
    if isWanted { try? Data().write(to: mark) } else { try? FileManager.default.removeItem(at: mark) }
  }

  private var share: Double {
    switch state {
    case .absent: 0
    case .ready: 1
    case .loading(let share), .paused(let share), .waitingForNetwork(let share), .noSpace(let share), .failed(let share): share
    }
  }

  /// The sound needs the line for itself.
  func hold(_ isHeld: Bool) {
    guard isHeld != self.isHeld else { return }
    self.isHeld = isHeld
    if isHeld { work?.cancel() } else if isWanted { load() }
  }

  /// Also what is half loaded. A transcript that is being made stops and waits.
  public func delete() {
    setWanted(false)
    let running = work
    running?.cancel()
    isDeleting = true
    (state, fittedByteCount) = (.absent, 0)
    onChange?()
    Task {
      await running?.value
      for file in model.files { try? await files.remove(file.id) }
      try? FileManager.default.removeItem(at: loading)
      remove(model)
      model = best
      isDeleting = false
      if isWanted { load() }
    }
  }

  // MARK: - Starting it

  private static let wantedMark = "Wanted"
  private static let choiceMark = "Choice"
  private static let timesPrefix = "Times "
  private static let unfitPrefix = "Unfit "
  private static let startPrefix = "Starting "

  /// Before every start of the model. `false`: two starts have already ended with the end of the app, so do not try again.
  func startBegins() -> Bool {
    let mark = root.appending(path: Self.startPrefix + model.id)
    let count = startCount
    guard count < 2 else { return false }
    try? String(count + 1).write(to: mark, atomically: true, encoding: .utf8)
    return true
  }

  private var startCount: Int {
    (try? String(contentsOf: root.appending(path: Self.startPrefix + model.id), encoding: .utf8)).flatMap(Int.init) ?? 0
  }

  func startEnded() {
    try? FileManager.default.removeItem(at: root.appending(path: Self.startPrefix + model.id))
    countFitted()
  }

  // MARK: - How long a start takes

  /// Core ML fits the model to the chip at the first start on this version of iOS and keeps the result. It says nothing on the way, so the
  /// only measure is time: that of the last start of the same kind on this phone, or of the phones it was tried on.
  struct StartTimes: Codable {
    var system: String?
    var first: Double?
    var again: Double?
  }

  private func times(of model: SpeechModel) -> StartTimes {
    let file = root.appending(path: Self.timesPrefix + model.id)
    return (try? JSONDecoder().decode(StartTimes.self, from: Data(contentsOf: file))) ?? StartTimes()
  }

  private func save(_ times: StartTimes, of model: SpeechModel) {
    try? JSONEncoder().encode(times).write(to: root.appending(path: Self.timesPrefix + model.id))
  }

  /// The model was not fitted yet, as far as is known here: an app that died while starting must fit it anew.
  public var isFirstStart: Bool {
    times(of: model).system != Self.system || FileManager.default.fileExists(atPath: root.appending(path: Self.startPrefix + model.id).path)
  }

  /// Seconds.
  public var expectedStart: Double {
    isFirstStart ? times(of: model).first ?? model.measuredFitting : times(of: model).again ?? 10
  }

  /// During a start: it was fitted before, and the last start came to its end. Fitting takes less memory when the parts are fitted one
  /// after the other first; for one that is fitted that would only be another load of everything.
  var isFitted: Bool { times(of: model).system == Self.system && startCount < 2 }

  /// The model has started. `wasFirst`: as `isFirstStart` said before.
  func startTook(_ seconds: Double, wasFirst: Bool) {
    var new = times(of: model)
    if wasFirst { new.first = seconds } else { new.again = seconds }
    new.system = Self.system
    save(new, of: model)
  }

  private static let system = ProcessInfo.processInfo.operatingSystemVersionString

  /// A share for the bar. It never stands still and never says 1 before the end.
  nonisolated static func share(after seconds: Double, expected: Double) -> Double {
    let done = seconds / max(expected, 1)
    return done < 0.9 ? done : 0.9 + 0.09 * (1 - exp(-(done - 0.9) * 2))
  }

  /// Watches the room while Core ML fits the model, which cannot be stopped but by taking the files away. Returns when it was cancelled,
  /// `true` when the room ran out.
  func watchRoom() async -> Bool {
    let before = freeSpace(root)
    while !Task.isCancelled {
      let now = freeSpace(root)
      // A little earlier than the floor: it goes down by hundreds of megabytes in a second. A phone that was full before and a model that
      // is fitted already are another matter.
      if now < 600_000_000, before - now > 100_000_000 {
        log.error("no room to fit \(self.model.id, privacy: .public)")
        remove(model)
        return true
      }
      try? await Task.sleep(for: .milliseconds(200))
    }
    return false
  }

  /// Too full to start a model that is not fitted yet.
  var isFull: Bool { freeSpace(root) < 600_000_000 }

  /// The model was taken away by `watchRoom`, and there is no smaller one.
  func ranOutOfRoom() { (state, fittedByteCount) = (.noSpace(0), 0) }

  /// Nobody but the speech models uses Core ML here.
  private static var fittedCache: URL {
    .cachesDirectory.appending(path: Bundle.main.bundleIdentifier ?? "-").appending(path: "com.apple.e5rt.e5bundlecache")
  }

  private func countFitted() {
    Task {
      let bytes = await Self.size(of: Self.fittedCache)
      if state == .ready { fittedByteCount = bytes }
    }
  }

  @concurrent private nonisolated static func size(of folder: URL) async -> Int64 {
    let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.totalFileAllocatedSizeKey])
    var bytes = 0
    while let file = files?.nextObject() as? URL {
      bytes += (try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0
    }
    return Int64(bytes)
  }

  /// The model goes, and the next smaller one is loaded. `false` when there is none. `isUnfit`: this phone cannot start it, not only for
  /// want of room, so it is never tried again.
  func takeSmaller(isUnfit: Bool) -> Bool {
    startEnded()
    let smaller = Array(models.drop { $0.id != model.id }.dropFirst())
    guard !smaller.isEmpty else { return false }
    // It was chosen, but it cannot be.
    if choice == model.id { setChoice(nil) }
    log.error("this phone cannot start \(self.model.id, privacy: .public)")
    if isUnfit { try? Data().write(to: root.appending(path: Self.unfitPrefix + model.id)) }
    remove(model)
    models.removeAll { $0.id == model.id }
    // Not by `load`: it might take the big one again, for which there is room now.
    model = SpeechModel.choose(from: smaller, free: freeSpace(root))
    state = .paused(0)
    load()
    return true
  }

  // MARK: - The work

  private enum Stop: Error { case noSpace, refused }

  private func run() async {
    var share = share(await loadedBytes())
    guard !Task.isCancelled else { return stopped(share) }
    state = .loading(share)
    guard hasRoom(share) else { return state = .noSpace(share) }
    // From now on this model is the one.
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    do {
      try await withThrowingTaskGroup(of: Void.self) { group in
        var rest = model.files.filter { !Self.isInPlace($0, folder) }[...]
        func next() {
          guard let file = rest.popFirst() else { return }
          group.addTask { try await self.load(file) }
        }
        for _ in 0..<Self.atOnce { next() }
        while try await group.next() != nil { next() }
      }
      try Task.checkCancellation()
      waiting = []
      state = .ready
      setWanted(false)
      log.info("ready")
    } catch {
      waiting = []
      share = self.share(await loadedBytes())
      state =
        switch error {
        case Stop.noSpace: .noSpace(share)
        case is CancellationError: state
        default: .failed(share)
        }
      if error is CancellationError || Task.isCancelled { stopped(share) }
      log.info("stopped: \(String(describing: error), privacy: .public)")
    }
  }

  /// Cancelled: by the listener, for the sound, or to delete everything.
  private func stopped(_ share: Double) {
    if !isDeleting { state = isWanted ? .waitingForNetwork(share) : .paused(share) }
  }

  @ObservationIgnored private var waiting: Set<String> = []

  /// One file: load, check, put in place. A file that is not what it should be is loaded once more.
  private func load(_ file: SpeechModel.File, isAgain: Bool = false) async throws {
    let part = try await files.file(for: file.id)
    let fetcher = makeFetcher(part, FeedAudioSource(id: file.id, url: file.url))
    await fetcher.start()
    let progress = Task {
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(1))
        await showProgress()
      }
    }
    defer { progress.cancel() }
    var end: Result<Void, any Error>?
    for await state in fetcher.states() {
      switch state {
      case .complete: end = .success(())
      case .noSpace: end = .failure(Stop.noSpace)
      case .gone: end = .failure(Stop.refused)
      case .waitingForNetwork: waiting.insert(file.path)
      case .running: waiting.remove(file.path)
      case .idle: break
      }
      if end != nil || Task.isCancelled { break }
    }
    await fetcher.stop()
    waiting.remove(file.path)
    try Task.checkCancellation()
    try end?.get()
    let source = loading.appending(path: "\(file.id.rawValue).audio")
    guard await Self.isRight(source, file, after: part) else {
      try? await files.remove(file.id)
      log.error("wrong bytes in \(file.path, privacy: .public)")
      if isAgain { throw Stop.refused }
      return try await load(file, isAgain: true)
    }
    let target = folder.appending(path: file.path)
    try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? FileManager.default.removeItem(at: target)
    try FileManager.default.moveItem(at: source, to: target)
    try? await files.remove(file.id)
  }

  private func showProgress() async {
    let bytes = await loadedBytes()
    guard let work, !work.isCancelled, state != .ready else { return }
    // Every request that is there is silent.
    let isWaiting = !waiting.isEmpty && waiting.count >= min(Self.atOnce, model.files.count { !Self.isInPlace($0, folder) })
    let new: State = isWaiting ? .waitingForNetwork(share(bytes)) : .loading(share(bytes))
    if new != state { state = new }
  }

  private func loadedBytes() async -> Int64 {
    let parts = await files.stored()
    return model.files.reduce(0) { $0 + (Self.isInPlace($1, folder) ? $1.bytes : min($1.bytes, parts[$1.id]?.bytes ?? 0)) }
  }

  /// In steps of a percent, or every screen would redraw at each tick.
  private func share(_ bytes: Int64) -> Double { (Double(bytes) / Double(max(1, byteCount)) * 200).rounded(.down) / 200 }

  /// For the rest of the files and for fitting the model to the chip after that.
  private func hasRoom(_ share: Double) -> Bool {
    freeSpace(root) >= Int64(Double(byteCount) * (1 - share)) + model.fittingBytes + model.keptFree
  }

  private static func isInPlace(_ file: SpeechModel.File, _ folder: URL) -> Bool {
    let attributes = try? FileManager.default.attributesOfItem(atPath: folder.appending(path: file.path).path)
    return (attributes?[.size] as? Int64) == file.bytes
  }

  /// `nonisolated` and off the main thread: hundreds of megabytes.
  @concurrent private nonisolated static func isRight(_ url: URL, _ file: SpeechModel.File, after part: EpisodeFile) async -> Bool {
    try? part.flush()
    guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
    defer { try? handle.close() }
    var (hash, count) = (SHA256(), Int64(0))
    while let data = try? handle.read(upToCount: 1 << 20), !data.isEmpty {
      hash.update(data: data)
      count += Int64(data.count)
    }
    return count == file.bytes && hash.finalize().map { String(format: "%02x", $0) }.joined() == file.sha256
  }
}

extension SpeechModel.File {
  var id: EpisodeID { EpisodeID(hashing: url.absoluteString) }
}
