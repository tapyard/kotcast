import AudioCore
import DesignSystem
import Library
import SwiftUI
import Transcription

/// «Язык подкаста». `episode`: is transcribed as soon as the language is chosen.
struct SpeechLanguageSheet: View {
  var id: ShowID
  var episode: EpisodeID?
  @Environment(AppModel.self) private var app
  @State private var query = ""
  /// `nil`: not read yet.
  @State private var speech: ShowSpeech?
  @State private var recent: [String]?

  var body: some View {
    Sheet("Язык подкаста") {
      Field("Поиск", text: $query, kind: .search)
      if let speech, let recent {
        let chosen = speech.language
        let word = Self.plain(query)
        if word.isEmpty {
          if let title = speech.automatic.flatMap(SpeechLanguage.init(code:))?.title {
            Rows {
              Row("Определять автоматически", subtitle: .verbatim(title), accessory: .check(chosen == nil)) {
                app.setSpeechLanguage(nil, for: id, then: episode)
              }
            }
            .padding(.top, 12)
          } else {
            Note("Не удалось определить язык. Выберите его сами.").padding(.top, 12)
          }
          let first = ([chosen].compactMap { $0 } + recent.filter { $0 != chosen }).prefix(4).compactMap(SpeechLanguage.init(code:))
          if !first.isEmpty { section("Недавние", first, chosen) }
          section("Все языки", SpeechLanguage.all.filter { !first.contains($0) }, chosen)
        } else {
          let found = SpeechLanguage.all.filter { Self.plain($0.title).contains(word) || $0.code == word }
          if found.isEmpty { Note("Ничего не нашлось").padding(.top, 16) } else { rows(found, chosen) }
        }
      }
    }
    .task { speech = try? await app.library.currentSpeech(of: id) }
    .task { for await new in app.library.recentSpeechLanguages() { recent = new } }
  }

  @ViewBuilder private func section(
    _ title: LocalizedStringResource, _ languages: [SpeechLanguage], _ chosen: String?
  ) -> some View {
    Note(title).accessibilityAddTraits(.isHeader).padding(.top, 20)
    rows(languages, chosen)
  }

  private func rows(_ languages: [SpeechLanguage], _ chosen: String?) -> some View {
    Rows {
      ForEach(languages) { language in
        Row(.verbatim(language.title), accessory: .check(language.code == chosen)) {
          app.setSpeechLanguage(language.code, for: id, then: episode)
        }
      }
    }
  }

  private static func plain(_ text: String) -> String {
    text.lowercased().replacing("ё", with: "е").trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
