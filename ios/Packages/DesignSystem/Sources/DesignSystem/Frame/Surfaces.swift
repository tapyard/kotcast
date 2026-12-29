import SwiftUI

/// The surface of floating bars and buttons in «Стекло». «Классика» has none: its buttons are plain.
struct Floating<S: InsettableShape>: ViewModifier {
  @Environment(\.theme) private var theme
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.hairline) private var hairline
  var shape: S
  var isInteractive = false

  func body(content: Content) -> some View {
    if !theme.isGlass {
      content
    } else if #available(iOS 26, macOS 26, *), !reduceTransparency {
      content.glassEffect(isInteractive ? .regular.interactive() : .regular, in: shape)
    } else {
      content
        .background(.chrome, in: shape)
        .overlay { shape.strokeBorder(.line, lineWidth: hairline) }
    }
  }
}

struct PressStyle: ButtonStyle {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.isEnabled) private var isEnabled
  /// A disabled button is paler, unless it draws that itself.
  var isDimmed = true

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .opacity(!isEnabled && isDimmed ? 0.55 : configuration.isPressed ? 0.62 : 1)
      .scaleEffect(configuration.isPressed && !reduceMotion ? 0.976 : 1)
      .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
  }
}

extension View {
  /// Text and lines of a page or a sheet that starts a new presentation.
  func surface(_ paint: Paint) -> some View {
    foregroundStyle(.ink).tint(Paint(name: .accent)).background(paint)
  }

  @ViewBuilder func largeContent(_ title: String, icon: Icon.Name) -> some View {
    #if os(iOS)
      accessibilityShowsLargeContentViewer {
        Icon(icon, size: 48)
        Text(verbatim: title)
      }
    #else
      self
    #endif
  }
}
