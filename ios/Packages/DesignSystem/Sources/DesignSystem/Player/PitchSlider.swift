import SwiftUI

/// «Высота голоса» below the wheel of the speed: −3…+3 semitones in halves, 0 in the middle, a tap on «0» below it goes back there.
///
/// The value is told while the finger moves, the end of it is the time to keep it; the screen keeps its own copy, as for `EqualizerSliders`.
public struct PitchSlider: View {
  public static let limit = 3.0
  @Environment(\.dynamicTypeSize) private var typeSize
  private let semitones: Double
  private let changed: (Double) -> Void
  private let ended: () -> Void

  /// - Parameters:
  ///   - changed: the new value, in halves of a semitone.
  ///   - ended: the finger has left it, or «0» was pressed.
  public init(semitones: Double, changed: @escaping (Double) -> Void, ended: @escaping () -> Void) {
    self.semitones = semitones
    self.changed = changed
    self.ended = ended
  }

  public var body: some View {
    let isAX = typeSize.isAccessibilitySize
    VStack(alignment: .leading, spacing: 4) {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 12) {
          title
          Spacer(minLength: 0)
          value
        }
        VStack(alignment: .leading, spacing: 2) {
          title
          value
        }
      }
      .accessibilityHidden(true)
      BandSlider(
        name: String(localized: "Высота голоса", bundle: .module), gain: semitones, isUpright: false, limit: Self.limit, step: 0.5,
        spoken: { $0 == 0 ? String(localized: "Без изменений", bundle: .module) : Format.pitch($0) }, ended: ended, changed: changed
      )
      .frame(height: 52)
      HStack(spacing: 0) {
        if !isAX { edge("Ниже") }
        Spacer(minLength: 0)
        reset
        Spacer(minLength: 0)
        if !isAX { edge("Выше") }
      }
      .padding(.top, -8)
    }
  }

  private var title: some View {
    Words(LocalizedStringResource("Высота голоса", bundle: .module)).textRole(.body)
  }

  private var value: some View {
    Group {
      if semitones == 0 {
        Text("Без изменений", bundle: .module).foregroundStyle(.muted)
      } else {
        Text(verbatim: Format.pitch(semitones)).foregroundStyle(.ink)
      }
    }
    .textRole(.body).monospacedDigit().lineLimit(1)
  }

  private func edge(_ text: LocalizedStringResource) -> some View {
    Text(text).textRole(.note).foregroundStyle(.muted).accessibilityHidden(true)
  }

  private var reset: some View {
    Button {
      guard semitones != 0 else { return }
      changed(0)
      ended()
    } label: {
      Text(verbatim: Format.gain(0)).textRole(.smallStrong).foregroundStyle(semitones == 0 ? .muted : .accent)
        .frame(width: 44, height: 44)
        .contentShape(.rect)
    }
    .buttonStyle(PressStyle())
    .accessibilityLabel(Text("Сбросить высоту голоса", bundle: .module))
  }
}
