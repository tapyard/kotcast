import CoreText
import SwiftUI

#if canImport(UIKit)
  import UIKit
#endif

/// Handjet, under the SIL Open Font License (`Resources/Handjet-OFL.txt`): letters of square elements, with all of Cyrillic, and a zero
/// changed here (see that file). What it does not have the system draws.
enum PixelFont {
  static func font(_ size: CGFloat, isBold: Bool) -> Font { Font(ctFont(size, isBold: isBold)) }

  #if canImport(UIKit)
    static func uiFont(_ size: CGFloat, isBold: Bool) -> UIFont { ctFont(size, isBold: isBold) as UIFont }
  #endif

  static func ctFont(_ size: CGFloat, isBold: Bool) -> CTFont {
    guard let descriptor = isBold ? bold : regular else {
      return CTFontCreateUIFontForLanguage(isBold ? .emphasizedSystem : .system, size, nil) ?? CTFontCreateWithName("Menlo" as CFString, size, nil)
    }
    return CTFontCreateWithFontDescriptor(descriptor, size, nil)
  }

  // Descriptors never change once they are made, and Core Text reads them from any thread.
  nonisolated(unsafe) private static let regular = descriptor(weight: 460)
  nonisolated(unsafe) private static let bold = descriptor(weight: 660)

  private static func descriptor(weight: Int) -> CTFontDescriptor? {
    guard let url = Bundle.module.url(forResource: "Handjet", withExtension: "ttf"),
      let all = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor], let first = all.first
    else { return nil }
    // `wght`
    return CTFontDescriptorCreateCopyWithVariation(first, 0x7767_6874 as CFNumber, CGFloat(weight))
  }
}
