import SwiftUI

/// Pictures on a grid. The drawings are the same as those of the other themes: a cell is filled where the middle of it lies in the drawing.
struct PixelArt: Equatable, Sendable {
  let columns: Int
  let rows: Int
  private let filled: [Bool]

  /// - Parameter drawing: in a box of `size`.
  init(_ drawing: Path, in size: CGSize, columns: Int) {
    let cell = size.width / CGFloat(columns)
    let rows = Int((size.height / cell).rounded())
    self.columns = columns
    self.rows = rows
    filled = (0..<rows * columns).map { index in
      // Not exactly the middle: on the ends of a curve the answer is by chance.
      drawing.contains(CGPoint(x: (CGFloat(index % columns) + 0.503) * cell, y: (CGFloat(index / columns) + 0.497) * cell))
    }
  }

  /// Rows of a picture by hand; everything but a dot and a space is filled.
  init(_ picture: [String]) {
    let width = picture.map(\.count).max() ?? 0
    (columns, rows) = (width, picture.count)
    filled = picture.flatMap { row in
      let cells = row.map { $0 != "." && $0 != " " }
      return cells + [Bool](repeating: false, count: width - cells.count)
    }
  }

  func isFilled(_ column: Int, _ row: Int) -> Bool { filled[row * columns + column] }

  var count: Int { filled.count { $0 } }
}

/// Draws the cells as squares, without seams between those that touch.
struct PixelArtShape: Shape {
  var art: PixelArt

  init(_ art: PixelArt) { self.art = art }

  nonisolated func path(in rect: CGRect) -> Path {
    let cell = min(rect.width / CGFloat(max(art.columns, 1)), rect.height / CGFloat(max(art.rows, 1)))
    let origin = CGPoint(x: rect.midX - cell * CGFloat(art.columns) / 2, y: rect.midY - cell * CGFloat(art.rows) / 2)
    return Path { path in
      for row in 0..<art.rows {
        var column = 0
        while column < art.columns {
          let start = column
          while column < art.columns, art.isFilled(column, row) { column += 1 }
          if column > start {
            path.addRect(
              CGRect(
                x: origin.x + CGFloat(start) * cell, y: origin.y + CGFloat(row) * cell, width: CGFloat(column - start) * cell,
                height: cell + 0.1))
          } else {
            column += 1
          }
        }
      }
    }
  }
}
