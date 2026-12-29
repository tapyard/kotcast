import Foundation

/// Turns the bytes of a feed into UTF-8 that `XMLParser` accepts: feeds in the wild carry HTML entities, bare `&`,
/// control characters and space before the declaration, each of which stops an XML parser for good.
enum XMLRepair {
  static func utf8(_ data: Data) -> [UInt8] {
    repair(Array(decode(data).utf8))
  }

  private static func decode(_ data: Data) -> String {
    if data.starts(with: [0xEF, 0xBB, 0xBF]) { return String(decoding: data.dropFirst(3), as: UTF8.self) }
    if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
      if let text = String(data: data, encoding: .utf16) { return text }
    }
    let head = String(decoding: data.prefix(200), as: UTF8.self)
    if let match = head.firstMatch(of: /encoding\s*=\s*["']([A-Za-z0-9._\-]+)["']/) {
      let name = String(match.1)
      let encoding = CFStringConvertIANACharSetNameToEncoding(name as CFString)
      if encoding != kCFStringEncodingInvalidId, name.lowercased() != "utf-8" {
        let cocoa = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))
        if let text = String(data: data, encoding: cocoa) { return text }
      }
    }
    return String(decoding: data, as: UTF8.self)
  }

  private static func repair(_ input: [UInt8]) -> [UInt8] {
    var output: [UInt8] = []
    output.reserveCapacity(input.count + 64)
    var i = 0
    while i < input.count, input[i] <= 0x20 { i += 1 }
    // The text is UTF-8 now, whatever the declaration says.
    if matches(input, i, "<?xml"), let end = find(input, "?>", from: i) { i = end + 2 }

    func copy(through terminator: String) {
      let end = find(input, terminator, from: i).map { $0 + terminator.utf8.count } ?? input.count
      for byte in input[i..<end] where isAllowed(byte) { output.append(byte) }
      i = end
    }

    while i < input.count {
      let byte = input[i]
      if byte == UInt8(ascii: "<"), i + 1 < input.count, input[i + 1] == UInt8(ascii: "!") {
        if matches(input, i, "<!--") {
          copy(through: "-->")
        } else if matches(input, i, "<![CDATA[") {
          copy(through: "]]>")
        } else {
          // A DOCTYPE and its entity declarations are dropped whole: no external and no expanding entities.
          i = endOfDeclaration(input, from: i)
        }
      } else if byte == UInt8(ascii: "&") {
        appendReference(input, at: &i, to: &output)
      } else {
        if isAllowed(byte) { output.append(byte) }
        i += 1
      }
    }
    return output
  }

  private static func appendReference(_ input: [UInt8], at i: inout Int, to output: inout [UInt8]) {
    let limit = min(input.count, i + 12)
    if let semicolon = input[i..<limit].firstIndex(of: UInt8(ascii: ";")) {
      let name = String(decoding: input[(i + 1)..<semicolon], as: UTF8.self)
      if ["amp", "lt", "gt", "quot", "apos"].contains(name) {
        output.append(contentsOf: input[i...semicolon])
        i = semicolon + 1
        return
      }
      if let scalar = HTMLEntities.scalar(name) {
        // Written as a number, so that `&#60;` stays text and does not become a tag.
        if scalar.value >= 0x20 || [9, 10, 13].contains(scalar.value), scalar.value != 0xFFFE, scalar.value != 0xFFFF {
          output.append(contentsOf: "&#\(scalar.value);".utf8)
        }
        i = semicolon + 1
        return
      }
      if name.first == "#" {
        i = semicolon + 1
        return
      }
    }
    output.append(contentsOf: "&amp;".utf8)
    i += 1
  }

  private static func isAllowed(_ byte: UInt8) -> Bool {
    byte >= 0x20 || byte == 9 || byte == 10 || byte == 13
  }

  static func matches(_ input: [UInt8], _ i: Int, _ text: String) -> Bool {
    var j = i
    for byte in text.utf8 {
      guard j < input.count, input[j] == byte else { return false }
      j += 1
    }
    return true
  }

  static func find(_ input: [UInt8], _ text: String, from start: Int) -> Int? {
    guard let first = text.utf8.first else { return nil }
    var i = start
    while i < input.count {
      if input[i] == first, matches(input, i, text) { return i }
      i += 1
    }
    return nil
  }

  private static func endOfDeclaration(_ input: [UInt8], from start: Int) -> Int {
    var depth = 0
    var i = start + 2
    while i < input.count {
      switch input[i] {
      case UInt8(ascii: "["): depth += 1
      case UInt8(ascii: "]"): depth -= 1
      case UInt8(ascii: ">") where depth <= 0: return i + 1
      default: break
      }
      i += 1
    }
    return input.count
  }
}
