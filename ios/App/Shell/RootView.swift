import DesignSystem
import SwiftUI

/// The window: tabs, mini player, player, sheets, toast.
struct RootView: View {
  @Environment(AppModel.self) private var app
  @Environment(\.scenePhase) private var scenePhase

  var body: some View {
    @Bindable var router = app.router
    ZStack {
      if let welcome = app.welcome { WelcomeScreen(welcome: welcome).transition(.opacity) } else { shell(router).transition(.opacity) }
    }
    .animation(.easeInOut(duration: 0.35), value: app.welcome == nil)
    .designSheet($router.sheet) { SheetPage(sheet: $0) }
    .confirmation($router.confirmation)
    .environment(\.theme, app.theme)
    .environment(\.accent, app.accent)
    .environment(\.skipSeconds, SkipSeconds(back: app.settings.skipSteps.back, forward: app.settings.skipSteps.forward))
    .appearance(app.appearance)
    .environment(\.coverViewer, app.coverViewer)
    .onOpenURL { if $0.isFileURL { app.openFile($0) } }
    .onChange(of: scenePhase, initial: true) {
      #if DEBUG
        if Demo.isInBackground { return }
      #endif
      app.scenePhaseChanged(to: scenePhase)
      if scenePhase == .background { BackgroundRefresh.ask() }
    }
  }

  private func shell(_ router: Router) -> some View {
    @Bindable var router = router
    return Shell(
      tabs: [
        TabItem(.new, "Новое", .waves), TabItem(.podcasts, "Подкасты", .podcasts), TabItem(.library, "Библиотека", .shelf),
      ],
      selection: router.tab, select: router.select,
      search: ShellSearch(field: router.search.map(field), open: { router.openSearch() }, close: router.closeSearch),
      player: PlayerLayer(
        isOpen: router.isPlayerOpen, showsPage: !router.playerPath.isEmpty, open: router.openPlayer,
        close: router.closePlayer),
      hidesDock: router.hidesDock, toast: $router.toast, toastAction: router.toastAction
    ) { tab in
      PageStack(path: router.path(of: tab)) {
        switch tab {
        case .new: NewPage()
        case .podcasts: PodcastsPage()
        case .library: LibraryPage()
        }
      } destination: {
        RoutePage(route: $0)
      }
    } mini: {
      if app.playback.item != nil { MiniPlayerView() }
    } fullPlayer: {
      PageStack(path: $router.playerPath) {
        PlayerScreen()
      } destination: {
        RoutePage(route: $0)
      }
      .onAppear { app.playback.showPlayer() }
    }
  }

  private func field(of search: SearchState) -> ShellSearch.Field {
    ShellSearch.Field(
      prompt: search.prompt, text: Binding(get: { search.words }, set: { search.words = $0 }),
      isTyping: Binding(get: { search.isTyping }, set: { search.isTyping = $0 }))
  }
}

private struct RoutePage: View {
  var route: Route

  var body: some View {
    switch route {
    case .show(let id): ShowPage(id: id)
    case .found(let show): FoundShowPage(show: show)
    case .archive(let id): ArchivePage(id: id)
    case .episode(let id): EpisodePage(id: id)
    case .queue: QueuePage()
    case .pick: PickPage()
    case .saved: SavedPage()
    case .recent: RecentPage()
    case .downloaded: DownloadedPage()
    case .search(let search): SearchPage(search: search)
    case .settings: SettingsPage()
    case .proxy: ProxyPage()
    case .equalizer: EqualizerPage()
    case .skipSteps: SkipStepsPage()
    case .showSpeeds: ShowSpeedsPage()
    case .transcript(let id, let place): TranscriptPage(id: id, place: place)
    case .notes: NotesPage()
    case .note(let id, let clip): NotePage(id: id, clip: clip)
    case .speechModel: SpeechModelPage()
    case .transcripts: TranscriptsPage()
    case .transcribing: TranscribingPage()
    case .journal: JournalPage()
    case .transcribedShows: TranscribedShowsPage()
    case .storage: StoragePage()
    case .storedEpisodes(let id): StoredEpisodesPage(id: id)
    case .many(let id): ManyPage(id: id)
    case .transfer: TransferPage()
    case .serverLogin: ServerLoginPage()
    case .server: ServerPage()
    case .serverLibraries: ServerLibrariesPage()
    case .serverLibrary(let library): ServerLibraryPage(library: library)
    case .serverBegun: ServerBegunPage()
    case .serverItem(let item):
      switch item.kind {
      case .books: BookPage(id: item.showID, item: item)
      case .podcasts: ServerPodcastPage(item: item)
      }
    case .book(let id): BookPage(id: id)
    }
  }
}

private struct SheetPage: View {
  var sheet: SheetRoute

  var body: some View {
    switch sheet {
    case .showActions(let id): ShowActionsSheet(id: id)
    case .episodeActions(let id): EpisodeActionsSheet(id: id)
    case .endRule(let scope): EndRuleSheet(scope: scope)
    case .loaded(let id): LoadedSheet(id: id)
    case .history(let id): HistorySheet(id: id)
    case .addByLink: AddByLinkSheet()
    case .linkFound(let id): LinkFoundSheet(id: id)
    case .noSpace: NoSpaceSheet()
    case .autoDownload(let id): AutoDownloadSheet(id: id)
    case .storedActions(let id): StoredActionsSheet(id: id)
    case .chapters: ChaptersSheet()
    case .speed: SpeedSheet()
    case .showSpeed(let id): ShowSpeedSheet(id: id)
    case .sleepTimer: SleepTimerSheet()
    case .sleepMinutes: SleepMinutesSheet()
    case .audioLimit: AudioLimitSheet()
    case .transcribe(let id): TranscribeSheet(id: id)
    case .speechLanguage(let id, let episode): SpeechLanguageSheet(id: id, episode: episode)
    case .voiceName(let id, let voice): VoiceNameSheet(id: id, voice: voice)
    case .clipActions(let id, let clip, let inNote): ClipActionsSheet(id: id, clip: clip, inNote: inNote)
    case .clipComment(let id, let clip): ClipCommentSheet(id: id, clip: clip)
    case .genres(let search): GenreSheet(search: search)
    case .countries: CountrySheet()
    case .serverOrder(let library): ServerOrderSheet(library: library)
    case .bookActions(let id): BookActionsSheet(id: id)
    }
  }
}
