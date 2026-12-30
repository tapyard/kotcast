import SwiftUI

/// Another app and how to get a file out of it: a press opens the way, another one closes it. In a `Card`.
public struct HintRow: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var isOpen = false
  private let title: String
  private let value: String?
  private let hint: LocalizedStringResource

  public init(_ title: String, value: String? = nil, hint: LocalizedStringResource) {
    self.title = title
    self.value = value
    self.hint = hint
  }

  public var body: some View {
    Button {
      withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) { isOpen.toggle() }
    } label: {
      RowBody {
        VStack(alignment: .leading, spacing: 6) {
          HStack(spacing: 12) {
            Words(title).textRole(.body).frame(maxWidth: .infinity, alignment: .leading)
            if let value { Text(verbatim: value).textRole(.note).foregroundStyle(.muted) }
            TextIcon(.down, size: 15).foregroundStyle(.muted).rotationEffect(.degrees(isOpen ? 180 : 0))
          }
          if isOpen { Words(hint).textRole(.note).foregroundStyle(.sub).multilineTextAlignment(.leading).transition(.opacity) }
        }
      }
    }
    .buttonStyle(PressStyle())
    .accessibilityHint(isOpen ? Text(verbatim: "") : Text("Показать, где взять файл", bundle: .module))
  }
}

/// A podcast to choose, with a round tick. In `EpisodeRows(…, hasFullLines: true)`.
public struct PickShowRow: View {
  @Environment(\.theme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dynamicTypeSize) private var typeSize
  private let name: String
  private let subtitle: String?
  private let cover: CoverArt?
  private let rank: Int?
  private let isChosen: Bool
  private let isLit: Bool
  private let action: () -> Void

  /// - Parameter isLit: the app has chosen it by itself and says so: a surface under the row, animated by the screen.
  public init(
    name: String, subtitle: String?, cover: CoverArt?, rank: Int? = nil, isChosen: Bool, isLit: Bool = false, action: @escaping () -> Void
  ) {
    self.name = name
    self.subtitle = subtitle
    self.cover = cover
    self.rank = rank
    self.isChosen = isChosen
    self.isLit = isLit
    self.action = action
  }

  public var body: some View {
    Button(action: action) {
      RowBody {
        Cover(cover, side: 56)
        if let rank, !typeSize.isAccessibilitySize {
          Text(verbatim: String(rank)).textRole(.smallStrong).monospacedDigit().lineLimit(1).fixedSize().frame(minWidth: 18)
        }
        VStack(alignment: .leading, spacing: 4) {
          Words(name).textRole(.strong)
          if let subtitle, !subtitle.isEmpty { Words(subtitle).textRole(.note).foregroundStyle(.muted).lineLimit(2) }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        tick
      }
      .background {
        theme.rounded(14).fill(.wash).padding(.horizontal, -10).opacity(isLit ? 1 : 0)
      }
    }
    .buttonStyle(PressStyle())
    .accessibilityAddTraits(isChosen ? .isSelected : [])
    .sensoryFeedback(.selection, trigger: isChosen)
  }

  private var tick: some View {
    let form = theme.form(Circle())
    return ZStack {
      form.strokeBorder(.loaded, lineWidth: 2)
      form.fill(.accent)
        .overlay { Icon(.check, size: 16).foregroundStyle(.page) }
        .scaleEffect(isChosen ? 1 : 0.3)
        .opacity(isChosen ? 1 : 0)
    }
    .frame(width: 28, height: 28)
    .animation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.45), value: isChosen)
  }
}

/// Covers that come one after another while podcasts are added.
public struct CoverGrid: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private let covers: [CoverArt?]

  public init(_ covers: [CoverArt?]) { self.covers = covers }

  public var body: some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 58), spacing: 10)], spacing: 10) {
      ForEach(covers.indices, id: \.self) { index in
        Cover(covers[index], side: 58).transition(reduceMotion ? .opacity : .scale(scale: 0.5).combined(with: .opacity))
      }
    }
    .animation(.spring(duration: 0.4, bounce: 0.3), value: covers.count)
    .accessibilityHidden(true)
  }
}

/// «✓ Подкасты  23»: one thing that is done, with its number.
public struct DoneRow: View {
  private let title: LocalizedStringResource
  private let value: String

  public init(_ title: LocalizedStringResource, _ value: String) {
    self.title = title
    self.value = value
  }

  public var body: some View {
    RowBody {
      TextIcon(.check, size: 18).foregroundStyle(.accent)
      Words(title).textRole(.body).frame(maxWidth: .infinity, alignment: .leading)
      Text(verbatim: value).textRole(.body).monospacedDigit().foregroundStyle(.muted)
    }
    .accessibilityElement(children: .combine)
  }
}

/// Something to know before an answer, on a quiet surface: «Сейчас вы не в сети Wi-Fi».
public struct Hint: View {
  @Environment(\.metrics) private var metrics
  private let icon: Icon.Name
  private let title: LocalizedStringResource
  private let text: LocalizedStringResource

  public init(_ icon: Icon.Name, _ title: LocalizedStringResource, text: LocalizedStringResource) {
    self.icon = icon
    self.title = title
    self.text = text
  }

  public var body: some View {
    HStack(alignment: .top, spacing: 12) {
      TextIcon(icon, size: 22).foregroundStyle(.accent)
      VStack(alignment: .leading, spacing: 4) {
        Words(title).textRole(.strong)
        Words(text).textRole(.note).foregroundStyle(.sub)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(15)
    .plate(.wash, metrics.card)
    .accessibilityElement(children: .combine)
  }
}
