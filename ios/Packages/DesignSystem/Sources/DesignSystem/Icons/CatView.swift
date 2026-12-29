import SwiftUI

/// The cat of empty states. It keeps still, blinks now and then, and lifts its ears once when it begins to listen.
public struct CatView: View {
  public enum Mood: String, CaseIterable, Sendable {
    case idle, listening, thinking, waiting
  }

  private let mood: Mood
  private let width: CGFloat
  @Environment(\.theme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var isBlinking = false
  @State private var earsUp = false

  public init(_ mood: Mood = .idle, width: CGFloat = 82) {
    self.mood = mood
    self.width = width
  }

  public var body: some View {
    Group {
      switch theme {
      case .terminal where width >= 32: LetterCat(mood: mood, isBlinking: isBlinking, width: width)
      case .pixel: PixelCat(mood: mood, isBlinking: isBlinking)
      default: drawn
      }
    }
    .frame(width: width, height: width * 80 / 88)
    .accessibilityHidden(true)
    .task(id: reduceMotion) { await blink() }
    .task(id: mood) { await liftEars() }
  }

  private var drawn: some View {
    let isSmall = width < 32
    return ZStack {
      ZStack {
        CatPart(.head).fill(.ink)
          .scaleEffect(y: earsUp ? 1.06 : 1, anchor: .bottom)
        if mood == .waiting {
          CatPart(.closedEyes).stroke(isSmall ? AnyShapeStyle(.page) : AnyShapeStyle(Self.yellow), style: stroke(3.5))
        } else {
          Group {
            CatPart(.eyes(rx: isSmall ? 6 : 8, ry: mood == .listening ? 11 : 8))
              .fill(isSmall ? AnyShapeStyle(.page) : AnyShapeStyle(Self.yellow))
            if !isSmall { CatPart(.pupils(isThinking: mood == .thinking)).fill(Self.pupil) }
          }
          .scaleEffect(y: isBlinking ? 0.08 : 1, anchor: UnitPoint(x: 0.5, y: 41 / 80))
        }
        if !isSmall {
          CatPart(.nose).fill(Self.nose)
          CatPart(.mouth).stroke(.page, style: stroke(2.1))
          CatPart(.whiskers).stroke(.ink, style: stroke(2.8))
        }
      }
      .rotationEffect(.degrees(mood == .listening ? -9 : mood == .thinking ? 9 : 0))
      if mood == .thinking { CatPart(.thoughts).fill(.ink) }
    }
  }

  fileprivate static let yellow = Color(red: 1, green: 0.84, blue: 0.435)
  fileprivate static let pupil = Color(red: 0.09, green: 0.09, blue: 0.13)
  fileprivate static let nose = Color(red: 0.933, green: 0.592, blue: 0.498)

  private func stroke(_ width: CGFloat) -> StrokeStyle {
    StrokeStyle(lineWidth: width * self.width / 88, lineCap: .round, lineJoin: .round)
  }

  private func blink() async {
    guard !reduceMotion else { return }
    while (try? await Task.sleep(for: .seconds(6))) != nil {
      withAnimation(.linear(duration: 0.07)) { isBlinking = true }
      try? await Task.sleep(for: .milliseconds(70))
      withAnimation(.linear(duration: 0.07)) { isBlinking = false }
    }
    isBlinking = false
  }

  private func liftEars() async {
    guard mood == .listening, !reduceMotion else { return }
    withAnimation(.easeOut(duration: 0.1)) { earsUp = true }
    try? await Task.sleep(for: .milliseconds(100))
    withAnimation(.easeIn(duration: 0.1)) { earsUp = false }
  }
}

/// The cat of a terminal, in letters.
private struct LetterCat: View {
  var mood: CatView.Mood
  var isBlinking: Bool
  var width: CGFloat

