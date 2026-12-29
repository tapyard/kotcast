import AudioCore
import Foundation
import Observation

/// What the lock screen shows.
public struct NowPlaying: Equatable, Sendable {
  public var title: String
  public var show: String
  public var artworkURL: URL?
  public var chapter: String?
  /// While nothing is open: where the episode of the last time was left.
  public var savedPlace: TimeInterval?
  public var duration: TimeInterval?
}

/// The sleep timer as screens see it. Changes once a second at most.
public struct SleepStatus: Equatable, Sendable {
  public var isRunning = false
  /// Real seconds until the stop; `nil` when off, and while the length of the episode is unknown.
  public var secondsLeft: Int?
  /// «Звук затихает»
  public var isFading = false
  /// Where the timer was switched on, for «Вернуться к началу таймера» once it is off.
  public var bookmark: SleepBookmark?
  public var bookmarkTitle: String?

  public init() {}
}

/// Joins the player with the library: which episode is open, what comes after it, the sleep timer, chapters, and what is remembered.
///
/// Screens read the episode, its place and its state here and not in the `PlayerController`: until the first play command the episode of
/// the last time is only shown, and nothing of it is opened or loaded. Commands of the listener go through `send`, the door of the audio
/// session, or the podcast would start by itself after a call.
///
/// `position` changes four times a second: read it only in the view that shows it.
@MainActor @Observable public final class PlaybackCoordinator: EpisodeOpening {
  public enum Notice: Equatable, Sendable {
    case sleepTimerStopped
    /// The timer was to end with the episode, and it is over.
    case sleepTimerEndedWithEpisode
    /// Nothing follows.
    case episodeEnded
  }

  /// The open episode, or the one of the last time; `nil` before the first one.
  public private(set) var item: PlayerItem?
  /// Of `item`: from the file, the feed, or the times in its description.
  public private(set) var chapters: [Chapter] = []
  public private(set) var chapterIndex: Int?
  /// «Дальше»: what the end rule chooses.
  public private(set) var next: EpisodeRow?
  public private(set) var sleep = SleepStatus()
  public private(set) var settings: AppSettings
  /// Of the show in the player: its own speed and pitch; `nil`: the common ones.
  public private(set) var showSpeed: ShowSpeed?
  /// Whether episodes may be loaded: there is a network, and not a mobile one that is switched off.
  public var hasNetwork = true {
    didSet { if hasNetwork != oldValue { watchFollowUps() } }
  }

  @ObservationIgnored public var onNotice: (@MainActor (Notice) -> Void)?

  @ObservationIgnored private let library: Library
  @ObservationIgnored private let files: EpisodeFiles
  @ObservationIgnored private let player: PlayerController
  @ObservationIgnored private let downloads: Downloads
  @ObservationIgnored private let bodies: any BodyLoading
  @ObservationIgnored private let source: @MainActor (EpisodeID) -> any AudioSource
  @ObservationIgnored private let send: @MainActor (SessionEvent) -> Void
  @ObservationIgnored private let setVolume: @MainActor (Float) -> Void
  @ObservationIgnored private let setSound: @MainActor (SoundShape) -> Void
  @ObservationIgnored private let setSkipSteps: @MainActor (SkipSteps) -> Void
  @ObservationIgnored private let clock: any Clock<Duration>
  @ObservationIgnored private let elapsed: () -> Duration

  /// An episode on its way into the player, and what the listener wants of it by now.
  private struct Opening {
    let number: Int
    let id: EpisodeID
    var plays: Bool
    var place: TimeInterval?
    var showFlag = FlagRule.overAMinute
    /// On top of its place.
    var skipped: TimeInterval = 0
    /// Marked as finished meanwhile, or not.
    var mark: Bool?
  }
  /// Its episode is being read from the library, which may not know it.
  private var asked: Opening?
  /// Of `item`. An older one gives up as soon as another one stands here.
  private var onTheWay: Opening?
  @ObservationIgnored private var openings = 0
  @ObservationIgnored private var itemWatch: Task<Void, Never>?
  @ObservationIgnored private var settingsWatch: Task<Void, Never>?
  @ObservationIgnored private var chapterSearch: Task<Void, Never>?
  /// Their audio has said which chapters it has, or that it has none.
  @ObservationIgnored private var readFiles: Set<EpisodeID> = []
  @ObservationIgnored private var sampler: (id: EpisodeID, bars: Int, sampler: PeakSampler)?

