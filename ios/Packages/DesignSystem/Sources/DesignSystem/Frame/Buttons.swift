import SwiftUI

/// A large button with a label.
public struct ActionButton: View {
  public enum Kind: Sendable {
    /// The main action of a page.
    case primary
    /// Accent on a quiet accent surface.
    case soft
    /// On a quiet surface.
    case plain
    /// On a quiet surface, in red.
    case danger
  }

  @Environment(\.theme) private var theme
  @Environment(\.metrics) private var metrics
  @Environment(\.isAloneOnPage) private var isAloneOnPage
  @Environment(\.isGrouped) private var isGrouped
  @Environment(\.dynamicTypeSize) private var typeSize
  private let title: LocalizedStringResource
  private let icon: Icon.Name?
  private let kind: Kind
  private let isWide: Bool
  private let action: () -> Void

  public init(
    _ title: LocalizedStringResource, icon: Icon.Name? = nil, kind: Kind = .plain, isWide: Bool = false,
    action: @escaping () -> Void
  ) {
    self.title = title
    self.icon = icon
    self.kind = kind
    self.isWide = isWide
    self.action = action
  }

  public var body: some View {
    let (text, surface) = colors
    Button(role: kind == .danger ? .destructive : nil, action: action) {
      Group {
        if typeSize.isAccessibilitySize {
          // The words go before the icon.
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { face }
            label
          }
        } else {
          HStack(spacing: 8) { face }
        }
      }
      .padding(.vertical, 11)
      .padding(.horizontal, 16)
      .frame(maxWidth: isWide || isAloneOnPage && typeSize.isAccessibilitySize ? .infinity : nil, minHeight: 48)
      .foregroundStyle(text)
      .plate(surface, metrics.button, hasShadow: true)
      .contentShape(.rect)
    }
    .buttonStyle(PressStyle())
  }

  @ViewBuilder private var face: some View {
    if let icon { TextIcon(icon, size: 20) }
    label
  }

  private var label: some View { Words(title).textRole(.strong).multilineTextAlignment(.center) }

  private var colors: (Paint, Paint) {
    switch kind {
    case .primary: (.page, theme.isGlass ? .ink : .accent)
    case .soft: (.accent, .wash)
    case .plain: (.ink, .soft)
    // On the grouped page of «Классика» the quiet surface is the page itself.
    case .danger: (.danger, isGrouped && !theme.isGlass ? .panel : .soft)
    }
  }
}

/// A round button inside a page: play, add to the queue, remove.
public struct RoundButton: View {
  @Environment(\.theme) private var theme
  private let icon: Icon.Name
  private let label: LocalizedStringResource
  private let isOn: Bool
  private let isAccent: Bool
  private let isQuiet: Bool
  private let side: CGFloat
  private let action: () -> Void

  /// - Parameters:
  ///   - isOn: the thing the button does is on: it plays, it is in the queue.
  ///   - isAccent: in accent colors whether on or not: the button beside the main one of an episode.
  public init(
    _ icon: Icon.Name, _ label: LocalizedStringResource, isOn: Bool = false, isAccent: Bool = false,
    action: @escaping () -> Void
  ) {
    self.init(icon, label: label, isOn: isOn, isAccent: isAccent, isQuiet: false, action: action)
  }

  /// - Parameter isQuiet: without a surface in «Классика», as in the rows of episodes.
  init(
    _ icon: Icon.Name, label: LocalizedStringResource, isOn: Bool, isAccent: Bool = false, isQuiet: Bool, side: CGFloat = 44,
    action: @escaping () -> Void
  ) {
    self.icon = icon
    self.label = label
    self.isOn = isOn
    self.isAccent = isAccent
    self.isQuiet = isQuiet
    self.side = side
    self.action = action
  }

  public var body: some View {
    let isBare = isQuiet && theme == .classic
    Button(action: action) {
      Icon(icon, size: icon == .close ? 17 : 20)
        .frame(width: side, height: side)
        .foregroundStyle(isOn || isAccent || isBare ? .accent : .ink)
        .plate(isBare ? nil : isOn || isAccent ? .wash : .soft, in: Circle(), isFramed: !isBare)
        .modifier(ChosenOutline(isOn: isOn, shape: theme.form(Circle())))
        .contentShape(.rect)
    }
    .buttonStyle(PressStyle())
    .accessibilityLabel(Text(label))
  }
}

