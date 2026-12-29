import Foundation

/// A forgiving reader of HTML from strangers: tags, their attributes and text. Linear, no recursion, never fails.
enum HTMLScanner {
  enum Token: Equatable {
    case text(String)
    case start(String, [String: String])
    case end(String)
  }

  static func tokens(_ html: String) -> [Token] {
    let input = Array(html.unicodeScalars)
    var tokens: [Token] = []
    var text = String.UnicodeScalarView()
    var i = 0

    func flush() {
      guard !text.isEmpty else { return }
      tokens.append(.text(HTMLEntities.decode(String(text))))
      text = .init()
    }
    func startsWith(_ word: String, at start: Int) -> Bool {
      var j = start
      for scalar in word.unicodeScalars {
        // `word` is lowercase ASCII.
        guard j < input.count else { return false }
        let found = input[j].value
        guard (0x41...0x5A).contains(found) ? found + 32 == scalar.value : found == scalar.value else { return false }
        j += 1
      }
      return true
    }
    func skip(past word: String) {
      while i < input.count, !startsWith(word, at: i) { i += 1 }
      i = min(input.count, i + word.unicodeScalars.count)
    }
    func isName(_ scalar: Unicode.Scalar) -> Bool {
      !scalar.properties.isWhitespace && scalar != "/" && scalar != ">" && scalar != "="
    }
    func name() -> String {
      var name = ""
      while i < input.count, isName(input[i]) {
        name.unicodeScalars.append(input[i])
        i += 1
      }
      return name.lowercased()
    }
    func skipSpace() {
      while i < input.count, input[i].properties.isWhitespace || input[i] == "/" { i += 1 }
    }
    func value() -> String {
      var value = ""
      if i < input.count, input[i] == "\"" || input[i] == "'" {
        let quote = input[i]
        i += 1
        while i < input.count, input[i] != quote {
          value.unicodeScalars.append(input[i])
          i += 1
        }
        i = min(input.count, i + 1)
      } else {
        while i < input.count, !input[i].properties.isWhitespace, input[i] != ">" {
          value.unicodeScalars.append(input[i])
          i += 1
        }
      }
      return HTMLEntities.decode(value)
    }

    while i < input.count {
      let next = i + 1 < input.count ? input[i + 1] : " "
      guard input[i] == "<", next.properties.isAlphabetic || next == "/" || next == "!" || next == "?" else {
        text.append(input[i])
        i += 1
        continue
      }
      flush()
      if startsWith("<!--", at: i) {
        skip(past: "-->")
      } else if next == "!" || next == "?" {
        skip(past: ">")
      } else if next == "/" {
        i += 2
        let tag = name()
        skip(past: ">")
        tokens.append(.end(tag))
      } else {
        i += 1
        let tag = name()
        var attributes: [String: String] = [:]
        while true {
          skipSpace()
          guard i < input.count, input[i] != ">", input[i] != "<" else { break }
          let key = name()
          if key.isEmpty {
            i += 1
            continue
          }
          skipSpace()
          var found = ""
          if i < input.count, input[i] == "=" {
            i += 1
            skipSpace()
            found = value()
          }
          if attributes[key] == nil { attributes[key] = found }
        }
        if i < input.count, input[i] == ">" { i += 1 }
        tokens.append(.start(tag, attributes))
        // Their text is not for reading.
        if tag == "script" || tag == "style" { skip(past: "</\(tag)") ; skip(past: ">") }
      }
    }
    flush()
    return tokens
  }
}

extension String {
  var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
