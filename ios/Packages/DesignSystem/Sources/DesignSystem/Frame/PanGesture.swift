import SwiftUI

/// A drag that begins only in one direction, so that scrolling around it goes on working.
struct PanGesture {
  enum Direction { case up, down, horizontal }

  struct Value: Equatable {
    var location: CGPoint
    var translation: CGSize
    /// Points per second.
    var velocity: CGSize
  }

  var direction: Direction
  var isEnabled = true
  var changed: (Value) -> Void
  /// `nil` when the system took the touch away.
  var ended: (Value?) -> Void
}

extension View {
  func onPan(
    _ direction: PanGesture.Direction, isEnabled: Bool = true,
    changed: @escaping (PanGesture.Value) -> Void, ended: @escaping (PanGesture.Value?) -> Void
  ) -> some View {
    #if canImport(UIKit)
      gesture(PanGesture(direction: direction, isEnabled: isEnabled, changed: changed, ended: ended))
    #else
      gesture(
        DragGesture(minimumDistance: 6)
          .onChanged { changed(PanGesture.Value($0)) }
          .onEnded { ended(PanGesture.Value($0)) },
        isEnabled: isEnabled)
    #endif
  }
}

#if canImport(UIKit)
  extension PanGesture: UIGestureRecognizerRepresentable {
    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator(direction) }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
      let pan = UIPanGestureRecognizer()
      pan.maximumNumberOfTouches = 1
      pan.delegate = context.coordinator
      return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) {
      if pan.isEnabled != isEnabled { pan.isEnabled = isEnabled }
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
      let velocity = pan.velocity(in: pan.view)
      let translation = pan.translation(in: pan.view)
      let value = Value(
        location: context.converter.localLocation,
        translation: CGSize(width: translation.x, height: translation.y),
        velocity: CGSize(width: velocity.x, height: velocity.y))
      switch pan.state {
      case .began, .changed: changed(value)
      case .ended: ended(value)
      case .cancelled, .failed: ended(nil)
      default: break
      }
    }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
      private let direction: Direction
      init(_ direction: Direction) { self.direction = direction }

      func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        // A handle of selected words is dragged, not the page under it.
        guard let pan = recognizer as? UIPanGestureRecognizer, SelectableTextView.selecting == nil else { return false }
        let velocity = pan.velocity(in: pan.view)
        switch direction {
        case .horizontal: return abs(velocity.x) > abs(velocity.y)
        case .up: return -velocity.y > abs(velocity.x)
        case .down: return velocity.y > abs(velocity.x) && !isScrolledDown(under: pan)
        }
      }

      /// A drag down closes only from the top of the text; elsewhere it scrolls.
      private func isScrolledDown(under pan: UIPanGestureRecognizer) -> Bool {
        var view = pan.view?.hitTest(pan.location(in: pan.view), with: nil)
        while let current = view {
          if let scroll = current as? UIScrollView, scroll.contentOffset.y > -scroll.adjustedContentInset.top + 1 {
            return true
          }
          view = current.superview
        }
        return false
      }

      func gestureRecognizer(
        _ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
      ) -> Bool {
        // Scrolling, but not the held finger that selects in a text, which is a scroll view too.
        other is UIPanGestureRecognizer && other.view is UIScrollView
      }
    }
  }
#else
  extension PanGesture.Value {
    init(_ drag: DragGesture.Value) {
      self.init(location: drag.location, translation: drag.translation, velocity: drag.velocity)
    }
  }
#endif

/// When a dragged layer goes on to the other end instead of coming back.
enum DragRule {
  /// - Parameters:
  ///   - distance: how far the finger went in the wanted direction.
  ///   - speed: its speed in that direction at the end.
  static func commits(distance: CGFloat, of travel: CGFloat, speed: CGFloat) -> Bool {
    speed > 600 || (distance > travel * 0.25 && speed > -600)
  }
}
