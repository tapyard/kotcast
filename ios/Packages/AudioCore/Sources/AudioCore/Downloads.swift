import Foundation
import Observation

/// Loads episodes beside the player as `DownloadQueue` decides, and knows what is on disk of every episode.
///
/// Episodes with nothing on disk go to iOS when they load by themselves, or when the app leaves the front with nothing playing; if iOS
/// cannot load one, it comes back into the queue.
@MainActor @Observable public final class Downloads {
  /// After a wait of the player the line stays its own for this long: a weak one brings the sound back and loses it again.
  private static let calm: Duration = .seconds(10)

  /// Of what is being loaded, also by the player, brought up to date once a second.
  public private(set) var stored: [EpisodeID: StoredEpisode] = [:]
  public private(set) var queue = DownloadQueue()
  @ObservationIgnored private var isRead = false

  /// The open episode, when its fetcher found it gone or the phone full, and what was on disk. While sound is wanted the player tries again
  /// every 30 s and looks for a moment as if it loaded; only more bytes prove that.
  private var givenUp: (id: EpisodeID, state: Fetcher.State, bytes: Int64)?

  /// All of an episode is on disk.
  @ObservationIgnored public var onCompleted: (@MainActor (EpisodeID) -> Void)?
  /// The listener wants it: a press, or it is being opened.
  @ObservationIgnored public var onWanted: (@MainActor (EpisodeID) -> Void)?
  /// «Загрузить», «Продолжить загрузку»: the caller keeps it, and asks again at the next start of the app.
  @ObservationIgnored public var onAsked: (@MainActor (EpisodeID) -> Void)?
  /// Their audio is gone, or their load was stopped: they do not come back as new ones. Only what the listener did (`byHand`) also keeps an
  /// episode from being loaded when it plays next.
  @ObservationIgnored public var onCleared: (@MainActor (_ ids: [EpisodeID], _ byHand: Bool) -> Void)?
  /// The limit has no room for an episode the listener asked for.
  @ObservationIgnored public var onNoRoom: (@MainActor (EpisodeID) -> Void)?
  /// There is no room for the next of many: these are not loaded any more.
  @ObservationIgnored public var onNoRoomForMany: (@MainActor ([EpisodeID]) -> Void)?
  /// iOS has told everything it woke the app for, and it is on disk.
  @ObservationIgnored public var onToldAll: (@MainActor () -> Void)?

  @ObservationIgnored private let files: EpisodeFiles
  @ObservationIgnored private let controller: PlayerController
  @ObservationIgnored private let makeFetcher: @Sendable (EpisodeFile, any AudioSource) -> Fetcher
  @ObservationIgnored private let source: @MainActor (EpisodeID) -> any AudioSource
  @ObservationIgnored private let clock: any Clock<Duration>
  @ObservationIgnored private let log = Log("downloads")

  /// The fetcher of `queue.loading`, started.
  @ObservationIgnored private var work: Task<Fetcher, any Error>?
  @ObservationIgnored private var states: Task<Void, Never>?
  @ObservationIgnored private var progress: Task<Void, Never>?
  /// Loaded since `stored` was last brought up to date.
  @ObservationIgnored private var changing: Set<EpisodeID> = []
  /// The open episode that has sounded, and the one whose sound broke off after that: the line does not carry anything beside it.
  @ObservationIgnored private var sounded: EpisodeID?
  @ObservationIgnored private var starved: EpisodeID?
  /// The line belongs to the sound; nothing else may load.
  public private(set) var isResting = false {
    didSet { if isResting != oldValue, let background { Task { await background.setResting(isResting) } } }
  }
  @ObservationIgnored private var rest: Task<Void, Never>?
  @ObservationIgnored private var handOvers: [CheckedContinuation<Void, Never>] = []

