import SwiftUI

/// One slider for each band of the sound, −12…+12 dB in whole steps: side by side, at accessibility sizes one below the other. In a `Card`.
///
/// The gains are told while the finger moves; the end of it is the time to save them.
public struct EqualizerSliders: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  private let bands: [Double]
  private let gains: [Double]
  private let changed: ([Double]) -> Void
  private let ended: () -> Void

  /// - Parameters:
  ///   - bands: the middle of each, in hertz.
  ///   - gains: in decibels, one for each band; halves are shown as they are.
  ///   - changed: gets all gains, one of them new.
  ///   - ended: the finger has left the slider that it moved.
  public init(_ bands: [Double], gains: [Double], changed: @escaping ([Double]) -> Void, ended: @escaping () -> Void) {
    self.bands = bands
    self.gains = bands.indices.map { gains.indices.contains($0) ? gains[$0] : 0 }
    self.changed = changed
    self.ended = ended
  }

  public var body: some View {
    if typeSize.isAccessibilitySize {
      ForEach(bands.indices, id: \.self) { band in
        VStack(spacing: 0) {
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
              Text(verbatim: Format.frequency(bands[band])).frame(maxWidth: .infinity, alignment: .leading)
              value(band)
            }
            VStack(alignment: .leading) {
              Text(verbatim: Format.frequency(bands[band]))
              value(band)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
          }
          .textRole(.body)
          .lineLimit(1)
          .accessibilityHidden(true)
          slider(band, isUpright: false).frame(height: 52)
        }
        .padding(.top, 13)
        .padding(.bottom, 6)
      }
    } else {
      VStack(spacing: 5) {
        columns { value($0).textRole(.smallStrong) }.accessibilityHidden(true)
        columns { slider($0, isUpright: true).frame(maxWidth: 44) }
          .frame(height: 206)
          .background { RowLine() }
        // The unit below the number.
        columns { Text(verbatim: Format.frequency(bands[$0]).replacing("\u{A0}", with: "\n")).textRole(.note).foregroundStyle(.muted) }
          .accessibilityHidden(true)
      }
      .multilineTextAlignment(.center)
      .minimumScaleFactor(0.7)
      .padding(.vertical, 14)
    }
  }

  private func columns<Column: View>(@ViewBuilder _ column: @escaping (Int) -> Column) -> some View {
    HStack(spacing: 0) { ForEach(bands.indices, id: \.self) { column($0).frame(maxWidth: .infinity) } }
  }

  private func value(_ band: Int) -> some View {
    Text(verbatim: Format.gain(gains[band])).monospacedDigit().lineLimit(1).foregroundStyle(gains[band] == 0 ? .muted : .ink)
  }

  private func slider(_ band: Int, isUpright: Bool) -> some View {
    BandSlider(name: Format.frequency(bands[band]), gain: gains[band], isUpright: isUpright, ended: ended) { gain in
      var gains = gains
      gains[band] = gain
      changed(gains)
    }
  }
}

/// One line with a knob, filled from 0 to the gain: upright in the equalizer, lying for «Высота голоса».
struct BandSlider: View {
  @Environment(\.theme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  nonisolated private static let knob: CGFloat = 26
  var name: String
  var gain: Double
  var isUpright: Bool
  /// Each way from 0, and its steps.
  var limit = GainScale.limit
  var step = 1.0
  /// For VoiceOver.
  var spoken: (Double) -> String = { Format.decibels($0) }
  var ended: () -> Void
  var changed: (Double) -> Void
  /// While a finger is on it.
  @State private var hold: GainScale.Hold?
  /// How often a finger has moved it: a preset moves it without a tick.
  @State private var ticks = 0

  var body: some View {
    GeometryReader { area in
      let scale = GainScale(length: (isUpright ? area.size.height : area.size.width) - Self.knob, limit: limit, step: step)
      let (zero, end) = (scale.place(of: 0), scale.place(of: gain))
      ZStack {
        theme.form(Capsule()).fill(.missing).frame(width: isUpright ? 5 : nil, height: isUpright ? nil : 5)
          .padding(isUpright ? .vertical : .horizontal, Self.knob / 2 - 2)
        if !isUpright { Rectangle().fill(.loaded).frame(width: 2, height: 22) }
        theme.form(Capsule()).fill(.accent).frame(width: isUpright ? 5 : abs(end - zero), height: isUpright ? abs(end - zero) : 5)
          .position(point((zero + end) / 2, in: area.size))
        Knob(shadow: 2.5).frame(width: Self.knob, height: Self.knob).position(point(end, in: area.size))
      }
      .contentShape(.rect)
      .modifier(
        Grip(isUpright: isUpright) { start, now in
          // From the lowest gain.
          func along(_ point: CGPoint) -> CGFloat { (isUpright ? area.size.height - point.y : point.x) - Self.knob / 2 }
          var hold = hold ?? scale.hold(at: along(start), gain: gain, reach: Self.knob / 2 + 4)
          let new = hold.move(to: along(now), on: scale)
          self.hold = hold
          if let new {
            ticks += 1
            changed(new)
          }
        } ended: {
          letGo()
        })
    }
    .animation(reduceMotion || hold != nil ? nil : .easeOut(duration: 0.18), value: gain)
    .sensoryFeedback(.selection, trigger: ticks)
    .onDisappear(perform: letGo)
    .accessibilityElement()
    .accessibilityLabel(Text(verbatim: name))
    .accessibilityValue(Text(verbatim: spoken(gain)))
    .accessibilityAdjustableAction { direction in
      let new = GainScale(length: 0, limit: limit, step: step).gain(gain, movedBy: direction == .increment ? 1 : -1)
      guard new != gain else { return }
      changed(new)
      ended()
    }
  }

  private func letGo() {
    let hasMoved = hold?.hasMoved == true
    hold = nil
    if hasMoved { ended() }
  }

  private func point(_ place: CGFloat, in size: CGSize) -> CGPoint {
    isUpright ? CGPoint(x: size.width / 2, y: size.height - Self.knob / 2 - place) : CGPoint(x: Self.knob / 2 + place, y: size.height / 2)
  }
}

/// An upright slider takes the finger as it comes down: the page would scroll the same way. A lying one takes a tap and a drag along it;
/// across it the page scrolls.
private struct Grip: ViewModifier {
  var isUpright: Bool
  /// Where the finger came down, and where it is.
  var moved: (CGPoint, CGPoint) -> Void
  /// Also when the system has taken the touch away; perhaps twice.
  var ended: () -> Void
  @GestureState private var isHeld = false

