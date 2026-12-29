import SwiftUI

/// The page of a transcript: a bar that stays, the text, and the player at the bottom. The shell hides its dock for it.
public struct ReaderPage<Head: View, Content: View, Dock: View>: View {
  @Environment(\.theme) private var theme
  @Environment(\.metrics) private var metrics
  @Environment(\.dismiss) private var dismiss
  @State private var dockHeight: CGFloat = 0
  private let title: LocalizedStringResource
  private let subtitle: String
  private let head: Head
  private let content: (CGFloat) -> Content
  private let dock: Dock

  /// - Parameters:
  ///   - subtitle: the episode.
  ///   - head: below the title: the search.
  ///   - content: gets how much the dock covers at the bottom.
  ///   - dock: `ReaderDock`.
  public init(
    _ title: LocalizedStringResource, subtitle: String, @ViewBuilder head: () -> Head,
    @ViewBuilder content: @escaping (CGFloat) -> Content, @ViewBuilder dock: () -> Dock
  ) {
    self.title = title
    self.subtitle = subtitle
    self.head = head()
    self.content = content
    self.dock = dock()
  }

  public var body: some View {
    let isGlass = theme.isGlass
    VStack(spacing: 0) {
      VStack(spacing: 0) {
        bar
        head.padding(.horizontal, metrics.margin)
      }
      .padding(.bottom, 10)
      .background(isGlass ? .page : .chrome)
      .overlay(alignment: .bottom) { Hairline() }
      content(dockHeight)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
          dock.onGeometryChange(for: CGFloat.self) {
            $0.size.height
          } action: {
            dockHeight = $0
          }
        }
        .ignoresSafeArea(.container, edges: .bottom)
    }
    // The keyboard of the search lies over the player.
    .ignoresSafeArea(.keyboard)
    .surface(.page)
    .overlay { StatusBarCover(paint: isGlass ? .page : .chrome) }
  }

  private var bar: some View {
    HStack(spacing: 8) {
      BarCluster { BarButton(.back, LocalizedStringResource("Назад", bundle: .module)) { dismiss() } }
      VStack(spacing: 2) {
        Text(title).textRole(TextRole(size: 17, weight: .semibold, style: .headline, limit: 24)).accessibilityAddTraits(.isHeader)
        Text(verbatim: subtitle).textRole(TextRole(size: 14, style: .subheadline, tracking: -0.02, limit: 19)).foregroundStyle(.muted)
      }
      .lineLimit(1)
      .frame(maxWidth: .infinity)
      // As wide as the button, so that the title stands in the middle.
      Color.clear.frame(width: 44, height: 1)
    }
    .padding(.horizontal, theme.isGlass ? metrics.margin - 4 : 5)
    .frame(minHeight: 58)
  }
}

/// «3 из 12» with the way to the previous and the next one.
public struct MatchRow: View {
  private let index: Int?
  private let count: Int
  private let previous: () -> Void
  private let next: () -> Void

  /// - Parameter index: of the chosen match, from 0.
  public init(index: Int?, count: Int, previous: @escaping () -> Void, next: @escaping () -> Void) {
    self.index = index
    self.count = count
    self.previous = previous
    self.next = next
  }

  public var body: some View {
    HStack(spacing: 0) {
      Group {
        if count == 0 {
          Text("Совпадений нет", bundle: .module)
        } else {
          Text("\((index ?? 0) + 1) из \(count)", bundle: .module)
        }
      }
      .textRole(.note).monospacedDigit().foregroundStyle(.sub)
      .padding(.leading, 9)
      .frame(maxWidth: .infinity, alignment: .leading)
      if count > 0 {
        button(Text("Предыдущее совпадение", bundle: .module), previous).rotationEffect(.degrees(180))
        button(Text("Следующее совпадение", bundle: .module), next)
      }
    }
    .frame(minHeight: 48)
    .padding(.bottom, -8)
  }

  private func button(_ label: Text, _ action: @escaping () -> Void) -> some View {
    Button(action: action) { Icon(.down, size: 21).foregroundStyle(.accent).frame(width: 48, height: 48).contentShape(.rect) }
      .buttonStyle(PressStyle())
      .accessibilityLabel(label)
  }
}

/// The player below a transcript. It reads the position: give it a view of its own.
public struct ReaderDock: View {
  @Environment(\.theme) private var theme
  @Environment(\.skipSeconds) private var skip
  private let data: TimelineData
  private let isPlaying: Bool
  private let note: LocalizedStringResource?
  private let follow: (() -> Void)?
  private let seek: (TimeInterval) -> Void
  private let returnToFlag: () -> Void
  private let back: () -> Void
  private let toggle: () -> Void
  private let forward: () -> Void

  /// - Parameters:
  ///   - note: «Ожидание сети»
  ///   - follow: «К текущей фразе»; `nil` while the text follows the sound.
  public init(
    _ data: TimelineData, isPlaying: Bool, note: LocalizedStringResource? = nil, follow: (() -> Void)?,
    seek: @escaping (TimeInterval) -> Void, returnToFlag: @escaping () -> Void, back: @escaping () -> Void,
    toggle: @escaping () -> Void, forward: @escaping () -> Void
  ) {
    self.data = data
    self.isPlaying = isPlaying
    self.note = note
    self.follow = follow
    self.seek = seek
    self.returnToFlag = returnToFlag
    self.back = back
    self.toggle = toggle
    self.forward = forward
  }

  public var body: some View {
    let isGlass = theme.isGlass
    VStack(spacing: 0) {
      Timeline(data, isCompact: true, follow: follow, seek: seek, returnToFlag: returnToFlag)
      HStack(spacing: 28) {
        button(.skipBack, 34, PlayerLabel.back(skip.back), back)
        Button(action: toggle) {
          Icon(isPlaying ? .pause : .play, size: 28)
            .foregroundStyle(theme == .classic ? .ink : .page)
            .frame(width: 56, height: 56)
            .plate(theme == .classic ? nil : isGlass ? .ink : .accent, in: Circle(), isFramed: theme.isDrawn)
            .contentShape(.circle)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(Text(verbatim: PlayerLabel.toggle(isPlaying)))
        button(.skipForward, 34, PlayerLabel.forward(skip.forward), forward)
      }
      .padding(.top, 5)
      if let note { Text(note).textRole(TextRole(size: 13, style: .footnote, limit: 19)).foregroundStyle(.sub).padding(.top, 2) }
    }
    .padding(.horizontal, isGlass ? 21 : 24)
    .padding(.top, isGlass ? 5 : 2)
    .padding(.bottom, isGlass ? 10 : 4)
    .modifier(Floating(shape: RoundedRectangle(cornerRadius: 31)))
    .padding(.horizontal, isGlass ? 13 : 0)
    .padding(.bottom, isGlass ? 18 : 25)
    .background {
      if isGlass {
        Rectangle().fill(.page)
          .mask { LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.4)) }
          .padding(.top, -16)
          .allowsHitTesting(false)
      } else {
        Rectangle().fill(.chrome).overlay(alignment: .top) { Hairline() }
      }
    }
  }

  private func button(_ icon: Icon.Name, _ size: CGFloat, _ label: String, _ action: @escaping () -> Void) -> some View {
    Button(action: action) { Icon(icon, size: size).frame(width: 56, height: 56).contentShape(.rect) }
      .buttonStyle(PressStyle())
      .accessibilityLabel(Text(verbatim: label))
  }
}