  var body: some View {
    let eyes = isBlinking || mood == .waiting ? "-.-" : mood == .listening ? "^.^" : mood == .thinking ? "o.O" : "o.o"
    let beside = mood == .listening ? " ♪" : mood == .thinking ? " ?" : mood == .waiting ? " z" : ""
    ZStack {
      Text(verbatim: " /\\_/\\ \n( \(eyes) )\n > ^ < ")
      Text(verbatim: beside).foregroundStyle(.accent).offset(x: width * 0.52, y: -width * 0.3)
    }
    .font(.system(size: width * 0.22, weight: .semibold, design: .monospaced))
    .foregroundStyle(.ink)
    // Centered lines would lose the spaces at their ends.
    .multilineTextAlignment(.leading)
    .fixedSize()
  }
}

/// The same drawing on a grid.
private struct PixelCat: View {
  var mood: CatView.Mood
  var isBlinking: Bool

  private static let head = art(.head)
  private static let closedEyes = PixelArt(CatPart(.closedEyes).drawing.strokedPath(StrokeStyle(lineWidth: 4)), in: box, columns: 22)
  private static let eyes = art(.eyes(rx: 8, ry: 8))
  private static let wideEyes = art(.eyes(rx: 8, ry: 11))
  private static let pupils = art(.pupils(isThinking: false))
  private static let thinkingPupils = art(.pupils(isThinking: true))
  private static let nose = PixelArt(Path(CGRect(x: 40, y: 48, width: 8, height: 4)), in: box, columns: 22)
  private static let whiskers = PixelArt(CatPart(.whiskers).drawing.strokedPath(StrokeStyle(lineWidth: 4)), in: box, columns: 22)
  private static let box = CGSize(width: 88, height: 80)

  private static func art(_ part: CatPart.Kind) -> PixelArt { PixelArt(CatPart(part).drawing, in: box, columns: 22) }

  var body: some View {
    ZStack {
      PixelArtShape(Self.whiskers).fill(.ink)
      PixelArtShape(Self.head).fill(.ink)
      if mood == .waiting || isBlinking {
        PixelArtShape(Self.closedEyes).fill(CatView.yellow)
      } else {
        PixelArtShape(mood == .listening ? Self.wideEyes : Self.eyes).fill(CatView.yellow)
        PixelArtShape(mood == .thinking ? Self.thinkingPupils : Self.pupils).fill(CatView.pupil)
      }
      PixelArtShape(Self.nose).fill(CatView.nose)
    }
  }
}

private struct CatPart: Shape {
  enum Kind {
    case head, closedEyes, nose, mouth, whiskers, thoughts
    case eyes(rx: CGFloat, ry: CGFloat)
    case pupils(isThinking: Bool)
  }

  var kind: Kind
  init(_ kind: Kind) { self.kind = kind }

  func path(in rect: CGRect) -> Path {
    let scale = rect.width / 88
    return drawing.applying(CGAffineTransform(scaleX: scale, y: scale))
  }

  var drawing: Path {
    switch kind {
    case .head:
      Path(svg: "M9 38 10 9Q10 3 15 6L34 18Q44 16 54 18L73 6Q78 3 78 9L79 38Q85 69 44 71Q3 69 9 38Z")
    case .closedEyes: Path(svg: "M21 44q8 6 15 0M52 44q8 6 15 0")
    case .nose: Path(svg: "M40 48h8l-4 4z")
    case .mouth: Path(svg: "M44 52q-3 7-8 3m8-3q3 7 8 3")
    case .whiskers: Path(svg: "M15 49 1 46m15 9L3 57m70-8 14-3m-15 9 13 2")
    case .eyes(let rx, let ry):
      ellipses([29, 59].map { CGRect(x: $0 - rx, y: 41 - ry, width: 2 * rx, height: 2 * ry) })
    case .pupils(let isThinking):
      ellipses(
        [29, 59].map {
          CGRect(x: $0 + (isThinking ? 3 : 0) - 3.7, y: (isThinking ? 38 : 41) - 6.8, width: 7.4, height: 13.6)
        })
    case .thoughts:
      ellipses(
        [(66, -2, 2), (75, -6, 3), (87, -8, 4)].map { x, y, r in
          CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)
        })
    }
  }

  private func ellipses(_ rects: [CGRect]) -> Path {
    Path { path in rects.forEach { path.addEllipse(in: $0) } }
  }
}