  @ObservationIgnored private var followUpsWatch: Task<Void, Never>?
  /// For the episode `after`; `nil` until read.
  @ObservationIgnored private var followUps: (after: EpisodeID?, rows: FollowUps)?
  @ObservationIgnored private var choices = 0
  /// `next` is the choice for this episode and all that is known now.
  @ObservationIgnored private var isNextReady = false
  @ObservationIgnored private var markedAsFinished: EpisodeID?

  @ObservationIgnored private var wasPaused = true
  @ObservationIgnored private var savedRate: Float
  @ObservationIgnored private var appliedSound: SoundShape?
  @ObservationIgnored private var learned: (id: EpisodeID, duration: TimeInterval)?

  @ObservationIgnored private var timer: SleepTimer
  @ObservationIgnored private var volume = 1.0
  @ObservationIgnored private var ticker: Task<Void, Never>?

  /// - Parameters:
  ///   - source: what the player loads an episode from.
  ///   - send: `AudioSessionBridge.send`.
  ///   - setVolume: of the engine, 0...1, for the fade of the sleep timer.
  ///   - setSound: of the engine: the equalizer and the de-esser.
  ///   - setSkipSteps: of the session and the lock screen.
  public init(
    library: Library, files: EpisodeFiles, player: PlayerController, downloads: Downloads, bodies: any BodyLoading,
    source: @escaping @MainActor (EpisodeID) -> any AudioSource, send: @escaping @MainActor (SessionEvent) -> Void,
    setVolume: @escaping @MainActor (Float) -> Void, setSound: @escaping @MainActor (SoundShape) -> Void = { _ in },
    setSkipSteps: @escaping @MainActor (SkipSteps) -> Void = { _ in },
    clock: any Clock<Duration> = ContinuousClock()
  ) {
    self.library = library
    self.files = files
    self.player = player
    self.downloads = downloads
    self.bodies = bodies
    self.source = source
    self.send = send
    self.setVolume = setVolume
    self.setSound = setSound
    self.setSkipSteps = setSkipSteps
    self.clock = clock
    elapsed = Self.stopwatch(clock)
    let settings = (try? library.currentSettings()) ?? AppSettings()
    self.settings = settings
    savedRate = Float(settings.rate)
    timer = SleepTimer(bookmark: settings.sleepBookmark)
    player.rate = savedRate
    applySound()
    setSkipSteps(settings.skipSteps)
    player.onEnded = { [weak self] in self?.ended($0) }
    downloads.onCompleted = { [weak self] id in Task { await self?.readChapters(of: id) } }
    watchSettings()
    watchPlayer()
    watchPosition()
    showSleep()
  }

  private static func stopwatch(_ clock: some Clock<Duration>) -> () -> Duration {
    let start = clock.now
    return { start.duration(to: clock.now) }
  }

  /// Shows the episode of the last time. Opens and loads nothing, so it may be called in a start in the background.
  public func restore() async {
    guard item == nil else { return }
    guard let id = settings.lastEpisode, let last = await value(library.playerItem(id)), item == nil else {
      return watchFollowUps()
    }
    follow(last)
    await readChapters(of: id)
  }

  // MARK: - What is shown

  /// `item` is the episode in the player.
  public var isOpen: Bool { item != nil && player.current == item?.id && onTheWay == nil }
  public var position: TimeInterval {
    if isOpen { return player.position }
    let place = onTheWay?.place ?? item?.row.listedPosition ?? 0
    return max(0, place + (onTheWay?.skipped ?? 0))
  }
  public var duration: TimeInterval? { (isOpen ? player.duration : nil) ?? item?.row.duration }

  public var status: PlayerController.Status {
    guard item != nil else { return .empty }
    if let onTheWay { return onTheWay.plays ? .starting : .paused }
    return isOpen ? player.status : .paused
  }

