import AudioCore
import DesignSystem
import Library
import SwiftUI

/// «Поиск». Its field stands in the bar at the bottom, see `RootView`; what is typed is in `search`.
struct SearchPage: View {
  @Bindable var search: SearchState
  @Environment(AppModel.self) private var app
  @State private var hasNotes = false

  var body: some View {
    // Another question is answered from its beginning.
    let question = [search.trimmed, "\(search.scope)", "\(search.genre ?? 0)", app.country.id]
    Page(.root("Поиск"), topOn: question) {
      SegmentedControl(SearchScope.allCases.map { Choice($0, search.title(of: $0)) }, selection: $search.scope)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Область поиска")
        .padding(.bottom, 12)
      switch search.scope {
      case .episodes: EpisodeResults(search: search, place: search.show.map { .show($0.id) } ?? .followed)
      case .library:
        NoteResults(words: search.trimmed, hasFound: $hasNotes)
        EpisodeResults(search: search, place: .library(stored: app.completeDownloads), hasOthers: hasNotes)
      case .directories: DirectoryResults(search: search)
      case .transcripts: TranscriptSearchResults(query: search.words) { search.scope = .directories }
      }
    } actions: {
      if search.scope == .directories {
        BarButton(.plus, "Добавить по ссылке") {
          search.isTyping = false
          app.router.sheet = .addByLink
        }
      }
    }
  }
}

/// The notes the words are in, above the episodes.
private struct NoteResults: View {
  var words: String
  @Binding var hasFound: Bool
  @Environment(AppModel.self) private var app
  @State private var notes: [EpisodeNote] = []

  var body: some View {
    Color.clear.frame(height: 0)
      .task(id: words) {
        guard !words.isEmpty else { return (notes, hasFound) = ([], false) }
        for await new in app.library.notes(matching: words) { (notes, hasFound) = (new, !new.isEmpty) }
      }
    if !words.isEmpty, !notes.isEmpty { PageSection("Заметки") { NoteGroups(notes: notes) } }
  }
}

/// Episodes the app knows. Without words: all there are at this place.
private struct EpisodeResults: View {
  private struct Question: Equatable {
    var words: String
    var place: EpisodePlace
  }

  var search: SearchState
  var place: EpisodePlace
  /// Something else was found above.
  var hasOthers = false
  @Environment(AppModel.self) private var app
  @State private var items: [EpisodeItem]?
  @State private var answered: Question?

  var body: some View {
    let question = Question(words: search.trimmed, place: place)
    // Something must be there for the task to run, and only one thing, or it would run for each.
    Color.clear.frame(height: 0)
      .task(id: question) {
        if answered != nil, answered?.words != question.words { try? await Task.sleep(for: .milliseconds(150)) }
        guard !Task.isCancelled else { return }
        for await new in app.library.find(question.words, in: place) { (items, answered) = (new, question) }
      }
    Group {
      // The old rows stay until the new ones come, but never those of another place.
      if let items, let answered, answered.place.isSame(as: place) {
        if !items.isEmpty {
          PageSection(title) { EpisodeRows(items) { EpisodeCell($0) } }
        } else if hasOthers {
        } else if !answered.words.isEmpty {
          EmptyState("Ничего не нашлось", text: "Проверьте написание или поищите новый подкаст.") {
            ActionButton("Искать в каталогах", icon: .search, kind: .soft) { search.scope = .directories }
          }
        } else if case .library = place {
          EmptyState("Библиотека пуста", text: "Здесь ищутся очередь, сохранённые, недавние и загруженные выпуски, а также заметки.")
        } else {
          EmptyState("Нет выпусков", text: "Подпишитесь на подкаст, и его выпуски появятся здесь.") {
            ActionButton("Найти подкаст", icon: .search, kind: .soft) { search.scope = .directories }
          }
        }
      }
    }
  }

  private var title: LocalizedStringResource {
    if case .show = place, let show = search.show { .verbatim(show.title) } else { "Выпуски" }
  }
}

extension EpisodePlace {
  /// Whatever is on disk now.
  fileprivate func isSame(as other: EpisodePlace) -> Bool {
    switch (self, other) {
    case (.library, .library): true
    default: self == other
    }
  }
}