  @ObservationIgnored private let keeper: StorageKeeper?
  @ObservationIgnored private let background: (any BackgroundLoading)?
  @ObservationIgnored private let check: HostCheck?
  /// Whether a background download may be started at all: not with a proxy, which iOS would leave out.
  @ObservationIgnored public var mayUseBackground = true
  /// The episode in the player before it is opened: it stays as if it were.
  @ObservationIgnored public var shown: EpisodeID?
  /// Of `queue.lent`: with iOS by now, and how much of each is there.
  private var inBackground: [EpisodeID: (bytes: Int64, total: Int64, loan: Int)] = [:]
  @ObservationIgnored private var loans = 0
  /// What iOS still had from before the start of the app is known. Until then nothing new is offered or loaded by itself.
  @ObservationIgnored private var isClaimed = false
  @ObservationIgnored private var beforeClaim: [EpisodeID]?
  public var lentToSystem: [EpisodeID] { Array(inBackground.keys) }
  /// Of `queue.lent`: being checked, and not with iOS yet.
  @ObservationIgnored private var checking: Set<EpisodeID> = []
  /// More would make each other slow, and a slow host is taken for a silenced one.
  private static let mostChecks = 3
  /// Of many asked for at once, so many go to iOS at a time.
  static let mostOffered = 10
  @ObservationIgnored private var checks = 0
  /// Taken back by us, so their end says nothing; and those whose audio was deleted since.
  @ObservationIgnored private var takenBack: Set<EpisodeID> = []
  @ObservationIgnored private var deleted: Set<EpisodeID> = []
  /// iOS could not load them, or their host is not for it on this network. Those of the server of the listener never are (`HostCheck`).
  @ObservationIgnored private var onlyHere: Set<EpisodeID> = []

  /// `keeper`: without one there is no limit. `background`, `check`: without them everything is loaded by the app itself.
  public convenience init(
    files: EpisodeFiles, controller: PlayerController,
    makeFetcher: @escaping @Sendable (EpisodeFile, any AudioSource) -> Fetcher,
    source: @escaping @MainActor (EpisodeID) -> any AudioSource, clock: any Clock<Duration> = ContinuousClock(),
    keeper: StorageKeeper? = nil, background: BackgroundLoader? = nil, transport: (any Transport)? = nil, policy: HostPolicyStore? = nil
  ) {
    let check = transport.flatMap { transport in policy.map { HostCheck(transport: transport, policy: $0) } }
    self.init(
      files: files, controller: controller, makeFetcher: makeFetcher, source: source, clock: clock, keeper: keeper,
      background: background, check: check)
  }

  init(
    files: EpisodeFiles, controller: PlayerController,
    makeFetcher: @escaping @Sendable (EpisodeFile, any AudioSource) -> Fetcher,
    source: @escaping @MainActor (EpisodeID) -> any AudioSource, clock: any Clock<Duration>, keeper: StorageKeeper?,
    background: (any BackgroundLoading)?, check: HostCheck?
  ) {
    self.keeper = keeper
    self.background = background
    self.check = check
    self.files = files
    self.controller = controller
    self.makeFetcher = makeFetcher
    self.source = source
    self.clock = clock
    keeper?.now = { [unowned self] in
      StorageKeeper.Now(
        open: Set([self.controller.current, queue.opening, shown].compactMap(\.self)), loading: beingLoaded.union(queue.lent), next: queue.next)
    }
    keeper?.remove = { [unowned self] in await makeRoom(without: $0) }
    isClaimed = background == nil
    watchPlayer()
    if let background { Task { await listen(to: background) } }
  }

  /// Reads what is on disk, also what iOS brought while the app did not run. Loads nothing. `cleared`: not to be loaded by themselves.
  public func readStored(cleared: Set<EpisodeID> = []) async {
    if background != nil { _ = await files.adoptAll() }
    stored = await files.stored()
    isRead = true
    perform(queue.decline(cleared))
  }

  // MARK: - The listener

  public func load(_ id: EpisodeID) {
    onWanted?(id)
    deleted.remove(id)
    perform(queue.ask(for: id))
  }

  /// By a press of the listener: `onAsked` keeps it beyond the end of the app.
  public func ask(_ id: EpisodeID) {
    load(id)
    onAsked?(id)
  }

  /// «Загрузить выпуски». The caller keeps the list: it is asked for again at the next start of the app.
  public func loadMany(_ ids: [EpisodeID]) {
    let ids = ids.filter { stored[$0]?.isComplete != true }
    deleted.subtract(ids)
    perform(queue.askForMany(ids))
    offerBeforeSleep()
  }

  public func stopMany(_ ids: [EpisodeID]) {
    perform(queue.forgetMany(Set(ids)))
    ids.forEach(takeBack)
  }

  /// The network of now is one they may use.
  public var mayLoadMany = true {
    didSet { if mayLoadMany != oldValue { perform(queue.setMayLoadBulk(mayLoadMany)) } }
  }

  public func pause(_ id: EpisodeID) {
    perform(queue.pause(id))
    takeBack(id)
    if id != controller.current { onCleared?([id], true) }
  }

