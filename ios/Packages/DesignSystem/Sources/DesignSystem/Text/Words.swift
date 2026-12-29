import SwiftUI

/// Text that at accessibility sizes hyphenates a Russian word that is wider than its whole line, and no other.
struct Words: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  private let text: String
  private let shown: String

  init(_ text: String) {
    self.text = text
    shown = text
  }

  init(_ text: LocalizedStringResource) { self.init(String(localized: text)) }

  /// A title: «Радио-Т» stays on one line.
  init(title: String) {
    text = title
    shown = Self.joiningHyphens(title)
  }

  var body: some View {
    let long = typeSize.isAccessibilitySize ? Self.longWords(shown) : []
    if long.isEmpty {
      if shown == text { Text(verbatim: text) } else { Text(verbatim: shown).accessibilityLabel(Text(verbatim: text)) }
    } else {
      WordsLayout {
        Text(verbatim: shown)
        Text(verbatim: Self.hyphenated(shown))
        ForEach(long, id: \.self) { Text(verbatim: $0).lineLimit(1).fixedSize() }
      }
      .accessibilityRepresentation { Text(verbatim: text) }
    }
  }

  /// The few longest words with what stands at them, as «Отписаться?»: if they fit a line, all do.
  nonisolated static func longWords(_ text: String) -> [String] {
    let words = Set(text.split(whereSeparator: \.isWhitespace).map(String.init).filter { $0.count >= 9 })
    return Array(words.sorted { ($0.count, $0) > ($1.count, $1) }.prefix(4))
  }

  /// A no-break hyphen between letters, in words short enough to stand on one line.
  nonisolated static func joiningHyphens(_ text: String) -> String {
    text.split(separator: " ", omittingEmptySubsequences: false).map { word -> String in
      guard word.count <= 14 else { return String(word) }
      let letters = Array(word)
      return String(
        letters.indices.map { index in
          let isInside = index > 0 && index < letters.count - 1
          return letters[index] == "-" && isInside && letters[index - 1].isLetter && letters[index + 1].isLetter
            ? "\u{2011}" : letters[index]
        })
    }.joined(separator: " ")
  }

  /// Puts soft hyphens where the system's Russian dictionary allows a break.
  nonisolated static func hyphenated(_ text: String) -> String {
    let locale = Format.locale as CFLocale
    guard CFStringIsHyphenationAvailableForLocale(locale) else { return text }
    let result = NSMutableString(string: text)
    var words: [NSRange] = []
    result.enumerateSubstrings(in: NSRange(location: 0, length: result.length), options: .byWords) { _, range, _, _ in
      // Shorter ones fit any line; broken, they are only harder to read.
      if range.length >= 9 { words.append(range) }
    }
    // From the end, so that the places found earlier stay right.
    for word in words.reversed() {
      let range = CFRange(location: word.location, length: word.length)
      var end = word.location + word.length
      while true {
        let place = CFStringGetHyphenationLocationBeforeIndex(result, end, range, 0, locale, nil)
        guard place >= word.location + 3, place < end else { break }
        if place <= word.location + word.length - 3 { result.insert("\u{AD}", at: place) }
        end = place
      }
    }
    return result as String
  }
}

/// Shows the first of its views, or the second when one of the others, single words, is wider than the line.
private struct WordsLayout: Layout {
  private func shown(_ width: CGFloat?, _ subviews: Subviews) -> Int {
    guard let width, width.isFinite else { return 0 }
    // The tight tracking of titles makes a word look a little narrower than a line needs.
    return subviews.dropFirst(2).contains { $0.sizeThatFits(.unspecified).width > width - 3 } ? 1 : 0
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    subviews[shown(proposal.width, subviews)].sizeThatFits(proposal)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let index = shown(proposal.width, subviews)
    for (other, view) in subviews.enumerated() {
      // The rest is only measured.
      view.place(at: other == index ? bounds.origin : CGPoint(x: -20000, y: 0), proposal: other == index ? proposal : .zero)
    }
  }

  func explicitAlignment(
    of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) -> CGFloat? {
    subviews[shown(proposal.width, subviews)].dimensions(in: proposal)[explicit: guide].map { bounds.minY + $0 }
  }
}
