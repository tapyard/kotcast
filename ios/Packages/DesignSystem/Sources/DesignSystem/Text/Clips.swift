import SwiftUI

/// The episode above its fragments: cover, title, on its own page also the podcast.
public struct ClipsHeader: View {
  private let title: String
  private let subtitle: String?
  private let cover: CoverArt?
  private let action: () -> Void

  public init(title: String, subtitle: String? = nil, cover: CoverArt?, action: @escaping () -> Void) {
    self.title = title
    self.subtitle = subtitle
    self.cover = cover
    self.action = action
  }

  public var body: some View {
    Button(action: action) {
      HStack(spacing: 12) {
        Cover(cover, side: 45)
        VStack(alignment: .leading, spacing: 4) {
          Words(title: title).textRole(TextRole(size: 19, weight: .semibold, style: .title3, tracking: -0.025))
          if let subtitle { Words(subtitle).textRole(.note).foregroundStyle(.muted) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        TextIcon(.forward, size: 16).foregroundStyle(.muted)
      }
      .padding(.top, 7)
      .padding(.bottom, 12)
      .frame(minHeight: 52)
      .contentShape(.rect)
    }
    .buttonStyle(PressStyle())
  }
}

/// A saved fragment of a transcript with what the listener wrote to it. It brings the line above it.
public struct ClipRow: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  private let text: String
  private let start: TimeInterval
  private let voices: String?
  private let date: Date
  private let comment: String?
  private let hasTranscript: Bool
  private let play: () -> Void
  private let openTranscript: () -> Void
  private let edit: () -> Void
  private let more: () -> Void
  private let hasEditButton: Bool

  /// - Parameters:
  ///   - hasTranscript: «В расшифровке», else «Расшифровать».
  ///   - hasEditButton: on the page of the note; a press on `comment` edits it everywhere.
  public init(
    _ text: String, start: TimeInterval, voices: String?, date: Date, comment: String?, hasTranscript: Bool,
    hasEditButton: Bool = false, play: @escaping () -> Void, openTranscript: @escaping () -> Void, edit: @escaping () -> Void,
    more: @escaping () -> Void
  ) {
    self.text = text
    self.start = start
    self.voices = voices
    self.date = date
    self.comment = comment
    self.hasTranscript = hasTranscript
    self.hasEditButton = hasEditButton
    self.play = play
    self.openTranscript = openTranscript
    self.edit = edit
    self.more = more
  }

  public var body: some View {
    let editLabel =
      comment == nil
      ? LocalizedStringResource("Добавить текст", bundle: .module) : LocalizedStringResource("Изменить текст", bundle: .module)
    VStack(alignment: .leading, spacing: 0) {
      RowLine()
      Button(action: play) {
        VStack(alignment: .leading, spacing: 9) {
          ClipLine(start: start, detail: voices, date: date)
          ClipExcerpt(text)
        }
        .padding(.top, 14)
        .frame(minHeight: 52)
        .contentShape(.rect)
      }
      .buttonStyle(PressStyle())
      .accessibilityHint(Text("Слушать с \(Format.spoken(start))", bundle: .module))
      if let comment {
        Button(action: edit) {
          Words(comment).textRole(.prose).foregroundStyle(.sub)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 15)
            .overlay(alignment: .leading) { Rectangle().fill(.accent).frame(width: 3) }
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityHint(Text(editLabel))
        .padding(.top, 9)
      }
      HStack(spacing: 4) {
        Button(action: openTranscript) {
          HStack(spacing: 6) {
            TextIcon(hasTranscript ? .transcript : .lines, size: 17)
            Words(
              hasTranscript
                ? LocalizedStringResource("В расшифровке", bundle: .module)
                : LocalizedStringResource("Расшифровать", bundle: .module)
            ).textRole(TextRole(size: 14, weight: .medium, style: .subheadline, tracking: -0.02))
          }
          .frame(minHeight: 44)
          .contentShape(.rect)
        }
        Spacer(minLength: 0)
        if hasEditButton { button(.edit, editLabel, size: 19, edit) }
        button(.more, LocalizedStringResource("Действия с фрагментом", bundle: .module), size: 20, more)
      }
      .buttonStyle(PressStyle())
      .foregroundStyle(.accent)
      .padding(.trailing, -10)
      .padding(.bottom, 4)
    }
  }

  private func button(
    _ icon: Icon.Name, _ label: LocalizedStringResource, size: CGFloat, _ action: @escaping () -> Void
  ) -> some View {
    Button(action: action) { Icon(icon, size: size).frame(width: 44, height: 44).contentShape(.rect) }
      .accessibilityLabel(Text(label))
  }
}

/// The text of a fragment alone, as in the sheets about it.
public struct ClipExcerpt: View {
  private let text: String
  public init(_ text: String) { self.text = text }

