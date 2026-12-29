import SwiftUI

/// Sizes and weights of the prototype. Every one grows with Dynamic Type.
public struct TextRole: Equatable, Sendable {
  var size: CGFloat
  var weight: Font.Weight = .regular
  var style: Font.TextStyle
  /// In shares of the size, as CSS has it.
  var tracking: CGFloat = -0.018
  /// Extra space between lines, in shares of the size.
  var leading: CGFloat = 0
  /// Only for the bars that stay on screen; they show the system's large content viewer instead.
  var limit: CGFloat = .infinity

  /// Title of a page.
  public static func page(_ theme: Theme) -> TextRole {
    TextRole(size: theme.isGlass ? 37 : 34, weight: .bold, style: .largeTitle, tracking: -0.035)
  }
  /// Title of the episode on its own page.
  public static let episode = TextRole(size: 37, weight: .bold, style: .largeTitle, tracking: -0.035)
  /// The same, smaller the longer it is: a title of 150 letters would take seven lines and push the buttons off the first screen.
  static func episode(_ title: String) -> TextRole {
    switch title.count {
    case ..<56: episode
    case ..<96: TextRole(size: 30, weight: .bold, style: .title, tracking: -0.032)
    default: TextRole(size: 25, weight: .bold, style: .title2, tracking: -0.03)
    }
  }
  /// Title of the episode in the player.
  public static let player = TextRole(size: 43, weight: .bold, style: .largeTitle, tracking: -0.035)
  /// Title of an empty state.
  public static let empty = TextRole(size: 25, weight: .bold, style: .title2, tracking: -0.03)
  /// Title of a section or of a sheet.
  public static let section = TextRole(size: 22, weight: .bold, style: .title2, tracking: -0.03)
  /// Title of an episode in a list.
  public static let title = TextRole(size: 20, weight: .semibold, style: .title3, tracking: -0.02)
  /// Name of the chapter in the player.
  public static let chapter = TextRole(size: 19, weight: .medium, style: .title3, tracking: -0.028)
  /// Labels of buttons, names of shows.
  public static let strong = TextRole(size: 17, weight: .semibold, style: .headline)
  public static let body = TextRole(size: 17, style: .body)
  /// Longer text.
  public static let prose = TextRole(size: 17, style: .body, leading: 0.22)
  /// Text under a title, notes, states.
  public static let note = TextRole(size: 14, style: .subheadline, tracking: -0.02, leading: 0.12)
  /// A small label that can be pressed.
  public static let smallStrong = TextRole(size: 14, weight: .semibold, style: .subheadline, tracking: -0.02)
  /// Errors in forms.
  public static let footnote = TextRole(size: 13, style: .footnote, tracking: -0.01)

  static let tab = TextRole(size: 11, weight: .medium, style: .caption2, tracking: 0, limit: 13)
  static let miniTitle = TextRole(size: 15, weight: .semibold, style: .subheadline, tracking: -0.01, limit: 20)
  static let miniNote = TextRole(size: 13, style: .footnote, tracking: -0.01, limit: 17)
  static let rate = TextRole(size: 18, weight: .semibold, style: .body)
  static let notch = TextRole(size: 23, style: .title2)
  static let notchOn = TextRole(size: 23, weight: .semibold, style: .title2)
}

extension View {
  public func textRole(_ role: TextRole) -> some View { modifier(TextRoleModifier(role)) }
}

private struct TextRoleModifier: ViewModifier {
  @Environment(\.theme) private var theme
  @ScaledMetric private var scaled: CGFloat
  private let role: TextRole

  init(_ role: TextRole) {
    self.role = role
    _scaled = ScaledMetric(wrappedValue: role.size, relativeTo: role.style)
  }

  func body(content: Content) -> some View {
    let size = theme.textSize(min(scaled, role.limit), of: role)
    content
      .font(theme.font(size, role.weight))
      .tracking(theme.isDrawn ? 0 : size * role.tracking)
      .lineSpacing(size * role.leading)
  }
}

extension Theme {
  /// Letters of one width need more room, so they are a little smaller.
  func textSize(_ size: CGFloat, of role: TextRole) -> CGFloat {
    switch self {
    case .glass, .classic: size
    case .terminal: size * (role.size > 24 ? 0.78 : role.size > 18 ? 0.86 : role.size > 14 ? 0.91 : 0.96)
    // Narrow, with low small letters.
    case .pixel: size * (role.size > 24 ? 1.16 : role.size > 18 ? 1.2 : 1.24)
    }
  }

  func font(_ size: CGFloat, _ weight: Font.Weight) -> Font {
    switch self {
    case .glass, .classic: .system(size: size, weight: weight)
    case .terminal: .system(size: size, weight: weight, design: .monospaced)
    case .pixel: PixelFont.font(size, isBold: weight != .regular)
    }
  }

  #if canImport(UIKit)
    func uiFont(_ size: CGFloat, _ weight: UIFont.Weight = .regular) -> UIFont {
      switch self {
      case .glass, .classic: .systemFont(ofSize: size, weight: weight)
      case .terminal: .monospacedSystemFont(ofSize: size * 0.88, weight: weight)
      case .pixel: PixelFont.uiFont(size * 1.18, isBold: weight != .regular)
      }
    }
  #endif
}
