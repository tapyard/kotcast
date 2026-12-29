import SwiftUI

/// The named colors of the prototype. Use them as styles: `.foregroundStyle(.muted)`, `.background(.page)`.
/// They follow the theme, light and dark, and Increase Contrast by themselves.
public struct Paint: ShapeStyle, Sendable {
  enum Name: CaseIterable {
    case ink, page, muted, sub, line, soft, accent, wash, danger, chrome, loaded, missing, panel, grouped, track, raised, frame, shade
    case paper, gold, hit, chosenHit
  }

  let name: Name

  public func resolve(in environment: EnvironmentValues) -> Color.Resolved {
    environment.palette[name].resolved
  }
}

extension ShapeStyle where Self == Paint {
  /// Main text and glyphs.
  public static var ink: Paint { Paint(name: .ink) }
  /// Background of a page.
  public static var page: Paint { Paint(name: .page) }
  /// Secondary text.
  public static var muted: Paint { Paint(name: .muted) }
  /// Text of states, a little stronger than `muted`.
  public static var sub: Paint { Paint(name: .sub) }
  /// Lines between rows and at the edges of bars.
  public static var line: Paint { Paint(name: .line) }
  /// Quiet surfaces: cards, fields, round buttons.
  public static var soft: Paint { Paint(name: .soft) }
  public static var accent: Paint { Paint(name: .accent) }
  /// Quiet accent surface, always under `accent`.
  public static var wash: Paint { Paint(name: .wash) }
  public static var danger: Paint { Paint(name: .danger) }
  /// Opaque or nearly opaque surface of bars.
  public static var chrome: Paint { Paint(name: .chrome) }
  /// Timeline: on the phone, not heard yet.
  public static var loaded: Paint { Paint(name: .loaded) }
  /// Timeline: not on the phone.
  public static var missing: Paint { Paint(name: .missing) }
  /// Cards on a grouped page, sheets, the chosen segment.
  public static var panel: Paint { Paint(name: .panel) }
  /// Under a fragment that was saved into a note.
  public static var paper: Paint { Paint(name: .paper) }
  /// The mark of a note, on `paper`.
  public static var gold: Paint { Paint(name: .gold) }
  /// Under words that were found, and under the one that was gone to.
  public static var hit: Paint { Paint(name: .hit) }
  static var chosenHit: Paint { Paint(name: .chosenHit) }
  /// Page under cards in «Классика».
  static var grouped: Paint { Paint(name: .grouped) }
  /// Around buttons and cards in «Терминал» and «Пиксель-арт».
  static var frame: Paint { Paint(name: .frame) }
  /// The hard shadow of «Пиксель-арт».
  static var shade: Paint { Paint(name: .shade) }
  /// Under the segments of a control on a card or on a grouped page.
  static var track: Paint { Paint(name: .track) }
  /// The chosen segment: always lighter than what is under it.
  static var raised: Paint { Paint(name: .raised) }
}

struct RGB: Equatable, Sendable {
  var red, green, blue: Double

  init(_ hex: UInt32) {
    red = Double(hex >> 16 & 0xFF) / 255
    green = Double(hex >> 8 & 0xFF) / 255
    blue = Double(hex & 0xFF) / 255
  }

  func mixed(with other: RGB, _ share: Double) -> RGB {
    var new = self
    new.red += (other.red - red) * share
    new.green += (other.green - green) * share
    new.blue += (other.blue - blue) * share
    return new
  }

  var resolved: Color.Resolved {
    Color.Resolved(red: Float(red), green: Float(green), blue: Float(blue))
  }

  var luminance: Double {
    func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
  }

  func contrast(with other: RGB) -> Double {
    let (a, b) = (luminance, other.luminance)
    return (max(a, b) + 0.05) / (min(a, b) + 0.05)
  }
}

struct Palette: Equatable, Sendable {
  var theme: Theme
  var isDark: Bool
  var isHighContrast = false
  var isInSheet = false
  var accent: Accent?

  /// Values of the prototype's CSS variables, after its last overrides.
  subscript(name: Paint.Name) -> RGB {
    if isHighContrast {
      switch name {
      case .muted, .sub: return Palette(theme: theme, isDark: isDark)[.ink]
      case .line: return Palette(theme: theme, isDark: isDark)[.muted]
      case .frame where theme.isDrawn: return Palette(theme: theme, isDark: isDark)[theme == .pixel && !isDark ? .ink : .muted]
      case .loaded where !isDark: return RGB(theme == .terminal ? 0x737860 : 0x7C7F9A)
      default: break
      }
    }
    if let accent {
      let color = accent.color(isDark: isDark)
      if name == .accent { return color }
      if name == .wash { return self[.page].mixed(with: color, Accent.washShare(isDark: isDark)) }
    }
    if theme.isDrawn { return Self.drawn(name, isPixel: theme == .pixel, isDark: isDark) }
    let classic = theme == .classic
    // On the raised panel of a dark sheet the quiet surface of the pages could not be seen.
    if name == .soft, isInSheet, classic, isDark { return RGB(0x343540) }
    return switch name {
    case .ink: RGB(isDark ? 0xFAFAFE : 0x13141B)
    case .page: RGB(isDark ? (classic ? 0x000000 : 0x101015) : 0xFFFFFF)
    case .muted: RGB(isDark ? 0xBCBCCA : 0x595C69)
    case .sub: RGB(isDark ? 0xCECEDA : 0x505462)
    case .line, .frame, .shade: RGB(isDark ? 0x343540 : 0xDFE0E7)
    case .soft: RGB(isDark ? (classic ? 0x252528 : 0x23242D) : (classic ? 0xEEEEF3 : 0xF1F2F6))
    case .accent: RGB(isDark ? (classic ? 0x70BAFF : 0xB4AFFF) : (classic ? 0x0057B8 : 0x4843C6))
    case .wash: RGB(isDark ? (classic ? 0x102946 : 0x323054) : (classic ? 0xE4EFFE : 0xEAEAFF))
    case .grouped: isDark || !classic ? self[.page] : self[.soft]
    case .track: RGB(isDark ? 0x343540 : 0xDFE0E7)
    case .raised: RGB(isDark ? 0x636472 : 0xFFFFFF)
    case .danger: RGB(isDark ? 0xFF8E95 : 0xBF2636)
    case .chrome: RGB(isDark ? (classic ? 0x19191B : 0x25252E) : (classic ? 0xF9F9F9 : 0xFFFFFF))
    case .loaded: RGB(isDark ? 0x8586A3 : 0x9699B4)
    case .missing: RGB(isDark ? 0x40414F : 0xDFE0E8)
    case .paper: RGB(isDark ? 0x5C4515 : 0xFFEFB4)
    case .gold: RGB(isDark ? 0xFFDA72 : 0x855100)
    // The words keep their color: the yellow of the light theme would hide them in the dark.
    case .hit: RGB(isDark ? 0x6E5200 : 0xFFDF80)
    case .chosenHit: RGB(isDark ? 0x9A5B00 : 0xFFB52E)
    case .panel: RGB(isDark ? (classic ? 0x1C1C1E : 0x101015) : 0xFFFFFF)
    }
  }
}

extension EnvironmentValues {
  @Entry var isInSheet = false

  var palette: Palette {
    Palette(
      theme: theme, isDark: colorScheme == .dark, isHighContrast: colorSchemeContrast == .increased,
      isInSheet: isInSheet, accent: accent)
  }
}
