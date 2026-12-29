import Foundation
import Testing

@testable import DesignSystem

@Test func hyphenationOnlyAddsSoftHyphens() {
  let text = "История прослушивания, Радио-Т 1043"
  let result = Words.hyphenated(text)
  #expect(String(String.UnicodeScalarView(result.unicodeScalars.filter { $0 != "\u{AD}" })) == text)
  if CFStringIsHyphenationAvailableForLocale(Format.locale as CFLocale) { #expect(result.unicodeScalars.contains("\u{AD}")) }
}

@Test func onlyLongWordsAreOfferedForHyphens() {
  #expect(Words.longWords("Когда выпуск закончился") == ["закончился"])
  #expect(Words.longWords("Что послушаем?") == ["послушаем?"])
  #expect(Words.longWords("Радио-Т 1043").isEmpty)
}

@Test(arguments: [
  ("Радио-Т 1043", "Радио\u{2011}Т 1043"), ("Дрип-пакет", "Дрип\u{2011}пакет"), ("2026-12", "2026-12"), ("— ну-", "— ну-"),
  ("Северо-Западный-край", "Северо-Западный-край"),
])
func titlesKeepShortCompoundsTogether(title: String, shown: String) {
  #expect(Array(Words.joiningHyphens(title).unicodeScalars) == Array(shown.unicodeScalars))
}
