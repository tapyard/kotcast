import DesignSystem
import Library
import SwiftUI

/// The scope «Расшифровки» of the search: the phrases that were found; without a query the episodes that have a text.
struct TranscriptSearchResults: View {
  var query: String
  /// «Искать в каталогах»; `nil`: without the button.
  var searchCatalogs: (() -> Void)?
  @Environment(AppModel.self) private var app
  @State private var hits: [PhraseHit]?
  /// What `hits` answers.
  @State private var answered = ""
  @State private var episodes: [EpisodeItem]?

  var body: some View {
    let asked = query.trimmingCharacters(in: .whitespacesAndNewlines)
    VStack(alignment: .leading, spacing: 0) {
      if asked.isEmpty || episodes?.isEmpty == true {
        if let episodes { transcribed(episodes) }
      } else if let hits, !answered.isEmpty {
        if hits.isEmpty { nothing } else { found(hits) }
      } else {
        LoadingState()
      }
    }
    .task { for await new in app.library.transcribedEpisodes() { episodes = new } }
    .task(id: asked) {
      guard !asked.isEmpty else { return (hits, answered) = (nil, "") }
      // Until the typing stops.
      try? await Task.sleep(for: .milliseconds(200))
      guard !Task.isCancelled else { return }
      for await new in app.library.phrases(matching: asked) { (hits, answered) = (new, asked) }
    }
  }

  private func found(_ hits: [PhraseHit]) -> some View {
    EpisodeRows(hits, hasFullLines: true) { hit in
      let voice = hit.voiceName ?? hit.phrase.voice.map { String(localized: "Голос \($0)") }
      PhraseRow(
        hit.phrase.text, marks: hit.marks, start: hit.phrase.start,
        detail: [hit.episode.title, voice].compactMap { $0 }.joined(separator: " · ")
      ) { app.playPhrase(of: hit.episode.id, at: hit.phrase.start) }
    }
  }

  @ViewBuilder private func transcribed(_ episodes: [EpisodeItem]) -> some View {
    if episodes.isEmpty {
      EmptyState("Нет расшифровок", text: "Откройте выпуск и нажмите «Расшифровать».")
    } else {
      PageSection("Расшифровки") { EpisodeRows(episodes) { EpisodeCell($0, isOwn: true) } }
    }
  }

  private var nothing: some View {
    EmptyState("Ничего не нашлось", text: "Попробуйте другие слова.") {
      if let searchCatalogs { ActionButton("Искать в каталогах", icon: .search, kind: .soft, action: searchCatalogs) }
    }
  }
}
