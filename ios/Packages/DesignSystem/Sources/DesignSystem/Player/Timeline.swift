import SwiftUI

/// The place in the episode: bars in «Стекло» and «Пиксель-арт», a rail in «Классика», blocks in «Терминал», the times below, the flag.
///
/// While a finger drags, it shows the finger; the place is reported once, at the end. A finger that rests for a second zooms the track in
/// around it, for a finer place, and there it sticks to the start of a chapter. The flag holds it everywhere.
/// Give it a view of its own that reads the position, so that nothing else redraws four times a second.
public struct Timeline: View {
  /// How many bars to measure.
  public static let barCount = 86

  @Environment(\.theme) private var theme
  @Environment(\.isTight) private var isTight
  private let data: TimelineData
  private let isCompact: Bool
  private let follow: (() -> Void)?
  private let seek: (TimeInterval) -> Void
  private let returnToFlag: () -> Void

  /// The share under the finger; after the drag it stays until the player has got there.
  @State private var finger: Double?
  @State private var isDragging = false
  @State private var width: CGFloat = 0
  @State private var bubbleWidth: CGFloat = 0
  /// Of the finger on the track, while it drags.
  @State private var fingerX: CGFloat = 0
  /// Where the finger last came to rest, and how often it has moved on from there: a second of rest zooms in.
  @State private var restX: CGFloat = 0
  @State private var moves = 0
  /// The part of the episode the zoomed track shows, in seconds.
  @State private var zoom: Zoom?
  /// The point of the track that stays where it is while it zooms in and back out; kept until the next zoom.
  @State private var zoomAnchor = UnitPoint.center
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  /// A finger of `PlayerShow`: it does here all that a real one does.
  @Environment(\.showHand) private var hand

  private struct Zoom: Equatable {
    var start: TimeInterval
    var span: TimeInterval
  }

  /// A finger that moves less than this rests.
  private static let rest: CGFloat = 4
  /// So far from the start of a chapter or the flag the zoomed finger sticks to it.
  private static let stickiness: CGFloat = 10

  /// - Parameters:
  ///   - isCompact: a thin rail in both themes, without chapters and the pole of the flag: below a transcript.
  ///   - follow: «К текущей фразе» between the times.
  public init(
    _ data: TimelineData, isCompact: Bool = false, follow: (() -> Void)? = nil, seek: @escaping (TimeInterval) -> Void,
    returnToFlag: @escaping () -> Void
  ) {
    self.data = data
    self.isCompact = isCompact
    self.follow = follow
    self.seek = seek
    self.returnToFlag = returnToFlag
  }

  public var body: some View {
    let shown = shownTime
    VStack(spacing: 0) {
      track(at: TimelineGeometry.share(of: shown, in: data.duration))
        .padding(.top, isCompact ? 0 : (data.flag == nil ? 0 : 14) + (isTight ? 10 : 13))
      TimelineClock(time: shown, duration: data.duration, rate: data.rate, flag: data.flag, follow: follow, returnToFlag: returnToFlag)
        .padding(.top, isCompact ? -4 : theme.hasSoundBars ? 10 : 0)
        // The line of the download below has much air of its own.
        .padding(.bottom, isTight || isCompact ? 0 : -8)
    }
    .onChange(of: data.position) { if !isDragging { finger = nil } }
    // A paused player reports nothing new when it was already there.
    .task(id: isDragging) {
      guard !isDragging, finger != nil else { return }
      try? await Task.sleep(for: .seconds(1))
      if !Task.isCancelled { finger = nil }
    }
  }

  private var shownTime: TimeInterval {
    guard let finger, let duration = data.duration else { return data.position }
    return TimelineGeometry.time(at: finger, in: duration)
  }

