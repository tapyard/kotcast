import SwiftUI

/// The look of the whole app. It changes shapes and layout, not only colors.
public enum Theme: String, CaseIterable, Codable, Sendable {
  /// Liquid Glass; iOS 26 and later.
  case glass
  case classic
  /// Phosphor on black or ink on paper: one width of letters, frames of lines, blocks.
  case terminal
  /// Letters, icons and corners on a grid of pixels, hard shadows.
  case pixel

  public static var available: [Theme] {
    if #available(iOS 26, macOS 26, *) { [.glass, .classic, .terminal, .pixel] } else { [.classic, .terminal, .pixel] }
  }

  public static var standard: Theme { available[0] }

  /// Bars and buttons float over the page. In the others they are drawn by the app and lie at its edges.
  var isGlass: Bool { self == .glass }
  /// Every outline is drawn with lines or pixels, nothing is round or soft.
  var isDrawn: Bool { self == .terminal || self == .pixel }
  /// The timeline is made of bars as high as the sound.
  var hasSoundBars: Bool { self == .glass || self == .pixel }
}

extension EnvironmentValues {
  @Entry public var theme = Theme.standard
}
