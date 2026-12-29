import SwiftUI

/// Light or dark; `nil` where one is asked for: as the iPhone has it.
public enum Appearance: String, CaseIterable, Codable, Sendable {
  case light, dark
}

extension View {
  /// For the whole window, with its sheets and those of the system. `preferredColorScheme` leaves an open sheet as it was when it goes back to `nil`.
  public func appearance(_ appearance: Appearance?) -> some View {
    #if canImport(UIKit)
      background(WindowAppearance(style: appearance == .light ? .light : appearance == .dark ? .dark : .unspecified).accessibilityHidden(true))
    #else
      self
    #endif
  }
}

#if canImport(UIKit)
  private struct WindowAppearance: UIViewRepresentable {
    var style: UIUserInterfaceStyle

    func makeUIView(context: Context) -> Probe {
      let view = Probe()
      view.isUserInteractionEnabled = false
      return view
    }

    func updateUIView(_ view: Probe, context: Context) { view.style = style }

    /// Knows its window before the first picture of it is drawn.
    final class Probe: UIView {
      var style = UIUserInterfaceStyle.unspecified { didSet { apply() } }

      override func didMoveToWindow() {
        super.didMoveToWindow()
        apply()
      }

      private func apply() {
        guard let window, window.overrideUserInterfaceStyle != style else { return }
        window.overrideUserInterfaceStyle = style
      }
    }
  }
#endif
