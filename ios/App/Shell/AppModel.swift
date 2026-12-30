import AVFAudio
import AudioCore
import DesignSystem
import Foundation
import Library
import Observation
import SwiftUI
import Transcription

/// The single instance of everything, and what the listener can do. Screens get it and the `Router` from the environment:
/// `@Environment(AppModel.self) private var app`.
///
/// Lists come from `library` as streams: `.task { for await items in app.library.timeline(limit: 100) { self.items = items } }`.
/// What plays is in `playback`. Words, colors and layouts are not here.
@MainActor @Observable final class AppModel {
  let library: Library
  let playback: PlaybackCoordinator
  let downloads: Downloads
  let feeds: FeedUpdates
  let autos: AutoDownloads
  /// Audiobookshelf: its lists and places.
  let sync: ServerSync
  let storage: StorageKeeper
  /// Audiobookshelf
  let server: ServerAccount
  let covers: CoverStore
  let coverViewer: CoverViewer
  let transcription: TranscriptionCenter
  @ObservationIgnored let transcriptionTime: TranscriptionBackground
  let router = Router()
  /// Where the listener was before the last jump from a transcript or a note.
  var former: FormerPlace?
  /// «Запомнить 1,5× для «Радио-Т»?», after the sheet «Скорость».
  var speedOffer: OfferedSpeed?
  var transfer = TransferState()
  /// The first launch, in place of the tabs until it is over.
  private(set) var welcome: Welcome?
  /// For the menus of the lists, which cannot wait for an answer.
  private(set) var queued: Set<EpisodeID> = []
  private(set) var queuedBooks: Set<ShowID> = []
  /// Those of the server that were opened once, and of which one a file is.
  private(set) var books: [ShowID: BookFiles] = [:]
  private(set) var bookOfFile: [EpisodeID: ShowID] = [:]
  /// Their load was stopped by hand: «Продолжить загрузку».
  var pausedBooks: Set<ShowID> = []
  private(set) var network = AppNetwork.State()
  /// Where the sound goes, for the icon of the audio device.
  private(set) var output = AudioOutput.phone

  @ObservationIgnored let files: EpisodeFiles
  @ObservationIgnored let player: PlayerController
  @ObservationIgnored let directory: any PodcastDirectory
  @ObservationIgnored private let appNetwork: AppNetwork
  @ObservationIgnored let policy: HostPolicyStore
  @ObservationIgnored private let engine: AVPlayerEngine
  @ObservationIgnored private let session: AudioSessionBridge
  @ObservationIgnored private let lockScreen: NowPlayingBridge
  @ObservationIgnored private var starting: Task<Void, Never>?
  @ObservationIgnored private var hasResumed = false
  @ObservationIgnored var hasResumedMany = false
  @ObservationIgnored private let log = Log("app")

