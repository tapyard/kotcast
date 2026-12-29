import SwiftUI

/// The color of what can be pressed, of the place in an episode and of what is chosen. `nil` in the environment: that of the theme.
public enum Accent: String, CaseIterable, Codable, Sendable {
  case blue, teal, green, orange, pink, purple

  /// Each is readable on every surface of all themes, in the light and in the dark: `TokenTests`.
  func color(isDark: Bool) -> RGB {
    switch self {
    case .blue: RGB(isDark ? 0x70BAFF : 0x0055B3)
    case .teal: RGB(isDark ? 0x5FD6DC : 0x005F66)
    case .green: RGB(isDark ? 0x7FDD8B : 0x1B6126)
    case .orange: RGB(isDark ? 0xFFB366 : 0x943C00)
    case .pink: RGB(isDark ? 0xFF9CC8 : 0xA8155C)
    case .purple: RGB(isDark ? 0xD3A8FF : 0x7030AE)
    }
  }

  /// How much of it is in the quiet surface under it.
  static func washShare(isDark: Bool) -> Double { isDark ? 0.25 : 0.12 }
}

extension EnvironmentValues {
  @Entry public var accent: Accent?
}
