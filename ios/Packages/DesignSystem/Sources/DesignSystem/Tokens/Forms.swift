import SwiftUI

extension Theme {
  /// The outline this theme gives to something that is round in «Стекло» and «Классика».
  func form<S: InsettableShape>(_ base: S, radius: CGFloat = .infinity) -> Form<S> { Form(base: base, theme: self, radius: radius) }
  func rounded(_ radius: CGFloat) -> Form<RoundedRectangle> {
    form(RoundedRectangle(cornerRadius: radius, style: .continuous), radius: radius)
  }
}

/// Round as it was made, square in «Терминал», with stairs for corners in «Пиксель-арт».
struct Form<Base: InsettableShape>: InsettableShape {
  var base: Base
  var theme: Theme
  var radius: CGFloat
  private var inset: CGFloat = 0

  init(base: Base, theme: Theme, radius: CGFloat) {
    self.base = base
    self.theme = theme
    self.radius = radius
  }

  func path(in rect: CGRect) -> Path {
    switch theme {
    case .glass, .classic: base.inset(by: inset).path(in: rect)
    case .terminal: rect.insetBy(dx: inset, dy: inset).isNull ? Path() : Path(rect.insetBy(dx: inset, dy: inset))
    case .pixel: Path(PixelCorners.points(in: rect.insetBy(dx: inset, dy: inset), radius: radius))
    }
  }

  func inset(by amount: CGFloat) -> Self {
    var form = self
    form.inset += amount
    return form
  }
}

enum PixelCorners {
  /// How many cells are missing in each row from the edge; the same for the columns.
  static func stairs(radius: CGFloat, side: CGFloat, cell: CGFloat) -> [Int] {
    let stairs = radius <= 9 ? [1] : radius <= 16 ? [2, 1] : [4, 2, 1, 1]
    return [stairs, [2, 1], [1]].first { CGFloat($0[0]) * cell * 2.5 <= side } ?? []
  }

  static func cell(side: CGFloat) -> CGFloat { side < 30 ? 2 : 3 }

  static func points(in rect: CGRect, radius: CGFloat) -> PixelOutline {
    // An inset larger than the rectangle.
    guard !rect.isNull, !rect.isEmpty else { return PixelOutline(points: []) }
    let side = min(rect.width, rect.height)
    let cell = cell(side: side)
    let stairs = stairs(radius: radius, side: side, cell: cell)
    // The upper left corner, from the left edge to the upper one.
    var corner: [CGPoint] = []
    for (row, missing) in stairs.enumerated().reversed() {
      let x = CGFloat(missing) * cell
      corner.append(CGPoint(x: x, y: CGFloat(row + 1) * cell))
      corner.append(CGPoint(x: x, y: CGFloat(row) * cell))
    }
    if let first = corner.first { corner.insert(CGPoint(x: 0, y: first.y), at: 0) } else { corner = [.zero] }
    let upperLeft = corner.map { CGPoint(x: rect.minX + $0.x, y: rect.minY + $0.y) }
    let upperRight = corner.reversed().map { CGPoint(x: rect.maxX - $0.x, y: rect.minY + $0.y) }
    let lowerRight = corner.map { CGPoint(x: rect.maxX - $0.x, y: rect.maxY - $0.y) }
    let lowerLeft = corner.reversed().map { CGPoint(x: rect.minX + $0.x, y: rect.maxY - $0.y) }
    return PixelOutline(points: upperLeft + upperRight + lowerRight + lowerLeft)
  }
}

struct PixelOutline { var points: [CGPoint] }

extension Path {
  init(_ outline: PixelOutline) {
    self.init { path in
      guard !outline.points.isEmpty else { return }
      path.addLines(outline.points)
      path.closeSubpath()
    }
  }
}

/// A surface with the outline of the theme: a frame in «Терминал», a frame and a hard shadow in «Пиксель-арт».
struct Plate<S: InsettableShape>: ViewModifier {
  @Environment(\.theme) private var theme
  /// `nil`: nothing in the round themes, an empty frame in the drawn ones.
  var paint: Paint?
  var base: S
  var radius: CGFloat
  var hasShadow: Bool
  /// Bare in the drawn themes too.
  var isFramed: Bool

  func body(content: Content) -> some View {
    let form = theme.form(base, radius: radius)
    content.background {
      ZStack {
        if theme == .pixel, hasShadow { form.fill(.shade).offset(x: 3, y: 3) }
        if let paint { form.fill(paint) } else if theme == .pixel, hasShadow { form.fill(.page) }
        if theme == .terminal, isFramed { form.strokeBorder(.frame, lineWidth: 1) }
        if theme == .pixel, isFramed { form.strokeBorder(.frame, lineWidth: 2) }
      }
    }
  }
}

extension View {
  func plate(_ paint: Paint?, _ radius: CGFloat, hasShadow: Bool = false, isFramed: Bool = true) -> some View {
    modifier(
      Plate(
        paint: paint, base: RoundedRectangle(cornerRadius: radius, style: .continuous), radius: radius, hasShadow: hasShadow,
        isFramed: isFramed))
  }

  func plate<S: InsettableShape>(_ paint: Paint?, in base: S, hasShadow: Bool = false, isFramed: Bool = true) -> some View {
    modifier(Plate(paint: paint, base: base, radius: .infinity, hasShadow: hasShadow, isFramed: isFramed))
  }
}

/// A share as a line: smooth, or in blocks.
struct ShareBar: View {
  @Environment(\.theme) private var theme
  var share: Double
  var height: CGFloat
  /// Even a small share is seen.
  var least: CGFloat = 0

  var body: some View {
    let share = min(max(share, 0), 1)
    if theme.isDrawn {
      BlockBar(share: share, shows: false).fill(.missing).overlay { BlockBar(share: share, shows: true).fill(.accent) }
        .frame(height: max(height, 8))
    } else {
      GeometryReader { bar in
        Capsule().fill(.missing)
          .overlay(alignment: .leading) {
            Capsule().fill(.accent).frame(width: share > 0 ? max(bar.size.width * share, least) : 0)
          }
          .clipShape(.capsule)
      }
      .frame(height: height)
    }
  }
}

/// ████░░
struct BlockBar: Shape {
  var share: Double
  /// The filled blocks, or the others.
  var shows: Bool

  func path(in rect: CGRect) -> Path {
    let count = max(Int((rect.width / max(rect.height * 0.9, 7)).rounded()), 4)
    let filled = Self.filled(share, of: count)
    let pitch = rect.width / CGFloat(count)
    return Path { path in
      for index in 0..<count where (index < filled) == shows {
        path.addRect(CGRect(x: rect.minX + CGFloat(index) * pitch, y: rect.minY, width: pitch - 2, height: rect.height))
      }
    }
  }

  /// All only when all is there, and one as soon as there is something.
  static func filled(_ share: Double, of count: Int) -> Int {
    guard share > 0 else { return 0 }
    return share >= 1 ? count : min(max(Int(share * Double(count)), 1), count - 1)
  }
}

/// Under large letters of «Пиксель-арт».
struct HardShadow: ViewModifier {
  @Environment(\.palette) private var palette

  func body(content: Content) -> some View { content.shadow(color: Color(palette[.shade].resolved), radius: 0, x: 2, y: 2) }
}
