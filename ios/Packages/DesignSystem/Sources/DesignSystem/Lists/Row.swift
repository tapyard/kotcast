import SwiftUI

/// One line of a card, a page or a sheet that does something when pressed.
public struct Row: View {
  public enum Accessory: Equatable, Sendable {
    case none
    /// Opens something.
    case disclosure
    /// One of several choices; the chosen one has a tick.
    case check(Bool)
  }

  @Environment(\.dynamicTypeSize) private var typeSize
  private let title: LocalizedStringResource
  private let subtitle: LocalizedStringResource?
  private let icon: Icon.Name?
  private let value: String?
  private let accessory: Accessory
  private let isOn: Bool
  private let action: () -> Void

  /// - Parameters:
  ///   - value: muted text at the trailing side, under the title at accessibility sizes.
  ///   - isOn: in the accent color: what the row takes back is on, as «Не сохранять».
  public init(
    _ title: LocalizedStringResource, subtitle: LocalizedStringResource? = nil, icon: Icon.Name? = nil,
    value: String? = nil, accessory: Accessory = .disclosure, isOn: Bool = false, action: @escaping () -> Void
  ) {
    self.title = title
    self.subtitle = subtitle
    self.icon = icon
    self.value = value
    self.accessory = accessory
    self.isOn = isOn
    self.action = action
  }

  public var body: some View {
    let isAX = typeSize.isAccessibilitySize
    Button(action: action) {
      RowBody {
        if let icon { TextIcon(icon, size: 22) }
        VStack(alignment: .leading, spacing: 4) {
          Words(title).textRole(.body)
          if let subtitle { Words(subtitle).textRole(.note).foregroundStyle(.muted) }
          if isAX, let value { valueText(value) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if !isAX, let value { valueText(value).multilineTextAlignment(.trailing) }
        switch accessory {
        case .none, .check(false): EmptyView()
        case .check(true): TextIcon(.check, size: 17)
        case .disclosure: TextIcon(.forward, size: 17).foregroundStyle(.muted)
        }
      }
      .foregroundStyle(accessory == .check(true) || isOn ? .accent : .ink)
    }
    .buttonStyle(PressStyle())
    .accessibilityAddTraits(accessory == .check(true) ? .isSelected : [])
  }

  private func valueText(_ value: String) -> some View {
    Text(verbatim: value).textRole(.body).monospacedDigit().foregroundStyle(.muted)
  }
}

/// «Пользователь  anna»: a line of a card that is only read.
public struct InfoRow: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  private let title: LocalizedStringResource
  private let value: String

  public init(_ title: LocalizedStringResource, _ value: String) {
    self.title = title
    self.value = value
  }

  public var body: some View {
    let layout =
      typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
    RowBody {
      layout {
        Words(title).textRole(.body)
        Text(verbatim: value).textRole(.body).foregroundStyle(.muted).multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
          .frame(maxWidth: .infinity, alignment: typeSize.isAccessibilitySize ? .leading : .trailing)
      }
    }
    .accessibilityElement(children: .combine)
  }
}

/// Height and padding of every row.
struct RowBody<Content: View>: View {
  @Environment(\.theme) private var theme
  @Environment(\.isInCard) private var isInCard
  @ViewBuilder var content: Content

  var body: some View {
    let isTight = isInCard && !theme.isGlass
    HStack(spacing: 12) { content }
      .padding(.vertical, isTight ? 11 : 13)
      .frame(maxWidth: .infinity, minHeight: isTight ? 46 : 52, alignment: .leading)
      .contentShape(.rect)
  }
}

/// A podcast in a list: cover, name and one line about it, or its latest episode.
public struct ShowRow: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  private let name: String
  private let subtitle: String?
  private let latest: EpisodeRowData?
  private let cover: CoverArt?
  private let rank: Int?
  private let action: () -> Void

  /// - Parameter rank: its place in a list of the most popular.
  public init(name: String, subtitle: String?, cover: CoverArt?, rank: Int? = nil, action: @escaping () -> Void) {
    self.rank = rank
    self.name = name
    self.subtitle = subtitle
    self.cover = cover
    self.action = action
    latest = nil
  }

