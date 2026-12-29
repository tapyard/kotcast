import SwiftUI
import Synchronization

/// The icons of the app, drawn from the prototype's paths.
public struct Icon: View {
  public enum Name: String, CaseIterable, Sendable {
    case waves
    case shelf
    case search
    case back
    case forward
    case down
    case queue
    case more
    case gear
    case play
    case pause
    case phone
    case download
    case check
    case close
    case plus
    case lines
    case link
    case moon
    case list
    case airplay
    case headphones
    case info
    case nextChapter
    case flag
    case trash
    case restore
    case archive
    /// Three lines to drag a row by.
    case grip
    case previousChapter
    /// Back by `SkipSeconds.back`, the number inside.
    case skipBack
    /// Forward by `SkipSeconds.forward`.
    case skipForward
    /// On the phone.
    case loaded
    case transcript
    case edit
    /// The tab «Подкасты».
    case podcasts
    case bookmark
    /// Saved.
    case marked
    /// «Заметки»
    case notes
    case globe
    case genre
    /// «Хранилище»
    case disk
  }

  @Environment(\.theme) private var theme
  @Environment(\.skipSeconds) private var skip
  private let name: Name
  private let size: CGFloat

  /// - Parameter size: side of the square in points. Icons do not grow with the text by themselves.
  public init(_ name: Name, size: CGFloat = 22) {
    self.name = name
    self.size = size
  }

  public var body: some View {
    glyph
      .frame(width: size, height: size)
      .accessibilityHidden(true)
  }

  @ViewBuilder private var glyph: some View {
    if theme == .pixel {
      PixelArtShape(name.art).overlay { if name == .skipBack || name == .skipForward { seconds(17) } }
    } else {
      drawn
    }
  }

  @ViewBuilder private var drawn: some View {
    switch name {
    case .loaded:
      theme.form(Circle()).inset(by: size / 24).overlay {
        Glyph(name: .loaded).stroke(.page, style: stroke(2.4 * size / 24))
      }
    case .skipBack, .skipForward:
      Glyph(name: name).stroke(style: stroke(2.8 * size / 44))
        .overlay { seconds(15) }
    case .play, .pause, .flag, .nextChapter, .previousChapter, .marked:
      Glyph(name: name).overlay {
        Glyph(name: name).stroke(style: stroke((name == .play || name == .pause ? 0.55 : 1.9) * size / 24))
      }
    default:
      Glyph(name: name).stroke(style: stroke(name.weight * size / 24))
    }
  }

  private func seconds(_ height: CGFloat) -> some View {
    Text(verbatim: "\(name == .skipBack ? skip.back : skip.forward)")
      .font(theme.font(height * size / 44, .semibold))
      .fixedSize()
      .offset(y: 1.6 * size / 44)
  }

  /// With sharp ends and corners in «Терминал».
  private func stroke(_ width: CGFloat) -> StrokeStyle {
    let isSharp = theme == .terminal
    return StrokeStyle(lineWidth: width, lineCap: isSharp ? .square : .round, lineJoin: isSharp ? .miter : .round, miterLimit: 3)
  }
}

extension Icon.Name {
  /// Each is drawn once, when it is first asked for: all together would be felt.
  private static let arts = Mutex<[Icon.Name: PixelArt]>([:])

  var art: PixelArt {
    Self.arts.withLock { arts in
      if let known = arts[self] { return known }
      let new = makeArt()
      arts[self] = new
      return new
    }
  }

  private func makeArt() -> PixelArt {
    let path = Path(svg: svg)
    func line(_ width: CGFloat) -> Path { path.strokedPath(StrokeStyle(lineWidth: width, lineCap: .square, lineJoin: .miter)) }
    let size = CGSize(width: box, height: box)
    return switch self {
    case .play, .pause, .flag, .nextChapter, .previousChapter, .marked: PixelArt(path.union(line(1)), in: size, columns: 16)
    case .loaded: PixelArt(Path(CGRect(x: 1, y: 1, width: 22, height: 22)).subtracting(line(2.2)), in: size, columns: 16)
    case .skipBack, .skipForward: PixelArt(line(2.6), in: size, columns: 24)
    default: PixelArt(line(self == .more ? 3 : 1.7), in: size, columns: 16)
    }
  }
}

