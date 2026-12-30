import SwiftUI

/// The player itself: the root of the `PageStack` that `Shell` opens from the mini player.
///
/// It keeps the buttons on the first screen: on a small screen or with large text the note goes below them, then the
/// header becomes tight, then the page opens scrolled just so far that they are seen. The bar never scrolls away.
public struct PlayerPage<Top: View, Notice: View, Controls: View, More: View, Actions: View>: View {
  private struct Sizes: Equatable {
    var viewport: CGFloat = 0
    var controls = ControlsEnd()
    var note: CGFloat = 0
  }

  @Environment(\.theme) private var theme
  @Environment(\.metrics) private var metrics
  @Environment(\.closePlayer) private var close
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var fit = PlayerFit.full
  @State private var position = ScrollPosition()
  @State private var sizes = Sizes()
  /// Where the controls ended in this `fit` when the layout was last at rest.
  @State private var restingEnd: CGFloat?
  @State private var didOpen = false
  private let top: Top
  private let note: Notice
  private let controls: Controls
  private let more: More
  private let actions: Actions

  /// - Parameters:
  ///   - top: `PlayerHeader`, `ChapterLine`, `Timeline`, `DownloadStatus`.
  ///   - note: a `Note` about the network, or nothing.
  ///   - controls: `TransportRow` and `ToolsRow`.
  ///   - more: what is below the first screen: `SleepTimerLine`, «Дальше», history.
  ///   - actions: `BarButton`s at the trailing side.
  public init(
    @ViewBuilder top: () -> Top, @ViewBuilder note: () -> Notice, @ViewBuilder controls: () -> Controls,
    @ViewBuilder more: () -> More, @ViewBuilder actions: () -> Actions
  ) {
    self.top = top()
    self.note = note()
    self.controls = controls()
    self.more = more()
    self.actions = actions()
  }

  public var body: some View {
    ScrollView {
      VStack(spacing: 0) {
        VStack(spacing: 0) {
          top.padding(.top, fit == .tight ? 0 : 10)
          if fit == .full { measuredNote }
          controls
        }
        .onGeometryChange(for: ControlsEnd.self) { [fit] in
          ControlsEnd(height: $0.size.height, fit: fit)
        } action: {
          sizes.controls = $0
        }
        if fit != .full { measuredNote.padding(.top, sizes.note > 0 ? 8 : 0) }
        more.environment(\.isInPlayer, true)
      }
      .padding(.horizontal, metrics.playerMargin)
      .padding(.bottom, 16)
    }
    .scrollPosition($position)
    // Opaque in both themes: a title that slides under the buttons cannot be read.
    .safeAreaInset(edge: .top, spacing: 0) { bar.background(.page) }
    .onScrollGeometryChange(for: CGFloat.self) {
      // Already without the bars and the safe area.
      $0.containerSize.height
    } action: { _, height in
      sizes.viewport = height
      didOpen = false
      change(to: .full)
    }
    .onChange(of: typeSize) { change(to: .full) }
    // In the same frame, or the title would be seen large first and small after it.
    .onChange(of: sizes) { adjust() }
    .environment(\.isTight, fit == .tight)
    .surface(.page)
    .overlay { StatusBarCover(paint: .page) }
  }

  private var measuredNote: some View {
    VStack(spacing: 0) { note }
      .onGeometryChange(for: CGFloat.self) {
        $0.size.height
      } action: {
        sizes.note = $0
      }
  }

  private func change(to fit: PlayerFit) {
    self.fit = fit
    restingEnd = nil
  }

  private func adjust() {
    guard sizes.controls.fit == fit else { return }
    let end = sizes.controls.height
    // The flag went away or a shorter title came: perhaps the full header fits again.
    if fit != .full, let restingEnd, end < restingEnd - 20 { return change(to: .full) }
    restingEnd = end
    guard sizes.viewport > 0, end > sizes.viewport else { return }
    if let next = fit.next(hasNote: sizes.note > 0) {
      change(to: next)
    } else if !didOpen {
      didOpen = true
      position.scrollTo(y: end - sizes.viewport)
    }
  }

  private var bar: some View {
    HStack {
      BarCluster { BarButton(.down, LocalizedStringResource("Свернуть", bundle: .module), action: close) }
      Spacer(minLength: 0)
      BarCluster { actions }
    }
    .environment(\.barTarget, 52)
    .frame(minHeight: 58)
    .padding(.top, 6)
    // The plain buttons of «Классика» stand with the glyph at the margin.
    .padding(.horizontal, metrics.playerMargin - (!theme.isGlass ? 15 : 0))
  }
}

/// Where the controls end, and in which `fit` that was: sizes come one after another, and a choice made from one of the layout before would
/// be about a layout that never was.
private struct ControlsEnd: Equatable {
  var height: CGFloat = 0
  var fit = PlayerFit.full
}

/// How the first screen of the player is packed.
enum PlayerFit: Equatable {
  case full, noteBelow, tight

  /// The next step when the controls do not fit; `nil`: only scrolling is left.
  func next(hasNote: Bool) -> PlayerFit? {
    switch self {
    // Without a note the first step would change nothing, and no new size would come.
    case .full: hasNote ? .noteBelow : .tight
    case .noteBelow: .tight
    case .tight: nil
    }
  }
}

extension EnvironmentValues {
  @Entry var isTight = false
  /// In a `PlayerCard`: less room for a long title.
  @Entry var isOnShowPaper = false
  /// Below the tools of the player: smaller titles, larger targets.
  @Entry var isInPlayer = false
}

