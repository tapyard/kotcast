import Foundation
import Library

/// Makes phrases for the screen of what Whisper heard: its own parts break in the middle of a sentence and may be one word long.
enum PhraseMaker {
  private static let enough = 60
  private static let most = 240

  /// `base`: where the piece begins in the episode. Numbers begin at 0; the library gives the real ones.
  static func phrases(_ parts: [HeardText], at base: TimeInterval) -> [Phrase] {
    var phrases: [Phrase] = []
    var open: HeardText?
    func close() {
      guard let text = open else { return }
      phrases.append(Phrase(number: phrases.count, start: base + text.start, end: base + text.end, text: text.text))
      open = nil
    }
    for part in parts where !isInvented(part.text) {
      // The same words again and again are a loop of the decoder.
      if part.text == open?.text || open == nil && part.text == phrases.last?.text { continue }
      if let text = open, part.start - text.end > 1.5 || text.text.count + part.text.count > most { close() }
      if open == nil {
        open = part
      } else {
        open!.text += " " + part.text
        open!.end = part.end
      }
      if let text = open, text.text.count >= enough, endsSentence(text.text) { close() }
    }
    close()
    return phrases
  }

  private static func endsSentence(_ text: String) -> Bool {
    text.last { !"\"»”)".contains($0) }.map { ".!?…。？！".contains($0) } ?? false
  }

  /// What Whisper has learned from subtitles and says over music and silence.
  static func isInvented(_ text: String) -> Bool {
    let words = text.lowercased().filter { $0.isLetter || $0.isNumber || $0 == " " }
    if !words.contains(where: \.isLetter) { return true }
    return ["субтитры сделал", "субтитры создавал", "субтитры подогнал", "субтитры делал", "редактор субтитров", "корректор а", "dimatorzok", "amaraorg", "subtitles by the"]
      .contains { words.contains($0) }
      || ["продолжение следует", "thanks for watching", "thank you for watching", "спасибо за просмотр", "подписывайтесь на канал"].contains(words)
  }
}
