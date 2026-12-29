import SwiftUI

/// The top of the page of a book: the cover with a few facts beside it, then the title over the whole width.
public struct BookHeader: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  private let title: String
  private let author: String
  private let facts: [String]
  private let cover: CoverArt?

  /// - Parameter facts: a line for each: «Читает …», the series, the year and the length. Empty ones are left out.
  public init(title: String, author: String, facts: [String], cover: CoverArt?) {
    self.title = title
    self.author = author
    self.facts = facts.filter { !$0.isEmpty }
    self.cover = cover
  }

  public var body: some View {
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
    VStack(alignment: .leading, spacing: 16) {
      layout {
        Cover(cover, side: 78)
        VStack(alignment: .leading, spacing: 4) {
          if !author.isEmpty { Words(author).textRole(.strong) }
          ForEach(Array(facts.enumerated()), id: \.offset) { Words($0.element).textRole(.note).foregroundStyle(.muted) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
      }
      // «Жизнь и удивительные приключения…» would fill the screen.
      Words(title: title).textRole(title.count > 60 ? .empty : .episode).accessibilityAddTraits(.isHeader)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.bottom, 10)
  }
}

/// How far the listener is in a book: the part, what is left, and the bar. It follows the sound, so it stands in a view of its own.
public struct BookProgress: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  private let place: String
  private let left: String?
  private let share: Double?

  /// - Parameters:
  ///   - place: «Часть 4 из 34», «34 части», «прослушано».
  ///   - left: «осталось 7 ч 49 мин»
  ///   - share: `nil`: without the bar, before the beginning and after the end.
  public init(_ place: String, left: String? = nil, share: Double? = nil) {
    self.place = place
    self.left = left
    self.share = share
  }

  public var body: some View {
    let layout =
      typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
    VStack(alignment: .leading, spacing: 9) {
      layout {
        Text(verbatim: place).frame(maxWidth: .infinity, alignment: .leading)
        if let left { Text(verbatim: left) }
      }
      .textRole(.note).monospacedDigit().foregroundStyle(.muted)
      if let share { ShareBar(share: share, height: 4, least: 4) }
    }
    .padding(.bottom, 19)
    .accessibilityElement(children: .combine)
  }
}

/// A file of a book. Its height follows from its title, so that it may stand in `EpisodeRows` with `hasFullLines`.
public struct PartRow: View {
  public enum Mark: Equatable, Sendable {
    case none
    /// Heard to its end.
    case heard
    /// The listener stopped in it.
    case place
    case sounding
  }

  @Environment(\.dynamicTypeSize) private var typeSize
  private let number: Int
  private let count: Int
  private let title: String
  private let duration: TimeInterval?
  private let mark: Mark
  private let action: () -> Void

  /// - Parameter count: how many there are: all titles begin at one line.
  public init(_ number: Int, of count: Int, title: String, duration: TimeInterval?, mark: Mark, action: @escaping () -> Void) {
    self.number = number
    self.count = count
    self.title = title
    self.duration = duration
    self.mark = mark
    self.action = action
  }

  private var isCurrent: Bool { mark == .place || mark == .sounding }

  public var body: some View {
    Button(action: action) {
      RowBody {
        if typeSize.isAccessibilitySize {
          VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
              digits(String(number)).foregroundStyle(isCurrent ? .accent : .muted)
              picture
            }
            words
            length
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        } else {
          ZStack {
            digits(String(repeating: "0", count: max(String(count).count, 2))).hidden()
            digits(String(number)).foregroundStyle(isCurrent ? .accent : .muted)
          }
          words.frame(maxWidth: .infinity, alignment: .leading)
          length
          picture.frame(minWidth: 18)
        }
      }
    }
    .buttonStyle(PressStyle())
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: spoken))
    .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
    .accessibilityAction(.default, action)
  }

  private var words: some View {
    Words(title).textRole(isCurrent ? .strong : .body).foregroundStyle(isCurrent ? .accent : .ink).multilineTextAlignment(.leading)
  }

  @ViewBuilder private var length: some View {
    if let duration, duration > 0 { digits(Format.clock(duration)).foregroundStyle(isCurrent ? .accent : .muted) }
  }

  @ViewBuilder private var picture: some View {
    switch mark {
    case .none: Color.clear.frame(width: 18, height: 1)
    case .heard: TextIcon(.check, size: 17).foregroundStyle(.muted)
    case .place: TextIcon(.bookmark, size: 17).foregroundStyle(.accent)
    case .sounding: TextIcon(.waves, size: 18).foregroundStyle(.accent)
    }
  }

  private func digits(_ text: String) -> some View {
    Text(verbatim: text).textRole(isCurrent ? .smallStrong : .note).monospacedDigit().lineLimit(1).fixedSize()
  }

  private var spoken: String {
    let state: String? =
      switch mark {
      case .none: nil
      case .heard: String(localized: "прослушано", bundle: .module)
      case .place: String(localized: "Текущая часть", bundle: .module)
      case .sounding: String(localized: "сейчас играет", bundle: .module)
      }
    return [String(number), title, duration.flatMap { $0 > 0 ? Format.spoken($0) : nil }, state].compactMap(\.self).joined(separator: ", ")
  }
}

/// «134 книги» and how they are sorted, below the field of a list. A press opens the choice.
public struct SortLine: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  private let count: String
  private let order: LocalizedStringResource
  private let action: () -> Void

  public init(_ count: String, order: LocalizedStringResource, action: @escaping () -> Void) {
    self.count = count
    self.order = order
    self.action = action
  }

  public var body: some View {
    let layout =
      typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 12))
    layout {
      Text(verbatim: count).textRole(.note).monospacedDigit().foregroundStyle(.muted).frame(maxWidth: .infinity, alignment: .leading)
      Button(action: action) {
        HStack(spacing: 7) {
          Words(order).textRole(.body).multilineTextAlignment(.leading)
          TextIcon(.down, size: 14)
        }
        .foregroundStyle(.accent).frame(minHeight: 44).contentShape(.rect)
      }
      .buttonStyle(PressStyle())
      // The count gives way, not the words.
      .layoutPriority(1)
      .accessibilityLabel(Text("Сортировка", bundle: .module))
      .accessibilityValue(Text(order))
    }
    .padding(.top, 8)
  }
}