  /// One the listener follows. `latest`: when it came out, what of it was heard and whether it is on the phone.
  public init(name: String, latest: EpisodeRowData?, cover: CoverArt?, action: @escaping () -> Void) {
    self.name = name
    self.latest = latest
    self.cover = cover
    self.action = action
    (subtitle, rank) = (nil, nil)
  }

  public var body: some View {
    Button(action: action) {
      if typeSize.isAccessibilitySize {
        // The arrow goes before a word of the name breaks.
        ViewThatFits(in: .horizontal) {
          RowBody {
            wide
            arrow
          }
          RowBody { wide }
        }
      } else {
        RowBody {
          Cover(cover, side: 56)
          place
          words.frame(maxWidth: .infinity, alignment: .leading)
          arrow
        }
      }
    }
    .buttonStyle(PressStyle())
  }

  @ViewBuilder private var place: some View {
    if let rank {
      Text(verbatim: String(rank)).textRole(.smallStrong).monospacedDigit().lineLimit(1).fixedSize().frame(minWidth: 18)
    }
  }

  /// At least as wide as the longest word of the name.
  @ViewBuilder private var wide: some View {
    Cover(cover, side: 56)
    place
    ZStack(alignment: .leading) {
      ForEach(Words.longWords(name), id: \.self) { word in
        Text(verbatim: word).textRole(.strong).lineLimit(1).fixedSize().padding(.trailing, 3).hidden().frame(height: 0)
      }
      words.frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
    }
  }

  private var words: some View {
    VStack(alignment: .leading, spacing: 4) {
      Words(name).textRole(.strong)
      if let subtitle, !subtitle.isEmpty {
        Words(subtitle).textRole(.note).foregroundStyle(.muted).lineLimit(3)
      }
      if let latest {
        Words(title: latest.title).textRole(.note).foregroundStyle(.sub).lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
        VStack(alignment: .leading, spacing: 4) {
          EpisodeFacts(episode: latest, words: latest.details(withDate: true))
          if let waiting = latest.download.waiting { Text(verbatim: waiting).textRole(.note).foregroundStyle(.accent) }
        }
        .accessibilityElement()
        .accessibilityLabel(Text(verbatim: latest.accessibilityLabel(withDate: true, withTitle: false)))
      }
    }
  }

  private var arrow: some View { TextIcon(.forward, size: 16).foregroundStyle(.muted) }
}

public struct SwitchRow: View {
  private let title: LocalizedStringResource
  private let subtitle: LocalizedStringResource?
  @Binding private var isOn: Bool

  public init(_ title: LocalizedStringResource, subtitle: LocalizedStringResource? = nil, isOn: Binding<Bool>) {
    self.title = title
    self.subtitle = subtitle
    _isOn = isOn
  }

  public var body: some View {
    Toggle(isOn: $isOn) {
      VStack(alignment: .leading, spacing: 4) {
        Words(title).textRole(.body)
        if let subtitle { Words(subtitle).textRole(.note).foregroundStyle(.muted) }
      }
    }
    .toggleStyle(SwitchStyle())
  }
}

private struct SwitchStyle: ToggleStyle {
  @Environment(\.theme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func makeBody(configuration: Configuration) -> some View {
    Button {
      configuration.isOn.toggle()
    } label: {
      RowBody {
        configuration.label.frame(maxWidth: .infinity, alignment: .leading)
        if theme == .terminal {
          SwitchMark(isOn: configuration.isOn)
        } else {
          let on = theme == .pixel ? AnyShapeStyle(.accent) : AnyShapeStyle(Color(red: 0.169, green: 0.718, blue: 0.396))
          theme.form(Capsule())
            .fill(configuration.isOn ? on : AnyShapeStyle(.loaded))
            .overlay { if theme == .pixel { theme.form(Capsule()).strokeBorder(.frame, lineWidth: 2) } }
            .frame(width: 50, height: 30)
            .overlay(alignment: configuration.isOn ? .trailing : .leading) {
              Knob(shadow: 2).frame(width: 26, height: 26).padding(2)
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: configuration.isOn)
        }
      }
    }
    .buttonStyle(.plain)
  }
}

/// [×] and [ ]
private struct SwitchMark: View {
  @ScaledMetric(relativeTo: .body) private var size: CGFloat = 19
  var isOn: Bool

