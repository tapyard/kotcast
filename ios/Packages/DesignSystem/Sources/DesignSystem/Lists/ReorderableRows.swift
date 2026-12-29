import SwiftUI

/// Rows that are moved by the grip of `EpisodeRow(variant: .queue)`, or by the actions of VoiceOver.
///
/// The rows under the finger only make room; `move` is called once, on the drop.
public struct ReorderableRows<Item: Identifiable, RowContent: View>: View {
  @State private var scroller = PageScroller()
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private let items: [Item]
  private let move: (_ from: Int, _ to: Int) -> Void
  private let row: (Item) -> RowContent

  private struct Drag {
    var id: Item.ID
    /// Of the finger on the screen.
    var translation: CGFloat = 0
    /// How far the page went under the finger.
    var scrolled: CGFloat = 0
    var location: CGFloat = 0
    var offset: CGFloat { translation + scrolled }
  }

  @State private var drag: Drag?
  @State private var heights: [Item.ID: CGFloat] = [:]

  /// - Parameter move: takes the item at `from` and puts it so that it stands at `to`.
  public init(
    _ items: [Item], move: @escaping (_ from: Int, _ to: Int) -> Void, @ViewBuilder row: @escaping (Item) -> RowContent
  ) {
    self.items = items
    self.move = move
    self.row = row
  }

  public var body: some View {
    let sizes = items.map { heights[$0.id] ?? 0 }
    let from = drag.flatMap { drag in items.firstIndex { $0.id == drag.id } }
    let to = from.map { Reorder.target(of: $0, movedBy: drag?.offset ?? 0, heights: sizes) }
    VStack(spacing: 0) {
      ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
        let isLifted = item.id == drag?.id
        row(item)
          .environment(\.rowGrip, grip(for: item.id, at: index))
          .background {
            if isLifted {
              LiftedPaper()
                .padding(.horizontal, -8)
            }
          }
          .onGeometryChange(for: CGFloat.self) {
            $0.size.height
          } action: {
            heights[item.id] = $0
          }
          .offset(y: isLifted ? drag?.offset ?? 0 : shift(of: index, from: from, to: to, heights: sizes))
          .zIndex(isLifted ? 1 : 0)
          .animation(isLifted || reduceMotion ? nil : .easeOut(duration: 0.18), value: to)
      }
    }
    .background { ScrollProbe(scroller: scroller) }
    .sensoryFeedback(.selection, trigger: to) { old, new in old != nil && new != nil }
    .task(id: drag?.id) { await scrollAtEdges() }
  }

  private func shift(of index: Int, from: Int?, to: Int?, heights: [CGFloat]) -> CGFloat {
    guard let from, let to else { return 0 }
    if index > from, index <= to { return -heights[from] }
    if index < from, index >= to { return heights[from] }
    return 0
  }

  private func grip(for id: Item.ID, at index: Int) -> RowGrip {
    RowGrip(
      changed: { translation, location in
        if drag?.id != id { drag = Drag(id: id) }
        drag?.translation = translation
        drag?.location = location
      },
      ended: { isDropped in
        guard let drag, let from = items.firstIndex(where: { $0.id == drag.id }) else {
          self.drag = nil
          return
        }
        let to = Reorder.target(of: from, movedBy: drag.offset, heights: items.map { heights[$0.id] ?? 0 })
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
          self.drag = nil
          if isDropped, to != from { move(from, to) }
        }
      },
      up: index > 0 ? { move(index, index - 1) } : nil,
      down: index < items.count - 1 ? { move(index, index + 1) } : nil)
  }

  private func scrollAtEdges() async {
    while drag != nil, !Task.isCancelled {
      try? await Task.sleep(for: .milliseconds(16))
      guard let room = scroller.room, let location = drag?.location else { continue }
      let speed = Reorder.scrollSpeed(at: location, in: room.visible)
      if speed != 0 { drag?.scrolled += scroller.scroll(by: speed) }
    }
  }
}

enum Reorder {
  /// The place where the dragged row falls: it passes a neighbour when its edge is over the middle of the neighbour.
  static func target(of index: Int, movedBy offset: CGFloat, heights: [CGFloat]) -> Int {
    var place = index
    var rest = abs(offset)
    let step = offset < 0 ? -1 : 1
    while heights.indices.contains(place + step), rest > heights[place + step] / 2 {
      rest -= heights[place + step]
      place += step
    }
    return place
  }

  /// Points per frame while the finger is within 70 points of an edge.
  static func scrollSpeed(at y: CGFloat, in range: ClosedRange<CGFloat>) -> CGFloat {
    let zone: CGFloat = 70
    if y < range.lowerBound + zone { return -min((range.lowerBound + zone - y) / zone, 1) * 9 }
    if y > range.upperBound - zone { return min((y - range.upperBound + zone) / zone, 1) * 9 }
    return 0
  }
}

/// What a row needs to be moved.
struct RowGrip {
  /// Translation and place of the finger on the screen.
  var changed: (CGFloat, CGFloat) -> Void
  /// `false` when the system took the touch away.
  var ended: (Bool) -> Void
  var up: (() -> Void)?
  var down: (() -> Void)?
}

extension EnvironmentValues {
  @Entry var rowGrip: RowGrip?
}

struct GripHandle: View {
  var grip: RowGrip
  var title: String
  @GestureState private var isHeld = false
  @State private var isDropped = false

  var body: some View {
    Icon(.grip, size: 20)
      .foregroundStyle(.muted)
      .frame(width: 44, height: 44)
      .contentShape(.rect)
      .highPriorityGesture(
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
          .updating($isHeld) { _, held, _ in held = true }
          .onChanged {
            isDropped = false
            grip.changed($0.translation.height, $0.location.y)
          }
          .onEnded { _ in
            isDropped = true
            grip.ended(true)
          }
      )
      // Without `onEnded` the system has cancelled the touch.
      .onChange(of: isHeld) {
        #if canImport(UIKit)
          SwipeBackDelegate.shared.isBlocked = isHeld
        #endif
        if !isHeld, !isDropped { grip.ended(false) }
      }
      .accessibilityElement()
      .accessibilityLabel(Text("Изменить порядок: \(title)", bundle: .module))
      .modifier(MoveActions(grip: grip))
  }
}

struct MoveActions: ViewModifier {
  var grip: RowGrip?

  func body(content: Content) -> some View {
    content.accessibilityActions {
      if let up = grip?.up { Button(String(localized: "Переместить выше", bundle: .module), action: up) }
      if let down = grip?.down { Button(String(localized: "Переместить ниже", bundle: .module), action: down) }
    }
  }
}

private struct LiftedPaper: View {
  @Environment(\.theme) private var theme

  var body: some View {
    if theme.isDrawn {
      Color.clear.plate(.panel, 12, hasShadow: true)
    } else {
      RoundedRectangle(cornerRadius: 14).fill(.panel).shadow(color: .black.opacity(0.18), radius: 12, y: 4)
    }
  }
}
