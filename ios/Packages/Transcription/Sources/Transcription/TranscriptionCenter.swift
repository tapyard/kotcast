import AudioCore
import Foundation
import Library
import Observation

/// Makes transcripts, one episode at a time, and knows the state of each. Screens read `state(of:)` and give commands here.
/// The text itself comes from `Library`. Nobody else writes transcripts: the center reads their states once and keeps them.
///
/// What was begun goes on after a restart. Every piece of up to half a minute is saved as soon as it is ready.
@MainActor @Observable public final class TranscriptionCenter {
  public enum State: Equatable, Sendable {
    /// Nothing was begun: «Расшифровать».
    case none
    /// Another episode is being done, or something must come first: the charger for an automatic one, a cooler phone.
    case waiting(Reason, Double)
    /// The speech model is on its way: a share, 0...1.
    case loadingModel(Double)
    /// The episode is on its way: a share, 0...1.
    case loadingEpisode(Double)
    /// iOS fits the model to this phone. The first time it takes minutes. How far that is, by time.
    case preparing(Double)
    /// The share of the episode that is in the text.
    case recognizing(Double)
    /// The listener stopped it.
    case paused(Double)
    /// It stopped by itself; `start` tries again.
    case failed(Problem, Double)
    /// The whole text is there.
    case complete
  }

  /// `power`: an automatic one off the charger, while the phone saves its battery.
  public enum Reason: Equatable, Sendable { case line, network, charger, power, heat, screen }

  public enum Problem: Equatable, Sendable {
    /// No room on the phone for the model or the episode.
    case noSpace
    /// The server has deleted the audio.
    case episodeGone
    /// The server does not give the speech model.
    case modelGone
    /// Neither of these: the audio cannot be read, the model does not start.
    case other
  }

  /// The speech model of this phone.
  public let model: SpeechModelStore

  /// The phone is charging.
  public var isCharging = false {
    didSet { if isCharging != oldValue { conditionsChanged() } }
  }
  /// Automatic ones need no charger.
  public var worksOffCharger = false {
    didSet { if worksOffCharger != oldValue { conditionsChanged() } }
  }
  /// «Режим энергосбережения»: then they wait for the charger all the same.
  public var isSavingPower = false {
    didSet { if isSavingPower != oldValue { conditionsChanged() } }
  }
  private var mayGoByItself: Bool { isCharging || worksOffCharger && !isSavingPower }
  /// Automatic ones may load their audio: a network that costs nothing, or what the settings allow.
  public var mayLoadAutomatically = false
  /// The app is on the screen, sounds, or iOS gave it time.
  public var mayWork = false {
    didSet { if mayWork != oldValue { conditionsChanged() } }
  }
  /// Not in the background with only the sound to keep the app alive: there iOS ends an app that takes too much of the processor.
  public var hasFullPower = false {
    // The minute before counts there too.
    didSet {
      guard hasFullPower != oldValue else { return }
      log.info("full power \(self.hasFullPower)")
      Task { await meter.look() }
    }
  }

  /// The sound waits for bytes: the line is its own.
  public var isSoundWaiting = false {
    didSet { if isSoundWaiting != oldValue { model.hold(isSoundWaiting) } }
  }

  private var infos: [EpisodeID: TranscriptInfo] = [:]
  private var problems: [EpisodeID: Problem] = [:]
  /// Of `current`.
  private var phase = State.none { didSet { if phase.inLog != oldValue.inLog { log.info("\(self.name(self.current), privacy: .public) \(self.phase.inLog, privacy: .public)") } } }
  public private(set) var current: EpisodeID?