/// A button that looks like accent text: «Добавить», «Изменить», «Вы подписаны».
public struct TextButton: View {
  private let title: LocalizedStringResource
  private let icon: Icon.Name?
  private let isSmall: Bool
  private let action: () -> Void

  public init(
    _ title: LocalizedStringResource, icon: Icon.Name? = nil, isSmall: Bool = false, action: @escaping () -> Void
  ) {
    self.title = title
    self.icon = icon
    self.isSmall = isSmall
    self.action = action
  }

  public var body: some View {
    Button(action: action) {
      HStack(spacing: 8) {
        if let icon { TextIcon(icon, size: 18) }
        Words(title).textRole(isSmall ? .note : .body).multilineTextAlignment(.leading)
      }
      .foregroundStyle(.accent)
      .frame(minHeight: 44)
      .contentShape(.rect)
    }
    .buttonStyle(PressStyle())
  }
}

/// Puts two or three buttons beside each other, and one under another at accessibility sizes.
public struct ButtonPair<Content: View>: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  private let content: Content

  public init(@ViewBuilder content: () -> Content) { self.content = content() }

  public var body: some View {
    let layout =
      typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
    layout { content }
  }
}

extension EnvironmentValues {
  /// The button of an empty page has the whole width before its words break.
  @Entry var isAloneOnPage = false
  /// Side of a button in a bar; larger in the player.
  @Entry var barTarget: CGFloat = 44
}

/// The main action of an episode with a round button beside it. When the words do not fit in one line, the main button
/// takes the whole width and the round one goes below.
public struct MainAction<Main: View, Beside: View>: View {
  private let main: Main
  private let beside: Beside

  /// - Parameters:
  ///   - main: a wide `ActionButton`.
  ///   - beside: a `RoundButton`.
  public init(@ViewBuilder main: () -> Main, @ViewBuilder beside: () -> Beside) {
    self.main = main()
    self.beside = beside()
  }

  public var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 12) {
        main
        beside
      }
      VStack(spacing: 8) {
        main
        beside
      }
    }
  }
}

/// A button of the bar at the top of a page.
public struct BarButton: View {
  @Environment(\.theme) private var theme
  @Environment(\.barTarget) private var side
  private let icon: Icon.Name?
  private let title: LocalizedStringResource
  private let action: () -> Void

  /// - Parameter title: for VoiceOver.
  public init(_ icon: Icon.Name, _ title: LocalizedStringResource, action: @escaping () -> Void) {
    self.icon = icon
    self.title = title
    self.action = action
  }

  /// A button with words, such as «Сохранить».
  public init(_ title: LocalizedStringResource, action: @escaping () -> Void) {
    icon = nil
    self.title = title
    self.action = action
  }

  public var body: some View {
    Button(action: action) {
      Group {
        if let icon {
          Icon(icon).frame(width: side, height: side)
        } else {
          Text(title).textRole(.strong).lineLimit(1).foregroundStyle(.accent)
            .padding(.horizontal, theme.isGlass ? 16 : 7).padding(.vertical, 8).frame(minHeight: side)
        }
      }
      .contentShape(.rect)
    }
    .buttonStyle(PressStyle())
    .accessibilityLabel(Text(title))
    .largeContent(String(localized: title), icon: icon ?? .check)
  }
}

/// The buttons at one side of a bar, in one capsule in «Стекло».
struct BarCluster<Content: View>: View {
  @Environment(\.theme) private var theme
  @ViewBuilder var content: Content

  var body: some View {
    Group(subviews: content) { subviews in
      if !subviews.isEmpty {
        HStack(spacing: 0) { subviews }
          .padding(.horizontal, theme.isGlass && subviews.count > 1 ? 3 : 0)
          .foregroundStyle(theme.isGlass ? .ink : .accent)
          .modifier(Floating(shape: Capsule(), isInteractive: true))
      }
    }
  }
}
