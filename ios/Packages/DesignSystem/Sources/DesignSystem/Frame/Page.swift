import SwiftUI

public enum PageTitle {
  /// First page of a tab: a large title with the actions beside it, scrolls away.
  case root(LocalizedStringResource)
  /// Pushed page: the back button stays at the top, a large title below it scrolls.
  case large(LocalizedStringResource)
  /// Pushed page with a small title in the bar.
  case inline(LocalizedStringResource)
  /// Pushed page that begins with its own header.
  case none
}

/// A scrolling page with its bar. The content stands in a column with the margins of the theme.
public struct Page<Content: View, Actions: View>: View {
  @Environment(\.theme) private var theme
  @Environment(\.metrics) private var metrics
  @Environment(\.dockInset) private var dockInset
  @Environment(\.raisedBar) private var raisedBar
  @Environment(\.tabPresses) private var tabPresses
  @Environment(\.dismiss) private var dismiss
  @State private var position = ScrollPosition()
  /// What the system covers at the bottom: the home indicator, and the same or more with a keyboard.
  @State private var homeInset: CGFloat = 0
  @State private var bottomInset: CGFloat = 0
  private let title: PageTitle
  private let isGrouped: Bool
  private let spacing: CGFloat
  private let refresh: (@MainActor @Sendable () async -> Void)?
  private let topOn: AnyHashable?
  private let content: Content
  private let actions: Actions

  /// - Parameters:
  ///   - isGrouped: a page of settings: cards on a grey page in «Классика», small section titles.
  ///   - spacing: above every `PageSection`.
  ///   - refresh: pull to refresh.
  ///   - topOn: another value takes the page to its top.
  ///   - actions: `BarButton`s at the trailing side.
  public init(
    _ title: PageTitle, isGrouped: Bool = false, spacing: CGFloat = 24, refresh: (@MainActor @Sendable () async -> Void)? = nil,
    topOn: AnyHashable? = nil, @ViewBuilder content: () -> Content, @ViewBuilder actions: () -> Actions = { EmptyView() }
  ) {
    self.title = title
    self.isGrouped = isGrouped
    self.spacing = spacing
    self.refresh = refresh
    self.topOn = topOn
    self.content = content()
    self.actions = actions()
  }

  public var body: some View {
    ScrollViewReader { scroller in
      page.environment(\.showOnPage) { id, place in withAnimation { scroller.scrollTo(id, anchor: place) } }
    }
  }

  private var page: some View {
    ScrollView {
      // Not a lazy column: a block that loads its own content is low when it is made and grows later. A lazy column drops it when it
      // grows out of sight, makes it low again, and so on without end. Only `EpisodeRows` are lazy, all of one kind.
      VStack(alignment: .leading, spacing: 0) {
        heading
        content
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, metrics.margin)
      .padding(.bottom, 11)
    }
    .scrollPosition($position)
    .scrollDismissesKeyboard(.interactively)
    // A swipe to the side that goes nowhere must not press the row under it.
    .onPan(.horizontal) { _ in
    } ended: { _ in
    }
    .modifier(Refresh(action: refresh))
    .modifier(PageBars(hasTopBar: !isRoot, bottom: max(ScrollRoom.dock(dockInset, home: homeInset, covered: bottomInset), raisedBar)) { bar })
    .background {
      InsetReader { bottomInset = $0 }
      InsetReader { homeInset = $0 }.ignoresSafeArea(.keyboard)
    }
    .environment(\.isGrouped, isGrouped)
    .environment(\.sectionSpacing, spacing)
    .surface(isGrouped && !theme.isGlass ? .grouped : .page)
    .overlay {
      StatusBarCover(paint: isRoot || theme.isGlass ? (isGrouped && !theme.isGlass ? .grouped : .page) : .chrome)
    }
    .onChange(of: topOn) { position.scrollTo(edge: .top) }
    .onChange(of: tabPresses) { if isRoot, tabPresses > 0 { withAnimation { position.scrollTo(edge: .top) } } }
  }

