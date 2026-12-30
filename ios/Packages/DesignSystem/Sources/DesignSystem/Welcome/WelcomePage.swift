import SwiftUI

/// A page of the first launch: how far it is, the content, and the buttons that stay at the bottom. It stands in place of `Shell`.
public struct WelcomePage<Content: View, Actions: View>: View {
  /// Where the content stands, and whether it scrolls.
  public enum Place: Sendable { case top, bottom, fills }

  @Environment(\.theme) private var theme
  @Environment(\.metrics) private var metrics
  private let steps: [Double]
  private let place: Place
  private let back: (() -> Void)?
  private let skip: (() -> Void)?
  private let content: Content
  private let actions: Actions

  /// - Parameters:
  ///   - steps: how much of each step is done, 0...1; empty: no bar at the top.
  ///   - place: `.fills`: the content has the whole room and its own margins, as `WelcomeSlides`.
  ///   - skip: «Пропустить».
  ///   - actions: wide `ActionButton`s one below the other, perhaps a `Note`.
  public init(
    steps: [Double] = [], place: Place = .top, back: (() -> Void)? = nil, skip: (() -> Void)? = nil,
    @ViewBuilder content: () -> Content, @ViewBuilder actions: () -> Actions
  ) {
    self.steps = steps
    self.place = place
    self.back = back
    self.skip = skip
    self.content = content()
    self.actions = actions()
  }

  public var body: some View {
    middle
      .safeAreaInset(edge: .top, spacing: 0) { if !steps.isEmpty { bar.background(.page) } }
      .safeAreaInset(edge: .bottom, spacing: 0) { foot }
      .surface(.page)
      .overlay { StatusBarCover(paint: .page) }
  }

  @ViewBuilder private var middle: some View {
    if place == .fills {
      content.frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      GeometryReader { area in
        ScrollView {
          VStack(alignment: .leading, spacing: 0) { content }
            .padding(.horizontal, metrics.margin)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: area.size.height, alignment: place == .bottom ? .bottomLeading : .topLeading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
      }
    }
  }

  private var bar: some View {
    HStack(spacing: 14) {
      if let back { BarCluster { BarButton(.back, LocalizedStringResource("Назад", bundle: .module), action: back) } }
      StepBar(steps: steps)
      if let skip { TextButton(LocalizedStringResource("Пропустить", bundle: .module), action: skip).fixedSize() }
    }
    .padding(.horizontal, metrics.margin)
    // The plain button stands with the glyph at the margin.
    .padding(.leading, theme.isGlass || back == nil ? 0 : -12)
    .frame(minHeight: 58)
  }

  private var foot: some View {
    VStack(spacing: 8) { actions }
      .frame(maxWidth: .infinity)
      .padding(.horizontal, metrics.margin)
      .padding(.top, 10)
      .padding(.bottom, 12)
      .background {
        // The text fades out under the buttons.
        Rectangle().fill(.page)
          .mask { LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.16)) }
          // Nothing scrolls there.
          .padding(.top, place == .fills ? 0 : -14)
          .ignoresSafeArea()
          .allowsHitTesting(false)
      }
  }
}

private struct StepBar: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  var steps: [Double]

  var body: some View {
    HStack(spacing: 5) { ForEach(steps.indices, id: \.self) { ShareBar(share: steps[$0], height: 4) } }
      .animation(reduceMotion ? nil : .smooth(duration: 0.4), value: steps)
      .accessibilityElement()
      .accessibilityLabel(Text("Шаг \(min(steps.count { $0 >= 1 } + 1, steps.count)) из \(steps.count)", bundle: .module))
  }
}

/// The title of a page of the first launch with the text below it.
public struct WelcomeTitle: View {
  @Environment(\.theme) private var theme
  private let title: LocalizedStringResource
  private let text: LocalizedStringResource?

  public init(_ title: LocalizedStringResource, text: LocalizedStringResource? = nil) {
    self.title = title
    self.text = text
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Words(title).textRole(TextRole(size: 30, weight: .bold, style: .title, tracking: -0.032)).accessibilityAddTraits(.isHeader)
      if let text { Words(text).textRole(TextRole(size: 17, style: .body, leading: 0.12)).foregroundStyle(.muted) }
    }
    .fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// The first of all pages: the cat listens, below it the name, what the app is for and what it does not do.
public struct WelcomeGreeting<Promises: View>: View {
  @Environment(\.theme) private var theme
  @Environment(\.dynamicTypeSize) private var typeSize
  private let name: String
  private let title: LocalizedStringResource
  private let text: LocalizedStringResource
  private let promises: Promises