  private func track(at share: Double) -> some View {
    ZStack(alignment: .leading) {
      ZStack(alignment: .leading) {
        // The whole episode stretches around the place of the finger until the zoomed track takes over: the track is seen to come closer.
        ZStack(alignment: .leading) {
          TimelineTrack(
            heard: data.heard, loaded: data.loaded, levels: data.levels, isRail: !theme.hasSoundBars || isCompact, height: isCompact ? 5 : 7)
          if !isCompact { ChapterDots(starts: data.chapters) }
        }
        .scaleEffect(x: zoomScale, y: 1, anchor: zoomAnchor)
        .opacity(zoom == nil ? 1 : 0)
        if let zoom, let duration = data.duration {
          ZoomedTrack(
            heard: TimelineGeometry.zoomed(data.heard, duration: duration, start: zoom.start, span: zoom.span),
            loaded: TimelineGeometry.zoomed(data.loaded, duration: duration, start: zoom.start, span: zoom.span),
            chapters: data.chapters.map { ($0 * duration - zoom.start) / zoom.span }.filter { (0...1).contains($0) },
            start: zoom.start, span: zoom.span, height: isCompact ? 5 : 7
          )
          .transition(
            .modifier(
              active: Squeezed(scale: reduceMotion ? 1 : zoom.span / duration, anchor: zoomAnchor),
              identity: Squeezed(scale: 1, anchor: zoomAnchor)
            )
            .combined(with: .opacity))
        }
      }
      // Stretched, the episode would spill out to the sides; the dots below the bars stay.
      .mask { Rectangle().padding(.vertical, -20) }
      if data.duration != nil { TimelineNeedle(isDot: isCompact).offset(x: needleX(share) - TimelineNeedle.half) }
    }
    .animation(.smooth(duration: reduceMotion ? 0.2 : 0.45), value: zoom)
    .frame(height: theme.hasSoundBars && !isCompact ? 64 : 36)
    .onGeometryChange(for: CGFloat.self) {
      $0.size.width
    } action: {
      width = $0
    }
    .contentShape(.rect.inset(by: -7))
    #if canImport(UIKit)
      // On a pushed page a drag to the right would go back instead.
      .background { SwipeBackBarrier().padding(-7) }
    #endif
    .onTapGesture { location in
      guard data.duration != nil else { return }
      finger = TimelineGeometry.share(at: location.x, width: width)
      report()
    }
    .onPan(.horizontal, isEnabled: data.duration != nil) { value in
      touch(at: value.location.x)
    } ended: { value in
      letGo(isTaken: value == nil)
    }
    .onChange(of: hand) { if let hand { touch(at: CGFloat(hand) * width) } else if isDragging { letGo() } }
    .task(id: moves) {
      // The finger has rested for a second: the track zooms in around it.
      guard isDragging, zoom == nil, let duration = data.duration, width > 0 else { return }
      try? await Task.sleep(for: .seconds(1))
      guard !Task.isCancelled, isDragging, let finger else { return }
      let span = TimelineGeometry.zoomSpan(duration)
      guard span < duration * 0.8 else { return }  // a short episode is as fine as it gets
      let start = TimelineGeometry.zoomStart(at: finger * duration, x: fingerX, width: width, span: span)
      var instantly = Transaction()
      instantly.disablesAnimations = true
      withTransaction(instantly) { zoomAnchor = UnitPoint(x: TimelineGeometry.zoomAnchor(start: start, span: span, duration: duration), y: 0.5) }
      zoom = Zoom(start: start, span: span)
    }
    .sensoryFeedback(.impact(weight: .light), trigger: zoom != nil) { !$0 && $1 && hand == nil }
    .accessibilityElement()
    .accessibilityLabel(Text("Позиция", bundle: .module))
    .accessibilityValue(Text(verbatim: spokenPlace))
    .accessibilityAdjustableAction { direction in
      guard let duration = data.duration else { return }
      seek(min(max(data.position + (direction == .increment ? 30 : -15), 0), max(duration - 1, 0)))
    }
    .overlay(alignment: .topLeading) {
      if !isCompact, let flag = data.flag, data.duration != nil {
        // While zoomed in it goes with its place, out to the side when that is not on the track.
        let x = needleX(TimelineGeometry.share(of: flag, in: data.duration))
        FlagPole(time: flag, action: returnToFlag)
          .offset(x: (zoom == nil ? TimelineGeometry.flagX(TimelineGeometry.share(of: flag, in: data.duration), width: width) : x) - 26)
          .opacity(x < 0 || x > width ? 0 : 1)
      }
    }
    .animation(.smooth(duration: reduceMotion ? 0.2 : 0.45), value: zoom)
    .overlay(alignment: .top) {
      // A line without height above the track, on which the bubble stands.
      Color.clear.frame(height: 0).overlay(alignment: .bottomLeading) { bubble }.offset(y: isCompact ? 4 : -6)
        .animation(.easeOut(duration: 0.12), value: isDragging)
    }
    .sensoryFeedback(trigger: fingerChapter) { old, new in old != nil && new != nil && hand == nil ? .selection : nil }
    .overlay(alignment: .leading) { if hand != nil { ShowFinger(isDown: true).offset(x: fingerX - ShowFinger.side / 2) } }
  }