  public func delete(_ id: EpisodeID) { delete([id]) }

  /// All but the open one. `byHand`: else the app does it, for the room or after a day.
  public func delete(_ ids: [EpisodeID], byHand: Bool = true) {
    // The player has just closed it, and that is told only on the next turn.
    if queue.player.current != controller.current { playerChanged() }
    let ids = ids.filter(queue.canDelete)
    deleted.formUnion(ids)
    ids.forEach(takeBack)
    for id in ids { perform(queue.delete(id, declines: byHand)) }
    if !ids.isEmpty { onCleared?(ids, byHand) }
  }

  /// It was put into the queue by hand.
  public func allow(_ id: EpisodeID) {
    onWanted?(id)
    perform(queue.allow(id))
  }

  /// Returns when their audio is gone.
  private func makeRoom(without ids: [EpisodeID]) async {
    delete(ids, byHand: false)
    while ids.contains(where: queue.isRemoving) { await withCheckedContinuation { handOvers.append($0) } }
  }
  public func canDelete(_ id: EpisodeID) -> Bool { queue.canDelete(id) }

  public func state(of id: EpisodeID, hasNetwork: Bool) -> DownloadState {
    let isOpen = id == controller.current
    let coming = inBackground[id].map { StoredEpisode(bytes: $0.bytes, total: $0.total > 0 ? $0.total : nil, isComplete: false) }
    return queue.state(
      of: id, stored: stored[id] ?? coming, hasNetwork: hasNetwork,
      isSoundWaiting: isOpen && controller.status == .waitingForNetwork, hasGivenUp: isOpen && hasGivenUp(id) != nil)
  }

  /// The server refuses the audio: «Выпуск недоступен». Until it is asked for again.
  public func isGone(_ id: EpisodeID) -> Bool { queue.refused.contains(id) || hasGivenUp(id) == .gone }

  private func hasGivenUp(_ id: EpisodeID) -> Fetcher.State? {
    guard let givenUp, givenUp.id == id, stored[id]?.bytes ?? 0 <= givenUp.bytes else { return nil }
    return givenUp.state
  }

  // MARK: - The player

  /// Before every `PlayerController.open`: returns when nothing here works on the episode. `false`: another one was handed over
  /// meanwhile, this one is not to be opened.
  public func handOver(_ id: EpisodeID) async -> Bool {
    onWanted?(id)
    deleted.remove(id)
    perform(queue.handOver(id))
    takeBack(id)
    // It may have been left out of the count while nobody loaded it.
    if let keeper { Task { _ = await keeper.makeRoom(for: id, total: nil) } }
    while queue.isHandedOver(id), !queue.isFree(id) {
      await withCheckedContinuation { handOvers.append($0) }
    }
    return queue.isHandedOver(id)
  }

  /// The episode that plays after the open one.
  public func setNext(_ id: EpisodeID?) { perform(queue.setNext(id)) }

  private func watchPlayer() {
    withObservationTracking {
      _ = (controller.current, controller.downloading, controller.status, controller.fetchState)
    } onChange: { [weak self] in
      // Called before the change: look on the next turn.
      Task { @MainActor in
        self?.playerChanged()
        self?.watchPlayer()
      }
    }
  }

  /// The wait at the opening of an episode ends the rest soon, one in the middle only when that episode is complete or paused: on a weak
  /// line the sound would break off again and again (measured: every 15 s at speed 2).
  private func playerChanged() {
    let (current, status) = (controller.current, controller.status)
    let isLoading = ![.complete, .gone, .noSpace].contains(controller.fetchState)
    let isWaiting = isLoading && status == .waitingForNetwork
    if status == .playing { sounded = current }
    if let current, [.gone, .noSpace].contains(controller.fetchState) {
      givenUp = (current, controller.fetchState, stored[current]?.bytes ?? 0)
    } else if givenUp != nil, givenUp?.id != current || controller.fetchState == .complete {
      givenUp = nil
    }
    if isWaiting, sounded == current { starved = current }
    offerBeforeSleep()
    if isWaiting || isLoading && starved == current && status != .paused && status != .empty {
      isResting = true
      rest?.cancel()
      rest = nil
    } else if isResting, rest == nil {
      rest = Task {
        try? await clock.sleep(for: Self.calm)
        guard !Task.isCancelled else { return }
        isResting = false
        rest = nil
        playerChanged()
      }
    }
    perform(
      queue.playerIs(
        DownloadQueue.Player(
          current: current, hasAllOfCurrent: controller.fetchState == .complete,
          downloading: controller.downloading, isWaitingForNetwork: isResting)))
  }