  private var isRoot: Bool { if case .root = title { true } else { false } }

  @ViewBuilder private var heading: some View {
    switch title {
    case .root(let title):
      RootHeading(title: title) { actions }
    case .large(let title):
      PageHeading(title: title)
        .padding(.top, theme.isGlass ? 6 : 15)
    case .inline, .none:
      Color.clear.frame(height: theme.isGlass ? 6 : 15)
    }
  }

  private var bar: some View {
    HStack(spacing: 10) {
      BarCluster { BarButton(.back, LocalizedStringResource("Назад", bundle: .module)) { dismiss() } }
      Spacer(minLength: 0)
      BarCluster { actions }
    }
    .overlay {
      if case .inline(let title) = title {
        Text(title).textRole(TextRole(size: 17, weight: .semibold, style: .headline, limit: 24)).lineLimit(1)
          .largeContent(String(localized: title), icon: .info)
          .accessibilityAddTraits(.isHeader)
          .padding(.horizontal, 60)
      }
    }
    .padding(.horizontal, theme.isGlass ? metrics.margin - 4 : 5)
    .padding(.vertical, theme.isGlass ? 7 : 0)
    .frame(minHeight: theme.isGlass ? 58 : 45)
    .foregroundStyle(.ink)
    .accessibilitySortPriority(1)
  }
}

/// Text never runs under the clock of the system.
struct StatusBarCover: View {
  var paint: Paint

  var body: some View {
    GeometryReader { page in
      Rectangle().fill(paint)
        .frame(height: page.safeAreaInsets.top)
        .offset(y: -page.safeAreaInsets.top)
    }
    .allowsHitTesting(false)
  }
}

/// With a cursor behind it in «Терминал», with a hard shadow in «Пиксель-арт».
private struct PageHeading: View {
  @Environment(\.theme) private var theme
  @ScaledMetric(relativeTo: .largeTitle) private var cursor: CGFloat = 26
  var title: LocalizedStringResource

  var body: some View {
    let words = Words(title).textRole(.page(theme)).accessibilityAddTraits(.isHeader)
    switch theme {
    case .glass, .classic: words
    case .terminal:
      HStack(alignment: .lastTextBaseline, spacing: cursor * 0.3) {
        words
        Rectangle().fill(.accent).frame(width: cursor * 0.55, height: cursor * 0.95)
          .alignmentGuide(.lastTextBaseline) { $0[.bottom] - 2 }
          .accessibilityHidden(true)
      }
    case .pixel: words.modifier(HardShadow())
    }
  }
}

private struct RootHeading<Actions: View>: View {
  @Environment(\.theme) private var theme
  var title: LocalizedStringResource
  @ViewBuilder var actions: Actions

  var body: some View {
    let words = PageHeading(title: title)
    // One under another only when they do not fit beside each other.
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 10) {
        words.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        BarCluster { actions }
      }
      VStack(alignment: .trailing, spacing: 8) {
        BarCluster { actions }
        words.frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .frame(minHeight: 58)
    .padding(.top, 6)
    .padding(.bottom, 16)
    // The plain buttons of «Классика» stand with the glyph at the margin.
    .padding(.trailing, !theme.isGlass ? -9 : 0)
  }
}

private struct Refresh: ViewModifier {
  var action: (@MainActor @Sendable () async -> Void)?

  func body(content: Content) -> some View {
    if let action { content.refreshable { await action() } } else { content }
  }
}

