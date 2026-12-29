import AudioCore
import DesignSystem
import Library
import Observation
import SwiftUI

enum AppTab: Hashable, CaseIterable { case new, podcasts, library }

/// A page that is pushed, over a tab or over the player.
enum Route: Hashable {
  case show(ShowID)
  /// Found by the search; perhaps not in the library yet.
  case found(DirectoryShow)
  case archive(ShowID)
  case episode(EpisodeID)
  case queue
  /// «Добавить в очередь»
  case pick
  case saved
  case recent
  case downloaded
  case search(SearchState)
  case settings
  case proxy
  /// «Эквалайзер»
  case equalizer
  /// «Перемотка»
  case skipSteps
  /// «Скорость подкастов»
  case showSpeeds
  /// `at`: scrolls to this second and stays there; `nil`: follows the sound, or opens at the saved place.
  case transcript(EpisodeID, at: TimeInterval?)
  /// «Заметки»
  case notes
  /// «Заметка» of an episode; `clip` is scrolled to.
  case note(EpisodeID, clip: Clip.ID?)
  /// «Расшифровка» in the settings: the speech model.
  case speechModel
  /// «Журнал»
  case journal
  /// «Ход расшифровки»
  case transcribing
  /// «Подкасты» whose episodes are transcribed by themselves.
  case transcribedShows
  /// «Расшифровки» in the storage: delete them one by one.
  case transcripts
  /// «Хранилище»
  case storage
  case storedEpisodes(ShowID)
  /// «Загрузить выпуски»
  case many(ShowID)
  /// «Импорт и экспорт»
  case transfer
  /// «Audiobookshelf»: the address, the name and the password.
  case serverLogin
  /// «Сервер»
  case server
  /// «Все библиотеки»
  case serverLibraries
  case serverLibrary(ServerLibrary)
  /// «Продолжить»: begun here or elsewhere.
  case serverBegun
  /// A book or a podcast from a list of the server; perhaps not in the library yet.
  case serverItem(ServerItem)
  /// A book that was opened before.
  case book(ShowID)
}

/// What an end rule is chosen for.
enum RuleScope: Hashable {
  case everywhere
  case show(ShowID)
  /// «Только для текущего выпуска»
  case once
}

enum SheetRoute: Hashable, Identifiable {
  case showActions(ShowID)
  case episodeActions(EpisodeID)
  case endRule(RuleScope)
  /// «Загрузка» of the open episode.
  /// «Загрузка» of an episode, also of one that is not in the player.
  case loaded(EpisodeID)
  /// The whole history of an episode.
  case history(EpisodeID)
  case addByLink
  /// «Нашёлся подкаст»
  case linkFound(ShowID)
  case noSpace
  /// «Автозагрузка» of a podcast.
  case autoDownload(ShowID)
  /// «Управление выпуском» in «Хранилище».
  case storedActions(EpisodeID)
  case chapters
  case speed
  /// Of one podcast in «Скорость подкастов».
  case showSpeed(ShowID)
  case sleepTimer
  /// «Через сколько минут?»
  case sleepMinutes
  /// «Свой размер» of «Лимит кэша»
  case audioLimit
  /// «Расшифровать выпуск?»
  case transcribe(EpisodeID)
  /// «Язык подкаста»; `then`: the episode to transcribe after it.
  case speechLanguage(ShowID, then: EpisodeID?)
  /// «Чей это голос?»
  case voiceName(EpisodeID, voice: Int)
  /// A saved fragment; `inNote`: opened from the page of the note itself.
  case clipActions(EpisodeID, Clip.ID, inNote: Bool)
  /// «Добавить текст», «Изменить текст»
  case clipComment(EpisodeID, Clip.ID)
  /// «Жанр» and «Страна» of the search.
  case genres(SearchState)
  case countries
  /// «Сортировка» of a library on the server, by its id.
  case serverOrder(String)
  /// «…» on the page of a book.
  case bookActions(ShowID)