  var body: some View {
    HStack(spacing: 0) {
      Text(verbatim: "[")
      Text(verbatim: "×").opacity(isOn ? 1 : 0)
      Text(verbatim: "]")
    }
    .font(.system(size: min(size, 34), weight: .semibold, design: .monospaced))
    .foregroundStyle(isOn ? .accent : .muted)
    .lineLimit(1).fixedSize()
    // The switch says by itself whether it is on.
    .accessibilityHidden(true)
  }
}

/// What a finger moves: a white button, or a block with a frame.
struct Knob: View {
  @Environment(\.theme) private var theme
  var shadow: CGFloat

  var body: some View {
    if theme.isDrawn {
      theme.rounded(theme == .pixel ? 9 : 0).fill(theme == .pixel ? .page : .accent)
        .overlay { theme.rounded(theme == .pixel ? 9 : 0).strokeBorder(theme == .pixel ? .ink : .page, lineWidth: 2) }
    } else {
      Circle().fill(.white).shadow(color: .black.opacity(shadow > 2 ? 0.25 : 0.13), radius: shadow, y: 1)
    }
  }
}

/// One segment.
public struct Choice<Value: Hashable> {
  var value: Value
  var title: LocalizedStringResource

  public init(_ value: Value, _ title: LocalizedStringResource) {
    self.value = value
    self.title = title
  }
}

/// Two to four choices side by side, four in two lines when the text is large; at accessibility sizes one under another, in a `Card` as rows with a tick.
public struct SegmentedControl<Value: Hashable>: View {
  @Environment(\.theme) private var theme
  @Environment(\.isGrouped) private var isGrouped
  @Environment(\.isInCard) private var isInCard
  @Environment(\.dynamicTypeSize) private var typeSize
  private let options: [Choice<Value>]
  @Binding private var selection: Value

  public init(_ options: [Choice<Value>], selection: Binding<Value>) {
    self.options = options
    _selection = selection
  }

  public var body: some View {
    if isInCard, typeSize.isAccessibilitySize {
      ForEach(options, id: \.value) { option in
        Row(option.title, accessory: .check(option.value == selection)) { selection = option.value }
      }
    } else {
      segments.padding(.vertical, isInCard ? 8 : 0)
    }
  }

  private var segments: some View {
    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 2))
    let isLong = options.count > 3
    return Group {
      if isLong, typeSize > .xLarge, !typeSize.isAccessibilitySize {
        VStack(spacing: 2) {
          ForEach(Array(stride(from: 0, to: options.count, by: 2)), id: \.self) { start in
            HStack(spacing: 2) { buttons(options[start..<min(start + 2, options.count)], isTight: false) }
          }
        }
      } else {
        layout { buttons(options[...], isTight: isLong && !typeSize.isAccessibilitySize) }
      }
    }
    .padding(3)
    .plate(isInCard || (isGrouped && !theme.isGlass) ? .track : .soft, theme.isGlass ? 14 : 8)
  }

  /// `isTight`: four in one line.
  private func buttons(_ options: ArraySlice<Choice<Value>>, isTight: Bool) -> some View {
    let shape = theme.rounded(theme.isGlass ? 12 : 8)
    return ForEach(options, id: \.value) { option in
      let isOn = option.value == selection
      Button {
        selection = option.value
      } label: {
        Words(option.title)
          .textRole(.smallStrong)
          .foregroundStyle(isOn && theme.isDrawn ? .page : .ink)
          .multilineTextAlignment(.center)
          .lineLimit(isTight ? 1 : nil)
          .minimumScaleFactor(isTight ? 0.85 : 1)
          .padding(.vertical, 8)
          .padding(.horizontal, isTight ? 2 : 5)
          .frame(maxWidth: .infinity, minHeight: 38)
          .background {
            if isOn {
              // Inverted, as a chosen line of a terminal.
              if theme.isDrawn { shape.fill(.accent) } else { shape.fill(.raised).shadow(color: .black.opacity(0.13), radius: 2.5, y: 1) }
            }
          }
          .modifier(ChosenOutline(isOn: isOn, shape: shape))
          .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityAddTraits(isOn ? .isSelected : [])
    }
  }
}