/// An icon beside text: it grows with it, but not so far that it takes the room of the words.
struct TextIcon: View {
  @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
  private let name: Icon.Name
  private let size: CGFloat

  init(_ name: Icon.Name, size: CGFloat) {
    self.name = name
    self.size = size
  }

  var body: some View { Icon(name, size: size * min(max(scale, 1), 1.6)) }
}

extension Icon.Name {
  fileprivate var weight: CGFloat {
    switch self {
    case .more: 3.5
    case .shelf, .podcasts: 2.6
    default: 1.9
    }
  }

  fileprivate var box: CGFloat { self == .skipBack || self == .skipForward ? 44 : 24 }

  var svg: String {
    switch self {
    case .waves: "M3 9v6M7.5 5v14M12 2v20M16.5 7v10M21 5v14"
    case .shelf: "M3 4v16M8 4v16M13 4v16M17 4l4 15"
    case .search: "M17 17l5 5M19 10.5A8.5 8.5 0 1 1 2 10.5a8.5 8.5 0 0 1 17 0"
    case .back: "M15 4l-8 8 8 8"
    case .forward: "M9 5l7 7-7 7"
    case .down: "M4 8l8 8 8-8"
    case .queue: "M3 5h18M3 11h10M3 17h10M17 12l5 4-5 4z"
    case .more: "M5 12h.2M12 12h.2M19 12h.2"
    case .gear:
      "M10 2h4l.6 2.7 2.1 1.2 2.6-.8 2 3.5-2 2v2.8l2 2-2 3.5-2.6-.8-2.1 1.2L14 22h-4l-.6-2.7-2.1-1.2-2.6.8-2-3.5 2-2v-2.8l-2-2 2-3.5 2.6.8 2.1-1.2zM15.5 12a3.5 3.5 0 1 0-7 0 3.5 3.5 0 0 0 7 0"
    case .play: "M6 4.3Q6 2.5 7.7 3.5L20.3 11Q22 12 20.3 13L7.7 20.5Q6 21.5 6 19.7Z"
    case .pause:
      "M5.2 4Q5.2 3 6.2 3H9Q10 3 10 4V20Q10 21 9 21H6.2Q5.2 21 5.2 20ZM14 4Q14 3 15 3H17.8Q18.8 3 18.8 4V20Q18.8 21 17.8 21H15Q14 21 14 20Z"
    case .phone: "M8 2h8q2 0 2 2v16q0 2-2 2H8q-2 0-2-2V4q0-2 2-2M10.5 19h3"
    case .download: "M12 3v12m-5-5 5 5 5-5M4 16v3q0 2 2 2h12q2 0 2-2v-3"
    case .check: "M4 12l5.5 5.5L20 6.5"
    case .close: "M5 5l14 14m0-14L5 19"
    case .plus: "M4 12h16M12 4v16"
    case .lines: "M4 5h16M4 10h16M4 15h13M4 20h8"
    case .link: "M10 14l4-4M7 12l-2 2a4 4 0 1 0 5 6l4-4a4 4 0 0 0 0-5M17 12l2-2a4 4 0 1 0-5-6l-4 4a4 4 0 0 0 0 5"
    case .moon: "M20.5 15A9.3 9.3 0 0 1 9 3a9.5 9.5 0 1 0 11.5 12z"
    case .list: "M3 5h1M3 12h1M3 19h1M9 5h12M9 12h12M9 19h12"
    case .airplay: "M5 17H4q-2 0-2-2V5q0-2 2-2h16q2 0 2 2v10q0 2-2 2h-1M12 13l6 8H6z"
    case .headphones: "M3 15v-3a9 9 0 1 1 18 0v3M3 14q0-2 2-2h2v9H5q-2 0-2-2zM21 14q0-2-2-2h-2v9h2q2 0 2-2z"
    case .info: "M22 12a10 10 0 1 1-20 0 10 10 0 1 1 20 0M12 11v6M12 7v.5"
    case .nextChapter: "M5 5v14l11-7zM19 5v14"
    case .flag: "M5 22V3M5 4h13l-3.5 4.5L18 13H5"
    case .trash: "M3 6h18M9 6V3h6v3m-10 0 1.5 15h11L19 6M10 10v7m4-7v7"
    case .restore: "M4 11a8 8 0 1 1 1.6 6M4 4v7h7"
    case .archive: "M3 4h18v5H3zM5 9v11h14V9M10 13h4"
    case .grip: "M4 7h16M4 12h16M4 17h16"
    case .previousChapter: "M19 5v14l-11-7zM5 5v14"
    case .skipBack: "M22 7a16.5 16.5 0 1 1-13 6M22 2l-5 5 5 5"
    case .skipForward: "M22 7a16.5 16.5 0 1 0 13 6M22 2l5 5-5 5"
    case .loaded: "M12 6v11m-4.5-4.5L12 17l4.5-4.5"
    case .transcript: "M4 3h16q2 0 2 2v11q0 2-2 2h-9l-5 4v-4H4q-2 0-2-2V5q0-2 2-2M6.5 8h11m-11 5h7"
    case .edit: "M14 6l4 4M4 16l13-13q1-1 2 0l2 2q1 1 0 2L8 20l-5 1z"
    case .podcasts:
      "M5.5 17.5a9.4 9.4 0 1 1 13 0M8 14a5.6 5.6 0 1 1 8 0M10.3 10a1.7 1.7 0 1 1 3.4 0 1.7 1.7 0 0 1-3.4 0M10 16q-.3-2 2-2t2 2l-.7 5q-.2 1-1.3 1t-1.3-1z"
    case .bookmark, .marked: "M5 5q0-2 2-2h10q2 0 2 2v16l-7-4.5L5 21z"
    case .notes: "M6 3h12q3 0 3 3v9l-6 6H6q-3 0-3-3V6q0-3 3-3M15 21v-4q0-2 2-2h4M7 8h10M7 12h6"
    case .globe:
      "M22 12a10 10 0 1 1-20 0 10 10 0 1 1 20 0M2 12h20M12 2C6 7 6 17 12 22M12 2c6 5 6 15 0 20"
    case .disk: "M3 11l3-7h12l3 7v7q0 2-2 2H5q-2 0-2-2zM3 12h18m-4 4h.3"
    case .genre: "M4 4h6v6H4zM14 4h6v6h-6zM4 14h6v6H4zM14 14h6v6h-6z"
    }
  }
}