  /// `baseVolume`: 0 keeps the demo silent. `serverKey`: where that of Audiobookshelf is kept. `background`: the name of the session that loads while the app sleeps; `nil`: none.
  /// `mayWelcome`: a new listener is welcomed; not in the demo.
  init(
    folder: URL, transport: any Transport = URLSessionTransport(), status: any NetworkStatus = SystemNetworkStatus(),
    baseVolume: Float = 1, background: String? = nil, mayWelcome: Bool = true,
    serverKey: (read: @MainActor () -> String?, write: @MainActor (String?) -> Void) = (ServerKey.read, ServerKey.write)
  ) throws {
    let library = try Library(directory: folder.appending(path: "Library"))
    let policy = HostPolicyStore(file: folder.appending(path: "hosts.json"))
    let network = AppNetwork(transport: transport, status: status, policy: policy, clock: ContinuousClock())
    let settings = (try? library.currentSettings()) ?? AppSettings()
    network.setOff(settings.isOffline)
    network.setMobileData(allowed: settings.usesMobileData)
    network.setProxy(settings.proxy, password: settings.proxy == nil ? nil : ProxyPassword.read())
    let server = ServerAccount(network: network, settings: settings.server, readKey: serverKey.read, writeKey: serverKey.write)

    let engine = AVPlayerEngine()
    engine.volume = baseVolume
    let files = EpisodeFiles(directory: folder.appending(path: "Episodes"))
    let storage = StorageKeeper(files: files, limit: settings.audioLimit.bytes) { ids in
      // What nobody can say anything about must not be deleted.
      (try? await library.audioFacts(ids)) ?? Dictionary(uniqueKeysWithValues: ids.map { ($0, AudioFacts(isSaved: true)) })
    }
    let scout = AddressScout(transport: network.episodes, policy: policy)
    let makeFetcher: @Sendable (EpisodeFile, any AudioSource) -> Fetcher = {
      Fetcher(
        file: $0, source: $1, transport: RoomTransport(network.episodes, id: $1.id, keeper: storage), policy: policy,
        network: network.episodesStatus, clock: ContinuousClock(), finalURL: scout.address(of: $1.id))
    }
    let player = PlayerController(
      engine: engine, library: files, makeFetcher: makeFetcher, listening: library.listening, clock: ContinuousClock(),
      policy: policy)
    let session = AudioSessionBridge(controller: player)
    let feeds = FeedUpdates(library: library, refresher: FeedRefresher(library: library, bodies: network.bodies) { await server.client })
    let source: @MainActor (EpisodeID) -> any AudioSource = {
      LibraryAudioSource(id: $0, library: library, refresher: feeds)
    }
    let downloads = Downloads(
      files: files, controller: player, makeFetcher: makeFetcher, source: source, keeper: storage,
      background: background.map { BackgroundLoader(identifier: $0, files: files) }, transport: network.episodes, policy: policy)
    let playback = PlaybackCoordinator(
      library: library, files: files, player: player, downloads: downloads, bodies: network.bodies, source: source,
      send: { session.send($0) }, setVolume: { engine.volume = $0 * baseVolume }, setSound: { engine.sound = $0 },
      setSkipSteps: { session.skipSteps = $0 })
    session.opening = playback
    session.openSaved = { [weak playback] in playback?.openSaved() }

    self.library = library
    self.playback = playback
    self.downloads = downloads
    downloads.scout = scout
    downloads.sameServer = { (try? await library.onSameServer(as: $0, among: $1)) ?? [] }
    self.feeds = feeds
    self.storage = storage
    self.server = server
    autos = AutoDownloads(library: library, files: files, downloads: downloads)
    sync = ServerSync(library: library, playback: playback, server: { server.asked })
    self.policy = policy
    self.files = files
    self.player = player
    self.engine = engine
    self.session = session
    appNetwork = network
    directory = Directories(bodies: network.bodies)
    transcription = Self.makeTranscription(
      folder: folder.appending(path: "Speech"), library: library, files: files, downloads: downloads, network: network, policy: policy,
      hasNetwork: { [weak playback] in playback?.hasNetwork ?? true })
    transcriptionTime = TranscriptionBackground(center: transcription) { ![.empty, .paused].contains(player.status) }
    let covers = CoverStore(folder: folder.appending(path: "Covers"), bodies: network.bodies)
    self.covers = covers
    coverViewer = CoverViewer { covers.uiImage($0, .full).map(Image.init(uiImage:)) }
    lockScreen = NowPlayingBridge(controller: player, session: session)

    if mayWelcome, !settings.isWelcomed, (try? library.isNew()) == true { welcome = Welcome() }
    server.onSettings = { [weak playback] new in playback?.change { $0.server = new } }
    playback.onNotice = { [weak self] in self?.show($0) }
    downloads.onNoRoom = { [router] id in
      router.toast = String(localized: "Не хватает места. Увеличьте лимит в хранилище.")
      // Else the same toast at every start.
      Task { try? await library.forgetAsked(id) }
    }
    downloads.mobileData = (settings.loadsNew && settings.loadsNewOverMobileData, settings.usesMobileData)
    downloads.isNetworkOff = settings.isOffline
    autos.isOn = settings.loadsNew
    downloads.mayUseBackground = settings.proxy?.isOn != true
    downloads.mayLoadAutomatic = false  // until the network is known
    downloads.mayLoadMany = false
    downloads.onNoRoomForMany = { [weak self] ids in
      self?.forgetMany(ids)
      self?.router.toast = String(localized: "Не хватает места. Не загружено: \(ids.count).")
    }
    watchNetwork()
    watchOutput()
    watchNowPlaying()
    watchSpace()
    watchTranscription()
    JournalKeeper.shared.watch(self)
    Task { [weak self, library] in
      for await rows in library.queue() {
        self?.queued = Set(rows.map(\.id))
        self?.queuedBooks = Set(rows.filter { $0.book != nil }.map(\.showID))
      }
    }
    Task { [weak self, library] in
      for await new in library.bookFiles() { self?.take(new) }
    }
  }

  /// The end of the first launch. It does not come again.
  func endWelcome() {
    playback.change { $0.isWelcomed = true }
    welcome = nil
    // They were added while nobody could see it.
    if transfer.work == nil { sayFailed(transfer.failed) }
  }

  func take(_ new: [ShowID: BookFiles]) {
    guard new != books else { return }
    books = new
    bookOfFile = Dictionary(new.flatMap { id, book in book.files.map { ($0.id, id) } }) { first, _ in first }
  }

