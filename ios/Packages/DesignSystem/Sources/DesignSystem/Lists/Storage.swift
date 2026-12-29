import SwiftUI

/// How much of the limit is used: the number, what it is out of, and a bar.
public struct UsageBlock: View {
  private static let number = TextRole(size: 39, weight: .bold, style: .largeTitle, tracking: -0.05)
  private let used: String
  private let of: LocalizedStringResource
  private let share: Double?

  /// - Parameters:
  ///   - used: `Format.size(bytes:)`
  ///   - share: 0...1; `nil` without a limit, then there is no bar.
  public init(_ used: String, of: LocalizedStringResource, share: Double?) {
    self.used = used
    self.of = of
    self.share = share
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 17) {
      ViewThatFits(in: .horizontal) {
        HStack(alignment: .firstTextBaseline, spacing: 6) { words }
        VStack(alignment: .leading, spacing: 4) { words }
      }
      .accessibilityElement(children: .combine)
      if let share {
        ShareBar(share: share, height: 12, least: 12).accessibilityHidden(true)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder private var words: some View {
    Text(verbatim: used).textRole(Self.number).monospacedDigit()
    Words(of).textRole(.body).foregroundStyle(.muted)
  }
}

/// A few steps on one line, the names below; a press on a name chooses it too. What is chosen is told when the finger leaves the line, and
/// the knob goes back if what is given did not follow. A value of the listener's own stands between the steps.
public struct StepSlider: View {
  @Environment(\.theme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dynamicTypeSize) private var typeSize
  private static let knob: CGFloat = 26
  private let label: LocalizedStringResource
  private let steps: [LocalizedStringResource]
  private let place: Double
  private let own: String?
  private let choose: (Int) -> Void
  /// Where the finger is, 0...1.
  @GestureState private var dragged: CGFloat?

  /// - Parameters:
  ///   - label: for VoiceOver.
  ///   - place: 1 is the second step, 1.5 halfway between it and the third.
  ///   - own: a value that is none of the steps, for VoiceOver.
  public init(
    _ label: LocalizedStringResource, steps: [LocalizedStringResource], place: Double, own: String? = nil, choose: @escaping (Int) -> Void
  ) {
    self.label = label
    self.steps = steps
    self.choose = choose
    (self.place, self.own) = (min(max(place, 0), Double(max(steps.count - 1, 0))), own)
  }

  private var selection: Int? { own == nil ? Int(place) : nil }

  private var last: CGFloat { CGFloat(max(steps.count - 1, 1)) }
  private var share: CGFloat { dragged ?? place / last }

  public var body: some View {
    let near = Int((share * last).rounded())
    let shown = dragged == nil ? selection : near
    VStack(spacing: 4) {
      GeometryReader { place in
        let width = place.size.width - Self.knob
        ZStack(alignment: .leading) {
          theme.form(Capsule()).fill(.missing).frame(height: 5)
          theme.form(Capsule()).fill(.accent).frame(width: width * share, height: 5)
          HStack(spacing: 0) {
            ForEach(steps.indices, id: \.self) { step in
              if step > 0 { Spacer(minLength: 0) }
              theme.form(Circle()).fill(CGFloat(step) <= share * last ? AnyShapeStyle(.accent) : AnyShapeStyle(.loaded)).frame(width: 9, height: 9)
            }
          }
          Knob(shadow: 2.5)
            .frame(width: Self.knob, height: Self.knob)
            .offset(x: width * share - Self.knob / 2)
        }
        .padding(.horizontal, Self.knob / 2)
        .frame(maxHeight: .infinity)
        .contentShape(.rect)
        .gesture(
          DragGesture(minimumDistance: 0)
            // Goes back by itself, also when scrolling takes the touch over.
            .updating($dragged) { value, dragged, _ in dragged = share(of: value, width) }
            .onEnded {
              let chosen = Int((share(of: $0, width) * last).rounded())
              // A mere touch of the knob between two steps does not move it.
              let isTouch = abs($0.translation.width) < 8 && abs($0.startLocation.x - Self.knob / 2 - width * self.place / last) < Self.knob
              if chosen != selection, selection != nil || !isTouch { choose(chosen) }
            })
      }
      .frame(height: 44)
      .animation(reduceMotion || dragged != nil ? nil : .easeOut(duration: 0.18), value: share)
      .accessibilityElement()
      .accessibilityLabel(Text(label))
      .accessibilityValue(own.map { Text(verbatim: $0) } ?? Text(steps[min(max(near, 0), steps.count - 1)]))
      .accessibilityAdjustableAction { direction in
        // From between two steps to the next one or the one before.
        let new = direction == .increment ? Int(place.rounded(.down)) + 1 : Int(place.rounded(.up)) - 1
        if steps.indices.contains(new) { choose(new) }
      }
      if typeSize.isAccessibilitySize {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())]) {
          ForEach(steps.indices, id: \.self) { name($0, isOn: $0 == shown, .center) }
        }
      } else {
        HStack(alignment: .top, spacing: 0) {
          ForEach(steps.indices, id: \.self) { step in
            name(step, isOn: step == shown, step == 0 ? .leading : step == steps.count - 1 ? .trailing : .center)
              // From the middle of its column to under its point.
              .visualEffect { [last] name, place in
                name.offset(x: step == 0 || CGFloat(step) == last ? 0 : place.size.width * (CGFloat(step) / last - 0.5))
              }
          }
        }
      }
    }
    .sensoryFeedback(.selection, trigger: shown)
  }

  private func share(of touch: DragGesture.Value, _ width: CGFloat) -> CGFloat {
    min(max((touch.location.x - Self.knob / 2) / max(width, 1), 0), 1)
  }

  private func name(_ step: Int, isOn: Bool, _ alignment: Alignment) -> some View {
    Button {
      if step != selection { choose(step) }
    } label: {
      Words(steps[step]).textRole(isOn ? .smallStrong : .note).foregroundStyle(isOn ? .accent : .muted)
        .frame(maxWidth: .infinity, minHeight: 32, alignment: alignment)
        .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityHidden(true)
  }
}