  /// The finger is on the track, `x` from its left edge.
  private func touch(at x: CGFloat) {
    guard let duration = data.duration else { return }
    isDragging = true
    fingerX = min(max(x, 0), width)
    if abs(x - restX) > Self.rest {
      restX = x
      moves += 1
    }
    if let zoom {
      let time = TimelineGeometry.time(atX: fingerX, start: zoom.start, span: zoom.span, width: width, duration: duration)
      // The starts of the chapters and the place of the flag.
      let starts = data.chapters.map { $0 * duration } + (data.flag.map { [$0] } ?? [])
      finger = TimelineGeometry.stuck(time, to: starts, within: zoom.span * Double(Self.stickiness / max(width, 1))) / duration
    } else {
      // The place of the flag holds the finger, as on the zoomed track.
      let time = TimelineGeometry.time(at: TimelineGeometry.share(at: x, width: width), in: duration)
      let reach = duration * Double(Self.stickiness / max(width, 1))
      finger = TimelineGeometry.stuck(time, to: data.flag.map { [$0] } ?? [], within: reach) / duration
    }
  }

  /// `isTaken`: the system took the touch away, nothing is chosen.
  private func letGo(isTaken: Bool = false) {
    isDragging = false
    zoom = nil
    if isTaken { finger = nil } else { report() }
  }

  /// The chapter under the finger while it drags.
  private var fingerChapter: Int? {
    guard isDragging, let finger, let index = TimelineGeometry.chapter(at: finger, starts: data.chapters),
      data.chapterNames.indices.contains(index), !data.chapterNames[index].isEmpty
    else { return nil }
    return index
  }

  /// Over the finger, which hides the track: the time, and the chapter if there are chapters.
  @ViewBuilder private var bubble: some View {
    if isDragging, let finger {
      let x = needleX(finger)
      let left = TimelineGeometry.bubbleX(at: x, bubble: bubbleWidth, width: width)
      ChapterBubble(
        name: fingerChapter.map { data.chapterNames[$0] }, time: Format.clock(shownTime), tail: x - left, room: width, bodyWidth: $bubbleWidth)
        .offset(x: left)
        .transition(.opacity)
    }
  }

  /// How much wider the whole episode is drawn while zoomed in.
  private var zoomScale: CGFloat {
    guard let zoom, let duration = data.duration, zoom.span > 0, !reduceMotion else { return 1 }
    return duration / zoom.span
  }

  /// Of the needle: under the finger on the zoomed track, else at its share.
  private func needleX(_ share: Double) -> CGFloat {
    guard let zoom, isDragging, let duration = data.duration, zoom.span > 0 else { return CGFloat(share) * width }
    return CGFloat((share * duration - zoom.start) / zoom.span) * width
  }

  private var spokenPlace: String {
    let time = Format.spoken(shownTime)
    guard let duration = data.duration else { return time }
    return String(localized: "\(time) из \(Format.spoken(duration))", bundle: .module)
  }

