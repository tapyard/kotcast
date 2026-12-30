import SwiftUI

/// The wheel of speeds with «Обычная скорость» below it. The speed changes while the wheel turns.
public struct SpeedWheel: View {
  nonisolated static let rates: [Double] = (5...30).map { Double($0) / 10 }

  nonisolated static func index(of rate: Double) -> Int {
    min(max(Int((rate * 10).rounded()) - 5, 0), rates.count - 1)
  }

  @Environment(\.theme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.isShow) private var isShow
  @ScaledMetric(relativeTo: .title2) private var notch: CGFloat = 46
  @Binding private var rate: Double
  @State private var stop: Int?

  public init(rate: Binding<Double>) {
    _rate = rate
    _stop = State(initialValue: Self.index(of: rate.wrappedValue))
  }

  public var body: some View {
    VStack(spacing: 16) {
      wheel
      ActionButton(LocalizedStringResource("Обычная скорость", bundle: .module), isWide: true) { turn(to: 1) }
    }
    .onChange(of: rate) { if stop != Self.index(of: rate) { turn(to: rate) } }
    .sensoryFeedback(.selection, trigger: stop) { _, _ in !isShow }
  }

  private var wheel: some View {
    let current = stop ?? Self.index(of: rate)
    return ScrollView(showsIndicators: false) {
      LazyVStack(spacing: 0) {
        ForEach(Self.rates.indices, id: \.self) { index in
          Button {
            turn(to: Self.rates[index])
          } label: {
            Text(verbatim: Format.rate(Self.rates[index]))
              .textRole(index == current ? .notchOn : .notch)
              .monospacedDigit()
              .foregroundStyle(index == current ? .ink : .muted)
              .frame(maxWidth: .infinity)
              .frame(height: notch)
              .contentShape(.rect)
          }
          .buttonStyle(.plain)
          .visualEffect { [notch] content, geometry in
            let middle = geometry.frame(in: .named("wheel")).midY
            let away = (middle - notch * 2.5) / notch
            let share = min(abs(away), 3)
            return
              content
              .scaleEffect(1 - share * 0.06)
              .rotation3DEffect(.degrees(min(max(-away * 22, -66), 66)), axis: (1, 0, 0), perspective: 0.3)
              .opacity(1 - share * 0.27)
          }
        }
      }
      .scrollTargetLayout()
    }
    .contentMargins(.vertical, notch * 2, for: .scrollContent)
    .scrollTargetBehavior(.viewAligned)
    .scrollPosition(id: $stop)
    .coordinateSpace(.named("wheel"))
    .frame(height: notch * 5)
    .background {
      Color.clear.frame(height: notch).plate(.soft, theme.isGlass ? 14 : 8)
    }
    .onChange(of: stop) {
      if let stop, Self.rates[stop] != rate { rate = Self.rates[stop] }
    }
    // The margins of the content make the frame of the scroll view for VoiceOver larger than the screen.
    .accessibilityHidden(true)
    .overlay {
      Color.clear
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel(Text("Скорость", bundle: .module))
        .accessibilityValue(Text(verbatim: Format.rate(rate)))
        .accessibilityAdjustableAction { direction in
          let index = Self.index(of: rate) + (direction == .increment ? 1 : -1)
          if Self.rates.indices.contains(index) { turn(to: Self.rates[index]) }
        }
    }
  }

  private func turn(to rate: Double) {
    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { stop = Self.index(of: rate) }
  }
}
