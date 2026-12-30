import SwiftUI

/// «Запомнить 1,5× для «Радио-Т»?» over the speed button of `TransportRow`, after the listener has changed the speed.
///
/// It goes by itself after ten seconds, but not for VoiceOver; that is no answer. Only «Больше не спрашивать» is a refusal.
public struct SpeedOffer {
  let show: String
  let rate: Double
  let pitch: Double
  let remember: () -> Void
  let decline: () -> Void
  let dismiss: () -> Void

  /// - Parameters:
  ///   - pitch: in semitones; also named when it is not 0.
  ///   - decline: «Больше не спрашивать».
  ///   - dismiss: no answer: the time is over, or VoiceOver has closed it.
  public init(
    show: String, rate: Double, pitch: Double, remember: @escaping () -> Void, decline: @escaping () -> Void,
    dismiss: @escaping () -> Void
  ) {
    self.show = show
    self.rate = rate
    self.pitch = pitch
    self.remember = remember
    self.decline = decline
    self.dismiss = dismiss
  }

  var question: String {
    pitch == 0
      ? String(localized: "Запомнить \(Format.rate(rate)) для «\(show)»?", bundle: .module)
      : String(localized: "Запомнить \(Format.rate(rate)) и \(Format.pitch(pitch)) для «\(show)»?", bundle: .module)
  }
}

/// On the ink of the bubbles of the player, with a tail down to the speed button.
struct SpeedOfferBubble: View {
  @Environment(\.theme) private var theme
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.isShow) private var isShow
  @AccessibilityFocusState private var isFocused: Bool
  var offer: SpeedOffer
  /// From the left edge.
  var tail: CGFloat
  @State private var bodyWidth: CGFloat = 0

  var body: some View {
    let corner: CGFloat = theme.isDrawn ? 0 : 18
    VStack(alignment: .leading, spacing: 8) {
      Text(verbatim: offer.question).textRole(.strong).fixedSize(horizontal: false, vertical: true)
        .accessibilityFocused($isFocused)
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 8) { buttons }
        VStack(alignment: .leading, spacing: 4) { buttons }
      }
    }
    .foregroundStyle(.page)
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .background {
      theme.rounded(corner).fill(.ink)
        .overlay(alignment: .bottomLeading) {
          BubbleTail().fill(.ink).frame(width: 18, height: 9)
            .offset(x: min(max(tail - 9, corner), max(bodyWidth - corner - 18, corner)), y: 8)
        }
        .onGeometryChange(for: CGFloat.self) {
          $0.size.width
        } action: {
          bodyWidth = $0
        }
    }
    .accessibilityElement(children: .contain)
    .accessibilityAction(.escape, offer.dismiss)
    .task {
      if isShow { return }
      if voiceOver || switchControl {
        isFocused = true
      } else if !typeSize.isAccessibilitySize {
        try? await Task.sleep(for: .seconds(10))
        if !Task.isCancelled { offer.dismiss() }
      }
    }
  }

  @ViewBuilder private var buttons: some View {
    Button(action: offer.remember) {
      Text("Запомнить", bundle: .module).textRole(.smallStrong).foregroundStyle(.ink)
        .padding(.horizontal, 14)
        .frame(minHeight: 40)
        .plate(.page, 12)
        .frame(minHeight: 52)
        .contentShape(.rect)
    }
    .buttonStyle(PressStyle())
    Button(action: offer.decline) {
      Text("Больше не спрашивать", bundle: .module).textRole(.smallStrong).foregroundStyle(.page)
        .padding(.horizontal, 6)
        .frame(minHeight: 52)
        .contentShape(.rect)
    }
    .buttonStyle(PressStyle())
  }
}

/// Below a bubble, pointing down.
struct BubbleTail: Shape {
  func path(in rect: CGRect) -> Path {
    Path { path in
      path.move(to: rect.origin)
      path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
      path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
      path.closeSubpath()
    }
  }
}

/// «Запомнено для «Радио-Т»» with «Забыть», below the wheel of the speed when the show in the player has its own.
public struct SavedSpeedLine: View {
  private let show: String
  private let forget: () -> Void

  public init(show: String, forget: @escaping () -> Void) {
    self.show = show
    self.forget = forget
  }

  public var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 12) {
        note.fixedSize()
        Spacer(minLength: 0)
        button
      }
      VStack(alignment: .leading, spacing: 0) {
        note
        button
      }
    }
  }

  private var note: some View {
    Words(String(localized: "Запомнено для «\(show)»", bundle: .module)).textRole(.note).foregroundStyle(.muted)
  }

  private var button: some View { TextButton(LocalizedStringResource("Забыть", bundle: .module), isSmall: true, action: forget) }
}
