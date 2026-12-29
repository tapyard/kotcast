/// Named and numeric character references, of HTML and of feeds that use HTML names in XML.
enum HTMLEntities {
  /// Without the `&` and the `;`. `nil`: not known.
  static func scalar(_ name: some StringProtocol) -> Unicode.Scalar? {
    if name.first == "#" {
      let digits = name.dropFirst()
      let value =
        digits.first == "x" || digits.first == "X" ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
      return value.flatMap(Unicode.Scalar.init)
    }
    return named[String(name)].flatMap(Unicode.Scalar.init)
  }

  static func decode(_ text: some StringProtocol) -> String {
    guard text.contains("&") else { return String(text) }
    var result = ""
    var rest = Substring(text)
    while let amp = rest.firstIndex(of: "&") {
      result += rest[..<amp]
      rest = rest[rest.index(after: amp)...]
      // The longest name is shorter than this; without a limit many lone `&` cost quadratic time.
      if let end = rest.prefix(12).firstIndex(of: ";"), let scalar = scalar(rest[..<end]) {
        result.unicodeScalars.append(scalar)
        rest = rest[rest.index(after: end)...]
      } else {
        result += "&"
      }
    }
    return result + rest
  }

  private static let named: [String: UInt32] = [
    "amp": 38, "lt": 60, "gt": 62, "quot": 34, "apos": 39, "nbsp": 160, "iexcl": 161, "cent": 162, "pound": 163,
    "yen": 165, "sect": 167, "copy": 169, "laquo": 171, "shy": 173, "reg": 174, "deg": 176, "plusmn": 177,
    "sup2": 178, "sup3": 179, "micro": 181, "para": 182, "middot": 183, "raquo": 187, "frac12": 189,
    "times": 215, "divide": 247, "aacute": 225, "agrave": 224, "acirc": 226, "auml": 228, "aring": 229,
    "ccedil": 231, "eacute": 233, "egrave": 232, "ecirc": 234, "euml": 235, "iacute": 237, "iuml": 239,
    "ntilde": 241, "oacute": 243, "ocirc": 244, "ouml": 246, "oslash": 248, "uacute": 250, "uuml": 252,
    "szlig": 223, "ensp": 8194, "emsp": 8195, "thinsp": 8201, "ndash": 8211, "mdash": 8212, "lsquo": 8216,
    "rsquo": 8217, "sbquo": 8218, "ldquo": 8220, "rdquo": 8221, "bdquo": 8222, "dagger": 8224, "bull": 8226,
    "hellip": 8230, "permil": 8240, "prime": 8242, "lsaquo": 8249, "rsaquo": 8250, "euro": 8364, "trade": 8482,
    "larr": 8592, "rarr": 8594, "minus": 8722,
  ]
}