  @ObservationIgnored private let library: Library
  @ObservationIgnored private let episodes: any EpisodeSupply
  @ObservationIgnored private let makeRecognizer: @Sendable (URL) async throws -> any SpeechRecognizing
  @ObservationIgnored private let makeVoices: @Sendable (URL) async throws -> any VoiceFinding
  @ObservationIgnored private let heat: @Sendable () -> ProcessInfo.ThermalState
  @ObservationIgnored private let poll: Duration
  @ObservationIgnored private var recognizer: (any SpeechRecognizing)?
  /// What the running work was begun with.
  @ObservationIgnored private var workModel: String?
  /// Started together with the recognizer: the first time iOS fits it to the chip too, which must not happen in the background.
  @ObservationIgnored private var finder: (any VoiceFinding)?
  /// Of a search for voices that was stopped.
  @ObservationIgnored private var found: (id: EpisodeID, startedAt: Date, blocks: [VoiceBlock])?
  @ObservationIgnored private let meter: ProcessorMeter
  @ObservationIgnored private var letGo: Task<Void, Never>?
  @ObservationIgnored private var work: Task<Void, Never>?
  @ObservationIgnored private var isRead = false
  /// What goes by itself, as `Library.automaticTranscripts` says.
  private var automatic = AutomaticTranscripts()
  @ObservationIgnored private var automaticWatch: Task<Void, Never>?
  /// «Все загруженные выпуски»: those that are complete on disk; `nil`: only the new ones of chosen shows.
  public var storedEpisodes: Set<EpisodeID>? {
    didSet { if storedEpisodes != oldValue, isRead { watchAutomatic() } }
  }
  /// Their language is not known after all.
  @ObservationIgnored private var withoutLanguage: Set<ShowID> = []
  @ObservationIgnored private var languages: [ShowID: String] = [:]
  /// The model is being started.
  @ObservationIgnored private var isStarting = false
  /// The last start of the model ended for want of room.
  @ObservationIgnored private var isOutOfRoom = false
  @ObservationIgnored private var withoutVoices: Set<EpisodeID> = []
  @ObservationIgnored private var memoryBreak: ContinuousClock.Instant?
  @ObservationIgnored private let log = Log("transcription")

  public convenience init(library: Library, episodes: any EpisodeSupply, model: SpeechModelStore) {
    self.init(
      library: library, episodes: episodes, model: model, makeRecognizer: { try await WhisperRecognizer(folder: $0, isFitted: await model.isFitted) },
      makeVoices: { try await SpeakerKitVoices(folder: $0.appending(path: "Voices")) }, heat: { ProcessInfo.processInfo.thermalState }, poll: .seconds(1))
  }

  init(
    library: Library, episodes: any EpisodeSupply, model: SpeechModelStore,
    makeRecognizer: @escaping @Sendable (URL) async throws -> any SpeechRecognizing,
    makeVoices: @escaping @Sendable (URL) async throws -> any VoiceFinding,
    heat: @escaping @Sendable () -> ProcessInfo.ThermalState, poll: Duration, meter: ProcessorMeter = ProcessorMeter()
  ) {
    self.meter = meter
    self.library = library
    self.episodes = episodes
    self.model = model
    self.makeRecognizer = makeRecognizer
    self.makeVoices = makeVoices
    self.heat = heat
    self.poll = poll
    model.onChange = { [weak self] in
      guard let self else { return }
      if model.state != .ready { letGoOfModels() }
      // Another one was chosen: the text goes on with that as soon as it is there.
      if work != nil, let workModel, workModel != model.model.id { work?.cancel() }
      if model.state == .absent {
        // Deleted by the listener: nobody loads it again unasked.
        for info in infos.values where info.state == .wanted { pause(info.id) }
        work?.cancel()
      }
      next()
    }
  }

  /// Whole texts an import has put into the library, for episodes that had none.
  public func adopt(_ imported: [TranscriptInfo]) {
    for info in imported {
      infos[info.id] = info
      problems[info.id] = nil
    }
  }