/// The podcast as a line that opens it, and the title that opens the episode.
public struct PlayerHeader<Details: View>: View {
  @Environment(\.theme) private var theme
  @Environment(\.isTight) private var isTight
  @Environment(\.isOnShowPaper) private var isOnShowPaper
  @Environment(\.dynamicTypeSize) private var typeSize
  private let title: String
  private let show: String
  private let cover: CoverArt?
  private let details: Details
  private let openShow: () -> Void
  private let openEpisode: () -> Void

  /// - Parameter details: a `Note` of one line below the name; when it follows the sound, a view of its own.
  public init(
    title: String, show: String, cover: CoverArt?, @ViewBuilder details: () -> Details, openShow: @escaping () -> Void,
    openEpisode: @escaping () -> Void
  ) {
    self.title = title
    self.show = show
    self.cover = cover
    self.details = details()
    self.openShow = openShow
    self.openEpisode = openEpisode
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: isTight ? 5 : 15) {
      ShowLine(
        show: show, cover: cover, coverSide: isTight ? 46 : 62, isWide: true, isTight: isTight, details: { details }, action: openShow)
      Button(action: openEpisode) {
        Words(title: title).textRole(isTight ? .section : .player).multilineTextAlignment(.leading).lineLimit(isOnShowPaper ? 2 : 3)
          .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
          .contentShape(.rect)
      }
      .buttonStyle(PressStyle())
      .accessibilityLabel(Text(verbatim: title))
      .accessibilityAddTraits(.isHeader)
    }
    .padding(.top, isTight ? 0 : theme.isGlass ? 11 : 18)
  }
}

extension PlayerHeader {
  /// Of an episode: when it came out and how long it is.
  public init(
    title: String, show: String, cover: CoverArt?, date: Date?, duration: TimeInterval?, openShow: @escaping () -> Void,
    openEpisode: @escaping () -> Void
  ) where Details == EpisodeDetails {
    self.init(
      title: title, show: show, cover: cover, details: { EpisodeDetails(date: date, duration: duration) }, openShow: openShow, openEpisode: openEpisode)
  }
}

/// The chapter that sounds now, between the arrows to the one before and the one after. Without chapters leave it out.
public struct ChapterLine: View {
  /// What the arrows go through; only VoiceOver says it.
  public enum Kind: Sendable { case chapters, parts }

  @Environment(\.isTight) private var isTight
  @Environment(\.dynamicTypeSize) private var typeSize
  private let title: String
  private let kind: Kind
  private let previous: (() -> Void)?
  private let next: (() -> Void)?
  private let open: () -> Void

  /// - Parameters:
  ///   - previous: `nil` in the first chapter.
  ///   - next: `nil` in the last one.
  ///   - open: shows the list of chapters.
  public init(_ title: String, kind: Kind = .chapters, previous: (() -> Void)?, next: (() -> Void)?, open: @escaping () -> Void) {
    self.title = title
    self.kind = kind
    self.previous = previous
    self.next = next
    self.open = open
  }

  public var body: some View {
    HStack(spacing: 6) {
      arrow(
        .previousChapter,
        kind == .parts ? LocalizedStringResource("Предыдущая часть", bundle: .module) : LocalizedStringResource("Предыдущая глава", bundle: .module),
        previous)
      name
      arrow(
        .nextChapter,
        kind == .parts ? LocalizedStringResource("Следующая часть", bundle: .module) : LocalizedStringResource("Следующая глава", bundle: .module),
        next)
    }
    .padding(.horizontal, -9)
    // Over the empty lower part of the line of the title.
    .padding(.top, isTight ? 4 : -7)
  }

  /// A tap opens the list, where the whole of a long name stands; a held finger selects words of it.
  private var name: some View {
    let lines = typeSize.isAccessibilitySize ? 3 : 2
    // Beside the text and not under it: a button there would take the held finger.
    let rest = Button(action: open) { Color.clear.contentShape(.rect) }.buttonStyle(.plain)
    return HStack(spacing: 0) {
      rest
      #if canImport(UIKit)
        SelectableWords(title, .chapter, alignment: .center, lines: lines, action: open).layoutPriority(1)
      #else
        Words(title).textRole(.chapter).multilineTextAlignment(.center).lineLimit(lines).layoutPriority(1)
      #endif
      Button(action: open) { TextIcon(.down, size: 15).padding(.leading, 6).frame(maxHeight: .infinity).contentShape(.rect) }.buttonStyle(.plain)
      rest
    }
    .frame(maxWidth: .infinity, minHeight: 52)
    .fixedSize(horizontal: false, vertical: true)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: title))
    .accessibilityAddTraits(.isButton)
    .accessibilityHint(kind == .parts ? Text("Части", bundle: .module) : Text("Главы", bundle: .module))
    .accessibilityAction(.default, open)
  }

  @ViewBuilder private func arrow(
    _ icon: Icon.Name, _ label: LocalizedStringResource, _ action: (() -> Void)?
  ) -> some View {
    if let action {
      Button(action: action) {
        Icon(icon, size: 27).foregroundStyle(.accent).frame(width: 52, height: 52).contentShape(.rect)
      }
      .buttonStyle(PressStyle())
      .accessibilityLabel(Text(label))
    } else {
      Color.clear.frame(width: 52, height: 52)
    }
  }
}
