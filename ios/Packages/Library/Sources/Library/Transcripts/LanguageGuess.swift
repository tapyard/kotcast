import Foundation
import NaturalLanguage

/// The language a show is spoken in, by its feed. A wrong one spoils the whole transcript, so a doubt is `nil`, and the listener is asked.
enum LanguageGuess {
  /// Of Whisper.
  static func of(_ feed: ParsedFeed) -> String? {
    // «Радио-Т 1043» fifteen times says nothing.
    let titles = feed.episodes.prefix(15).map { feed.title.isEmpty ? $0.title : $0.title.replacing(feed.title, with: "") }
    var texts = [feed.title, feed.summary] + titles.filter { $0.contains(where: \.isLetter) }
    // Links, names and thanks: only when there is little else.
    if texts.joined().count < 400 { texts += feed.episodes.prefix(3).map { String(NotesText.plain($0.notes).prefix(1500)) } }
    return choose(text: of(texts.joined(separator: "\n")), feed: feed.language.flatMap(WhisperCode.of))
  }

  /// What the author has said counts more than a guess. But hosts put their own language over every feed: «en-us» stands over many a Russian
  /// one, and «ru» over others.
  static func choose(text: String?, feed: String?) -> String? {
    guard let text else { return feed }
    guard let feed else { return text }
    return ["en", "ru"].contains(feed) ? text : feed
  }

  /// `nil` when there is too little text, or it is not sure.
  static func of(_ text: String) -> String? {
    let text = mainScript(String(text.prefix(6000)).lowercased())
    guard text.count(where: \.isLetter) >= 30 else { return nil }
    if let own = byLetters(text) { return own }
    let recognizer = NLLanguageRecognizer()
    recognizer.processString(text)
    guard let best = recognizer.languageHypotheses(withMaximum: 1).first, best.value >= 0.8, let code = WhisperCode.of(best.key.rawValue)
    else { return nil }
    // Hardly a sentence in Ukrainian is without its letters.
    if code == "uk", !text.contains(where: { "іїєґ".contains($0) }) { return "ru" }
    // Measured: a language the system does not know it takes for a neighbour, and is quite sure of it. Belarusian, Uzbek and Serbian become
    // Kazakh, all that is spoken in the Balkans becomes Croatian. Kazakh itself is known by its letters.
    return ["kk", "hr"].contains(code) ? nil : code
  }

  /// «Разработка и DevOps: Kubernetes, Docker» is Russian: with many English names in it only the other words count.
  private static func mainScript(_ text: String) -> String {
    func isCyrillic(_ letter: Character) -> Bool { letter.unicodeScalars.contains { (0x400...0x52F).contains($0.value) } }
    let (all, cyrillic) = (text.count(where: \.isLetter), text.count(where: isCyrillic))
    guard cyrillic * 4 >= all, cyrillic < all else { return text }
    return text.split(whereSeparator: \.isWhitespace).filter { $0.contains(where: isCyrillic) }.joined(separator: " ")
  }

  /// Languages the system does not know, by letters that only they have: at least two of them, for one may be in a name.
  private static func byLetters(_ text: String) -> String? {
    func has(_ letters: String) -> Bool { text.count { letters.contains($0) } >= 2 }
    if has("ұ") { return "kk" }
    if has("ӯӣҷ") { return "tg" }
    if has("җ") { return "tt" }
    if has("ў") { return has("қғҳ") ? "uz" : has("і") ? "be" : nil }
    if has("ћђ") { return "sr" }
    if has("ѓќѕ") { return "mk" }
    // Short texts in Russian become Ukrainian or Kazakh to the system. None of the letters of the peoples of the Volga and the steppe:
    if !text.contains(where: { "әөүңқғһҳұ".contains($0) }) {
      let isUkrainian = text.contains { "іїєґ".contains($0) }
      if !isUkrainian, text.contains(where: { "ыэё".contains($0) }) { return "ru" }
      if isUkrainian, !text.contains(where: { "ыэёъ".contains($0) }) { return "uk" }
    }
    if has("ə") { return "az" }
    if has("ļķģņ") { return "lv" }
    if has("ėųį") { return "lt" }
    if has("õ"), text.contains(where: { "äü".contains($0) }) { return "et" }
    return nil
  }
}
