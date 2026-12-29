import Foundation

/// What was typed into a search of transcripts. All its words must be in one phrase, each in any of its forms; a word the system has no
/// forms of and the one being typed also count from their beginning.
struct PhraseQuery {
  private struct Word {
    var text: String
    var lemmas: Set<String> = []
    var beginning: String?

    func matches(_ forms: WordForms.Forms) -> Bool {
      forms.word == text || forms.lemma.map(lemmas.contains) ?? false || beginning.map(forms.word.hasPrefix) ?? false
    }
  }

  private var words: [Word]

  init(_ query: String, forms: [WordForms]) {
    let typed = WordForms.words(in: query)
    let count = typed.count
    let isTyping = typed.last?.range.upperBound == query.utf16.count
    words = typed.enumerated().compactMap { index, typed in
      let found = forms.map { $0.forms(of: typed.text) }
      var word = Word(text: Library.fold(typed.text))
      guard !word.text.isEmpty else { return nil }
      word.lemmas = Set(found.compactMap(\.lemma))
      if word.lemmas.isEmpty {
        word.beginning = Self.stem(word.text)
      } else if isTyping, index == count - 1 {
        word.beginning = word.text
      }
      return word
    }
  }

  var isEmpty: Bool { words.isEmpty }

  /// For `phraseWords`. A word holds letters, digits and marks only, so the quotes always close.
  var match: String {
    words.map { word in
      var parts = ["word : \"\(word.text)\""]
      if let beginning = word.beginning { parts.append("word : \"\(beginning)\" *") }
      parts += word.lemmas.sorted().map { "lemma : \"\($0.replacing("\"", with: ""))\"" }
      return "(" + parts.joined(separator: " OR ") + ")"
    }.joined(separator: " AND ")
  }

  /// In UTF-16, in order; empty unless every word is there.
  func marks(in text: String, forms: WordForms) -> [Range<Int>] {
    var found = Set<Int>()
    var marks: [Range<Int>] = []
    for word in WordForms.words(in: text) {
      let forms = forms.forms(of: word.text)
      let matching = words.indices.filter { words[$0].matches(forms) }
      if !matching.isEmpty { marks.append(word.range) }
      found.formUnion(matching)
    }
    return found.count == words.count ? marks : []
  }

  /// «нейронка» → «нейронк», «Умпутуна» → «умпутун»: names and new words have endings too.
  private static func stem(_ word: String) -> String {
    var stem = Substring(word)
    for _ in 0..<2 where stem.count > 4 && "аеиоуыэюяь".contains(stem.last!) { stem.removeLast() }
    return String(stem)
  }
}