  // MARK: - By themselves, and in the background

  /// New episodes, in this order; replaces the ones from before that wait.
  public func loadByItself(_ ids: [EpisodeID]) {
    guard isClaimed else { return beforeClaim = ids }
    let ids = ids.filter { stored[$0]?.isComplete != true }
    // Offered first: once a fetcher has its first bytes, an episode is not for iOS any more.
    offer(ids.filter { mayLoadAutomatic || allowsMobileData($0) })
    perform(queue.loadByItself(ids))
  }

  /// Asks where their audio is, so that the first sound does not wait for a redirect: the next one, then these. Only while nothing plays.
  public func lookAhead(_ ids: [EpisodeID]) {
    guard let scout, looking == nil else { return }
    looking = Task {
      // The checks ask the same hosts, and learn the addresses too.
      await offersSettled()
      let ids = ([queue.next].compactMap(\.self) + ids).filter { stored[$0] == nil && !queue.lent.contains($0) }
      await scout.look(for: ids, source: source) {
        isOnline && mayLoadAutomatic && [.paused, .empty].contains(controller.status)
      }
      looking = nil
    }
  }
  @ObservationIgnored public var scout: AddressScout?
  @ObservationIgnored private var looking: Task<Void, Never>?

  /// The network of now is one that new episodes may use.
  public var mayLoadAutomatic = true {
    didSet {
      guard mayLoadAutomatic != oldValue else { return }
      if mayLoadAutomatic { offer(queue.automatic) }
      perform(queue.setMayLoadAutomatic(mayLoadAutomatic))
    }
  }
  /// Another network, or none: what a host did before says nothing.
  public func networkChanged(isOnline: Bool) {
    self.isOnline = isOnline
    onlyHere = []
    silence = nil
    perform(queue.isHeard())
    if isOnline, mayLoadAutomatic { offer(queue.automatic) }
    offerBeforeSleep()
  }
  @ObservationIgnored private var isOnline = true

  /// «Офлайн-режим»: what iOS loads comes back into the queue and waits there with the rest.
  @ObservationIgnored public var isNetworkOff = false {
    didSet { if isNetworkOff { takeBackAll() } }
  }

  private func takeBackAll() { Array(queue.lent).forEach(takeBack) }

  /// For the background, where the network may change: what loads by itself, and what the listener asked for.
  @ObservationIgnored public var mobileData = (automatic: false, asked: true)

  @ObservationIgnored public var isAppInFront = true {
    didSet { if isAppInFront != oldValue { offerBeforeSleep() } }
  }

  /// Nothing plays and the app is not in front: it will sleep soon, and iOS loads on what has not begun.
  private func offerBeforeSleep() {
    guard !isAppInFront, controller.status == .paused || controller.status == .empty else { return }
    // The app may be asleep before the calm is over, and then nobody would let iOS go on.
    rest?.cancel()
    rest = nil
    isResting = false
    // Each is asked for at its server first, and there is half a minute for that. iOS wakes the app when these are here.
    let many = queue.bulk.lazy.filter { self.stored[$0] == nil && !self.onlyHere.contains($0) }.prefix(Self.mostOffered)
    offer(queue.wishes + many + (mayLoadAutomatic ? queue.automatic : []))
  }

  /// Returns when everything offered to iOS is with it, or back in the queue.
  public func offersSettled() async {
    while !checking.isEmpty { await withCheckedContinuation { handOvers.append($0) } }
  }

  private func allowsMobileData(_ id: EpisodeID) -> Bool {
    queue.wishes.contains(id) ? mobileData.asked : mobileData.automatic
  }