  func body(content: Content) -> some View {
    Group {
      if isUpright {
        content
          .highPriorityGesture(
            DragGesture(minimumDistance: 0)
              .updating($isHeld) { _, isHeld, _ in isHeld = true }
              .onChanged { moved($0.startLocation, $0.location) }
              .onEnded { _ in ended() }
          )
          // Without `onEnded` the system has cancelled the touch.
          .onChange(of: isHeld) { if !isHeld { ended() } }
      } else {
        content
          .onTapGesture {
            moved($0, $0)
            ended()
          }
          .onPan(.horizontal) {
            moved(CGPoint(x: $0.location.x - $0.translation.width, y: $0.location.y - $0.translation.height), $0.location)
          } ended: { _ in
            ended()
          }
      }
    }
    #if canImport(UIKit)
      // A finger that moves a slider does not go back.
      .background { SwipeBackBarrier() }
    #endif
  }
}

/// Where a gain stands on the line, and what a finger there means: −12…+12 in whole steps, or another range of steps around 0.
struct GainScale {
  static let limit = 12.0
  /// From the lowest gain to the highest.
  var length: CGFloat
  /// Each way from 0.
  var limit = 12.0
  var step = 1.0

  func place(of gain: Double) -> CGFloat { CGFloat((gain + limit) / (2 * limit)) * length }

  /// On a step.
  func gain(at place: CGFloat) -> Double {
    length > 0 ? valid(((Double(place / length) * 2 * limit - limit) / step).rounded() * step) : 0
  }

  /// By steps; one between two goes to the next step first.
  func gain(_ gain: Double, movedBy steps: Int) -> Double {
    steps == 0 ? gain : valid(((gain / step).rounded(steps > 0 ? .down : .up) + Double(steps)) * step)
  }

  /// By whole decibels.
  static func gain(_ gain: Double, movedBy steps: Int) -> Double { GainScale(length: 0).gain(gain, movedBy: steps) }

  private func valid(_ gain: Double) -> Double { min(max(gain, -limit), limit) }

  /// A finger on the knob takes it along and does not move it by a mere touch; anywhere else on the line the knob comes to the finger.
  func hold(at place: CGFloat, gain: Double, reach: CGFloat) -> Hold {
    Hold(knob: abs(self.place(of: gain) - place) <= reach ? (gain, place) : nil, gain: gain)
  }

  struct Hold {
    /// What the knob showed when it was taken, and where the finger was.
    fileprivate let knob: (gain: Double, finger: CGFloat)?
    fileprivate var gain: Double
    fileprivate(set) var hasMoved = false

    /// `nil`: still the same.
    mutating func move(to place: CGFloat, on scale: GainScale) -> Double? {
      let new =
        if let knob {
          scale.gain(knob.gain, movedBy: Int(((place - knob.finger) / max(scale.place(of: scale.step) - scale.place(of: 0), 1)).rounded()))
        } else {
          scale.gain(at: place)
        }
      guard new != gain else { return nil }
      (gain, hasMoved) = (new, true)
      return new
    }
  }
}

/// How far the de-esser turns the sound down at this moment: the number and a bar below it. In a `Card`, below its choice.
///
/// It changes many times a second: build it in a small view of its own.
public struct SofteningMeter: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dynamicTypeSize) private var typeSize
  private let title: LocalizedStringResource
  private let value: String?
  private let share: Double

  /// - Parameters:
  ///   - value: `Format.decibels(…)`; `nil` while nothing plays, then a dash and an empty bar.
  ///   - share: 0...1 of the deepest it can go.
  public init(_ title: LocalizedStringResource, value: String?, share: Double) {
    self.title = title
    self.value = value
    self.share = value == nil ? 0 : min(max(share, 0), 1)
  }

  public var body: some View {
    let layout =
      typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
    RowBody {
      VStack(alignment: .leading, spacing: 10) {
        layout {
          Words(title).textRole(.body)
          Text(verbatim: value ?? "—").textRole(.body).foregroundStyle(.muted).monospacedDigit()
            .frame(maxWidth: .infinity, alignment: typeSize.isAccessibilitySize ? .leading : .trailing)
        }
        .accessibilityElement(children: .combine)
        ShareBar(share: share, height: 8)
          .animation(reduceMotion ? nil : .linear(duration: 0.1), value: share)
          .accessibilityHidden(true)
      }
    }
  }
}
