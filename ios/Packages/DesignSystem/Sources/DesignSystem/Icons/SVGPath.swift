import SwiftUI

extension Path {
  /// Reads the `d` attribute of an SVG path. Only for the constant paths of this package.
  init(svg d: String) {
    self.init()
    var reader = SVGReader(d)
    var command: Character = "M"
    var start = CGPoint.zero
    var here = CGPoint.zero
    /// Of the curve before, for `T`.
    var lastControl: CGPoint?
    while let next = reader.command(repeating: command) {
      command = next
      let relative = command.isLowercase
      let base = relative ? here : .zero
      func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: base.x + x, y: base.y + y) }
      var control: CGPoint?
      defer { lastControl = control }
      switch command.uppercased() {
      case "M":
        here = point(reader.number(), reader.number())
        start = here
        move(to: here)
        command = relative ? "l" : "L"
      case "L":
        here = point(reader.number(), reader.number())
        addLine(to: here)
      case "H":
        here.x = base.x + reader.number()
        addLine(to: here)
      case "V":
        here.y = base.y + reader.number()
        addLine(to: here)
      case "Q":
        let bend = point(reader.number(), reader.number())
        here = point(reader.number(), reader.number())
        addQuadCurve(to: here, control: bend)
        control = bend
      case "T":
        // The bend before, mirrored.
        let bend = CGPoint(x: 2 * here.x - (lastControl ?? here).x, y: 2 * here.y - (lastControl ?? here).y)
        here = point(reader.number(), reader.number())
        addQuadCurve(to: here, control: bend)
        control = bend
      case "C":
        let (first, second) = (point(reader.number(), reader.number()), point(reader.number(), reader.number()))
        here = point(reader.number(), reader.number())
        addCurve(to: here, control1: first, control2: second)
      case "A":
        let radius = reader.number()
        _ = reader.number()  // the second radius: all arcs here are circles
        _ = reader.number()
        let large = reader.flag()
        let sweep = reader.flag()
        let end = point(reader.number(), reader.number())
        addCircleArc(from: here, to: end, radius: radius, large: large, sweep: sweep)
        here = end
      case "Z":
        closeSubpath()
        here = start
      default:
        preconditionFailure("the path has a command that is not read here: \(command)")
      }
    }
  }

  private mutating func addCircleArc(from a: CGPoint, to b: CGPoint, radius: CGFloat, large: Bool, sweep: Bool) {
    let half = hypot(b.x - a.x, b.y - a.y) / 2
    guard half > 0 else { return }
    let r = max(radius, half)
    let offset = (r * r - half * half).squareRoot() * (large == sweep ? -1 : 1)
    let center = CGPoint(
      x: (a.x + b.x) / 2 - offset * (b.y - a.y) / (2 * half),
      y: (a.y + b.y) / 2 + offset * (b.x - a.x) / (2 * half))
    addArc(
      center: center, radius: r,
      startAngle: .radians(atan2(a.y - center.y, a.x - center.x)),
      endAngle: .radians(atan2(b.y - center.y, b.x - center.x)),
      clockwise: !sweep)
  }
}

private struct SVGReader {
  private let text: [Character]
  private var index = 0

  init(_ text: String) { self.text = Array(text) }

  private mutating func skipSeparators() {
    while index < text.count, text[index] == " " || text[index] == "," { index += 1 }
  }

  /// The next command letter, or the last one again when numbers follow without a letter.
  mutating func command(repeating last: Character) -> Character? {
    skipSeparators()
    guard index < text.count else { return nil }
    guard text[index].isLetter else { return last }
    defer { index += 1 }
    return text[index]
  }

  mutating func flag() -> Bool {
    skipSeparators()
    defer { index += 1 }
    return text[index] == "1"
  }

  mutating func number() -> CGFloat {
    skipSeparators()
    let start = index
    var seenDot = false
    if index < text.count, text[index] == "-" { index += 1 }
    while index < text.count, text[index].isNumber || (text[index] == "." && !seenDot) {
      if text[index] == "." { seenDot = true }
      index += 1
    }
    precondition(index > start, "a number is missing in the path")
    return CGFloat(Double(String(text[start..<index]))!)
  }
}
