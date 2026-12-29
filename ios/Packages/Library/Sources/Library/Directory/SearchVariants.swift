import Foundation

/// The queries sent to the directory for one typed query: it matches words literally.
public enum SearchVariants {
  /// The likely ones first, no two alike.
  public static func of(_ query: String) -> [String] {
    let typed = collapsed(query.lowercased())
    guard !typed.isEmpty else { return [] }
    let bare = withoutPunctuation(typed)
    let isCyrillic = typed.unicodeScalars.contains { (0x400...0x4FF).contains($0.value) }
    let convert = isCyrillic ? latin : cyrillic
    // Before the punctuation goes: `;'[],.` are letters of the other layout.
    let swapped = String(typed.map { (isCyrillic ? toLatinKeys : toCyrillicKeys)[$0] ?? $0 })
    var variants = [typed, bare, convert(typed), convert(bare)]
    // Typed in the wrong layout, the words read as words once swapped back; else they are noise.
    if readsAsWords(swapped) { variants += [swapped, withoutPunctuation(swapped)] }
    var seen: Set<String> = []
    return variants.filter { !$0.isEmpty && seen.insert($0).inserted }
  }

  static func withoutPunctuation(_ text: String) -> String {
    collapsed(String(text.map { $0.isLetter || $0.isNumber ? $0 : " " }))
  }

  private static func collapsed(_ text: String) -> String {
    text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  private static func readsAsWords(_ text: String) -> Bool {
    let letters = text.filter(\.isLetter)
    let vowels = letters.count { "aeiouyаеёиоуыэюя".contains($0) }
    return vowels * 4 >= letters.count && !letters.isEmpty
  }

  private static func latin(_ text: String) -> String {
    text.map { toLatin[$0] ?? String($0) }.joined()
  }

  private static func cyrillic(_ text: String) -> String {
    var result = ""
    var rest = Substring(text)
    var afterVowel = false
    while let first = rest.first {
      if let (from, to) = digraphs.first(where: { rest.hasPrefix($0.0) }) {
        result += to
        rest = rest.dropFirst(from.count)
        afterVowel = false
        continue
      }
      if first == "y" {
        result += afterVowel ? "й" : "ы"
        afterVowel = false
      } else {
        result += toCyrillic[first] ?? String(first)
        afterVowel = "aeiou".contains(first)
      }
      rest = rest.dropFirst()
    }
    return result
  }

  private static let toLatin: [Character: String] = [
    "а": "a", "б": "b", "в": "v", "г": "g", "д": "d", "е": "e", "ё": "yo", "ж": "zh", "з": "z", "и": "i", "й": "y",
    "к": "k", "л": "l", "м": "m", "н": "n", "о": "o", "п": "p", "р": "r", "с": "s", "т": "t", "у": "u", "ф": "f",
    "х": "kh", "ц": "ts", "ч": "ch", "ш": "sh", "щ": "shch", "ъ": "", "ы": "y", "ь": "", "э": "e", "ю": "yu",
    "я": "ya",
  ]

  private static let digraphs = [
    ("shch", "щ"), ("sch", "щ"), ("zh", "ж"), ("kh", "х"), ("ts", "ц"), ("ch", "ч"), ("sh", "ш"), ("yu", "ю"),
    ("ya", "я"), ("yo", "ё"),
  ]

  private static let toCyrillic: [Character: String] = [
    "a": "а", "b": "б", "c": "к", "d": "д", "e": "е", "f": "ф", "g": "г", "h": "х", "i": "и", "j": "дж", "k": "к",
    "l": "л", "m": "м", "n": "н", "o": "о", "p": "п", "q": "к", "r": "р", "s": "с", "t": "т", "u": "у", "v": "в",
    "w": "в", "x": "кс", "z": "з",
  ]

  /// The same keys of the ЙЦУКЕН and QWERTY layouts.
  private static let latinKeys = "`qwertyuiop[]asdfghjkl;'zxcvbnm,."
  private static let cyrillicKeys = "ёйцукенгшщзхъфывапролджэячсмитьбю"
  private static let toCyrillicKeys = Dictionary(uniqueKeysWithValues: zip(latinKeys, cyrillicKeys))
  private static let toLatinKeys = Dictionary(uniqueKeysWithValues: zip(cyrillicKeys, latinKeys))
}
