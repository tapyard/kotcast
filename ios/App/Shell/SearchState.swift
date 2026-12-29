import Library
import Observation
import SwiftUI

/// Where the search looks. A new scope: a case here, its words below, and what it finds in `SearchPage`.
enum SearchScope: Hashable, CaseIterable {
  /// The episodes of the shows the listener follows, or of one show when the search was opened from its page.
  case episodes
  case library
  case directories
  /// What was said, in every transcript.
  case transcripts
}

/// One opened search. It lives as long as its page is in the path, so the words are still there after a look at a result.
@MainActor @Observable final class SearchState: Hashable {
  /// The show whose page the search was opened from.
  struct Place: Equatable {
    var id: ShowID
    var title: String
  }

  var words: String
  /// The words stay; without any the field waits for them.
  var scope: SearchScope { didSet { if scope != oldValue, trimmed.isEmpty { isTyping = true } } }
  /// The keyboard is there.
  var isTyping = true
  /// `Genre.id`; `nil`: «Все жанры».
  var genre: Int?
  let show: Place?

  init(scope: SearchScope, words: String = "", show: Place? = nil) {
    self.scope = scope
    self.words = words
    self.show = show
  }

  var trimmed: String { words.trimmingCharacters(in: .whitespacesAndNewlines) }

  func title(of scope: SearchScope) -> LocalizedStringResource {
    switch scope {
    case .episodes: show == nil ? "Подписки" : "В подкасте"
    case .library: "Библиотека"
    case .directories: "Каталоги"
    case .transcripts: "Расшифровки"
    }
  }

  /// In the empty field.
  var prompt: String {
    switch scope {
    case .episodes: show.map { String(localized: "В «\($0.title)»") } ?? String(localized: "В подписках")
    case .library: String(localized: "В библиотеке")
    case .directories: String(localized: "В каталогах")
    case .transcripts: String(localized: "В расшифровках")
    }
  }

  nonisolated static func == (left: SearchState, right: SearchState) -> Bool { left === right }
  nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}
