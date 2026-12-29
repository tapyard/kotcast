import SwiftUI

/// A titled part of a page; it stands directly in the column of the page.
public struct PageSection<Content: View, Trailing: View>: View {
  @Environment(\.isGrouped) private var isGrouped
  @Environment(\.theme) private var theme
  @Environment(\.sectionSpacing) private var spacing
  @Environment(\.dynamicTypeSize) private var typeSize
  private let title: LocalizedStringResource?
  private let footer: LocalizedStringResource?
  private let content: Content
  private let trailing: Trailing

  /// - Parameter trailing: a `TextButton` at the end of the title line.
  public init(
    _ title: LocalizedStringResource? = nil, footer: LocalizedStringResource? = nil,
    @ViewBuilder content: () -> Content, @ViewBuilder trailing: () -> Trailing = { EmptyView() }
  ) {
    self.title = title
    self.footer = footer
    self.content = content()
    self.trailing = trailing()
  }

  public var body: some View {
    let isSmall = isGrouped && !theme.isGlass
    if let title {
      heading(title, isSmall: isSmall)
        .padding(.top, spacing)
        .padding(.bottom, isSmall ? 7 : 10)
    } else {
      Color.clear.frame(height: spacing)
    }
    content
    if let footer {
      Note(footer).padding(.top, 8).padding(.horizontal, isSmall ? 12 : 0)
    }
  }

  @ViewBuilder private func heading(_ title: LocalizedStringResource, isSmall: Bool) -> some View {
    if isSmall {
      Words(title).textRole(.note).foregroundStyle(.muted).accessibilityAddTraits(.isHeader).padding(.horizontal, 12)
    } else {
      let layout =
        typeSize.isAccessibilitySize
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
      layout {
        if theme.isDrawn {
          HeadingLine(title: title)
        } else {
          Words(title).textRole(.section).accessibilityAddTraits(.isHeader)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // The button is taller than the line of the title and must not push it.
        trailing.padding(.vertical, -10)
      }
    }
  }
}

extension EnvironmentValues {
  /// Above every `PageSection`; a page may set its own.
  @Entry var sectionSpacing: CGFloat = 24
  @Entry var isInCard = false
}

/// Rows on one rounded surface, with lines between them.
public struct Card<Content: View>: View {
  @Environment(\.isGrouped) private var isGrouped
  @Environment(\.theme) private var theme
  @Environment(\.metrics) private var metrics
  private let content: Content

  public init(@ViewBuilder content: () -> Content) { self.content = content() }

  public var body: some View {
    Rows { content }
      .environment(\.isInCard, true)
      .padding(.horizontal, 15)
      .plate(isGrouped && !theme.isGlass ? .panel : .soft, metrics.card)
  }
}

/// Rows with lines between them, straight on the page or in a sheet. For a few rows; long lists are `EpisodeRows`.
public struct Rows<Content: View>: View {
  private let content: Content

  public init(@ViewBuilder content: () -> Content) { self.content = content() }

  public var body: some View {
    VStack(spacing: 0) {
      Group(subviews: content) { subviews in
        ForEach(subviews) { row in
          if row.id != subviews.first?.id { RowLine() }
          row
        }
      }
    }
  }
}

/// A long list of episodes: rows are made when they come on the screen, and dropped when they leave it. The height of a row must
/// follow from its item alone, never from something the row loads by itself.
public struct EpisodeRows<Item: Identifiable, RowContent: View>: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  private let items: [Item]
  private let hasFullLines: Bool
  private let row: (Item) -> RowContent

  /// - Parameter hasFullLines: for rows of podcasts: the lines are as wide as the page and as strong as in `Rows`.
  public init(_ items: [Item], hasFullLines: Bool = false, @ViewBuilder row: @escaping (Item) -> RowContent) {
    self.items = items
    self.hasFullLines = hasFullLines
    self.row = row
  }

  public var body: some View {
    let first = items.first?.id
    LazyVStack(spacing: 0) {
      ForEach(items) { item in
        VStack(spacing: 0) {
          if item.id != first {
            RowLine(width: hasFullLines ? 1 : 0.62).padding(.leading, hasFullLines || typeSize.isAccessibilitySize ? 0 : 70)
          }
          row(item)
        }
      }
    }
  }
}

/// «── Выпуски ─────», in «Пиксель-арт» with a block before it.
struct HeadingLine: View {
  @Environment(\.theme) private var theme
  @Environment(\.dynamicTypeSize) private var typeSize
  @ScaledMetric(relativeTo: .title2) private var block: CGFloat = 10
  var title: LocalizedStringResource

  var body: some View {
    let words = Words(title).textRole(.section).accessibilityAddTraits(.isHeader)
    if typeSize.isAccessibilitySize {
      words.frame(maxWidth: .infinity, alignment: .leading)
    } else {
      HStack(spacing: 9) {
        if theme == .pixel {
          Rectangle().fill(.accent).frame(width: block, height: block)
        } else {
          Rectangle().fill(.frame).frame(width: 12, height: 1)
        }
        // The line gives way, not the words.
        words.layoutPriority(1)
        if theme == .terminal { Rectangle().fill(.frame).frame(maxWidth: .infinity).frame(height: 1) } else { Spacer(minLength: 0) }
      }
    }
  }
}