  /// Once, at the start of the app: reads what was begun.
  public func readStored() async {
    for await stored in library.transcripts() {
      for info in stored where infos[info.id] == nil { infos[info.id] = info }
      break
    }
    // What ended with the app again and again must not end it once more, and the sound with it.
    for mark in WorkMark.all(in: model.root) {
      log.info("\(self.name(mark.id), privacy: .public) was being done when the app ended, \(mark.count) times in a row")
      guard let info = infos[mark.id] else {
        WorkMark.clear(mark.id, in: model.root)
        continue
      }
      if info.state == .complete, !info.hasVoicesDone, mark.count >= 3 {
        infos[mark.id]?.hasVoicesDone = true
        write { try await $0.setVoices([:], of: mark.id, startedAt: info.startedAt) }
        WorkMark.clear(mark.id, in: model.root)
      } else if info.state == .wanted, mark.count >= 2 {
        pause(mark.id)
        WorkMark.clear(mark.id, in: model.root)
      }
    }
    isRead = true
    model.goOn()
    if infos.values.contains(where: { $0.state == .wanted && !$0.isAutomatic }) { model.load() }
    next()
    watchAutomatic()
  }

  private func watchAutomatic() {
    automaticWatch?.cancel()
    automaticWatch = Task { [library, storedEpisodes] in
      for await new in library.automaticTranscripts(stored: storedEpisodes) {
        guard !Task.isCancelled else { return }
        automatic = new
        withoutLanguage = []
        // No rule wants it any more: it stops where it is, and goes on when one does again.
        if let current, let info = infos[current], !mayGo(info) { work?.cancel() }
        next()
      }
    }
  }

  /// A press, or a rule that still holds.
  private func mayGo(_ info: TranscriptInfo) -> Bool { !info.isAutomatic || automatic.begun.contains(info.id) }

  /// Waiting for their turn without a press, in the order of the work. Those that were begun are not here.
  public var waitingByThemselves: [EpisodeRow] { automatic.waiting.filter { infos[$0.id] == nil } }

  /// Begun and not ready, whatever the reason: the ones of the listener first, then by the time they were begun.
  public var unfinished: [EpisodeID] {
    infos.values.filter { $0.state != .complete }.sorted { ($0.isAutomatic ? 1 : 0, $0.startedAt) < ($1.isAutomatic ? 1 : 0, $1.startedAt) }.map(\.id)
  }

  /// Why nothing goes by itself now; `nil`: it may.
  public var automaticReason: Reason? { mayGoByItself ? nil : worksOffCharger ? .power : .charger }

  public func state(of id: EpisodeID) -> State {
    guard let info = infos[id] else { return .none }
    let share = share(info)
    switch info.state {
    case .complete: return .complete
    case .paused: return .paused(share)
    case .wanted:
      if let problem = problems[id] { return .failed(problem, share) }
      if id == current { return phase }
      if !mayGo(info) { return .paused(share) }
      return .waiting(!info.isAutomatic || mayGoByItself ? .line : worksOffCharger ? .power : .charger, share)
    }
  }

  public var isPreparing: Bool { if case .preparing = phase { true } else { false } }

  public func language(of id: EpisodeID) -> String? { infos[id]?.language }

  // MARK: - The listener

  /// «Расшифровать», «Продолжить», «Загрузить и расшифровать»: the model and the episode are loaded first if they are missing. `language`:
  /// of Whisper; ignored where a text is begun already.
  public func start(_ id: EpisodeID, language: String) {
    problems[id] = nil
    memoryBreak = nil
    if var info = infos[id] {
      guard info.state != .complete else { return }
      let wasAutomatic = info.isAutomatic
      info.state = .wanted
      info.isAutomatic = false
      infos[id] = info
      write { library in
        try await library.setState(.wanted, ofTranscript: id)
        if wasAutomatic { try await library.setAutomatic(false, ofTranscript: id) }
      }
    } else {
      begin(TranscriptInfo(id: id, language: language, model: model.model.id))
    }
    if model.state != .ready { model.load() }
    // A press comes before what goes by itself.
    if let current, current != id, infos[current]?.isAutomatic == true || infos[current]?.state == .complete { work?.cancel() }
    next()
  }