  /// - Parameter promises: `Promises` and `PromiseLink`.
  public init(name: String, title: LocalizedStringResource, text: LocalizedStringResource, @ViewBuilder promises: () -> Promises) {
    self.name = name
    self.title = title
    self.text = text
    self.promises = promises()
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      CatView(.listening, width: typeSize.isAccessibilitySize ? 96 : 136)
        .frame(maxWidth: .infinity, minHeight: typeSize.isAccessibilitySize ? 130 : 240)
        .background { SoundRings() }
      Text(verbatim: name).textRole(.strong).foregroundStyle(.accent)
      Words(title).textRole(.page(theme)).accessibilityAddTraits(.isHeader).padding(.top, 6)
      Words(text).textRole(TextRole(size: 17, style: .body, leading: 0.12)).foregroundStyle(.muted).padding(.top, 10)
      VStack(alignment: .leading, spacing: 8) { promises }.padding(.top, 16)
    }
    .fixedSize(horizontal: false, vertical: true)
  }
}

/// Rings that go out from the cat, as the sound does.
private struct SoundRings: View {
  @Environment(\.theme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { moment in
      let time = reduceMotion ? 2 : moment.date.timeIntervalSinceReferenceDate
      Canvas { context, size in
        for ring in 0..<3 {
          let share = (time / 4.5 + Double(ring) / 3).truncatingRemainder(dividingBy: 1)
          let side = 120 + share * 210
          let rect = CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
          var context = context
          context.opacity = 0.55 * min(share * 5, 1) * (1 - share)
          context.stroke(theme.isDrawn ? Path(rect) : Path(ellipseIn: rect), with: .style(.accent), lineWidth: 2)
        }
      }
    }
    .frame(width: 340, height: 340)
    .accessibilityHidden(true)
  }
}

/// «✓ Без рекламы», two beside each other where they fit.
public struct Promises: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  private let texts: [LocalizedStringResource]

  public init(_ texts: [LocalizedStringResource]) { self.texts = texts }

  public var body: some View {
    let column = VStack(alignment: .leading, spacing: 8) { ForEach(texts.indices, id: \.self) { Promise(text: texts[$0]) } }
    if typeSize.isAccessibilitySize {
      column
    } else {
      ViewThatFits(in: .horizontal) {
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
          ForEach(Array(stride(from: 0, to: texts.count, by: 2)), id: \.self) { index in
            GridRow {
              if texts.indices.contains(index + 1) {
                Promise(text: texts[index]).fixedSize()
                Promise(text: texts[index + 1]).fixedSize()
              } else {
                Promise(text: texts[index]).gridCellColumns(2)
              }
            }
          }
        }
        column
      }
    }
  }
}

/// «✓ Код открыт: github.com/…», which opens the address.
public struct PromiseLink: View {
  private let text: LocalizedStringResource
  private let address: String
  private let url: URL

  public init(_ text: LocalizedStringResource, address: String, url: URL) {
    self.text = text
    self.address = address
    self.url = url
  }

  public var body: some View {
    Link(destination: url) {
      HStack(alignment: .firstTextBaseline, spacing: 7) {
        TextIcon(.check, size: 14).foregroundStyle(.accent).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 5) { words }
          VStack(alignment: .leading, spacing: 2) { words }
        }
      }
      // As high as a finger needs, without pushing the lines apart.
      .padding(.vertical, 13)
      .contentShape(.rect)
      .padding(.vertical, -13)
    }
    .buttonStyle(PressStyle())
  }

  @ViewBuilder private var words: some View {
    Words(text).textRole(.note).foregroundStyle(.sub)
    Text(verbatim: address).textRole(.smallStrong).foregroundStyle(.accent)
  }
}

private struct Promise: View {
  var text: LocalizedStringResource

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 7) {
      TextIcon(.check, size: 14).foregroundStyle(.accent).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
      Words(text).textRole(.note).foregroundStyle(.sub)
    }
    .accessibilityElement(children: .combine)
  }
}

/// What one slide says, and what the player does meanwhile.
public struct WelcomeSlide {
  var scene: PlayerShow.Scene
  var title: LocalizedStringResource
  var text: LocalizedStringResource

  public init(_ scene: PlayerShow.Scene, title: LocalizedStringResource, text: LocalizedStringResource) {
    self.scene = scene
    self.title = title
    self.text = text
  }
}

