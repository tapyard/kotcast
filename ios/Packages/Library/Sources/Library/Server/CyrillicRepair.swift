import Foundation

extension String {
  /// Old MP3 tags hold Windows-1251 and say that it is Latin-1: «Êàëîøè ñ÷àñòüÿ». Repaired only when all letters are of that kind and
  /// become Cyrillic ones; a single letter is no proof. The same for UTF-8 that was read so. Beside English words, «wap ÌÄÑ», each word of at
  /// least three such letters is taken by itself: no language of Europe has words without a plain letter.
  var repairedCyrillic: String {
    let whole = repairedAtOnce
    guard whole == self, contains(where: \.isASCII), unicodeScalars.allSatisfy({ Self.latin($0) != nil }) else { return whole }
    return split(separator: " ", omittingEmptySubsequences: false).map { word in
      let odd = word.unicodeScalars.count { (0xC0...0xFF).contains($0.value) && $0.properties.isAlphabetic }
      return odd >= 3 ? String(word).repairedAtOnce : String(word)
    }.joined(separator: " ")
  }

  private var repairedAtOnce: String {
    var bytes: [UInt8] = []
    var letters = 0
    for scalar in unicodeScalars {
      guard let byte = Self.latin(scalar) else { return self }
      bytes.append(byte)
      guard scalar.properties.isAlphabetic else { continue }
      guard byte >= 0x80 else { return self }
      if byte >= 0xC0 { letters += 1 }
    }
    guard letters > 1 else { return self }
    guard let repaired = String(validating: bytes, as: UTF8.self) ?? String(bytes: bytes, encoding: .windowsCP1251) else { return self }
    let isCyrillic = repaired.unicodeScalars.allSatisfy { !$0.properties.isAlphabetic || (0x400...0x4FF).contains($0.value) }
    return isCyrillic ? repaired : self
  }

  /// The byte it was: as Latin-1, or as the Windows-1252 that many programs take it for.
  private static func latin(_ scalar: Unicode.Scalar) -> UInt8? {
    if let byte = UInt8(exactly: scalar.value) { return byte }
    return String(scalar).data(using: .windowsCP1252)?.first
  }

  /// One line of a tag as it is shown.
  var asName: String { NotesText.line(self).repairedCyrillic }
}
