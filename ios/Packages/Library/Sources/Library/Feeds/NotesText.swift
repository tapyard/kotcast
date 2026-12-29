import Foundation

/// The HTML of a description as text: paragraphs, lists, bold, italics and safe links. No WebKit.
public enum NotesText {
  private static let inputLimit = 300_000

  public static func attributed(_ html: String) -> AttributedString {
    var writer = Writer()
    let tokens = HTMLScanner.tokens(String(html.unicodeScalars.prefix(inputLimit)))
    // A description without any markup of lines is plain text: its own line breaks count.
    writer.keepsNewlines = !tokens.contains { token in
      if case .start(let tag, _) = token { tag == "br" || tag == "p" || tag == "li" || tag == "div" } else { false }
    }
    for token in tokens {
      switch token {
      case .text(let text): writer.write(text)
      case .start(let tag, let attributes): writer.open(tag, attributes)
      case .end(let tag): writer.close(tag)
      }
    }
    return writer.finish()
  }

  public static func plain(_ html: String) -> String {
    String(attributed(html).characters)
  }

  /// One line, for a title or a name: entities that were escaped twice decoded, breaks gone. What looks like a tag
  /// stays: in a title it is meant.
  static func line(_ text: String) -> String {
    HTMLEntities.decode(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  private struct Writer {
    var keepsNewlines = false
    private var result = AttributedString()
    private var run = ""
    private var attributes = AttributeContainer()
    private var breaks = 0
    private var space = false
    private var prefix = ""
    private var bold = 0
    private var italic = 0
    private var preformatted = 0
    private var links: [URL?] = []
    /// The number of the next item of each open list; `nil`: bullets.
    private var lists: [Int?] = []

    mutating func open(_ tag: String, _ values: [String: String]) {
      switch tag {
      case "br": breaks = min(2, breaks + 1)
      case "p", "blockquote", "table": paragraph()
      case "h1", "h2", "h3", "h4", "h5", "h6":
        paragraph()
        bold += 1
      case "pre":
        paragraph()
        preformatted += 1
      case "ul", "ol":
        breaks = max(breaks, lists.isEmpty ? 2 : 1)
        if lists.count < 8 { lists.append(tag == "ol" ? 1 : nil) }
      case "li":
        breaks = max(breaks, 1)
        let indent = String(repeating: "    ", count: max(0, lists.count - 1))
        if let number = lists.last ?? nil {
          prefix = "\(indent)\(number). "
          lists[lists.count - 1] = number &+ 1
        } else {
          prefix = "\(indent)• "
        }
      case "div", "tr", "section", "article", "header", "footer", "hr": breaks = max(breaks, 1)
      case "td", "th": space = true
      case "b", "strong": bold += 1
      case "i", "em": italic += 1
      case "a": links.append(safeLink(values["href"]))
      case "img":
        // WordPress puts its emoji in as pictures.
        if values["class"]?.contains("wp-smiley") == true || values["class"]?.contains("emoji") == true {
          write(values["alt"] ?? "")
        }
      default: break
      }
    }

    mutating func close(_ tag: String) {
      switch tag {
      case "p", "blockquote", "table": paragraph()
      case "h1", "h2", "h3", "h4", "h5", "h6":
        paragraph()
        bold = max(0, bold - 1)
      case "pre":
        paragraph()
        preformatted = max(0, preformatted - 1)
      case "ul", "ol":
        _ = lists.popLast()
        breaks = max(breaks, lists.isEmpty ? 2 : 1)
      case "li", "div", "tr", "section", "article", "header", "footer": breaks = max(breaks, 1)
      case "b", "strong": bold = max(0, bold - 1)
      case "i", "em": italic = max(0, italic - 1)
      case "a": _ = links.popLast()
      default: break
      }
    }

    private mutating func paragraph() {
      // Inside a list a `<p>` in every item would tear the list apart.
      breaks = max(breaks, lists.isEmpty ? 2 : 1)
    }

    /// Many feeds write their addresses as plain text: those are links too.
    mutating func write(_ text: String) {
      guard links.isEmpty, text.contains("://") else { return write(text, link: links.last ?? nil) }
      var rest = text.startIndex
      // No real address is longer, and `withoutTail` counts all of it again for every bracket.
      for match in text.matches(of: /[Hh][Tt][Tt][Pp][Ss]?:\/\/[^\s<>"«»]{1,2000}/) {
        let address = Self.withoutTail(match.output)
        write(String(text[rest..<match.range.lowerBound]), link: nil)
        write(String(address), link: safeLink(String(address)))
        rest = address.endIndex
      }
      write(String(text[rest...]), link: nil)
    }

    /// Without the punctuation of the sentence around it. A bracket stays when the address opened it.
    private static func withoutTail(_ address: Substring) -> Substring {
      var address = address
      while let last = address.last {
        let opening: Character? = last == ")" ? "(" : last == "]" ? "[" : nil
        if let opening {
          guard address.count(where: { $0 == last }) > address.count(where: { $0 == opening }) else { break }
        } else if !".,;:!?…'”“}".contains(last) {
          break
        }
        address.removeLast()
      }
      return address
    }

    private mutating func write(_ text: String, link: URL?) {
      var current = AttributeContainer()
      var intent: InlinePresentationIntent = []
      if bold > 0 { intent.insert(.stronglyEmphasized) }
      if italic > 0 { intent.insert(.emphasized) }
      if !intent.isEmpty { current.inlinePresentationIntent = intent }
      if let link { current.link = link }

      for scalar in text.unicodeScalars {
        if scalar == " " || scalar == "\n" || scalar == "\r" || scalar == "\t" {
          if scalar == "\n", keepsNewlines || preformatted > 0 {
            breaks = min(2, breaks + 1)
          } else {
            space = true
          }
          continue
        }
        let written = !result.characters.isEmpty || !run.isEmpty
        // What separates two runs belongs to neither: a link does not underline the space before it. Inside a run it is
        // part of it.
        var gap = ""
        if breaks > 0 {
          if written { gap = String(repeating: "\n", count: breaks) }
        } else if space, written, prefix.isEmpty {
          gap = " "
        }
        gap += prefix
        breaks = 0
        space = false
        prefix = ""
        if !gap.isEmpty { append(gap, current == attributes ? current : AttributeContainer()) }
        append(String(scalar), current)
      }
    }

    private mutating func append(_ text: String, _ container: AttributeContainer) {
      if container != attributes {
        flush()
        attributes = container
      }
      run += text
    }

    private mutating func flush() {
      if !run.isEmpty { result.append(AttributedString(run, attributes: attributes)) }
      run = ""
    }

    mutating func finish() -> AttributedString {
      flush()
      return result
    }

    private func safeLink(_ href: String?) -> URL? {
      guard var href = href?.trimmed else { return nil }
      if href.hasPrefix("//") { href = "https:" + href }
      guard let url = URL(string: href),
        ["http", "https", "mailto"].contains(url.scheme?.lowercased())
      else { return nil }
      return url
    }
  }
}
