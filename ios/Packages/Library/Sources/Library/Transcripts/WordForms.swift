import Foundation
import NaturalLanguage

/// Words of one language as the search compares them: folded, with the first form where the system knows it. A word is looked at alone,
/// so the same word gives the same in a query and in every text. Not for two threads.
final class WordForms {
  struct Word {
    /// UTF-16
    var range: Range<Int>
    var text: String
  }

  struct Forms {
    var word: String
    var lemma: String?
  }

  private let tagger = NLTagger(tagSchemes: [.lemma])
  private let language: NLLanguage
  private var known: [String: Forms] = [:]

  /// Of Whisper.
  init(language: String) { self.language = NLLanguage(language) }

  func forms(of word: String) -> Forms {
    if let forms = known[word] { return forms }
    let forms = Forms(word: Library.fold(word), lemma: lemma(of: word.lowercased()).map(Library.fold))
    known[word] = forms
    return forms
  }

  private func lemma(of word: String) -> String? {
    if let lemma = tag(word) { return lemma }
    // The system knows «ёлки» but not «елки».
    guard language == .russian, !word.contains("ё") else { return nil }
    return word.indices.lazy.filter { word[$0] == "е" }
      .compactMap { self.tag(word.replacingCharacters(in: $0...$0, with: "ё")) }.first
  }

  private func tag(_ word: String) -> String? {
    guard !word.isEmpty else { return nil }
    tagger.string = word
    tagger.setLanguage(language, range: word.startIndex..<word.endIndex)
    let (tag, range) = tagger.tag(at: word.startIndex, unit: .word, scheme: .lemma)
    guard let lemma = tag?.rawValue, !lemma.isEmpty, range == word.startIndex..<word.endIndex else { return nil }
    return lemma
  }

  static func words(in text: String) -> [Word] {
    if text.unicodeScalars.contains(where: \.isWrittenWithoutSpaces) {
      let tokenizer = NLTokenizer(unit: .word)
      tokenizer.string = text
      return tokenizer.tokens(for: text.startIndex..<text.endIndex).map {
        Word(range: $0.lowerBound.utf16Offset(in: text)..<$0.upperBound.utf16Offset(in: text), text: String(text[$0]))
      }
    }
    var words: [Word] = []
    var word = String.UnicodeScalarView()
    var offset = 0
    func end() {
      guard !word.isEmpty else { return }
      let text = String(word)
      words.append(Word(range: offset - text.utf16.count..<offset, text: text))
      word = String.UnicodeScalarView()
    }
    for scalar in text.unicodeScalars {
      if scalar.isOfWord { word.append(scalar) } else { end() }
      offset += scalar.utf16.count
    }
    end()
    return words
  }
}

extension Unicode.Scalar {
  fileprivate var isOfWord: Bool {
    switch properties.generalCategory {
    case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber, .letterNumber,
      .otherNumber, .nonspacingMark, .spacingMark: true
    default: false
    }
  }

  /// Thai, Lao, Burmese, Khmer, Chinese, Japanese.
  fileprivate var isWrittenWithoutSpaces: Bool {
    switch value {
    case 0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF, 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF: true
    default: false
    }
  }
}
