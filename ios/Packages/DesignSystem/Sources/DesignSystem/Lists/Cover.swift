import SwiftUI

/// The picture of a show or an episode, and the address it is known by: with it the whole screen can show it larger.
public struct CoverArt: Equatable, Sendable {
  var image: Image
  var url: URL?

  public init(_ image: Image, url: URL? = nil) {
    self.image = image
    self.url = url
  }
}

/// The picture of a show or an episode. The app loads it; without one a quiet placeholder is drawn. Held for a moment it opens over the
/// whole screen, wherever it stands; those of the calendar are too small for a finger.
public struct Cover: View {
  @Environment(\.theme) private var theme
  @Environment(\.metrics) private var metrics
  @Environment(\.coverViewer) private var viewer
  private let art: CoverArt?
  private let side: CGFloat
  private let corner: CGFloat?

  public init(_ art: CoverArt?, side: CGFloat = 57) { self.init(art, side: side, corner: nil) }

  init(_ art: CoverArt?, side: CGFloat, corner: CGFloat?) {
    self.art = art
    self.side = side
    self.corner = corner
  }

  public var body: some View {
    let corner = corner ?? side * metrics.cover
    let shape = theme.rounded(corner)
    ZStack {
      if let art {
        art.image.resizable().scaledToFill()
      } else {
        Rectangle().fill(.soft)
        Icon(.waves, size: side * 0.45).foregroundStyle(.muted)
      }
    }
    .frame(width: side, height: side)
    .clipShape(shape)
    .overlay {
      if theme.isDrawn {
        shape.strokeBorder(.frame, lineWidth: theme == .pixel && side > 30 ? 2 : 1)
      } else {
        shape.strokeBorder(Color(red: 0.506, green: 0.51, blue: 0.588).opacity(0.17), lineWidth: 1)
      }
    }
    #if canImport(UIKit)
      .overlay {
        if let viewer, let art, art.url != nil, side >= 36 {
          GeometryReader { place in
            // Before the button around the cover, which gets every shorter touch.
            Color.clear.contentShape(.rect).highPriorityGesture(
              LongPressGesture(minimumDuration: 0.35).onEnded { _ in
                viewer.show(art, from: place.frame(in: .global), corner: theme.isDrawn ? 0 : corner, theme: theme)
              })
          }
        }
      }
    #endif
    .accessibilityHidden(true)
  }
}
