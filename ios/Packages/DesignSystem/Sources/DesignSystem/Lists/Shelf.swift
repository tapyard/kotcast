import SwiftUI

/// A part of «Библиотека»: a title that opens the whole list, and its first two rows.
public struct Shelf<Item: Identifiable, RowContent: View, Beside: View>: View {
  private let title: LocalizedStringResource
  private let items: [Item]
  private let emptyText: LocalizedStringResource
  private let open: () -> Void
  private let row: (Item) -> RowContent
  private let beside: Beside

  /// - Parameters:
  ///   - emptyText: one line instead of the rows.
  ///   - beside: a `TextButton` at that line.
  public init(
    _ title: LocalizedStringResource, _ items: [Item], emptyText: LocalizedStringResource, open: @escaping () -> Void,
    @ViewBuilder row: @escaping (Item) -> RowContent, @ViewBuilder beside: () -> Beside = { EmptyView() }
  ) {
    self.title = title
    self.items = items
    self.emptyText = emptyText
    self.open = open
    self.row = row
    self.beside = beside()
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Button(action: open) {
        HStack(spacing: 5) {
          Words(title).textRole(.section)
          TextIcon(.forward, size: 18).foregroundStyle(.muted)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(.rect)
      }
      .buttonStyle(PressStyle())
      .accessibilityAddTraits(.isHeader)
      if items.isEmpty {
        HStack(spacing: 8) {
          Words(emptyText).textRole(.body).foregroundStyle(.muted).frame(maxWidth: .infinity, alignment: .leading)
          beside
        }
        .frame(minHeight: 44)
      } else {
        ShelfRows(Array(items.prefix(2)), row: row)
      }
    }
    .padding(.bottom, 17)
  }
}

/// A part of «Библиотека» that is no list of episodes: its title in the line of the others, and rows on a surface.
public struct ShelfCard<Content: View, Beside: View>: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  private let title: LocalizedStringResource
  private let content: Content
  private let beside: Beside

  /// - Parameters:
  ///   - content: a `Card`, and a `Notice` above it.
  ///   - beside: a small `TextButton` at the end of the title.
  public init(_ title: LocalizedStringResource, @ViewBuilder content: () -> Content, @ViewBuilder beside: () -> Beside) {
    self.title = title
    self.content = content()
    self.beside = beside()
  }

  public var body: some View {
    let layout =
      typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 12))
    VStack(alignment: .leading, spacing: 0) {
      layout {
        Words(title).textRole(.section).accessibilityAddTraits(.isHeader).frame(maxWidth: .infinity, alignment: .leading)
        beside
      }
      .frame(minHeight: 44)
      content
    }
    .padding(.bottom, 17)
  }
}

/// Rows of episodes with a line between them that begins at the text.
public struct ShelfRows<Item: Identifiable, RowContent: View>: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  private let items: [Item]
  private let row: (Item) -> RowContent

  public init(_ items: [Item], @ViewBuilder row: @escaping (Item) -> RowContent) {
    self.items = items
    self.row = row
  }

  public var body: some View {
    let first = items.first?.id
    LazyVStack(spacing: 0) {
      ForEach(items) { item in
        VStack(spacing: 0) {
          if item.id != first { RowLine(width: 0.65).padding(.leading, typeSize.isAccessibilitySize ? 0 : 58) }
          row(item)
        }
      }
    }
  }
}

/// An episode on a shelf. One that was begun shows how far it is.
public struct ShelfRow: View {
  /// Where the listener stopped.
  public struct Place: Equatable, Sendable {
    var position: TimeInterval
    var duration: TimeInterval

    public init(position: TimeInterval, duration: TimeInterval) {
      self.position = position
      self.duration = duration
    }
  }

  @Environment(\.dynamicTypeSize) private var typeSize
  private let episode: EpisodeRowData
  private let show: String
  private let place: Place?
  private let isPlaying: Bool
  private let open: () -> Void
  private let play: () -> Void

  /// - Parameter show: empty when the title says it already, as that of a book.
  public init(
    _ episode: EpisodeRowData, show: String, place: Place? = nil, isPlaying: Bool, open: @escaping () -> Void,
    play: @escaping () -> Void
  ) {
    self.episode = episode
    self.show = show
    self.place = place
    self.isPlaying = isPlaying
    self.open = open
    self.play = play
  }