/// Slides beside each other, moved by a finger or by `selection`: the player at work, the words below it, a dot for each.
public struct WelcomeSlides<Live: View, Below: View>: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private let slides: [WelcomeSlide]
  private let episode: PlayerShow.Episode?
  private let isLive: Bool
  private let live: (PlayerShow.Scene) -> Live
  private let below: (PlayerShow.Scene) -> Below
  @Binding private var selection: Int
  @State private var position = ScrollPosition(idType: Int.self)
  /// The slide that takes most of the width.
  @State private var inFront: Int?
  @State private var isMovedByFinger = false

  /// - Parameters:
  ///   - episode: what the player plays; `nil` while it is still looked for.
  ///   - isLive: `live` stands in place of the scripts, but not of `.transcript`, which has a text of its own.
  ///   - live: the components of the player with a real sound behind them, for the same paper.
  ///   - below: between the player and the words, an `ActionButton` or nothing.
  public init(
    _ slides: [WelcomeSlide], episode: PlayerShow.Episode?, selection: Binding<Int>, isLive: Bool,
    @ViewBuilder live: @escaping (PlayerShow.Scene) -> Live, @ViewBuilder below: @escaping (PlayerShow.Scene) -> Below
  ) {
    self.slides = slides
    self.episode = episode
    self.isLive = isLive
    self.live = live
    self.below = below
    _selection = selection
  }

  public var body: some View {
    VStack(spacing: 10) {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 0) {
          ForEach(slides.indices, id: \.self) { index in
            let scene = slides[index].scene
            Slide(slide: slides[index], episode: episode, isShown: index == selection, isLive: isLive && scene != .transcript) {
              live(scene)
            } below: {
              below(scene)
            }
              .containerRelativeFrame(.horizontal)
              .accessibilityHidden(index != selection)
          }
        }
        .scrollTargetLayout()
      }
      .scrollTargetBehavior(.paging)
      .scrollPosition($position)
      // Where it was, when the page comes back.
      .onAppear { position.scrollTo(id: selection) }
      .onScrollPhaseChange { _, phase in
        if phase == .interacting { isMovedByFinger = true } else if phase == .idle || phase == .animating { isMovedByFinger = false }
      }
      .onScrollGeometryChange(for: Int.self) {
        Int(($0.contentOffset.x / max($0.containerSize.width, 1)).rounded())
      } action: { _, new in
        inFront = new
        // On the way of a script it passes others.
        if isMovedByFinger, slides.indices.contains(new) { selection = new }
      }
      dots
    }
    .onChange(of: selection) {
      // A finger has brought it there already.
      if inFront != selection { withAnimation(reduceMotion ? nil : .smooth(duration: 0.4)) { position.scrollTo(id: selection) } }
    }
  }

  private var dots: some View {
    HStack(spacing: 7) {
      ForEach(slides.indices, id: \.self) { index in
        Dot(isOn: index == selection)
      }
    }
    .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: selection)
    .frame(height: 14)
    .accessibilityElement()
    .accessibilityLabel(Text("Страница \(selection + 1) из \(slides.count)", bundle: .module))
    .accessibilityAdjustableAction { direction in
      let new = selection + (direction == .increment ? 1 : -1)
      if slides.indices.contains(new) { selection = new }
    }
  }

  private struct Dot: View {
    @Environment(\.theme) private var theme
    var isOn: Bool

    var body: some View {
      theme.form(Capsule()).fill(isOn ? .accent : .loaded).frame(width: isOn ? 20 : 7, height: 7)
    }
  }
}

/// The player gets what the words leave of the height; with large text all of it scrolls.
private struct Slide<Live: View, Below: View>: View {
  var slide: WelcomeSlide
  var episode: PlayerShow.Episode?
  var isShown: Bool
  var isLive: Bool
  @ViewBuilder var live: Live
  @ViewBuilder var below: Below
  @Environment(\.metrics) private var metrics
  @State private var words: CGFloat = 0

  var body: some View {
    GeometryReader { area in
      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          ZStack {
            if let episode {
              if isLive {
                PlayerCard(slide.scene, title: episode.title) { live }.transition(.opacity)
              } else {
                // Another episode begins the script anew.
                PlayerShow(slide.scene, episode: episode, isRunning: isShown).id(episode.title).transition(.opacity)
              }
            } else {
              LoadingState(height: 0)
            }
          }
          .animation(.easeOut(duration: 0.3), value: episode?.title)
          .animation(.easeOut(duration: 0.3), value: isLive)
          .frame(maxWidth: .infinity)
          .frame(height: min(max(area.size.height - words - 32, 210), 460))
          VStack(alignment: .leading, spacing: 20) {
            below
            WelcomeTitle(slide.title, text: slide.text)
          }
          .onGeometryChange(for: CGFloat.self) {
            $0.size.height
          } action: {
            words = $0
          }
        }
        .padding(.top, 4)
        // Inside, or the shadow of the player would be cut.
        .padding(.horizontal, metrics.margin)
      }
      .scrollBounceBehavior(.basedOnSize)
    }
  }
}
