import CoreText
import SwiftUI
import Testing

@testable import DesignSystem

struct DrawnThemeTests {
  @Test func thePixelTypefaceHasTheLettersOfTheInterface() {
    let font = PixelFont.ctFont(17, isBold: false)
    #expect(CTFontCopyFamilyName(font) as String == "Handjet")
    #expect(CTFontCopyFamilyName(PixelFont.ctFont(17, isBold: true)) as String == "Handjet")
    let small = "абвгдеёжзийклмнопрстуфхцчшщъыьэюя"
    let letters = Array((small + small.uppercased() + "0123456789«»–−·%×+,.:?!").utf16)
    var glyphs = [CGGlyph](repeating: 0, count: letters.count)
    #expect(CTFontGetGlyphsForCharacters(font, letters, &glyphs, letters.count))
  }

  @Test func blocksAreHonest() {
    #expect([0, 0.001, 0.5, 0.999, 1].map { BlockBar.filled($0, of: 10) } == [0, 1, 5, 9, 10])
  }

  /// No picture of the pixel theme is empty or a full square.
  @Test(arguments: Icon.Name.allCases) func iconsHavePixels(name: Icon.Name) {
    let art = name.art
    #expect(art.count > (name == .more ? 5 : 14), "\(name)")
    #expect(art.count < art.columns * art.rows * 9 / 10, "\(name)")
  }

  @Test func outlines() {
    let rect = CGRect(x: 0, y: 0, width: 84, height: 48)
    for theme in Theme.allCases {
      #expect(theme.form(Capsule()).path(in: rect).boundingRect.integral == rect, "\(theme)")
      #expect(theme.form(Capsule()).inset(by: 2).path(in: rect).boundingRect.integral == rect.insetBy(dx: 2, dy: 2), "\(theme)")
    }
    #expect(theme(.terminal, holdsTheCornerOf: rect))
    #expect(!theme(.pixel, holdsTheCornerOf: rect))
  }

  @Test(arguments: Theme.allCases) func nothingIsDrawnWhereThereIsNoRoom(theme: Theme) {
    let small = CGRect(x: 0, y: 0, width: 3, height: 3)
    let box = theme.rounded(12).inset(by: 2).path(in: small).boundingRect
    #expect(box.isEmpty || box.isNull)
  }

  private func theme(_ theme: Theme, holdsTheCornerOf rect: CGRect) -> Bool {
    theme.rounded(20).path(in: rect).contains(CGPoint(x: rect.minX + 1, y: rect.minY + 1))
  }

  @Test func theDrawnThemesAreThereOnEverySystem() { #expect(Theme.available.contains(.terminal) && Theme.available.contains(.pixel)) }
}