  private func offer(_ ids: [EpisodeID]) {
    guard let background, let check, mayUseBackground, isClaimed, isOnline, !isNetworkOff else { return }
    for id in ids where stored[id] == nil && !onlyHere.contains(id) {
      guard queue.lend(id) else { continue }
      checking.insert(id)
      deleted.remove(id)
      let (source, isAutomatic) = (source(id), !queue.wishes.contains(id) && !queue.bulk.contains(id))
      let isOfMany = queue.bulk.contains(id)
      Task {
        while checks >= Self.mostChecks { await withCheckedContinuation { handOvers.append($0) } }
        guard checking.contains(id) else { return }
        checks += 1
        var answer = HostCheck.Answer.unknown
        var hasRoom = await keeper?.makeRoom(for: id, total: nil, isAutomatic: isAutomatic, leavesFree: isOfMany) ?? true
        if hasRoom, let url = try? await source.url(refresh: false) { answer = await check.ask(url) }
        var file: BackgroundLoader.Order.File?
        if case .file(let found) = answer { file = found }
        if let file { scout?.learn(file.url, of: id) }
        if let total = file?.info.total { hasRoom = await keeper?.makeRoom(for: id, total: total, isAutomatic: isAutomatic, leavesFree: isOfMany) ?? true }
        checks -= 1
        // Taken back meanwhile.
        guard checking.remove(id) != nil else { return perform([]) }
        // What came from before the start of the app may have arrived meanwhile.
        guard hasRoom, let file, stored[id] == nil else {
          if answer == .no { onlyHere.insert(id) }
          return perform(queue.returned(id, isComplete: stored[id]?.isComplete == true))
        }
        loans += 1
        inBackground[id] = (0, file.info.total, loans)
        takenBack.remove(id)
        background.start(BackgroundLoader.Order(id: id, file: file, allowsMobileData: allowsMobileData(id)))
        if isResting { await background.setResting(true) }
        perform([])
      }
    }
  }

  /// Somebody else needs the episode, or nobody does.
  private func takeBack(_ id: EpisodeID) {
    guard queue.lent.contains(id) else { return }
    if checking.remove(id) != nil { return perform(queue.returned(id, isComplete: false)) }
    takenBack.insert(id)
    Task { [clock, loan = inBackground[id]?.loan] in
      await background?.cancel(id)
      // `ended` comes at once; but nothing here may keep an episode from being played.
      try? await clock.sleep(for: .seconds(2))
      if queue.lent.contains(id), let loan, inBackground[id]?.loan == loan { giveBack(id) }
    }
  }

  private func giveBack(_ id: EpisodeID) {
    inBackground[id] = nil
    perform(queue.returned(id, isComplete: stored[id]?.isComplete == true))
  }