  public var body: some View {
    Words(text).textRole(TextRole(size: 17, weight: .medium, style: .body, leading: 0.16)).foregroundStyle(.ink)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// A phrase that was found in a transcript, the words marked. A press plays from there.
public struct PhraseRow: View {
  private let text: String
  private let marks: [Range<Int>]
  private let start: TimeInterval
  private let detail: String?
  private let action: () -> Void

  /// - Parameters:
  ///   - marks: in UTF-16.
  ///   - detail: the episode and the voice.
  public init(_ text: String, marks: [Range<Int>], start: TimeInterval, detail: String?, action: @escaping () -> Void) {
    self.text = text
    self.marks = marks
    self.start = start
    self.detail = detail
    self.action = action
  }

  public var body: some View {
    Button(action: action) {
      VStack(alignment: .leading, spacing: 8) {
        ClipLine(start: start, detail: detail, date: nil)
        Text(Self.marked(text, marks)).textRole(.prose).foregroundStyle(.ink)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(.vertical, 14)
      .contentShape(.rect)
    }
    .buttonStyle(PressStyle())
    .accessibilityHint(Text("Слушать с \(Format.spoken(start))", bundle: .module))
  }

  nonisolated static func marked(_ text: String, _ marks: [Range<Int>]) -> AttributedString {
    var result = AttributedString(text)
    let count = text.utf16.count
    for mark in marks where mark.lowerBound >= 0 && mark.upperBound <= count {
      let from = AttributedString.Index(String.Index(utf16Offset: mark.lowerBound, in: text), within: result)
      let to = AttributedString.Index(String.Index(utf16Offset: mark.upperBound, in: text), within: result)
      guard let from, let to, from < to else { continue }
      result[from..<to].swiftUI.backgroundColor = Color(red: 1, green: 0.875, blue: 0.502)
      result[from..<to].swiftUI.foregroundColor = Color(red: 0.094, green: 0.082, blue: 0.031)
    }
    return result
  }
}

/// The time as a small button, then whose words they are, and the day at the end.
private struct ClipLine: View {
  @Environment(\.theme) private var theme
  @Environment(\.dynamicTypeSize) private var typeSize
  var start: TimeInterval
  var detail: String?
  var date: Date?

  var body: some View {
    let isAX = typeSize.isAccessibilitySize
    let layout = isAX ? AnyLayout(VStackLayout(alignment: .leading, spacing: 9)) : AnyLayout(HStackLayout(spacing: 12))
    layout {
      HStack(spacing: 6) {
        TextIcon(.play, size: 13)
        Text(verbatim: Format.clock(start)).textRole(.smallStrong).monospacedDigit().lineLimit(1).fixedSize()
      }
      .foregroundStyle(.accent)
      .padding(.vertical, 5)
      .padding(.horizontal, 10)
      .plate(.wash, theme.isGlass ? 24 : 8, isFramed: false)
      if let detail { Words(detail).textRole(.note).lineLimit(isAX ? nil : 2) }
      if let date {
        if !isAX { Spacer(minLength: 0) }
        Text(verbatim: day(date)).textRole(.note).lineLimit(1).fixedSize()
      }
    }
    .foregroundStyle(.muted)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func day(_ date: Date) -> String {
    Calendar.current.isDateInToday(date) ? String(localized: "Сегодня", bundle: .module) : Format.shortDate(date)
  }
}

/// A field for a few lines of the listener's own words.
public struct TextBox: View {
  @Environment(\.theme) private var theme
  @Environment(\.metrics) private var metrics
  @FocusState private var isFocused: Bool
  private let prompt: LocalizedStringResource
  @Binding private var text: String

  public init(_ prompt: LocalizedStringResource, text: Binding<String>) {
    self.prompt = prompt
    _text = text
  }

  public var body: some View {
    TextField(text: $text, prompt: Text(prompt).foregroundStyle(.muted), axis: .vertical) { Text(prompt) }
      .textFieldStyle(.plain)
      .textRole(.prose)
      .foregroundStyle(.ink)
      .lineLimit(4...10)
      .focused($isFocused)
      .padding(14)
      .plate(.soft, metrics.card)
      .overlay { if isFocused { theme.rounded(metrics.card).strokeBorder(.accent, lineWidth: 2) } }
      .contentShape(.rect)
      .onTapGesture { isFocused = true }
      // The prompt goes away with the first letter, and VoiceOver would not know what the field is.
      .accessibilityLabel(Text(prompt))
  }
}