  /// «Приостановить», «Остановить». What is ready stays.
  public func pause(_ id: EpisodeID) {
    guard var info = infos[id], info.state == .wanted else { return }
    info.state = .paused
    infos[id] = info
    problems[id] = nil
    write { try await $0.setState(.paused, ofTranscript: id) }
    if current == id { work?.cancel() }
    // The model is loaded for nobody else.
    if !infos.values.contains(where: { $0.state == .wanted }), model.state != .ready { model.pause() }
  }

  /// «Удалить расшифровку». Clips stay.
  public func delete(_ id: EpisodeID) {
    infos[id] = nil
    problems[id] = nil
    if current == id { work?.cancel() }
    write { try await $0.deleteTranscript(id) }
  }

  // MARK: - The phone

  /// Gives back what the model takes. The work goes on after a while.
  public func memoryIsShort() {
    guard work != nil || recognizer != nil || finder != nil else { return }
    log.info("memory is short")
    memoryBreak = .now + .seconds(60)
    letGoOfModels()
    work?.cancel()
    Task {
      try? await Task.sleep(for: .seconds(60))
      if memoryBreak.map({ $0 <= .now }) ?? false { memoryBreak = nil }
      next()
    }
  }

  /// The listener swipes the app away, or iOS ends it in order: that says nothing about the model or the work.
  public func appEnds() {
    if isStarting { model.startEnded() }
    if let current { WorkMark.clear(current, in: model.root) }
  }

  /// Nothing more to do now: for the task of the background that waits for it.
  public var isIdle: Bool { current == nil }

  /// Something that is wanted could be done if there were time.
  public var hasWork: Bool { infos.values.contains { $0.state == .wanted && problems[$0.id] == nil && mayGo($0) } || !waitingByThemselves.isEmpty }

  private func name(_ id: EpisodeID?) -> String { id.map { String($0.rawValue.prefix(6)) } ?? "-" }

  private func conditionsChanged() {
    log.info(
      "may work \(self.mayWork), charging \(self.isCharging), off charger \(self.worksOffCharger), saving power \(self.isSavingPower), heat \(self.heat().rawValue)")
    if !mayWork {
      // The app may be ended while it sleeps: that says nothing about the model or the work.
      appEnds()
    }
    if let current, !mayWork || infos[current]?.isAutomatic == true && !mayGoByItself { work?.cancel() }
    next()
  }

  // MARK: - The work

  private struct Stop: Error { var problem: Problem }

  private func next() {
    guard isRead, work == nil, mayWork, memoryBreak.map({ $0 < .now }) ?? true else { return }
    guard let id = choose() else {
      // The next press may come soon; the model takes seconds to start and hundreds of megabytes to keep.
      if recognizer != nil || finder != nil, letGo == nil {
        letGo = Task {
          try? await Task.sleep(for: .seconds(20))
          if !Task.isCancelled { letGoOfModels() }
          letGo = nil
        }
      }
      return
    }
    letGo?.cancel()
    letGo = nil
    current = id
    log.info("\(self.name(id), privacy: .public) begins, by itself \(self.infos[id]?.isAutomatic == true), voices \(self.infos[id]?.state == .complete)")
    phase = .waiting(.line, infos[id].map(share) ?? 0)
    work = Task(priority: .utility) {
      do {
        try await run(id)
      } catch is CancellationError {
        log.info("\(self.name(id), privacy: .public) interrupted, may work \(self.mayWork)")
      } catch {
        problems[id] = (error as? Stop)?.problem ?? .other
        log.error("stopped: \(String(describing: error), privacy: .public)")
      }
      WorkMark.clear(id, in: model.root)
      work = nil
      current = nil
      next()
    }
  }