  /// Once, at every start, also in the background: reads what is there. Nothing is opened, played or loaded.
  func start() async {
    if let starting { return await starting.value }
    let task = Task { await readAll() }
    starting = task
    await task.value
  }

  private func readAll() async {
    async let stored: Void = downloads.readStored(cleared: (try? library.clearedIDs()) ?? [])
    await playback.restore()
    await transcription.readStored()
    await stored
    log.info("started, state \(UIApplication.shared.applicationState.rawValue)")
  }

  /// «Сохранить» was pressed and the app ended before all of the audio was there. One whose audio the listener has deleted, or whose load
  /// they stopped, is left alone. Once, and never in a start by iOS in the background.
  private func resumeSaved() async {
    guard !hasResumed else { return }
    hasResumed = true
    await start()
    guard let saved = try? await library.currentSavedIDs(), let cleared = try? await library.clearedIDs() else { return }
    await readBooks()
    // The files of a book are loaded as many are: `resumeMany` goes on with them.
    for id in saved.subtracting(cleared) where downloads.stored[id]?.isComplete != true && book(of: id) == nil { downloads.load(id) }
  }

  func scenePhaseChanged(to phase: ScenePhase) {
    log.info("scene \(String(describing: phase), privacy: .public)")
    switch phase {
    case .active:
      covers.allowLoading()
      downloads.isAppInFront = true
      playback.appBecameActive()
      transcriptionTime.isOnScreen = true
      Task {
        await resumeSaved()
        // Before anything is played: the listener may have gone on elsewhere.
        Task { await sync.refreshIfStale() }
        await updateNew()
      }
    case .background:
      transcriptionTime.isOnScreen = false
      transcriptionTime.ask()
      let task = UIApplication.shared.beginBackgroundTask()
      Task {
        await playback.appEnteredBackground()
        Task { await sync.leave() }
        downloads.isAppInFront = false
        await downloads.offersSettled()
        UIApplication.shared.endBackgroundTask(task)
      }
    default: break
    }
  }

  // MARK: - New episodes

  /// What is new by now, and once more after the feeds were asked, if they are due.
  func updateNew() async {
    await start()
    await resumeMany()
    await autos.update()
    if await feeds.refreshIfStale() { await autos.update() }
  }