/// One of an order that is only read: its number, what it is, and a line about it.
public struct OrderRow: View {
  private let number: Int
  private let title: LocalizedStringResource
  private let subtitle: LocalizedStringResource?

  public init(_ number: Int, _ title: LocalizedStringResource, subtitle: LocalizedStringResource? = nil) {
    self.number = number
    self.title = title
    self.subtitle = subtitle
  }

  public var body: some View {
    RowBody {
      Text(verbatim: String(number)).textRole(.strong).monospacedDigit().foregroundStyle(.accent).lineLimit(1).fixedSize().frame(minWidth: 22)
      VStack(alignment: .leading, spacing: 4) {
        Words(title).textRole(.body)
        if let subtitle { Words(subtitle).textRole(.note).foregroundStyle(.muted) }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .accessibilityElement(children: .combine)
  }
}

/// A podcast in «Хранилище»: a small cover, the name, what its episodes take.
public struct StoredShowRow: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  private let name: String
  private let size: String
  private let cover: CoverArt?
  private let action: () -> Void

  public init(name: String, size: String, cover: CoverArt?, action: @escaping () -> Void) {
    self.name = name
    self.size = size
    self.cover = cover
    self.action = action
  }

  public var body: some View {
    let isAX = typeSize.isAccessibilitySize
    let amount = Text(verbatim: size).textRole(.body).monospacedDigit().foregroundStyle(.muted)
    Button(action: action) {
      RowBody {
        Cover(cover, side: 39)
        VStack(alignment: .leading, spacing: 4) {
          Words(name).textRole(.body)
          if isAX { amount }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if !isAX { amount.lineLimit(1).fixedSize() }
        TextIcon(.forward, size: 16).foregroundStyle(.muted)
      }
    }
    .buttonStyle(PressStyle())
    .accessibilityElement(children: .combine)
  }
}