  /// First what the listener asked for, in the order of the presses.
  private func choose() -> EpisodeID? {
    let wanted = infos.values.filter { $0.state == .wanted && problems[$0.id] == nil && mayGo($0) }.sorted { $0.startedAt < $1.startedAt }
    if let info = wanted.first(where: { !$0.isAutomatic }) { return info.id }
    guard model.state == .ready else { return nil }
    if mayGoByItself, let info = wanted.first { return info.id }
    // The text is there, the app ended before the voices were.
    if let info = infos.values.first(where: {
      $0.state == .complete && !$0.hasVoicesDone && !withoutVoices.contains($0.id) && (mayGoByItself || !$0.isAutomatic)
    }) {
      return info.id
    }
    guard mayGoByItself else { return nil }
    for row in automatic.waiting where infos[row.id] == nil && !withoutLanguage.contains(row.showID) {
      guard let language = languages[row.showID] else {
        readLanguage(of: row.showID)
        return nil
      }
      begin(TranscriptInfo(id: row.id, language: language, model: model.model.id, isAutomatic: true))
      automatic.begun.insert(row.id)
      return row.id
    }
    return nil
  }

  private func readLanguage(of show: ShowID) {
    Task {
      // The next one has its turn when nobody knows this one's.
      if let language = try? await library.currentSpeech(of: show).used { languages[show] = language } else { withoutLanguage.insert(show) }
      next()
      languages[show] = nil
    }
  }

  private func begin(_ info: TranscriptInfo) {
    infos[info.id] = info
    write { try await $0.beginTranscript(info) }
  }

  /// In the order of the commands.
  private func write(_ change: @escaping @Sendable (Library) async throws -> Void) {
    let before = writes
    writes = Task { [library, log] in
      await before?.value
      do { try await change(library) } catch {
        log.error("cannot write: \(String(describing: error), privacy: .public)")
      }
    }
  }
  @ObservationIgnored private var writes: Task<Void, Never>?
  /// Everything that was commanded is in the library.
  func settled() async { await writes?.value }

  private func run(_ id: EpisodeID) async throws {
    // The row of the transcript must be there before its text.
    await writes?.value
    // The voices come when no other text waits.
    if infos[id]?.state == .complete { try await findVoices(id) } else { try await makeText(id) }
  }

  private func letGoOfModels() { (recognizer, finder) = (nil, nil) }

  /// Returns when the work may go on. In the background, with only the sound to keep the app alive, it rests for that as long as the measured
  /// time of the processor asks; work that is too much for the background waits for the screen or the charger.
  private func rest(before work: ProcessorMeter.Work, _ id: EpisodeID) async throws {
    var isResting = false
    while !hasFullPower {
      let rest = await meter.rest(before: work)
      if rest == 0 { return }
      if !isResting {
        isResting = true
        log.info("rests, \(rest ?? -1) s for the processor")
      }
      if rest == nil, infos[id]?.state != .complete { phase = .waiting(.screen, infos[id].map(share) ?? 0) }
      // In short steps: what the player uses meanwhile counts, and the listener may come back.
      try await Task.sleep(for: min(.seconds(rest ?? 5), .seconds(5)))
    }
    await meter.look()
  }

  private func waitForFullPower(_ id: EpisodeID) async throws {
    while !hasFullPower {
      if infos[id]?.state != .complete { phase = .waiting(.screen, infos[id].map(share) ?? 0) }
      try await Task.sleep(for: poll)
    }
  }

  /// The second step: the text can be read meanwhile. If it fails, the text stays without voices.
  private func findVoices(_ id: EpisodeID) async throws {
    guard let info = infos[id], !info.hasVoicesDone else { return }
    // Tried once in a run of the app: a crash or a lack of memory must not come again and again.
    withoutVoices.insert(id)
    WorkMark.set(id, in: model.root)
    guard let audio = await episodes.audio(of: id) else { return }
    recognizer = nil
    let phrases = await phrases(of: id)
    if found?.id != id || found?.startedAt != info.startedAt { found = (id, info.startedAt, []) }
    do {
      if finder == nil {
        try await waitForFullPower(id)
        finder = try await makeVoices(model.folder)
      }
      guard let finder else { return }
      let voices = try await Self.voices(finder, of: phrases, in: audio, known: found?.blocks ?? []) { [heat, meter, weak self] in
        while heat().rawValue >= ProcessInfo.ThermalState.serious.rawValue { try await Task.sleep(for: .seconds(5)) }
        try await self?.rest(before: .voices, id)
        await meter.begin()
      } keep: { [meter, weak self] block in
        await meter.end(.voices)
        await self?.keep(block, of: id)
      }
      found = nil
      try Task.checkCancellation()
      try await library.setVoices(voices, of: id, startedAt: info.startedAt)
      infos[id]?.hasVoicesDone = true
      log.info("voices: \(Set(voices.values).count)")
    } catch where !(error is CancellationError) {
      log.error("no voices: \(String(describing: error), privacy: .public)")
      guard model.state == .ready else { return }
      // It would fail again at every start.
      try await library.setVoices([:], of: id, startedAt: info.startedAt)
      infos[id]?.hasVoicesDone = true
    } catch {
      // Stopped by a press, or by the end of the time: later. After a warning about memory not in this run of the app.
      if memoryBreak == nil { withoutVoices.remove(id) }
      throw error
    }
  }