  /// iOS gives the app half a minute now and then. Returns when everything new is loaded or with iOS.
  func refreshInBackground() async {
    log.info("refresh in the background")
    var isDone = false
    Task {
      await updateNew()
      isDone = true
    }
    // A slow feed must not take the time of the others: what they brought goes to iOS before the half minute is over.
    let end = ContinuousClock.now + .seconds(18)
    while !isDone, !Task.isCancelled, ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(200)) }
    if !isDone { await autos.update() }
    if !Task.isCancelled { await downloads.offersSettled() }
  }

  // MARK: - Settings

  var settings: AppSettings { playback.settings }
  var theme: Theme {
    settings.theme.flatMap(Theme.init).flatMap { Theme.available.contains($0) ? $0 : nil } ?? .standard
  }

  func setTheme(_ theme: Theme) { playback.change { $0.theme = theme.rawValue } }

  /// `nil`: «Авто»
  var appearance: Appearance? { settings.appearance.flatMap(Appearance.init) }
  func setAppearance(_ appearance: Appearance?) { playback.change { $0.appearance = appearance?.rawValue } }

  /// `nil`: «Стандартный»
  var accent: Accent? { settings.accent.flatMap(Accent.init) }
  func setAccent(_ accent: Accent?) { playback.change { $0.accent = accent?.rawValue } }
  /// How far the de-esser turned the hissing down since the last call, in decibels; for the meter of the settings.
  func takeSoftening() -> Double { engine.takeSoftening() }

  /// «Офлайн-режим»
  func setOffline(_ isOffline: Bool) {
    downloads.isNetworkOff = isOffline
    appNetwork.setOff(isOffline)
    playback.change { $0.isOffline = isOffline }
    if !isOffline { Task { await updateNew() } }
  }

  /// «Мобильная сеть»
  func setMobileData(_ isAllowed: Bool) {
    appNetwork.setMobileData(allowed: isAllowed)
    downloads.mobileData.asked = isAllowed
    playback.change { $0.usesMobileData = isAllowed }
  }

  /// «Автозагрузка»: where new episodes load by themselves.
  enum NewEpisodes { case never, wifi, anywhere }

  var newEpisodes: NewEpisodes { !settings.loadsNew ? .never : settings.loadsNewOverMobileData ? .anywhere : .wifi }

  func setNewEpisodes(_ new: NewEpisodes) {
    playback.change { ($0.loadsNew, $0.loadsNewOverMobileData) = (new != .never, new == .anywhere) }
    downloads.mobileData.automatic = new == .anywhere
    autos.isOn = new != .never
    allowAutomatic()
    Task { await autos.update() }
  }

  private func allowAutomatic() {
    // Not of the settings: those are written a moment later.
    downloads.mayLoadMany = downloads.mobileData.automatic || !network.isMobileOnly
    downloads.mayLoadAutomatic = autos.isOn && (downloads.mobileData.automatic || !network.isMobileOnly)
    transcription.mayLoadAutomatically = hasEpisodeNetwork && downloads.mayLoadAutomatic
  }

  /// Whose directory of Apple Podcasts is asked.
  var country: DirectoryCountry { DirectoryCountry(settings.country ?? DirectoryCountry.standard()) }

  func setCountry(_ new: DirectoryCountry) {
    let old = country
    guard new != old else { return }
    playback.change {
      $0.country = new.id
      $0.recentCountries = Array(([old.id] + $0.recentCountries.filter { $0 != old.id && $0 != new.id }).prefix(3))
    }
  }

  /// The password goes to the Keychain; `nil` keeps the one that is there, an empty one takes it away.
  func setProxy(_ proxy: ProxySettings, password: String?) {
    if let password { ProxyPassword.write(password) }
    appNetwork.setProxy(proxy, password: ProxyPassword.read())
    downloads.mayUseBackground = !proxy.isOn
    playback.change { $0.proxy = proxy }
  }

  var hasProxyPassword: Bool { ProxyPassword.read() != nil }

  func rule(for scope: RuleScope, show: Show? = nil) -> EndRule? {
    switch scope {
    case .everywhere: settings.endRule
    case .show: show?.endRule
    case .once: playback.onceRule
    }
  }

  /// `nil`: «Общее правило», «Как обычно».
  func setRule(_ rule: EndRule?, for scope: RuleScope) {
    switch scope {
    case .everywhere: if let rule { playback.change { $0.endRule = rule } }
    case .show(let id): Task { try? await library.setEndRule(rule, for: id) }
    case .once: playback.setOnceRule(rule)
    }
  }

  // MARK: - What comes from outside

  private func watchNetwork() {
    Task {
      for await state in appNetwork.states() {
        let isOther = state.path != network.path
        network = state
        if isOther { downloads.networkChanged(isOnline: state.isOnline) }
        playback.hasNetwork = hasEpisodeNetwork
        allowAutomatic()
      }
    }
  }

  /// Episodes may be loaded now.
  var hasEpisodeNetwork: Bool { network.isOnline && !network.isHeldForWiFi }

  private func watchOutput() {
    readOutput()
    _ = NotificationCenter.default.addObserver(
      forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.readOutput() } }
  }

  private func readOutput() {
    let ports = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType)
    let headphones: Set<AVAudioSession.Port> = [.headphones, .bluetoothA2DP, .bluetoothLE, .bluetoothHFP]
    let new: AudioOutput =
      if ports.contains(where: headphones.contains) {
        .headphones
      } else if ports.contains(where: { $0 != .builtInSpeaker && $0 != .builtInReceiver }) {
        .external
      } else {
        .phone
      }
    if new != output { output = new }
  }

  private func watchNowPlaying() {
    let now = withObservationTracking {
      // Playing in the background wants its cover too.
      if player.current != nil { covers.allowLoading() }
      return (playback.nowPlaying, playback.nowPlaying.flatMap { covers.uiImage($0.artworkURL, .full) })
    } onChange: { [weak self] in
      Task { @MainActor in self?.watchNowPlaying() }
    }
    downloads.shown = playback.item?.id
    guard let content = now.0 else { return }
    lockScreen.update(title: content.title, show: content.show, artwork: now.1)
    lockScreen.chapter = content.chapter
    lockScreen.savedPlace = content.savedPlace.map { ($0, content.duration) }
  }

  private func watchSpace() {
    let now = withObservationTracking {
      SpaceWarning.Moment(
        current: player.current, fetchState: player.fetchState, isQueueFull: downloads.queue.isFull,
        storedCount: downloads.stored.count)
    } onChange: { [weak self] in
      Task { @MainActor in self?.watchSpace() }
    }
    if spaceWarning.isDue(now) { router.sheet = .noSpace }
  }
  @ObservationIgnored private var spaceWarning = SpaceWarning()

  private func show(_ notice: PlaybackCoordinator.Notice) {
    router.toast =
      switch notice {
      case .sleepTimerStopped: String(localized: "Таймер сна сработал")
      case .sleepTimerEndedWithEpisode: String(localized: "Таймер сна остановил воспроизведение")
      case .episodeEnded: String(localized: "Выпуск закончился")
      }
  }
}