  private func listen(to background: any BackgroundLoading) async {
    while !isRead { await withCheckedContinuation { handOvers.append($0) } }
    for id in await background.running() where inBackground[id] == nil {
      // Opened or loaded by the app already.
      if stored[id] == nil, queue.lend(id) {
        loans += 1
        inBackground[id] = (0, 0, loans)
      } else {
        await background.cancel(id)
      }
    }
    if isNetworkOff { takeBackAll() }
    isClaimed = true
    if let ids = beforeClaim { loadByItself(ids) }
    beforeClaim = nil
    offerBeforeSleep()
    await background.setResting(isResting)
    for await news in background.news {
      switch news {
      case .progress(let id, let bytes, let total):
        guard let loan = inBackground[id]?.loan else { continue }
        inBackground[id] = (bytes, total, loan)
        if total > 0 { keeper?.learn(total, of: id) }
      case .ended(let id, let hasArrived):
        let isOurDoing = takenBack.remove(id) != nil
        if hasArrived {
          if deleted.contains(id) { await files.dropArrived(id) } else { await files.adopt(id) }
        }
        stored[id] = await files.stored(id)
        let isComplete = stored[id]?.isComplete == true
        if !isComplete, !isOurDoing { onlyHere.insert(id) }
        // One from before the start of the app may be longer than anybody knew.
        if isComplete { _ = await keeper?.makeRoom(for: id, total: stored[id]?.total) }
        if queue.lent.contains(id), !checking.contains(id) { giveBack(id) }
        if hasArrived, isComplete { onCompleted?(id) }
      case .toldAll:
        // The next of many, before the app sleeps again.
        if !isAppInFront, !queue.bulk.isEmpty {
          offerBeforeSleep()
          let end = ContinuousClock.now + .seconds(15)
          while !checking.isEmpty, ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(100)) }
        }
        onToldAll?()
      }
    }
  }

  // MARK: - The work

  /// The limit has no room for the episode.
  private struct NoRoom: Error {}

  private func perform(_ commands: [DownloadQueue.Command]) {
    for command in commands {
      switch command {
      case .start(let id): start(id)
      case .stop(let id): stop(id)
      case .letGo(let id): controller.stopLoading(id)
      case .remove(let id): remove(id)
      }
    }
    watchProgress()
    let waiting = handOvers
    handOvers = []
    for handOver in waiting { handOver.resume() }
  }

  private func start(_ id: EpisodeID) {
    let isOfMany = queue.bulk.contains(id) && id != queue.next
    let isAutomatic = !queue.wishes.contains(id) && !isOfMany && id != queue.next
    let work = Task { [files, makeFetcher, keeper, source = source(id)] in
      guard await keeper?.makeRoom(for: id, total: nil, isAutomatic: isAutomatic, leavesFree: isOfMany) ?? true else { throw NoRoom() }
      let fetcher = makeFetcher(try await files.file(for: id), source)
      await fetcher.start()
      return fetcher
    }
    self.work = work
    states = Task {
      do {
        // Without the last news of a fetcher that was stopped: the episode may have a new one by then.
        for await state in try await work.value.states() where !Task.isCancelled {
          if state == .noSpace, await hasNoRoom(id) { continue }
          perform(queue.fetcherIs(state, for: id))
          if state == .complete { onCompleted?(id) }
        }
      } catch is NoRoom {
        leaveOut(id)
      } catch {
        log.error("cannot open the episode file: \(String(describing: error), privacy: .public)")
        perform(queue.fetcherIs(error as? EpisodeFileError == .noSpace ? .noSpace : .gone, for: id))
      }
    }
  }

  /// The disk is full, or only the limit is reached: the real length was more than the feed had said.
  private func hasNoRoom(_ id: EpisodeID) async -> Bool {
    guard let keeper, !(await keeper.makeRoom(for: id, total: nil)) else { return false }
    leaveOut(id)
    return true
  }

  private func leaveOut(_ id: EpisodeID) {
    let isAsked = queue.wishes.contains(id)
    // The others would be refused one after another.
    if queue.bulk.contains(id) {
      let many = queue.bulk
      onNoRoomForMany?(many)
      return stopMany(many)
    }
    perform(queue.noRoom(for: id))
    if isAsked { onNoRoom?(id) }
  }

  private func stop(_ id: EpisodeID) {
    let (work, states) = (work, states)
    Task {
      try? await work?.value.stop()
      states?.cancel()
      self.work = nil
      perform(queue.stopped(id))
    }
  }

  private func remove(_ id: EpisodeID) {
    Task {
      do { try await files.remove(id) } catch {
        log.error("cannot delete the audio: \(String(describing: error), privacy: .public)")
      }
      stored[id] = await files.stored(id)
      perform(queue.removed(id))
    }
  }

  /// So many seconds nothing may come for the one that loads while others wait. A fetcher itself never gives up.
  static let longestSilence = 60
  /// Of these those whose audio lies on the same server as that of the first.
  @ObservationIgnored public var sameServer: (@MainActor (EpisodeID, [EpisodeID]) async -> Set<EpisodeID>)?
  @ObservationIgnored private var silence: (id: EpisodeID, bytes: Int64, seconds: Int)?

  /// The server at home may be off for days, and only one episode loads at a time.
  private func watchSilence() async {
    guard let id = queue.loading, isOnline, !isResting else { return silence = nil }
    let bytes = stored[id]?.bytes ?? 0
    guard let last = silence, last.id == id, last.bytes == bytes else {
      if let last = silence, last.id == id, bytes > last.bytes { perform(queue.isHeard()) }
      return silence = (id, bytes, 0)
    }
    silence?.seconds += 1
    guard last.seconds + 1 >= Self.longestSilence else { return }
    silence = nil
    log.info("nothing comes for a download: the others go first")
    let waiting = queue.wishes + queue.bulk + queue.automatic
    let others = await sameServer?(id, waiting) ?? []
    guard queue.loading == id else { return }
    perform(queue.passOver(others.union([id])))
  }

  private func watchProgress() {
    changing.formUnion(beingLoaded)
    guard progress == nil, !changing.isEmpty else { return }
    progress = Task {
      while !changing.isEmpty {
        let ids = changing
        // What ends from now on is read once more.
        changing = beingLoaded
        for id in ids {
          let new = await files.stored(id)
          if stored[id] != new { stored[id] = new }
          // The last bytes from before.
          if givenUp?.id == id, controller.fetchState == givenUp?.state { givenUp?.bytes = new?.bytes ?? 0 }
        }
        if !changing.isEmpty {
          await watchSilence()
          try? await clock.sleep(for: .seconds(1))
        }
      }
      progress = nil
    }
  }

  private var beingLoaded: Set<EpisodeID> { controller.downloading.union([queue.loading].compactMap(\.self)) }
}