  private func keep(_ block: VoiceBlock, of id: EpisodeID) {
    if found?.id == id { found?.blocks.append(block) }
  }

  private func phrases(of id: EpisodeID) async -> [Phrase] {
    for await phrases in library.phrases(of: id) { return phrases }
    return []
  }

  @concurrent private nonisolated static func voices(
    _ finder: any VoiceFinding, of phrases: [Phrase], in audio: (url: URL, mimeType: String?), known: [VoiceBlock],
    rest: @Sendable () async throws -> Void, keep: @Sendable (VoiceBlock) async -> Void
  ) async throws -> [Int: Int] {
    try await finder.voices(of: phrases, audio: audio.url, mimeType: audio.mimeType, known: known, rest: rest, keep: keep)
  }

  private func makeText(_ id: EpisodeID) async throws {
    var audio = try await gather(id)
    guard let info = infos[id] else { throw CancellationError() }
    var whisper = try await recognizerReady(info)
    while whisper == nil {
      let hadNoRoom = isOutOfRoom
      isOutOfRoom = false
      guard model.takeSmaller(isUnfit: !hadNoRoom) else {
        if hadNoRoom { model.ranOutOfRoom() }
        throw Stop(problem: hadNoRoom ? .noSpace : .other)
      }
      audio = try await gather(id)
      whisper = try await recognizerReady(info)
    }
    guard let whisper else { return }
    workModel = model.model.id
    let word = model.model.word(for: info.language)
    defer { workModel = nil }
    let reader = try await Self.open(audio, from: info.doneUntil)
    let duration = reader.duration
    guard duration > 1 else { throw Stop(problem: .other) }
    log.info("reading from \(Int(info.doneUntil)) of \(Int(duration)) s")
    infos[id]?.duration = duration
    phase = .recognizing(share(infos[id] ?? info))
    WorkMark.set(id, in: model.root)
    let begun = ContinuousClock.now
    while let piece = try await reader.next() {
      try await coolDown(id)
      try await rest(before: .text, id)
      let (started, used) = (ContinuousClock.now, ProcessorMeter.process().used)
      await meter.begin()
      // In the background a piece must stay short.
      let heard = piece.isSilent ? [] : try await whisper.recognize(piece.samples, language: word, tries: hasFullPower ? 3 : 1)
      try Task.checkCancellation()
      let phrases = PhraseMaker.phrases(heard, at: piece.start)
      try await library.append(phrases, to: id, startedAt: info.startedAt, doneUntil: piece.end, duration: duration)
      guard infos[id] != nil else { throw CancellationError() }
      infos[id]?.doneUntil = piece.end
      phase = .recognizing(share(infos[id]!))
      // So long nothing has ended the app: it was not this. After one piece would be too early, it dies in the middle too.
      if ContinuousClock.now - begun > .seconds(600) { WorkMark.clear(id, in: model.root) }
      await meter.end(.text)
      log.info(
        "piece \(Int(piece.start))-\(Int(piece.end)) s took \((ContinuousClock.now - started) / .seconds(1)) s, processor \(ProcessorMeter.process().used - used) s, heat \(self.heat().rawValue)")
      // A rest as long as the work on a warm phone, which the listener holds.
      if heat() == .serious { try await Task.sleep(for: ContinuousClock.now - started) }
    }
    infos[id]?.state = .complete
    try await library.setState(.complete, ofTranscript: id)
    log.info("complete")
  }

