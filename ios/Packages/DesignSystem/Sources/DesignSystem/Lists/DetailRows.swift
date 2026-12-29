import SwiftUI

/// One stretch of listening: when it was, from where to where, how long. A press goes on from its end.
public struct HistoryRow: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  private let date: Date
  private let from: TimeInterval
  private let to: TimeInterval
  private let action: () -> Void

  public init(date: Date, from: TimeInterval, to: TimeInterval, action: @escaping () -> Void) {
    self.date = date
    self.from = from
    self.to = to
    self.action = action
  }

  public var body: some View {
    let isAX = typeSize.isAccessibilitySize
    let length = Text(verbatim: Format.spent(to - from)).textRole(.body).foregroundStyle(.muted)
    Button(action: action) {
      RowBody {
        VStack(alignment: .leading, spacing: 4) {
          Words(Format.when(date)).textRole(.strong)
          Text(verbatim: "\(Format.clock(from)) – \(Format.clock(to))").textRole(.note).monospacedDigit()
            .foregroundStyle(.muted)
          if isAX { length }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if !isAX { length }
      }
    }
    .buttonStyle(PressStyle())
    .accessibilityHint(Text("Продолжить с \(Format.clock(to))", bundle: .module))
  }
}

public struct ChapterItem: Equatable, Sendable {
  var start: TimeInterval
  var title: String

  public init(start: TimeInterval, title: String) {
    self.start = start
    self.title = title
  }
}

/// The chapters of an episode: start, name, and a mark on the one that sounds now. All names begin at one line.
public struct ChapterRows: View {
  private let chapters: [ChapterItem]
  private let current: Int?
  private let shown: Int?
  private let action: (Int) -> Void
  @State private var isLit = false

  /// - Parameters:
  ///   - current: index of the chapter that sounds now.
  ///   - shown: index of the chapter to scroll to and blink a couple of times as the list appears, as a messenger shows the first unread
  ///     message; the list must stand in a scroll view.
  ///   - action: gets the index of the pressed one.
  public init(_ chapters: [ChapterItem], current: Int?, shown: Int? = nil, action: @escaping (Int) -> Void) {
    self.chapters = chapters
    self.current = current
    self.shown = shown
    self.action = action
  }

  public var body: some View {
    let longest = chapters.map { Format.clock($0.start) }.max { $0.count < $1.count } ?? ""
    ScrollViewReader { scroller in
      Rows {
        ForEach(Array(chapters.enumerated()), id: \.offset) { index, chapter in
          ChapterRow(chapter: chapter, longestTime: longest, isCurrent: index == current, isLit: isLit && index == shown) { action(index) }
            .id(Place(index: index))
        }
      }
      .task {
        guard let shown, chapters.indices.contains(shown) else { return }
        // Once the rows are laid out.
        await Task.yield()
        scroller.scrollTo(Place(index: shown), anchor: .center)
        // While the sheet comes up, then twice.
        try? await Task.sleep(for: .milliseconds(350))
        for _ in 0..<2 {
          withAnimation(.easeInOut(duration: 0.25)) { isLit = true }
          try? await Task.sleep(for: .milliseconds(450))
          withAnimation(.easeInOut(duration: 0.35)) { isLit = false }
          try? await Task.sleep(for: .milliseconds(400))
        }
      }
    }
  }

  /// Of a row, for the scroll view: unlike a bare number, it is no one else's.
  private struct Place: Hashable { var index: Int }
}

private struct ChapterRow: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.theme) private var theme
  var chapter: ChapterItem
  var longestTime: String
  var isCurrent: Bool
  /// Blinks under it.
  var isLit = false
  var action: () -> Void

  var body: some View {
    let isAX = typeSize.isAccessibilitySize
    let layout =
      isAX ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
    // No button around it: the name can be selected and copied.
    RowBody {
      layout {
        ZStack(alignment: .leading) {
          if !isAX { time(longestTime).hidden() }
          time(Format.clock(chapter.start)).foregroundStyle(.accent)
        }
        #if canImport(UIKit)
          SelectableWords(chapter.title, .body, action: action).frame(maxWidth: .infinity, alignment: .leading)
        #else
          Words(chapter.title).textRole(.body).frame(maxWidth: .infinity, alignment: .leading)
        #endif
      }
      if isCurrent { TextIcon(.waves, size: 18).foregroundStyle(.muted) }
    }
    .background { Button(action: action) { Color.clear.contentShape(.rect) }.buttonStyle(.plain) }
    .background {
      RoundedRectangle(cornerRadius: theme.isDrawn ? 0 : 12, style: .continuous).fill(.wash)
        .padding(.horizontal, -8)
        .opacity(isLit ? 1 : 0)
        .allowsHitTesting(false)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: "\(Format.clock(chapter.start)), \(chapter.title)"))
    .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
    .accessibilityAction(.default, action)
  }

  private func time(_ text: String) -> some View {
    Text(verbatim: text).textRole(.smallStrong).monospacedDigit().lineLimit(1).fixedSize()
  }
}

/// A stretch of the episode that is on the phone, for the sheet «Загрузка».
public struct LoadedRangeRow: View {
  private let from: TimeInterval
  private let to: TimeInterval

  public init(from: TimeInterval, to: TimeInterval) {
    self.from = from
    self.to = to
  }

  public var body: some View {
    RowBody {
      DownloadMark(state: .downloaded, size: 18)
      Text(verbatim: "\(Format.clock(from)) – \(Format.clock(to))").textRole(.body).monospacedDigit()
    }
    .accessibilityElement(children: .combine)
  }
}