/// The top bar and the room for the dock.
private struct PageBars<Bar: View>: ViewModifier {
  @Environment(\.theme) private var theme
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.isCovered) private var isCovered
  var hasTopBar: Bool
  var bottom: CGFloat
  @ViewBuilder var bar: Bar

  private var isOpaque: Bool { !theme.isGlass || reduceTransparency }

  @ViewBuilder private var topBar: some View {
    if hasTopBar {
      // `accessibilityHidden` does not reach the bars of iOS 26; what is hidden altogether keeps its room and leaves the tree.
      if isCovered { surfacedBar.hidden() } else { surfacedBar }
    }
  }

  private var surfacedBar: some View {
    bar
      .background { if isOpaque { Rectangle().fill(!theme.isGlass ? .chrome : .page) } }
      .overlay(alignment: .bottom) { if isOpaque { Hairline() } }
  }

  func body(content: Content) -> some View {
    // One branch for both themes: another one would build the page anew, without its place and state.
    if #available(iOS 26, macOS 26, *) {
      content
        .safeAreaBar(edge: .top, spacing: 0) { topBar }
        .safeAreaBar(edge: .bottom, spacing: 0) { Color.clear.frame(height: bottom) }
        .scrollEdgeEffectStyle(.soft, for: .vertical)
        .scrollEdgeEffectHidden(isOpaque, for: .all)
    } else {
      content
        .safeAreaInset(edge: .top, spacing: 0) { topBar }
        .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: bottom) }
    }
  }
}

/// Tells the bottom safe area of the place it stands in.
struct InsetReader: View {
  var changed: (CGFloat) -> Void

  var body: some View {
    Color.clear.onGeometryChange(for: CGFloat.self) {
      $0.safeAreaInsets.bottom
    } action: {
      changed($0)
    }
  }
}

/// Lets a dragged row scroll its page near the edges. It looks at the scroll view only when asked, see `Page`.
@MainActor final class PageScroller {
  #if canImport(UIKit)
    /// A view inside the page.
    fileprivate weak var probe: UIView?

    private var scrollView: UIScrollView? {
      var view = probe?.superview
      while let current = view {
        if let scrollView = current as? UIScrollView { return scrollView }
        view = current.superview
      }
      return nil
    }

    var room: ScrollRoom? {
      scrollView.map {
        ScrollRoom(
          frame: $0.convert($0.bounds, to: nil), top: $0.adjustedContentInset.top, bottom: $0.adjustedContentInset.bottom,
          content: $0.contentSize.height, offset: $0.contentOffset.y)
      }
    }

    /// Scrolls by some points and returns how far it really went.
    func scroll(by distance: CGFloat) -> CGFloat {
      guard let scrollView, let room else { return 0 }
      let to = room.offset(movedBy: distance)
      scrollView.contentOffset.y = to
      return to - room.offset
    }
  #else
    var room: ScrollRoom? { nil }
    func scroll(by distance: CGFloat) -> CGFloat { 0 }
  #endif
}

/// Stands behind the rows and tells the scroller where to look.
struct ScrollProbe: View {
  var scroller: PageScroller

  var body: some View {
    #if canImport(UIKit)
      Probe(scroller: scroller).allowsHitTesting(false).accessibilityHidden(true)
    #endif
  }

  #if canImport(UIKit)
    private struct Probe: UIViewRepresentable {
      var scroller: PageScroller

      func makeUIView(context: Context) -> UIView {
        let view = UIView()
        scroller.probe = view
        return view
      }

      func updateUIView(_ view: UIView, context: Context) {}
    }
  #endif
}

/// How far a page can scroll and which part of it no bar covers.
struct ScrollRoom: Equatable {
  /// The whole scroll view on the screen, also under the bars.
  var frame = CGRect.zero
  /// What the bars and the safe area cover.
  var top: CGFloat = 0
  var bottom: CGFloat = 0
  var content: CGFloat = 0
  /// `-top` at rest.
  var offset: CGFloat = 0

  var visible: ClosedRange<CGFloat> {
    let start = frame.minY + top
    return start...max(start, frame.maxY - bottom)
  }

  /// Room for the dock above what the system covers already. The keyboard lies over the dock: with room for both there
  /// would be an empty band above it that takes no touches. The narrow bar of an external keyboard covers only a part.
  static func dock(_ dock: CGFloat, home: CGFloat, covered: CGFloat) -> CGFloat {
    max(dock - max(covered - home, 0), 0)
  }