  /// Waits until the model and the whole audio are on the phone.
  private func gather(_ id: EpisodeID) async throws -> (url: URL, mimeType: String?) {
    var hasAsked = false
    while true {
      try Task.checkCancellation()
      let share = infos[id].map(share) ?? 0
      let audio = await episodes.audio(of: id)
      if model.state == .ready, let audio { return audio }
      let isAutomatic = infos[id]?.isAutomatic == true
      if audio == nil, !hasAsked, !isAutomatic || mayLoadAutomatically {
        hasAsked = true
        episodes.load(id)
      } else if isAutomatic, hasAsked, !mayLoadAutomatically {
        // Another network, where only the listener may load.
        hasAsked = false
        episodes.stop(id)
      }
      switch model.state {
      case .noSpace: throw Stop(problem: .noSpace)
      case .failed: throw Stop(problem: .modelGone)
      case .paused, .absent:
        // Stopped or deleted on the page of the model.
        pause(id)
        throw CancellationError()
      case .loading(let share): phase = .loadingModel(share)
      case .waitingForNetwork: phase = .waiting(.network, share)
      case .ready: phase = try episodePhase(id, share, hasAsked)
      }
      try await Task.sleep(for: poll)
    }
  }

  private func episodePhase(_ id: EpisodeID, _ share: Double, _ hasAsked: Bool) throws -> State {
    switch episodes.state(of: id) {
    case .loading(let loaded): return .loadingEpisode(loaded)
    case .waitingForNetwork: return .waiting(.network, share)
    case .noSpace: throw Stop(problem: .noSpace)
    case .gone: throw Stop(problem: .episodeGone)
    case .stopped:
      guard hasAsked else { return .waiting(.network, share) }
      // The download was stopped by hand: this wanted it, so this stops too.
      pause(id)
      throw CancellationError()
    }
  }

  /// `nil`: this phone cannot start the model.
  private func recognizerReady(_ info: TranscriptInfo) async throws -> (any SpeechRecognizing)? {
    if let recognizer { return recognizer }
    // iOS may have to fit it to the chip, and nobody can stop that or say what it takes.
    try await waitForFullPower(info.id)
    let (begun, isFirst, expected) = (ContinuousClock.now, model.isFirstStart, model.expectedStart)
    phase = .preparing(0)
    isStarting = true
    let progress = Task {
      while !Task.isCancelled {
        try? await Task.sleep(for: poll)
        guard isStarting, !Task.isCancelled, case .preparing = phase else { return }
        let share = SpeechModelStore.share(after: (ContinuousClock.now - begun) / .seconds(1), expected: expected)
        // In steps of a percent, as it is shown.
        phase = .preparing((share * 100).rounded(.down) / 100)
      }
    }
    defer {
      isStarting = false
      progress.cancel()
    }
    // Once more after an error: only two in a row say that this phone cannot do it.
    while model.startBegins() {
      if let new = try await startRecognizer() {
        if finder == nil, recognizer != nil { finder = try? await makeVoices(model.folder) }
        model.startTook((ContinuousClock.now - begun) / .seconds(1), wasFirst: isFirst)
        try Task.checkCancellation()
        return new
      }
      if isOutOfRoom { return nil }
    }
    return nil
  }

  /// Seconds the first start of the model takes here, or `nil` when it was fitted before.
  public var firstStart: Double? { model.isFirstStart ? model.expectedStart : nil }