  /// Sound is wanted, whether or not it comes: the button shows «Пауза».
  public var isPlaying: Bool { status != .paused && status != .empty }

  /// Of the open episode; empty until it is opened.
  public var listening: ListeningState { isOpen ? player.listening : ListeningState() }

  public var chapter: Chapter? { chapterIndex.map { chapters[$0] } }

  public var nowPlaying: NowPlaying? {
    item.map {
      NowPlaying(
        title: $0.row.title, show: $0.row.overTitle, artworkURL: $0.row.artworkURL, chapter: chapter?.title,
        savedPlace: player.current == nil ? $0.row.listedPosition : nil, duration: $0.row.duration)
    }
  }

  /// Heights for the timeline of `item`: what is known first, then more as audio arrives. For a `.task(id:)` of the episode.
  public func levels(bars: Int) -> AsyncStream<[Float?]> {
    let id = item?.id
    return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
      let task = Task {
        while !Task.isCancelled, let id, item?.id == id {
          if let sampler = await sampler(for: id, bars: bars) {
            for await levels in await sampler.levels() { continuation.yield(levels) }
            // The file was replaced by another version.
            if self.sampler?.sampler === sampler { self.sampler = nil }
          }
          try? await Task.sleep(for: .seconds(1))
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  private func sampler(for id: EpisodeID, bars: Int) async -> PeakSampler? {
    if let sampler, sampler.id == id, sampler.bars == bars { return sampler.sampler }
    guard isOpen, let duration, let file = try? await files.file(for: id) else { return nil }
    let new = PeakSampler(file: file, duration: duration, bars: bars)
    sampler = (id, bars, new)
    return new
  }

  // MARK: - Commands

  /// Plays an episode, from its own place or from another one. The newest call wins. `showFlag`: `.always` marks the place that is left,
  /// however near it is.
  public func play(_ id: EpisodeID, at place: TimeInterval? = nil, showFlag: FlagRule = .overAMinute) {
    open(id, play: true, at: place, showFlag: showFlag)
  }

  /// The player is shown: the episode of the last time is opened, paused, and begins to load.
  public func showPlayer() {
    // The press that shows it may have asked for another episode in the same moment.
    if let item, !isOpen, wantsSoundOnTheWay == nil { open(item.id, play: false, at: nil) }
  }

  /// A play command with nothing open, from a screen, the lock screen or headphones. It may come before `restore` is done.
  public func openSaved() {
    if let id = item?.id ?? settings.lastEpisode ?? next?.id { play(id) }
  }

  public func toggle() { send(.toggle) }
  public func pause() { send(.pause) }
  public func skipBack() { skip(.skipBackward) }
  public func skipForward() { skip(.skipForward) }
  public func setRate(_ rate: Double) { send(.rate(Float(rate))) }

  public func seek(to place: TimeInterval) {
    if isOpen || wantsSoundOnTheWay != nil {
      send(.seek(place))
    } else if let item {
      open(item.id, play: false, at: place)
    }
  }

  private func skip(_ event: SessionEvent) {
    if isOpen || wantsSoundOnTheWay != nil {
      send(event)
    } else {
      seek(to: position + TimeInterval(event == .skipForward ? settings.skipSteps.forward : -settings.skipSteps.back))
    }
  }

  public func returnToFlag() {
    if let flag = listening.flag { send(.seek(flag)) }
  }

  public func previousChapter() {
    if let chapterIndex, chapterIndex > 0 { seek(to: chapters[chapterIndex - 1].start) }
  }

  public func nextChapter() {
    let index = chapterIndex.map { $0 + 1 } ?? 0
    if chapters.indices.contains(index) { seek(to: chapters[index].start) }
  }

  /// «Отметить прослушанным», «Отметить непрослушанным» for any episode. For the open one `true` is its end: something may follow.
  public func setFinished(_ id: EpisodeID, _ finished: Bool) {
    if onTheWay?.id == id {
      onTheWay?.mark = finished
    } else if player.current == id {
      if finished {
        markedAsFinished = id
        // The session may owe a resume after a call: it would begin the episode anew.
        send(.pause)
      }
      player.setFinished(finished)
    } else {
      Task { try? await library.setFinished(id, finished) }
    }
  }

  /// «Удалить из кэша»: the audio goes, and the episode is not loaded by itself again. The open one is closed first, as after a start of
  /// the app: shown at its place, and a play command opens it anew.
  public func deleteAudio(of id: EpisodeID) {
    if player.current == id {
      // The session may owe a resume after a call.
      send(.pause)
      player.close()
      Task { await list(id) }
    }
    downloads.delete(id)
  }

  /// The listener went on elsewhere: what is in the player goes there too, unless it plays. `false`: it plays, or something else is there.
  @discardableResult public func standAt(_ id: EpisodeID, _ place: TimeInterval) -> Bool {
    guard !isPlaying, wantsSoundOnTheWay == nil else { return false }
    if isOpen {
      open(id, play: false, at: place)
    } else if item?.id != id {
      // Only shown: it takes its place from the library, and nothing loads.
      Task {
        guard let new = await value(library.playerItem(id)), !isOpen, wantsSoundOnTheWay == nil else { return }
        follow(new)
        change { $0.lastEpisode = id }
      }
    }
    return true
  }

  /// Instead of the usual rule, until this episode is over or another one is opened. `nil`: as usual.
  public func setOnceRule(_ rule: EndRule?) { change { $0.onceRule = rule } }

  public var onceRule: EndRule? { settings.lastEpisode == item?.id ? settings.onceRule : nil }

  /// The rule that will count at the end of this episode.
  public var endRule: EndRule {
    NextEpisodePicker.rule(once: onceRule, show: item?.showRule, common: settings.endRule)
  }

  public func appBecameActive() { player.appBecameActive() }

  /// Returns when the place is saved, also for the lists.
  public func appEnteredBackground() async {
    player.appEnteredBackground()
    if let id = player.current { await list(id) }
  }

  // MARK: - Opening

  private func open(_ id: EpisodeID, play: Bool, at place: TimeInterval?, showFlag: FlagRule = .overAMinute) {
    let newest = asked ?? onTheWay
    if newest?.id == id || newest == nil && isOpen && player.current == id {
      if let place { send(.seek(place, showFlag: showFlag)) }
      if play, !(wantsSoundOnTheWay ?? isPlaying) { send(.play) }
      return
    }
    openings += 1
    let (number, before) = (openings, asked)
    asked = Opening(number: number, id: id, plays: play, place: place, showFlag: showFlag)
    Task { await bring(id, number, instead: before) }
  }

  /// `instead`: asked for just before and dropped for this one, if the library does not know this one.
  private func bring(_ id: EpisodeID, _ number: Int, instead: Opening?) async {
    let new = await value(library.playerItem(id))
    guard let mine = asked, mine.number == number else { return }
    asked = nil
    guard let new else {
      guard let instead else { return }
      asked = instead
      return await bring(instead.id, instead.number, instead: nil)
    }
    onTheWay = mine
    let old = player.current
    if new.id != item?.id { follow(new) }
    guard await downloads.handOver(id), let plays = onTheWay?.plays, onTheWay?.number == number else { return }
    await player.open(source(id), durationHint: new.row.duration, play: plays)
    guard let wish = onTheWay, wish.number == number else { return }
    onTheWay = nil
    // Not through the session: it knows of these commands, and a call that took the sound away still owes it.
    if let place = wish.place {
      player.seek(to: place + wish.skipped, showFlag: wish.showFlag)
    } else if wish.skipped != 0 { player.skip(wish.skipped) }
    if wish.plays != plays { if wish.plays { player.play() } else { player.pause() } }
    if let mark = wish.mark { setFinished(id, mark) }
    findChapters(id)
    change {
      if $0.lastEpisode != id { $0.onceRule = nil }
      $0.lastEpisode = id
    }
    try? await library.opened(id)
    try? await library.remove(id)
    if let old, old != id {
      if markedAsFinished == old, !downloads.queue.wishes.contains(old) { player.stopLoading(old) }
      await list(old)
    }
    markedAsFinished = nil
  }

  /// Shows an episode, and every later change of what the library knows of it.
  private func follow(_ new: PlayerItem) {
    itemWatch?.cancel()
    chapterSearch?.cancel()
    show(new)
    watchFollowUps()
    itemWatch = Task { [library] in
      for await item in library.playerItem(new.id) {
        if let item, !Task.isCancelled { show(item) }
      }
    }
  }

  private func show(_ new: PlayerItem) {
    let old = item
    if new != old { item = new }
    // Later values of the same episode may be older than what this one has written since.
    if new.id != old?.id {
      showSpeed = new.showSpeed
      applySpeed()
    }
    if new.episode != old?.episode {
      let found = ChapterResolver.resolve(new.episode)
      if found != chapters {
        chapterIndex = nil
        chapters = found
      }
    }
    showChapter()
    if new.showRule != old?.showRule { chooseNext() }
  }

  /// Lists follow the player only once a minute; now they show the place as it is.
  private func list(_ id: EpisodeID) async {
    await player.saved()
    try? await library.updateListedPosition(of: id)
  }

  // MARK: - Commands on the way

  public var wantsSoundOnTheWay: Bool? { (asked ?? onTheWay)?.plays }

  /// The last wish counts, whoever says it: a screen, the lock screen, a call, the sleep timer.
  public func takeOnTheWay(_ call: ControllerCall) -> Bool {
    func change(_ opening: inout Opening) -> Bool {
      switch call {
      case .play: opening.plays = true
      case .pause: opening.plays = false
      case .toggle: opening.plays.toggle()
      case .skip(let seconds): opening.skipped += seconds
      case .seek(let place, let showFlag): (opening.place, opening.skipped, opening.showFlag) = (place, 0, showFlag)
      case .setRate, .configureSession, .rebuild, .openSaved: return false
      }
      return true
    }
    if asked != nil { return change(&asked!) }
    return onTheWay != nil && change(&onTheWay!)
  }

  // MARK: - The end and what follows

  private func ended(_ id: EpisodeID) {
    // Another one was asked for already.
    guard item?.id == id, wantsSoundOnTheWay == nil else { return }
    if isNextReady, followUps?.after == id, followUps?.rows.isBook == false { return goOn(after: id) }
    Task {
      if followUps == nil || followUps?.after != id, let rows = await value(library.followUps(of: id, among: await onDisk())) {
        followUps = (id, rows)
      }
      if followUps?.rows.isBook == true {
        // The next file is to begin at its start, whatever place it had, and the book stands there also when it does not play now.
        try? await library.ended(id)
        if isNextReady, item?.id == id, isOpen, wantsSoundOnTheWay == nil { return goOn(after: id) }
      }
      await choose()
      if item?.id == id, isOpen, wantsSoundOnTheWay == nil { goOn(after: id) }
    }
  }

  private func goOn(after id: EpisodeID) {
    let isOver = timer.episodeEnded(isFollowed: next != nil)
    showSleep()
    change { $0.onceRule = nil }
    if isOver {
      onNotice?(.sleepTimerEndedWithEpisode)
    } else if let next {
      play(next.id)
    } else {
      onNotice?(.episodeEnded)
    }
  }

  /// From the disk itself: at the start of the app `downloads` may not have read it yet.
  private func onDisk() async -> Set<EpisodeID>? { hasNetwork ? nil : Set(await files.stored().keys) }

  private func watchFollowUps() {
    followUpsWatch?.cancel()
    followUps = nil
    isNextReady = false
    let id = item?.id
    followUpsWatch = Task {
      for await rows in library.followUps(of: id, among: await onDisk()) {
        guard !Task.isCancelled else { return }
        followUps = (id, rows)
        chooseNext()
      }
    }
  }

  private func chooseNext() {
    isNextReady = false
    Task { await choose() }
  }

  private func choose() async {
    choices += 1
    let number = choices
    guard let followUps, followUps.after == item?.id else { return }
    let rows = followUps.rows
    let (queue, sameShow, subscribed) = (
      await candidates(rows.queue), await candidates(rows.sameShow), await candidates(rows.subscribed))
    guard number == choices else { return }
    let current = item.map { NextEpisodePicker.Candidate(id: $0.id, publishedAt: $0.row.publishedAt) }
    var id = NextEpisodePicker.next(
      after: current, rule: rows.isBook && endRule == .nextInShow ? .queue : endRule, queue: queue, sameShow: sameShow, subscribed: subscribed,
      isOnline: hasNetwork)
    // A book goes on to its end, whatever the usual rule says. Only a choice for this once is stronger.
    if let part = rows.nextPart, onceRule == nil || onceRule == .nextInShow {
      let canPlay = hasNetwork ? true : await hasSound(part)
      guard number == choices else { return }
      if canPlay { id = part.id }
    }
    let new = (rows.queue + rows.sameShow + rows.subscribed + [rows.nextPart].compactMap { $0 }).first { $0.id == id }
    if new != next { next = new }
    isNextReady = true
    downloads.setNext(id)
  }

  private func candidates(_ rows: [EpisodeRow]) async -> [NextEpisodePicker.Candidate] {
    var candidates: [NextEpisodePicker.Candidate] = []
    for row in rows {
      candidates.append(
        NextEpisodePicker.Candidate(
          id: row.id, publishedAt: row.publishedAt, isFinished: row.isFinished,
          isOnDisk: hasNetwork ? false : await hasSound(row)))
    }
    return candidates
  }

  /// There is something on disk to play from its place.
  private func hasSound(_ row: EpisodeRow) async -> Bool {
    guard let stored = await files.stored(row.id) else { return false }
    if stored.isComplete { return true }
    let place = row.isFinished ? 0 : row.duration.map { row.listedPosition / $0 } ?? 0
    return await files.parts(of: row.id).contains { $0.contains(place) && place < $0.upperBound }
  }

  // MARK: - What the player says

  private func watchPlayer() {
    withObservationTracking {
      _ = (player.current, player.status, player.duration, player.fetchState, player.rate)
    } onChange: { [weak self] in
      // Called before the change: look on the next turn.
      Task { @MainActor in
        self?.playerChanged()
        self?.watchPlayer()
      }
    }
  }

  private func watchPosition() {
    withObservationTracking {
      _ = (player.position, player.current, onTheWay?.number)
    } onChange: { [weak self] in
      Task { @MainActor in
        self?.showChapter()
        self?.watchPosition()
      }
    }
  }

  private func showChapter() {
    let place = position
    // Half a second: a seek to a chapter may land just before it.
    let index = chapters.lastIndex { $0.start <= place + 0.5 }
    if index != chapterIndex { chapterIndex = index }
  }

  private func playerChanged() {
    if player.rate != savedRate {
      savedRate = player.rate
      let rate = (Double(player.rate) * 100).rounded() / 100
      if var own = showSpeed, let show = item?.episode.showID {
        own.rate = rate
        showSpeed = own
        Task { try? await library.setSpeed(own, for: show) }
      } else {
        change { $0.rate = rate }
      }
    }
    let isPaused = player.status == .paused
    if isPaused, !wasPaused, let id = player.current { Task { await list(id) } }
    wasPaused = isPaused
    learnDuration()
  }

  /// A feed may name no length. For some MP3 the player only guesses while a part is missing, so a length that is known gives way only to
  /// that of the whole file.
  private func learnDuration() {
    guard isOpen, let item, let duration = player.fileDuration else { return }
    let isKnown = item.episode.duration.map { player.fetchState != .complete || abs($0 - duration) < 1 } ?? false
    if isKnown || learned.map({ $0 == (item.id, duration) }) ?? false { return }
    learned = (item.id, duration)
    Task { try? await library.setDuration(duration, for: item.id) }
  }

  // MARK: - Chapters

  /// Reads the chapters inside the audio, if enough of it is on disk, without opening the episode or loading anything. The library keeps
  /// them. For the page of an episode when it is shown; it does itself what is needed at the start and after a download.
  public func readChapters(of id: EpisodeID) async {
    // Opening the file of an episode that is not there would make it.
    guard !readFiles.contains(id), await files.stored(id) != nil, let file = try? await files.file(for: id) else { return }
    _ = await readChapters(of: id, in: file)
  }

  /// Those of the file win, but its tag may arrive late; until then those of the feed or its chapter file are shown.
  private func findChapters(_ id: EpisodeID) {
    chapterSearch?.cancel()
    chapterSearch = Task {
      if readFiles.contains(id) { return await loadChapters(id) }
      guard let file = try? await files.file(for: id) else { return }
      var changes = file.changes().makeAsyncIterator()
      var isFileAsked = false
      while !Task.isCancelled {
        let answer = await readChapters(of: id, in: file)
        if case .chapters = answer { return }
        if !isFileAsked {
          isFileAsked = true
          await loadChapters(id)
        }
        guard answer == .notYet else { return }
        try? await Task.sleep(for: .seconds(1))
        if await changes.next() == nil { return }
      }
    }
  }

  /// `absent` also for a single chapter, which divides nothing.
  private func readChapters(of id: EpisodeID, in file: EpisodeFile) async -> ChapterFile.Answer {
    let answer = await Self.chapters(in: file)
    if answer != .notYet { readFiles.insert(id) }
    guard case .chapters(let found) = answer, found.count >= 2 else { return answer == .notYet ? .notYet : .absent }
    if (try? await library.currentEpisode(id))?.chapters != found { try? await library.setChapters(found, for: id) }
    return answer
  }

  @concurrent private nonisolated static func chapters(in file: EpisodeFile) async -> ChapterFile.Answer {
    let now = file.snapshot()
    guard let total = now.info?.total else { return .notYet }
    return ChapterFile.read { offset, count in
      let wanted = min(Int64(count), max(0, total - offset))
      let data = try? file.read(at: offset, count: Int(wanted), version: now.version)
      return data?.count == Int(wanted) ? data : nil
    }
  }

  private func loadChapters(_ id: EpisodeID) async {
    func withoutChapters() async -> Episode? {
      (try? await library.currentEpisode(id)).flatMap { $0.chapters.count < 2 ? $0 : nil }
    }
    guard let url = await withoutChapters()?.chaptersURL, let found = try? await ChapterJSON.load(url, bodies: bodies),
      found.count >= 2, await withoutChapters() != nil  // those of the file may have come meanwhile
    else { return }
    try? await library.setChapters(found, for: id)
  }

  // MARK: - Settings

  public func change(_ change: @escaping @Sendable (inout AppSettings) -> Void) {
    Task { try? await library.updateSettings(change) }
  }

  /// Heard at once and not kept: for a slider while the finger is on it. `change` keeps it. The pitch stays what it is.
  public func tryOut(_ sound: SoundShape) {
    var sound = sound
    sound.pitch = speed.pitch
    appliedSound = sound
    setSound(sound)
  }

  // MARK: - Speed and pitch

  /// What counts now: those of the show in the player, or the common ones.
  public var speed: ShowSpeed { showSpeed ?? ShowSpeed(rate: settings.rate, pitch: settings.pitch) }

  /// «Высота голоса» while the finger is on it: heard, not kept.
  public func tryOutPitch(_ pitch: Double) {
    var sound = settings.sound
    sound.pitch = pitch
    appliedSound = sound
    setSound(sound)
  }

  /// «Высота голоса»: that of the show in the player, if it has its own, or the common one.
  public func setPitch(_ pitch: Double) {
    if var own = showSpeed, let show = item?.episode.showID {
      own.pitch = SoundShape(pitch: pitch).pitch
      showSpeed = own
      applySound()
      Task { try? await library.setSpeed(own, for: show) }
    } else {
      change { $0.pitch = SoundShape(pitch: pitch).pitch }
    }
  }

  /// «Запомнить»: the show in the player keeps these, and the common speed and pitch go back to those before.
  public func rememberSpeed(_ own: ShowSpeed, common: ShowSpeed) {
    guard let show = item?.episode.showID else { return }
    showSpeed = own
    applySpeed()
    change {
      $0.rate = common.rate
      $0.pitch = common.pitch
    }
    Task { try? await library.setSpeed(own, for: show) }
  }

  /// From the settings, or «Забыть» (`nil`): the show in the player sounds so at once.
  public func setSpeed(_ speed: ShowSpeed?, of show: ShowID) {
    if item?.episode.showID == show {
      showSpeed = speed
      applySpeed()
    }
    Task { try? await library.setSpeed(speed, for: show) }
  }

  /// «Больше не спрашивать», or «Снова спрашивать».
  public func setDeclinesSpeed(_ declines: Bool, of show: ShowID) {
    Task { try? await library.setDeclinesSpeed(declines, for: show) }
  }

  private func applySpeed() {
    let rate = Float(speed.rate)
    if player.rate != rate {
      savedRate = rate
      player.rate = rate
    }
    applySound()
  }

  private func applySound() {
    var sound = settings.sound
    sound.pitch = speed.pitch
    guard sound != appliedSound else { return }
    appliedSound = sound
    setSound(sound)
  }

  private func watchSettings() {
    settingsWatch = Task { [library] in
      for await new in library.settings() where new != settings {
        let old = settings
        settings = new
        if new.sound != old.sound { applySound() }
        if new.skipSteps != old.skipSteps { setSkipSteps(new.skipSteps) }
        if (new.endRule, new.lastEpisode) != (old.endRule, old.lastEpisode) || new.onceRule != old.onceRule { chooseNext() }
      }
    }
  }

  /// The newest value there is now.
  private func value<Value: Sendable>(_ stream: AsyncStream<Value?>) async -> Value? {
    for await value in stream { return value }
    return nil
  }

  private func value<Value: Sendable>(_ stream: AsyncStream<Value>) async -> Value? {
    for await value in stream { return value }
    return nil
  }

  // MARK: - Sleep timer

  /// `false` when the minutes are not in `SleepTimer.allowedMinutes`, or there is no episode.
  @discardableResult public func startSleepTimer(_ kind: SleepTimer.Kind) -> Bool {
    guard let now = moment(), timer.start(kind, at: now) else { return false }
    let bookmark = timer.bookmark
    change { $0.sleepBookmark = bookmark }
    showSleep()
    keepTicking()
    return true
  }

  /// «+15 минут»
  public func extendSleepTimer() {
    timer.extend()
    showSleep()
  }

  public func turnOffSleepTimer() {
    timer.turnOff()
    showSleep()
  }

  /// «Вернуться к началу таймера»
  public func returnToSleepBookmark() {
    guard let bookmark = timer.takeBookmark() else { return }
    change { $0.sleepBookmark = nil }
    showSleep()
    play(bookmark.episode, at: bookmark.position)
  }

  /// Until the timer is off and the volume is back.
  private func keepTicking() {
    guard ticker == nil, timer.isRunning || volume != 1 else { return }
    ticker = Task {
      var last = elapsed()
      while timer.isRunning || volume != 1 {
        try? await clock.sleep(for: .milliseconds(250))
        let now = elapsed()
        tick((now - last) / .seconds(1))
        last = now
      }
      ticker = nil
    }
  }

  private func tick(_ seconds: TimeInterval) {
    guard let now = moment() else { return }
    switch timer.tick(now, elapsed: seconds) {
    case .none: break
    case .volume(let new):
      volume = new
      setVolume(Float(new))
    case .stop:
      send(.pause)
      onNotice?(.sleepTimerStopped)
    }
    showSleep()
  }

  private func moment() -> SleepTimer.Moment? {
    guard let item else { return nil }
    let playback: SleepTimer.Playback =
      switch status {
      case .playing: .playing
      case .starting, .waitingForNetwork: .waiting
      case .paused, .empty: .paused
      }
    return SleepTimer.Moment(
      episode: item.id, position: position, duration: duration, rate: Double(player.rate), playback: playback,
      chapters: chapters)
  }

  private func showSleep() {
    var new = sleep
    new.isRunning = timer.isRunning
    new.secondsLeft = timer.shownSeconds
    new.isFading = timer.isFading
    if new.bookmark != timer.bookmark {
      new.bookmark = timer.bookmark
      new.bookmarkTitle = nil
      if let id = timer.bookmark?.episode {
        Task {
          let title = try? await library.currentEpisode(id)?.title
          if sleep.bookmark?.episode == id { sleep.bookmarkTitle = title }
        }
      }
    }
    if new != sleep { sleep = new }
  }
}
