import SwiftUI
import Testing

@testable import DesignSystem

struct TokenTests {
  static let palettes = Theme.allCases.flatMap { theme in
    [false, true].flatMap { dark in
      [false, true].flatMap { contrast in
        [false, true].flatMap { sheet in
          ([nil] + Accent.allCases).map { Palette(theme: theme, isDark: dark, isHighContrast: contrast, isInSheet: sheet, accent: $0) }
        }
      }
    }
  }

  /// Text on every surface it is put on.
  @Test(arguments: palettes)
  func textIsReadable(palette: Palette) {
    let pairs: [(Paint.Name, [Paint.Name])] = [
      (.ink, [.page, .soft, .panel, .chrome, .wash, .track, .raised]),
      (.muted, [.page, .soft, .panel, .chrome]),
      (.sub, [.page, .soft, .panel]),
      (.accent, [.page, .soft, .panel, .chrome, .wash]),
      (.danger, [.page, .soft, .panel]),
      (.page, [.ink, .accent]),
      (.ink, [.paper, .hit, .chosenHit]),
      (.gold, [.paper]),
    ]
    // Found words in a phrase that was heard already.
    let own: [(Paint.Name, [Paint.Name])] = palette.theme.isDrawn ? [(.muted, [.hit, .chosenHit])] : []
    for (text, surfaces) in pairs + own {
      for surface in surfaces {
        #expect(palette[text].contrast(with: palette[surface]) >= 4.5, "\(text) on \(surface)")
      }
    }
  }

  @Test(arguments: palettes)
  func heardStandsOutFromLoadedAndMissing(palette: Palette) {
    #expect(palette[.accent].contrast(with: palette[.loaded]) >= 1.5)
    #expect(palette[.loaded].contrast(with: palette[.missing]) >= 1.5)
    if palette.isHighContrast { #expect(palette[.loaded].contrast(with: palette[.page]) >= 3) }
  }

  /// In dark as in light the raised half is the chosen one.
  @Test(arguments: palettes)
  func chosenSegmentIsLighterThanItsTrack(palette: Palette) {
    for track in [Paint.Name.track, .soft] {
      #expect(palette[.raised].luminance > palette[track].luminance)
      if palette.isDark { #expect(palette[.raised].contrast(with: palette[track]) >= 2) }
    }
  }

  @Test func quietSurfaceIsSeenOnADarkSheet() {
    let sheet = Palette(theme: .classic, isDark: true, isInSheet: true)
    #expect(sheet[.soft].contrast(with: sheet[.panel]) >= 1.37)
  }

  @Test(arguments: [(1, 3, 1), (0.62, 3, 2.0 / 3), (0.62, 2, 0.5), (0.1, 3, 1.0 / 3)] as [(CGFloat, CGFloat, CGFloat)])
  func linesAreWholePixels(width: CGFloat, scale: CGFloat, result: CGFloat) {
    #expect(abs(RowLine.rounded(width, scale: scale) - result) < 0.001)
  }

  @Test func contrastIsThatOfWCAG() {
    #expect(abs(RGB(0x000000).contrast(with: RGB(0xFFFFFF)) - 21) < 0.01)
  }

  @Test(arguments: Icon.Name.allCases)
  func iconFitsItsBox(name: Icon.Name) {
    let side: CGFloat = name == .skipBack || name == .skipForward ? 44 : 24
    let box = Path(svg: name.svg).boundingRect
    #expect(box.width > 0)
    #expect(CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: -0.5, dy: -0.5).contains(box))
  }

  @Test func arcsBendTheRightWay() {
    // A half circle to the right of the line from top to bottom, then one to the left.
    #expect(Path(svg: "M0 0a5 5 0 0 1 0 10").boundingRect.maxX > 4.9)
    #expect(Path(svg: "M0 0a5 5 0 0 0 0 10").boundingRect.minX < -4.9)
  }
}
