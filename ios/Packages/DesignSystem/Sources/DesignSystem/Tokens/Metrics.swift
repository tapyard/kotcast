import SwiftUI

/// Distances and radii of the prototype.
public struct Metrics: Equatable, Sendable {
  /// Side margins of a page and of a sheet.
  public var margin: CGFloat
  /// Side margins of the player.
  public var playerMargin: CGFloat = 24
  /// Corners of cards and fields.
  var card: CGFloat
  /// Corners of a sheet.
  var sheet: CGFloat
  var button: CGFloat
  /// Corners of a cover, in shares of its side.
  var cover: CGFloat

  init(_ theme: Theme) {
    switch theme {
    case .glass: (margin, card, sheet, button, cover) = (21, 23, 34, 32, 0.19)
    case .classic: (margin, card, sheet, button, cover) = (17, 12, 16, 11, 0.12)
    case .terminal: (margin, card, sheet, button, cover) = (17, 0, 0, 0, 0)
    case .pixel: (margin, card, sheet, button, cover) = (17, 12, 20, 12, 0.14)
    }
  }
}

extension EnvironmentValues {
  public var metrics: Metrics { Metrics(theme) }
  /// One physical pixel.
  var hairline: CGFloat { 1 / max(displayScale, 1) }
}

/// A line between rows or at the edge of a bar.
struct Hairline: View {
  @Environment(\.hairline) private var thinnest
  @Environment(\.theme) private var theme
  var axis = Axis.horizontal

  private var hairline: CGFloat { theme == .pixel ? 2 : theme == .terminal ? 1 : thinnest }

  var body: some View {
    Rectangle().fill(theme.isDrawn ? .frame : .line)
      .frame(width: axis == .vertical ? hairline : nil, height: axis == .horizontal ? hairline : nil)
      .accessibilityHidden(true)
  }
}

/// A line between two rows, stronger than the edge of a bar.
struct RowLine: View {
  @Environment(\.displayScale) private var scale
  @Environment(\.theme) private var theme
  var width: CGFloat = 1

  var body: some View {
    Group {
      switch theme {
      case .glass, .classic: Rectangle().fill(.line).frame(height: Self.rounded(width, scale: scale))
      case .terminal: Dashes(dash: 5, gap: 3).fill(.line).frame(height: 1)
      case .pixel: Dashes(dash: 2, gap: 4).fill(.frame).frame(height: 2)
      }
    }
    .accessibilityHidden(true)
  }

  /// Whole pixels, at least one.
  nonisolated static func rounded(_ width: CGFloat, scale: CGFloat) -> CGFloat {
    max((width * scale).rounded(), 1) / max(scale, 1)
  }
}

/// Increase Contrast: the chosen control also gets an outline.
struct ChosenOutline<S: InsettableShape>: ViewModifier {
  @Environment(\.colorSchemeContrast) private var contrast
  var isOn: Bool
  var shape: S

  func body(content: Content) -> some View {
    content.overlay {
      if isOn, contrast == .increased { shape.strokeBorder(.accent, lineWidth: 1) }
    }
  }
}

/// ┄┄┄
private struct Dashes: Shape {
  var dash: CGFloat
  var gap: CGFloat

  func path(in rect: CGRect) -> Path {
    Path { path in
      for x in stride(from: rect.minX, to: rect.maxX, by: dash + gap) {
        path.addRect(CGRect(x: x, y: rect.minY, width: min(dash, rect.maxX - x), height: rect.height))
      }
    }
  }
}