  private func report() {
    if let finger, let duration = data.duration { seek(TimelineGeometry.time(at: finger, in: duration)) }
  }
}

/// «33:18 О циклах и заводах», or «33:18» alone, with a tail that points at the finger.
private struct ChapterBubble: View {
  @Environment(\.theme) private var theme
  @Environment(\.dynamicTypeSize) private var typeSize
  /// Without chapters, only the time.
  var name: String?
  var time: String
  /// From the left edge.
  var tail: CGFloat
  /// The width of the track.
  var room: CGFloat
  /// Of the paper, which is only as wide as the name needs.
  @Binding var bodyWidth: CGFloat

  var body: some View {
    let corner: CGFloat = theme.isDrawn ? 0 : 14
    VStack(alignment: .leading, spacing: 2) {
      if let name {
        Text(verbatim: time).textRole(.note).monospacedDigit().opacity(0.75)
        Words(name).textRole(.strong).lineLimit(7)
      } else {
        Text(verbatim: time).textRole(.strong).monospacedDigit()
      }
    }
    .foregroundStyle(.page)
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .background {
      RoundedRectangle(cornerRadius: corner, style: .continuous).fill(.ink)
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
    .padding(.bottom, 8)
    // As wide as the name needs, up to seven lines of it: a long one grows upward over the title.
    .frame(maxWidth: typeSize.isAccessibilitySize ? room : min(room, 290), alignment: .leading)
    .fixedSize(horizontal: false, vertical: true)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

/// What is on the phone, in color, and the place of the player: for the sheet «Загрузка».
public struct LoadedBar: View {
  private let data: TimelineData
  @State private var width: CGFloat = 0

  public init(_ data: TimelineData) { self.data = data }

  public var body: some View {
    ZStack(alignment: .leading) {
      // What was heard has nothing to do with it: the parts that are here take its color.
      TimelineTrack(heard: data.loaded, loaded: [], levels: [], isRail: true, height: 10)
      if data.duration != nil {
        TimelineNeedle(style: .ink)
          .offset(x: CGFloat(TimelineGeometry.share(of: data.position, in: data.duration)) * width - TimelineNeedle.half)
      }
    }
    .frame(height: 64)
    .onGeometryChange(for: CGFloat.self) {
      $0.size.width
    } action: {
      width = $0
    }
    .accessibilityHidden(true)
  }
}

/// Narrower about the anchor, as the zoomed track first appears inside the whole episode.
private struct Squeezed: ViewModifier {
  var scale: CGFloat
  var anchor: UnitPoint

  func body(content: Content) -> some View { content.scaleEffect(x: scale, y: 1, anchor: anchor) }
}

/// A few minutes over the whole width, while a resting finger has zoomed in: a rail, a tick every few seconds, the starts of chapters.
private struct ZoomedTrack: View {
  @Environment(\.theme) private var theme
  var heard: [Range<Double>]
  var loaded: [Range<Double>]
  /// Shares of this track.
  var chapters: [Double]
  var start: TimeInterval
  var span: TimeInterval
  var height: CGFloat

  var body: some View {
    ZStack {
      TimelineTrack(heard: heard, loaded: loaded, levels: [], isRail: true, height: height)
      Ticks(start: start, span: span, step: TimelineGeometry.tickStep(span)).stroke(.muted, lineWidth: 1)
      Marks(shares: chapters).fill(.accent)
    }
  }

  /// Short lines above and below the rail; each minute a longer one.
  private struct Ticks: Shape {
    var start: TimeInterval
    var span: TimeInterval
    var step: TimeInterval

    func path(in rect: CGRect) -> Path {
      Path { path in
        guard span > 0, step > 0 else { return }
        var time = (start / step).rounded(.up) * step
        while time <= start + span {
          let x = rect.minX + CGFloat((time - start) / span) * rect.width
          let isLong = time.truncatingRemainder(dividingBy: max(step * 6, 60)) == 0
          let reach: CGFloat = isLong ? 14 : 8
          path.move(to: CGPoint(x: x, y: rect.midY - reach))
          path.addLine(to: CGPoint(x: x, y: rect.midY - 6))
          path.move(to: CGPoint(x: x, y: rect.midY + 6))
          path.addLine(to: CGPoint(x: x, y: rect.midY + reach))
          time += step
        }
      }
    }
  }

  /// The start of a chapter: a line through the whole track.
  private struct Marks: Shape {
    var shares: [Double]

    func path(in rect: CGRect) -> Path {
      Path { path in
        for share in shares { path.addRect(CGRect(x: rect.minX + CGFloat(share) * rect.width - 1, y: rect.midY - 18, width: 2, height: 36)) }
      }
    }
  }
}

/// Plain shapes: what was heard grows with the position, so this one is drawn again with it.
private struct TimelineTrack: View {
  @Environment(\.theme) private var theme
  @Environment(\.accessibilityDifferentiateWithoutColor) private var withoutColor
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  var heard: [Range<Double>]
  var loaded: [Range<Double>]
  var levels: [Float?]
  var isRail: Bool
  var height: CGFloat = 7

  var body: some View {
    if theme.isDrawn, isRail {
      blocks
    } else if theme == .pixel {
      // Half as many bars, in steps of a pixel.
      bars(count: Timeline.barCount / 2, levels: stride(from: 0, to: levels.count, by: 2).map { levels[$0] }, step: 4)
    } else if isRail {
      ZStack {
        Capsule().fill(.missing).frame(height: withoutColor ? 2 : height)
        SpansShape(spans: loaded).fill(.loaded).frame(height: withoutColor ? 5 : height)
        SpansShape(spans: heard).fill(.accent).frame(height: withoutColor ? 9 : height)
      }
      .clipShape(.capsule)
    } else {
      bars(count: Timeline.barCount, levels: levels, step: nil)
    }
  }

  private func bars(count: Int, levels: [Float?], step: Double?) -> some View {
    let tones = TimelineGeometry.tones(count: count, heard: heard, loaded: loaded)
    let exact = TimelineGeometry.heights(levels: levels, tones: tones, tallest: 60)
    let heights = step.map { step in exact.map { max(($0 / step).rounded(), 1) * step } } ?? exact
    func shape(_ tone: TimelineGeometry.Tone) -> BarsShape {
      BarsShape(heights: Heights(heights), shown: tones.map { $0 == tone }, isSquare: step != nil)
    }
    return ZStack {
      shape(.missing).fill(.missing)
      shape(.loaded).fill(.loaded)
      shape(.heard).fill(.accent)
      if withoutColor {
        SpansShape(spans: heard).fill(.accent).frame(height: 2).frame(maxHeight: .infinity, alignment: .bottom)
      }
    }
    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: heights)
  }

  /// ███▓▓░░: what is not here is only half as high.
  private var blocks: some View {
    let tones = TimelineGeometry.tones(count: 40, heard: heard, loaded: loaded)
    let full: Double = height < 7 ? 9 : 16
    func shape(_ tone: TimelineGeometry.Tone, _ height: Double) -> BarsShape {
      BarsShape(heights: Heights(tones.map { _ in height }), shown: tones.map { $0 == tone }, isSquare: true)
    }
    return ZStack {
      shape(.missing, withoutColor ? 2 : full * 0.4).fill(.missing)
      shape(.loaded, withoutColor ? full * 0.5 : full).fill(.loaded)
      shape(.heard, full).fill(.accent)
    }
  }
}

private struct SpansShape: Shape {
  var spans: [Range<Double>]

  func path(in rect: CGRect) -> Path {
    Path { path in
      for span in spans {
        let width = max((span.upperBound - span.lowerBound) * rect.width, 1)
        path.addRoundedRect(
          in: CGRect(x: span.lowerBound * rect.width, y: 0, width: width, height: rect.height),
          cornerSize: CGSize(width: min(rect.height, width) / 2, height: min(rect.height, width) / 2))
      }
    }
  }
}

private struct BarsShape: Shape {
  var heights: Heights
  var shown: [Bool]
  var isSquare = false

  var animatableData: Heights {
    get { heights }
    set { heights = newValue }
  }

  func path(in rect: CGRect) -> Path {
    let pitch = rect.width / CGFloat(max(shown.count, 1))
    return Path { path in
      for index in shown.indices where shown[index] && heights.values.indices.contains(index) {
        let height = CGFloat(heights.values[index])
        if isSquare {
          path.addRect(CGRect(x: CGFloat(index) * pitch, y: rect.midY - height / 2, width: pitch - 2, height: height))
        } else {
          path.addRoundedRect(
            in: CGRect(x: (CGFloat(index) + 0.15) * pitch, y: rect.midY - height / 2, width: pitch * 0.7, height: height),
            cornerSize: CGSize(width: pitch * 0.35, height: pitch * 0.35))
        }
      }
    }
  }
}

/// All heights as one animated value.
struct Heights: VectorArithmetic, Sendable {
  var values: [Double]
  init(_ values: [Double]) { self.values = values }

  static let zero = Heights([])
  static func + (a: Heights, b: Heights) -> Heights { joined(a, b, +) }
  static func - (a: Heights, b: Heights) -> Heights { joined(a, b, -) }
  mutating func scale(by factor: Double) { for index in values.indices { values[index] *= factor } }
  var magnitudeSquared: Double { values.reduce(0) { $0 + $1 * $1 } }

  /// `zero` has no values, so the shorter one counts as zeros.
  private static func joined(_ a: Heights, _ b: Heights, _ join: (Double, Double) -> Double) -> Heights {
    Heights(
      (0..<max(a.values.count, b.values.count)).map { index in
        join(index < a.values.count ? a.values[index] : 0, index < b.values.count ? b.values[index] : 0)
      })
  }
}

private struct TimelineNeedle: View {
  /// Half of the frame, so that the middle stands at the place.
  static let half: CGFloat = 10
  @Environment(\.theme) private var theme
  var isDot = false
  var style = Paint.accent

  var body: some View {
    ZStack(alignment: .top) {
      if theme.isDrawn {
        let isBar = theme == .pixel && !isDot
        Rectangle().fill(.ink).frame(width: 4, height: isBar ? 64 : isDot ? 17 : 28).padding(.horizontal, 2).background(.page)
      } else if theme.isGlass, !isDot {
        Capsule().fill(.page).frame(width: 7, height: 63)
        Capsule().fill(style).frame(width: 3, height: 59).padding(.top, 2)
        Circle().fill(style).frame(width: 9, height: 9).offset(y: -1)
      } else {
        Circle().fill(.ink).frame(width: isDot ? 13 : 15, height: isDot ? 13 : 15).shadow(color: .black.opacity(0.19), radius: 2.5, y: 1)
      }
    }
    .frame(width: Self.half * 2)
    .allowsHitTesting(false)
  }
}

private struct ChapterDots: View {
  @Environment(\.theme) private var theme
  var starts: [Double]

  var body: some View {
    // Under the bars or the blocks; in «Классика» on the rail.
    let isBelow = theme != .classic
    Canvas { context, size in
      let side: CGFloat = isBelow ? 4 : 5
      let y = isBelow ? size.height - side - (theme == .terminal ? 1 : 0) : (size.height - side) / 2
      for start in starts where start > 0 && start < 1 {
        let dot = CGRect(x: start * size.width - side / 2, y: y, width: side, height: side)
        if !isBelow { context.fill(shape(dot.insetBy(dx: -1, dy: -1)), with: .style(.page)) }
        context.fill(shape(dot), with: .style(.sub))
      }
    }
    .padding(.bottom, theme.hasSoundBars ? -5 : 0)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  private func shape(_ dot: CGRect) -> Path { theme.isDrawn ? Path(dot) : Path(ellipseIn: dot) }
}

private struct FlagPole: View {
  @Environment(\.theme) private var theme
  var time: TimeInterval
  var action: () -> Void

  var body: some View {
    Button(action: action) {
      ZStack(alignment: .topLeading) {
        Icon(.flag, size: 19).offset(x: 21, y: 3)
        Capsule().frame(width: 2, height: theme.hasSoundBars ? 62 : 32).offset(x: 25, y: 18)
      }
      .foregroundStyle(.accent)
      .frame(width: 52, height: 52, alignment: .topLeading)
      .contentShape(.rect)
    }
    .buttonStyle(PressStyle())
    .offset(y: theme.hasSoundBars ? -21 : -27)
    .accessibilityLabel(Text("Вернуться туда, где вы остановились: \(Format.clock(time))", bundle: .module))
  }
}

private struct TimelineClock: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  var time: TimeInterval
  var duration: TimeInterval?
  var rate: Double
  var flag: TimeInterval?
  var follow: (() -> Void)?
  var returnToFlag: () -> Void

  var body: some View {
    let isAX = typeSize.isAccessibilitySize
    VStack(spacing: 0) {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 6) {
          passed
          Spacer(minLength: 0)
          if hasMiddle, !isAX {
            middle
            Spacer(minLength: 0)
          }
          left
        }
        VStack(spacing: 0) {
          HStack(spacing: 6) {
            passed
            Spacer(minLength: 0)
            left
          }
          if !isAX { middle }
        }
        VStack(alignment: .leading, spacing: 0) {
          passed
          left
        }
      }
      if isAX, let follow { followButton(follow) }
      if let flag, isAX || follow != nil { back(to: flag) }
    }
    .monospacedDigit()
  }