private struct Glyph: Shape {
  // Parsed once: the same few paths are drawn in every row.
  private static let paths = Dictionary(
    uniqueKeysWithValues: Icon.Name.allCases.map { ($0, Path(svg: $0.svg)) })

  var name: Icon.Name

  func path(in rect: CGRect) -> Path {
    let scale = min(rect.width, rect.height) / name.box
    return Self.paths[name]!.applying(CGAffineTransform(scaleX: scale, y: scale))
  }
}

/// How much of an episode is on the phone: a ring, or four quarters of a block.
struct ProgressRing: View {
  @Environment(\.theme) private var theme
  var share: Double
  var size: CGFloat = 16

  var body: some View {
    let style = StrokeStyle(lineWidth: 2.6 * size / 20, lineCap: .round)
    Group {
      if theme.isDrawn {
        Quarters(range: 0..<4).fill(.missing).overlay { Quarters(range: 0..<BlockBar.filled(share, of: 4)).fill(.accent) }
      } else {
        ZStack {
          Circle().stroke(.missing, style: style)
          Circle().trim(from: 0, to: min(max(share, 0), 1)).stroke(.accent, style: style)
            .rotationEffect(.degrees(-90))
        }
      }
    }
    .padding(size / 10)
    .frame(width: size, height: size)
    .accessibilityHidden(true)
  }
}

/// Clockwise from the upper right one, as the ring goes.
private struct Quarters: Shape {
  var range: Range<Int>

  func path(in rect: CGRect) -> Path {
    let gap = max(rect.width / 9, 1)
    let side = (rect.width - gap) / 2
    return Path { path in
      for index in range {
        let (column, row) = [(1, 0), (1, 1), (0, 1), (0, 0)][index]
        path.addRect(
          CGRect(x: rect.minX + CGFloat(column) * (side + gap), y: rect.minY + CGFloat(row) * (side + gap), width: side, height: side))
      }
    }
  }
}