  public var body: some View {
    let isAX = typeSize.isAccessibilitySize
    Group {
      if isAX {
        ZStack(alignment: .topTrailing) {
          main { VStack(alignment: .leading, spacing: 12) { label } }
          button.padding(.top, 11)
        }
      } else {
        HStack(spacing: 8) {
          main { HStack(spacing: 12) { label } }
          button
        }
      }
    }
  }

  private func main(@ViewBuilder label: () -> some View) -> some View {
    Button(action: open) {
      label()
        .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
        .padding(.vertical, typeSize.isAccessibilitySize ? 14 : 9)
        .contentShape(.rect)
    }
    .buttonStyle(PressStyle())
    .accessibilityLabel(Text(verbatim: show.isEmpty ? spoken : "\(show), \(spoken)"))
  }

  @ViewBuilder private var label: some View {
    Cover(episode.cover, side: 46)
    VStack(alignment: .leading, spacing: 4) {
      Words(title: episode.title).textRole(.strong).multilineTextAlignment(.leading)
        .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
      details
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder private var details: some View {
    if let place, episode.download.waiting == nil {
      let layout =
        typeSize.isAccessibilitySize
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 9))
      layout {
        ShareBar(share: place.position / max(place.duration, 1), height: 4).frame(width: typeSize.isAccessibilitySize ? nil : 56)
        Text(verbatim: "\(Format.clock(place.position)) / \(Format.clock(place.duration))").textRole(.note).monospacedDigit()
          .foregroundStyle(.muted)
      }
    } else {
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        DownloadMark(state: episode.download, size: 15)
        if episode.isSaved { SavedMark() }
        Text(verbatim: words).textRole(.note).foregroundStyle(episode.download.waiting == nil ? .muted : .accent)
          .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
      }
    }
  }

  /// The podcast is named while there is nothing to say about the listening.
  private var words: String {
    let details = episode.details(withDate: false, saysWaiting: true)
    guard episode.download.waiting == nil, case .fresh = episode.progress else { return details }
    return Format.joined([show, details])
  }

  private var spoken: String {
    var episode = episode
    if let place { episode.progress = .left(max(place.duration - place.position, 0)) }
    return episode.accessibilityLabel(withDate: false)
  }

  private var button: some View {
    RoundButton(
      isPlaying ? .pause : .play,
      label: isPlaying
        ? LocalizedStringResource("Пауза", bundle: .module)
        : place.map { LocalizedStringResource("Продолжить с \(Format.clock($0.position)): \(episode.title)", bundle: .module) }
          ?? LocalizedStringResource("Слушать \(episode.title)", bundle: .module),
      isOn: isPlaying, isQuiet: true, side: typeSize.isAccessibilitySize ? 52 : 44, action: play)
  }
}

/// The ways to other lists at the foot of «Библиотека»: side by side, one under another when the text is large.
public struct ShelfLinks<Content: View>: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  private let content: Content

  /// - Parameter content: `ShelfLink`s.
  public init(@ViewBuilder content: () -> Content) { self.content = content() }

  public var body: some View {
    VStack(spacing: 0) {
      RowLine()
      if typeSize > .xxLarge {
        Rows { content }
      } else {
        HStack(spacing: 12) {
          content
          Spacer(minLength: 0)
        }
      }
    }
  }
}

public struct ShelfLink: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  private let title: LocalizedStringResource
  private let icon: Icon.Name
  private let action: () -> Void

  public init(_ title: LocalizedStringResource, _ icon: Icon.Name, action: @escaping () -> Void) {
    self.title = title
    self.icon = icon
    self.action = action
  }

  public var body: some View {
    Button(action: action) {
      HStack(spacing: 7) {
        TextIcon(icon, size: 22).foregroundStyle(.accent)
        Words(title).textRole(TextRole(size: 17, weight: .medium, style: .body))
          .frame(maxWidth: typeSize > .xxLarge ? .infinity : nil, alignment: .leading)
        TextIcon(.forward, size: 14).foregroundStyle(.muted)
      }
      .frame(minHeight: 52)
      .contentShape(.rect)
    }
    .buttonStyle(PressStyle())
  }
}