  private var hasMiddle: Bool { follow != nil || flag != nil }

  @ViewBuilder private var middle: some View {
    if let follow { followButton(follow) } else if let flag { back(to: flag) }
  }

  private var passed: some View { text(Format.clock(time)).foregroundStyle(.ink) }

  @ViewBuilder private var left: some View {
    if let duration {
      VStack(alignment: .trailing, spacing: 0) {
        text(Format.clockLeft(duration - time)).foregroundStyle(.muted)
        // How long it really takes at this speed.
        if abs(rate - 1) > 0.001 {
          Text(String(localized: "\(Format.clock(max(duration - time, 0) / rate)) при \(Format.rate(rate))", bundle: .module))
            .textRole(.note).foregroundStyle(.muted).lineLimit(1).fixedSize()
            .accessibilityHidden(true)
        }
      }
    }
  }

  private func text(_ value: String) -> some View {
    Text(verbatim: value).textRole(TextRole(size: 14, weight: .medium, style: .subheadline, tracking: -0.02))
      .lineLimit(1).fixedSize()
      .accessibilityHidden(true)
  }

  private func followButton(_ action: @escaping () -> Void) -> some View {
    button(.waves, Text("К текущей фразе", bundle: .module), action)
  }

  private func back(to flag: TimeInterval) -> some View {
    button(.flag, Text("Вы были на \(Format.clock(flag))", bundle: .module), returnToFlag)
  }

  private func button(_ icon: Icon.Name, _ text: Text, _ action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 5) {
        SmallIcon(name: icon)
        text.textRole(.smallStrong)
          .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
      }
      .foregroundStyle(.accent)
      .padding(.horizontal, 6)
      .frame(minHeight: 52)
      .contentShape(.rect)
    }
    .buttonStyle(PressStyle())
    .padding(.vertical, typeSize.isAccessibilitySize ? 0 : -17)
  }
}

private struct SmallIcon: View {
  @ScaledMetric(relativeTo: .subheadline) private var side: CGFloat = 14
  var name: Icon.Name
  var body: some View { Icon(name, size: side) }
}