  func offset(movedBy distance: CGFloat) -> CGFloat {
    let end = max(content - (frame.height - bottom), -top)
    return min(max(offset + distance, -top), end)
  }
}

extension EnvironmentValues {
  @Entry var isGrouped = false
  /// Scrolls the page to the view with this `id`: just so far that it is seen, or so that it stands at this place of the screen.
  @Entry public var showOnPage: @MainActor (AnyHashable, UnitPoint?) -> Void = { _, _ in }
}

/// A stack of pages. Pages are pushed by adding to `path`; the swipe from the left edge goes back, as everywhere.
public struct PageStack<Route: Hashable, Root: View, Destination: View>: View {
  @Binding private var path: [Route]
  private let root: Root
  private let destination: (Route) -> Destination

  public init(
    path: Binding<[Route]>, @ViewBuilder root: () -> Root, @ViewBuilder destination: @escaping (Route) -> Destination
  ) {
    _path = path
    self.root = root()
    self.destination = destination
  }

  public var body: some View {
    NavigationStack(path: $path) {
      root.modifier(OwnBar())
        .navigationDestination(for: Route.self) { destination($0).modifier(OwnBar()) }
    }
  }
}

private struct OwnBar: ViewModifier {
  @Environment(\.isCovered) private var isCovered

  func body(content: Content) -> some View {
    #if os(iOS)
      content
        .toolbar(.hidden, for: .navigationBar)
        .background(SwipeBack())
        .accessibilityHidden(isCovered)
    #else
      content
    #endif
  }
}

#if canImport(UIKit)
  /// The system turns its swipe back off together with its bar; this turns it on again.
  private struct SwipeBack: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController {
      override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        enable()
      }

      override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        enable()
      }

      private func enable() {
        guard let navigation = navigationController else { return }
        var gestures = [navigation.interactivePopGestureRecognizer]
        // From anywhere on the page, as people go back since iOS 26.
        if #available(iOS 26, *) { gestures.append(navigation.interactiveContentPopGestureRecognizer) }
        for gesture in gestures {
          gesture?.delegate = SwipeBackDelegate.shared
          gesture?.isEnabled = true
        }
      }
    }
  }

  /// In the background of something that is dragged sideways on a pushed page.
  struct SwipeBackBarrier: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
      let view = UIView()
      view.isUserInteractionEnabled = false
      SwipeBackDelegate.shared.barriers.add(view)
      return view
    }
    func updateUIView(_ view: UIView, context: Context) {}
  }

  final class SwipeBackDelegate: NSObject, UIGestureRecognizerDelegate {
    static let shared = SwipeBackDelegate()
    /// A row is held by its grip: the finger is not going back.
    var isBlocked = false
    /// Where a finger that begins there is not going back.
    let barriers = NSHashTable<UIView>.weakObjects()

    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
      guard let navigation = recognizer.view?.next as? UINavigationController else { return false }
      if SelectableTextView.selecting != nil { return false }
      if let pan = recognizer as? UIPanGestureRecognizer, let view = pan.view {
        let (now, moved) = (pan.location(in: view), pan.translation(in: view))
        let start = view.convert(CGPoint(x: now.x - moved.x, y: now.y - moved.y), to: nil)
        if barriers.allObjects.contains(where: { $0.window != nil && $0.convert($0.bounds, to: nil).contains(start) }) { return false }
      }
      // On the first page, or during a transition, the gesture would freeze the stack.
      return !isBlocked && navigation.viewControllers.count > 1 && navigation.transitionCoordinator == nil
    }

    func gestureRecognizer(
      _ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
    ) -> Bool {
      // Only what is dragged. A finger that rests keeps this one waiting, and with it the gestures that tell how long it rests: held text
      // would never be selected.
      guard other is UIPanGestureRecognizer else { return false }
      // Before everything on the page. Of the two the one from the edge goes first: waiting for each other neither would begin.
      let edge = (recognizer.view?.next as? UINavigationController)?.interactivePopGestureRecognizer
      return recognizer === edge || other !== edge
    }
  }
#endif
