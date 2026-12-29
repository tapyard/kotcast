import DesignSystem
import Library
import SwiftUI
import Transcription

/// A show of the library, followed or not.
struct ShowPage: View {
  var id: ShowID
  @Environment(AppModel.self) private var app
  @State private var show: Show?
  @State private var items: [EpisodeItem]?
  @State private var hasFailed = false
  @State private var speech = ShowSpeech()
  /// «Расшифровывать новые выпуски» was pressed, and the sheet asks for the language first.
  @State private var isAskedForLanguage = false
  private let found: DirectoryShow?

  /// - Parameters:
  ///   - show: as it is in the library, when that is known: the page has its header from the first moment.
  ///   - found: where the listener comes from; its cover is there already.
  init(id: ShowID, show: Show? = nil, found: DirectoryShow? = nil) {
    self.id = id
    self.found = found
    _show = State(initialValue: show)
  }

  var body: some View {
    Page(.none, spacing: 16, refresh: { await refresh() }) {
      // One piece in the lazy column, as on the page of an episode.
      VStack(alignment: .leading, spacing: 0) {
        if let show {
          ShowTop(
            name: show.title, about: show.summary, artworkURL: show.artworkURL, isSubscribed: show.isSubscribed
          ) { app.toggleSubscription(show) }
          if show.isSubscribed {
            Card {
              Row("Автозагрузка", icon: .download, value: show.autoDownload.name) { app.router.sheet = .autoDownload(id) }
              Row("Когда выпуск закончился", subtitle: rule(of: show), icon: .queue) {
                app.router.sheet = .endRule(.show(id))
              }
              Row("Язык подкаста", subtitle: language, icon: .lines) { app.router.sheet = .speechLanguage(id, then: nil) }
              SwitchRow(
                app.settings.transcribesAll ? "Расшифровывать загруженные выпуски" : "Расшифровывать новые выпуски",
                subtitle: app.settings.transcribesOnCharger ? "Только на зарядке" : "И без зарядки", isOn: transcribesNew)
            }
            .padding(.top, 16)
            PiecesNote(id: items?.first?.id)
          }
        }
        if hasFailed { FailureState("Не удалось загрузить подкаст") { Task { await refresh() } } }
        if let items {
          PageSection("Выпуски") {
            if items.isEmpty { Note("Пока нет выпусков.") }
            EpisodeRows(Array(items.prefix(Show.recentCount))) { EpisodeCell($0) }.environment(\.isOnShowPage, true)
            if items.count > Show.recentCount {
              Row("Архив подкаста", icon: .archive) { app.router.push(.archive(id)) }
            }
          }
        } else {
          LoadingState()
        }
      }
    } actions: {
      BarButton(.more, "Действия") { app.router.sheet = .showActions(id) }
    }
    .task {
      for await new in app.library.show(id) {
        app.covers.show(found?.artworkURL, insteadOf: new?.artworkURL)
        show = new
        app.router.showTitles[id] = new?.title
      }
    }
    .task { for await new in app.library.episodes(of: id) { items = new } }
    .task { for await new in app.library.speech(of: id) { speech = new } }
    .onChange(of: app.router.sheet) { _, sheet in
      guard isAskedForLanguage, sheet == nil else { return }
      isAskedForLanguage = false
      Task {
        // Nothing when the sheet was closed without a choice.
        guard try await app.library.currentSpeech(of: id).used != nil else { return }
        try await app.library.setTranscribesNew(true, for: id)
        app.offerSpeechModel()
      }
    }
  }

  private var language: LocalizedStringResource {
    speech.label
  }

  private var transcribesNew: Binding<Bool> {
    Binding {
      speech.goesByItself(all: app.settings.transcribesAll)
    } set: { isOn in
      if app.settings.transcribesAll {
        speech.isLeftOut = !isOn
        return app.setTranscribes(isOn, id)
      }
      if isOn, speech.used == nil {
        isAskedForLanguage = true
        app.router.sheet = .speechLanguage(id, then: nil)
      } else {
        speech.transcribesNew = isOn
        Task { try? await app.library.setTranscribesNew(isOn, for: id) }
        if isOn { app.offerSpeechModel() }
      }
    }
  }

  private func rule(of show: Show) -> LocalizedStringResource {
    if let rule = show.endRule { return rule.title }
    return "Общее правило · \(String(localized: app.settings.endRule.title))"
  }

  private func refresh() async {
    hasFailed = false
    hasFailed = await app.reload(id) == .failed
  }
}

/// The header of a show. Of a long text about it only the beginning, or the episodes would lie a screen lower.
struct ShowTop: View {
  var name: String
  var about: String
  var artworkURL: URL?
  var isSubscribed: Bool
  var toggle: () -> Void
  @Environment(AppModel.self) private var app
  @State private var isExpanded = false

  var body: some View {
    let isLong = about.count > 200 && !isExpanded
    VStack(alignment: .leading, spacing: 0) {
      ShowHeader(
        name: name, about: isLong ? nil : about, cover: app.covers.image(artworkURL), isSubscribed: isSubscribed,
        toggle: toggle)
      if isLong {
        // Under the cover, where the header itself has the text.
        Note(.verbatim(about)).lineLimit(3).padding(.top, 8)
        TextButton("Ещё", isSmall: true) { isExpanded = true }.padding(.bottom, 8)
      }
    }
  }
}

/// «Архив подкаста»: all that does not stand on the page of the show.
struct ArchivePage: View {
  var id: ShowID
  @Environment(AppModel.self) private var app
  @State private var items: [EpisodeItem]?

  var body: some View {
    Page(.large("Архив")) {
      if let items {
        Note(.verbatim(items.first?.showTitle ?? "")).padding(.top, 8)
        EpisodeRows(Array(items.dropFirst(Show.recentCount))) { EpisodeCell($0) }.environment(\.isOnShowPage, true)
      } else {
        LoadingState()
      }
    }
    .task { for await new in app.library.episodes(of: id) { items = new } }
  }
}