  private func startRecognizer() async throws -> (any SpeechRecognizing)? {
    let started = ContinuousClock.now
    let new: any SpeechRecognizing
    let room = Task { await model.watchRoom() }
    defer { room.cancel() }
    do {
      new = try await makeRecognizer(model.folder)
    } catch {
      log.error("the model does not start: \(String(describing: error), privacy: .public)")
      room.cancel()
      isOutOfRoom = await room.value
      // Deleted or stopped meanwhile: no word about the model.
      guard model.state == .ready, !Task.isCancelled else {
        model.startEnded()
        if isOutOfRoom, model.state == .ready { model.ranOutOfRoom() }
        isOutOfRoom = false
        throw CancellationError()
      }
      if !isOutOfRoom, model.isFull {
        // It was full before: no word about the model either, and nothing of it has to go.
        model.startEnded()
        throw Stop(problem: .noSpace)
      }
      return nil
    }
    room.cancel()
    if await room.value {
      if Task.isCancelled || model.state != .ready {
        model.startEnded()
        if model.state == .ready { model.ranOutOfRoom() }
        throw CancellationError()
      }
      isOutOfRoom = true
      return nil
    }
    model.startEnded()
    log.info("model started in \(String(describing: ContinuousClock.now - started), privacy: .public)")
    // Kept also when this episode was stopped meanwhile: it took long enough.
    if model.state == .ready, memoryBreak == nil { recognizer = new }
    try Task.checkCancellation()
    return new
  }

  private func coolDown(_ id: EpisodeID) async throws {
    guard heat() == .critical else { return }
    while heat().rawValue >= ProcessInfo.ThermalState.serious.rawValue {
      phase = .waiting(.heat, infos[id].map(share) ?? 0)
      try await Task.sleep(for: .seconds(5))
    }
  }

  @concurrent private nonisolated static func open(
    _ audio: (url: URL, mimeType: String?), from place: TimeInterval
  ) async throws -> EpisodeReader {
    try EpisodeReader(url: audio.url, mimeType: audio.mimeType, from: place)
  }

  private func share(_ info: TranscriptInfo) -> Double {
    guard info.state != .complete else { return 1 }
    guard let duration = info.duration, duration > 0 else { return 0 }
    // In steps of a percent, as it is shown.
    return (min(1, info.doneUntil / duration) * 100).rounded(.down) / 100
  }
}

extension TranscriptionCenter.State {
  /// In the log, where every percent would be too much.
  fileprivate var inLog: String {
    func share(_ share: Double) -> String { "\(Int(share * 20) * 5)%" }
    return switch self {
    case .none: "none"
    case .waiting(let reason, let done): "waits for \(reason) at \(share(done))"
    case .loadingModel(let done): "loads the model \(share(done))"
    case .loadingEpisode(let done): "loads the episode \(share(done))"
    case .preparing(let done): "starts the model \(share(done))"
    case .recognizing(let done): "recognizes \(share(done))"
    case .paused(let done): "paused at \(share(done))"
    case .failed(let problem, let done): "failed at \(share(done)): \(problem)"
    case .complete: "complete"
    }
  }
}

/// Which work goes on, on the disk, a file for each episode: found at the next start, it says that the app ended in the middle of it, and how
/// often in a row.
private struct WorkMark {
  var id: EpisodeID
  var count: Int

  private static let prefix = "Working "
  private static func file(_ id: EpisodeID, in root: URL) -> URL { root.appending(path: prefix + id.rawValue) }

  static func all(in root: URL) -> [WorkMark] {
    ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).filter { $0.hasPrefix(prefix) }.map {
      let id = EpisodeID(rawValue: String($0.dropFirst(prefix.count)))
      return WorkMark(id: id, count: count(id, in: root))
    }
  }
  private static func count(_ id: EpisodeID, in root: URL) -> Int {
    (try? String(contentsOf: file(id, in: root), encoding: .utf8)).flatMap(Int.init) ?? 0
  }

  static func set(_ id: EpisodeID, in root: URL) {
    try? String(count(id, in: root) + 1).write(to: file(id, in: root), atomically: true, encoding: .utf8)
  }

  static func clear(_ id: EpisodeID, in root: URL) { try? FileManager.default.removeItem(at: file(id, in: root)) }
}