  var id: Self { self }
}

/// Where the listener is. The player is a layer over the tabs with a path of its own: a show opened from the player goes back to it.
@MainActor @Observable final class Router {
  private(set) var tab = AppTab.new
  private var paths: [AppTab: [Route]] = [:]
  private(set) var isPlayerOpen = false
  var playerPath: [Route] = []
  /// Another value changes the open sheet in place, `nil` closes it.
  var sheet: SheetRoute?
  var confirmation: Confirmation?
  var toast: String? {
    didSet { toastAction = nil }
  }
  /// Belongs to the toast that is there.
  private(set) var toastAction: ToastAction?

  func showToast(_ text: String, action: ToastAction) {
    toast = text
    toastAction = action
  }

  /// The page in front brings its own player.
  var hidesDock: Bool {
    if case .transcript = front { true } else { false }
  }

  /// The page in front; `nil`: the first one.
  private var front: Route? { isPlayerOpen ? playerPath.last : paths[tab]?.last }

  /// The search whose page is in front.
  var search: SearchState? { if case .search(let search) = front { search } else { nil } }

  /// Over the page in front, which comes back when the search is closed. `scope`: `nil` for where the listener is.
  func openSearch(_ scope: SearchScope? = nil, words: String = "") {
    if let search {
      if let scope { search.scope = scope }
      return
    }
    var show: SearchState.Place?
    switch front {
    case .show(let id), .archive(let id): show = showTitles[id].map { SearchState.Place(id: id, title: $0) }
    case .found(let found):
      show = foundShows[found.feedURL].flatMap { id in showTitles[id].map { SearchState.Place(id: id, title: $0) } }
    default: break
    }
    let own: SearchScope =
      switch front {
      case .show, .archive, .found: show == nil ? .directories : .episodes
      case .queue, .pick, .saved, .recent, .downloaded: .library
      default:
        switch tab {
        case .new: .episodes
        case .podcasts: .directories
        case .library: .library
        }
      }
    let scope = scope ?? own
    // At once, as the bar changes in place; the way back too.
    atOnce { push(.search(SearchState(scope: scope, words: words, show: show))) }
  }

  func closeSearch() {
    search?.isTyping = false
    atOnce { pop() }
  }

  /// Told by the pages of shows: the search opened from one names it.
  @ObservationIgnored var showTitles: [ShowID: String] = [:]
  /// Which show of the library a found one has become.
  @ObservationIgnored var foundShows: [URL: ShowID] = [:]

  private func atOnce(_ change: () -> Void) {
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction, change)
  }

  /// Onto what is in front. Closes the sheet the press came from.
  func push(_ route: Route) {
    sheet = nil
    search?.isTyping = false
    if isPlayerOpen {
      if playerPath.last != route { playerPath.append(route) }
    } else if path(of: tab).wrappedValue.last != route {
      paths[tab, default: []].append(route)
    }
  }

  /// Takes the page in front away.
  func pop() {
    sheet = nil
    if isPlayerOpen {
      if playerPath.popLast() == nil { isPlayerOpen = false }
    } else {
      _ = paths[tab]?.popLast()
    }
  }

  /// Back to the first page of what is in front.
  func popAll() {
    sheet = nil
    if isPlayerOpen { playerPath = [] } else { paths[tab] = [] }
  }

  /// Every press on a tab, also on the chosen one, which goes to its first page.
  func select(_ new: AppTab) {
    sheet = nil
    if new == tab, !isPlayerOpen { paths[tab] = [] }
    tab = new
    isPlayerOpen = false
  }

  /// The player itself, without a page over it.
  func openPlayer() {
    sheet = nil
    search?.isTyping = false
    playerPath = []
    isPlayerOpen = true
  }

  func closePlayer() { isPlayerOpen = false }

  func path(of tab: AppTab) -> Binding<[Route]> {
    Binding { self.paths[tab] ?? [] } set: { self.paths[tab] = $0 }
  }
}
