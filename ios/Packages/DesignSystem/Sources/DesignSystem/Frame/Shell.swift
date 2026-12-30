import SwiftUI

/// How the player lies over the tabs. The app's router owns the state; the shell draws it and moves it with the finger.
public struct PlayerLayer {
  var isOpen: Bool
  var showsPage: Bool
  var open: @MainActor () -> Void
  var close: @MainActor () -> Void

  /// - Parameters:
  ///   - isOpen: the player layer is over the tabs.
  ///   - showsPage: a page is pushed over the player; the dock is back then.
  ///   - open: show the player itself, without pages over it.
  ///   - close: take the whole layer away.
  public init(
    isOpen: Bool, showsPage: Bool, open: @escaping @MainActor () -> Void, close: @escaping @MainActor () -> Void
  ) {
    self.isOpen = isOpen
    self.showsPage = showsPage
    self.open = open
    self.close = close
  }
}

extension EnvironmentValues {
  @Entry var openPlayer: @MainActor () -> Void = {}
  @Entry var closePlayer: @MainActor () -> Void = {}
  /// What the dock covers at the bottom of a page, without the safe area.
  @Entry var dockInset: CGFloat = 0
  /// Grows when the chosen tab is pressed again: its first page goes to the top.
  @Entry var tabPresses = 0
  /// The pages are under the player or in another tab: VoiceOver must not walk through them.
  @Entry var isCovered = false
  /// The field of the search and what is under it, when it stands above the keyboard; else 0.
  @Entry var raisedBar: CGFloat = 0
}

/// A button in the toast.
public struct ToastAction {
  var title: LocalizedStringResource
  var icon: Icon.Name
  var action: @MainActor () -> Void

  public init(_ title: LocalizedStringResource, icon: Icon.Name, action: @escaping @MainActor () -> Void) {
    self.title = title
    self.icon = icon
    self.action = action
  }
}

/// The whole window: the pages of the tabs, the dock with the mini player, the player layer, the toast.
public struct Shell<Tab: Hashable, Content: View, Mini: View, Player: View>: View {
  @Environment(\.theme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private let tabs: [TabItem<Tab>]
  private let selection: Tab
  private let select: (Tab) -> Void
  private let search: ShellSearch?
  private let player: PlayerLayer
  private let hidesDock: Bool
  private let toastAction: ToastAction?
  @Binding private var toast: String?
  private let content: (Tab) -> Content
  private let mini: Mini
  private let fullPlayer: Player

  @State private var visited: Set<Tab> = []
  @State private var presses: [Tab: Int] = [:]
  @State private var dockHeight: CGFloat = 0
  @State private var miniFrame = CGRect.zero
  @State private var searchHeight: CGFloat = 56
  /// What the system covers at the bottom: the home indicator, and with the keyboard.
  @State private var homeInset: CGFloat = 0
  @State private var keyboardInset: CGFloat = 0
  /// 0 is the mini player, 1 the whole screen.
  @State private var progress: CGFloat
  @State private var isMounted: Bool
  /// The player covers everything and nothing moves.
  @State private var isAtRestOpen: Bool

  /// - Parameters:
  ///   - select: called for every press, also of the chosen tab: go to its first page then.
  ///   - search: its button and, on its page, its field.
  ///   - hidesDock: the page in front has a player of its own at the bottom, as `ReaderPage`.
  ///   - toastAction: makes a button of the toast that is there.
  ///   - mini: `MiniPlayer`, or nothing while there is no episode.
  ///   - fullPlayer: a `PageStack` with `PlayerPage` as its root.
  public init(
    tabs: [TabItem<Tab>], selection: Tab, select: @escaping (Tab) -> Void, search: ShellSearch? = nil, player: PlayerLayer,
    hidesDock: Bool = false, toast: Binding<String?>, toastAction: ToastAction? = nil,
    @ViewBuilder content: @escaping (Tab) -> Content, @ViewBuilder mini: () -> Mini,
    @ViewBuilder fullPlayer: () -> Player
  ) {
    self.tabs = tabs
    self.selection = selection
    self.select = select
    self.search = search
    self.player = player
    self.hidesDock = hidesDock
    self.toastAction = toastAction
    _toast = toast
    self.content = content
    self.mini = mini()
    self.fullPlayer = fullPlayer()
    _progress = State(initialValue: player.isOpen ? 1 : 0)
    _isMounted = State(initialValue: player.isOpen)
    _isAtRestOpen = State(initialValue: player.isOpen)
  }

  public var body: some View {
    GeometryReader { window in
      let size = CGSize(
        width: window.size.width, height: window.size.height + window.safeAreaInsets.top + window.safeAreaInsets.bottom)
      let dockProgress = player.showsPage ? 0 : progress
      ZStack(alignment: .bottom) {
        pages
          .environment(\.dockInset, max(0, dockHeight - window.safeAreaInsets.bottom))
        if isMounted {
          // An overlay: the layer is as large as the screen and must not stretch the stack.
          Color.clear.overlay(alignment: .top) {
            fullPlayer
              .environment(\.dockInset, player.showsPage ? max(0, dockHeight - window.safeAreaInsets.bottom) : 0)
              .environment(\.closePlayer, player.close)
              .safeAreaPadding(window.safeAreaInsets)
              .frame(width: size.width, height: size.height)
              .background(.page)
              .modifier(LayerWindow(progress: progress, mini: startFrame(in: size), size: size, dissolves: reduceMotion))
              .onPan(.down, isEnabled: !player.showsPage && player.isOpen) { value in
                isAtRestOpen = false
                progress = 1 - min(max(value.translation.height, 0) / travel(in: size), 1)
              } ended: { value in
                release(value, sign: 1, in: size, then: player.close)
              }
          }
          .ignoresSafeArea()
        }
        // Taken away and not only hidden: VoiceOver still finds the hidden buttons.
        if !hidesDock, !isAtRestOpen || player.showsPage {
          dock(bottomInset: window.safeAreaInsets.bottom, progress: dockProgress, size: size)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .ignoresSafeArea()
            .transition(.move(edge: .bottom))
        }
      }
      .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: hidesDock)
      .overlay(alignment: .top) { ToastView(text: $toast, action: toastAction) }
      .coordinateSpace(.named(Self.space))
    }
    .environment(\.raisedBar, isRaised ? searchHeight + Self.gapAboveKeyboard : 0)
    .ignoresSafeArea(.keyboard)
    .overlay(alignment: .bottom) { searchBar }
    .background {
      InsetReader { keyboardInset = $0 }
      InsetReader { homeInset = $0 }.ignoresSafeArea(.keyboard)
    }
    .surface(.page)
    .environment(\.openPlayer, player.open)
    .onChange(of: player.isOpen) { settle() }
    .onChange(of: selection, initial: true) { visited.insert(selection) }
  }

  private static var space: String { "shell" }

  private static var gapAboveKeyboard: CGFloat { 8 }

  /// The field stands above the keyboard. The rest of the dock stays behind the keyboard.
  private var isRaised: Bool { search?.field != nil && keyboardInset > homeInset + 20 }

  /// Not in the dock: only out here the system moves it with its keyboard.
  @ViewBuilder private var searchBar: some View {
    if let search, let field = search.field, !isAtRestOpen || player.showsPage {
      let isGlass = theme.isGlass
      let progress = player.showsPage ? 0 : progress
      SearchBar(field: field, close: search.close)
        .onGeometryChange(for: CGFloat.self) {
          $0.size.height
        } action: {
          searchHeight = $0
        }
        .padding(.horizontal, isGlass ? 14 : 17)
        .padding(.bottom, isRaised ? Self.gapAboveKeyboard : dockBottom(homeInset) - homeInset)
        .background {
          if isRaised {
            if isGlass {
              Rectangle().fill(.page)
                .mask { LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.62)) }
                .padding(.top, -22)
                .allowsHitTesting(false)
            } else {
              Rectangle().fill(.chrome).overlay(alignment: .top) { Hairline() }
            }
          }
        }
        .offset(y: reduceMotion ? 0 : progress * dockHeight)
        .opacity(1 - min(progress * 2, 1))
        .allowsHitTesting(progress < 0.5)
    }
  }

  /// From the lower edge of the screen to the bar.
  private func dockBottom(_ inset: CGFloat) -> CGFloat { theme.isGlass ? 18 : min(max(inset - 9, 4), 25) }

  private var pages: some View {
    ZStack {
      ForEach(tabs.filter { visited.contains($0.id) || $0.id == selection }) { tab in
        let isOn = tab.id == selection
        content(tab.id)
          .environment(\.tabPresses, presses[tab.id, default: 0])
          // Hidden from inside: from here it would not reach the pages of a navigation stack.
          .environment(\.isCovered, !isOn || isAtRestOpen)
          .opacity(isOn ? 1 : 0)
          .allowsHitTesting(isOn)
      }
    }
  }

  private func dock(bottomInset: CGFloat, progress: CGFloat, size: CGSize) -> some View {
    let isGlass = theme.isGlass
    return VStack(spacing: 0) {
      Group(subviews: mini) { subviews in
        if !subviews.isEmpty {
          VStack(spacing: 0) {
            subviews
            if !isGlass { Hairline() }
          }
          .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .global)
          } action: {
            miniFrame = $0
          }
          .onPan(.up, isEnabled: !player.isOpen || player.showsPage) { value in
            // Under a pushed page the layer is there already; only the release counts.
            guard !player.isOpen else { return }
            isMounted = true
            self.progress = min(max(-value.translation.height, 0) / travel(in: size), 1)
          } ended: { value in
            release(value, sign: -1, in: size, then: player.open)
          }
          .padding(.bottom, isGlass ? 9 : 0)
          .opacity(1 - min(progress * 4, 1))
        }
      }
      Group {
        if search?.field == nil {
          TabBar(
            tabs: tabs, selection: selection,
            select: { tab in
              if tab == selection { presses[tab, default: 0] += 1 }
              select(tab)
            }, openSearch: search?.open)
        } else {
          Color.clear.frame(height: searchHeight)
        }
      }
      .offset(y: reduceMotion ? 0 : progress * dockHeight)
      .opacity(1 - min(progress * 2, 1))
    }
    .padding(.horizontal, isGlass ? 13 : 0)
    .padding(.bottom, dockBottom(bottomInset))
    .background {
      Group {
        if isGlass {
          // The page fades out under the glass, or its text would mix with that of the dock.
          Rectangle().fill(.page)
            .mask {
              LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.62))
            }
            .padding(.top, -22)
        } else {
          Rectangle().fill(.chrome).overlay(alignment: .top) { Hairline() }
        }
      }
      .opacity(1 - min(progress * 2, 1))
      .allowsHitTesting(false)
    }
    .onGeometryChange(for: CGFloat.self) {
      $0.size.height
    } action: {
      dockHeight = $0
    }
    .allowsHitTesting(progress < 0.5)
  }

  private func startFrame(in size: CGSize) -> CGRect {
    miniFrame == .zero ? CGRect(x: 0, y: size.height, width: size.width, height: 61) : miniFrame
  }

  private func travel(in size: CGSize) -> CGFloat { max(startFrame(in: size).minY, 1) }

  /// The router decides, and `settle` moves the layer where the router says; a short drag comes back.
  private func release(_ value: PanGesture.Value?, sign: CGFloat, in size: CGSize, then action: () -> Void) {
    if let value,
      DragRule.commits(
        distance: value.translation.height * sign, of: travel(in: size), speed: value.velocity.height * sign)
    {
      action()
    } else {
      settle()
    }
  }

  private func settle() {
    let isOpen = player.isOpen
    if isOpen { isMounted = true }
    isAtRestOpen = false
    withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(duration: 0.35, bounce: 0)) {
      progress = isOpen ? 1 : 0
    } completion: {
      // The player redraws while it exists: a closed one must not stay.
      if progress == 0 { isMounted = false }
      isAtRestOpen = progress == 1
    }
  }
}

/// Shows the full-size player through a window that grows from the mini player.
private struct LayerWindow: ViewModifier, Animatable {
  @Environment(\.theme) private var theme
  var progress: CGFloat
  var mini: CGRect
  var size: CGSize
  var dissolves: Bool

  nonisolated var animatableData: CGFloat {
    get { progress }
    set { progress = newValue }
  }

  func body(content: Content) -> some View {
    let p = min(max(progress, 0), 1)
    if dissolves {
      content.opacity(p)
    } else {
      let frame = CGRect(
        x: mini.minX * (1 - p), y: mini.minY * (1 - p),
        width: mini.width + (size.width - mini.width) * p, height: mini.height + (size.height - mini.height) * p)
      content
        .frame(width: frame.width, height: frame.height, alignment: .top)
        .clipShape(.rect(cornerRadius: p == 1 || theme.isDrawn ? 0 : 30 + 20 * p, style: .continuous))
        .contentShape(.rect)
        .opacity(min(p * 4, 1))
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .offset(x: frame.minX, y: frame.minY)
    }
  }
}

extension View {
  /// The toast of `Shell`, for what stands in front before there is one.
  public func toasts(_ text: Binding<String?>) -> some View { overlay(alignment: .top) { ToastView(text: text) } }
}

struct ToastView: View {
  @Environment(\.theme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Binding var text: String?
  var action: ToastAction?

  var body: some View {
    ZStack {
      if let text, let action {
        Button {
          self.text = nil
          action.action()
        } label: {
          HStack(spacing: 10) {
            TextIcon(action.icon, size: 19).foregroundStyle(.accent)
            Words(text).frame(maxWidth: .infinity, alignment: .leading)
            Words(action.title).fontWeight(.semibold).foregroundStyle(.accent)
          }
          .textRole(TextRole(size: 14, weight: .medium, style: .subheadline, tracking: -0.02))
          .foregroundStyle(.ink)
          .padding(.vertical, 13)
          .padding(.horizontal, 16)
          .frame(minHeight: 50)
          .plate(.panel, 23, hasShadow: true)
          .overlay { if !theme.isDrawn { RoundedRectangle(cornerRadius: 23).strokeBorder(.line, lineWidth: 1) } }
          .shadow(color: .black.opacity(theme.isDrawn ? 0 : 0.13), radius: 8, y: 2)
          .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .padding(.horizontal, 20)
        .padding(.top, 4)
        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
      } else if let text {
        Words(text)
          .textRole(TextRole(size: 14, weight: .medium, style: .subheadline, tracking: -0.02))
          .multilineTextAlignment(.center)
          .foregroundStyle(.page)
          .padding(.vertical, 13)
          .padding(.horizontal, 16)
          .frame(maxWidth: .infinity)
          .plate(.ink, 23)
          .padding(.horizontal, 20)
          .padding(.top, 4)
          .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
      }
    }
    .animation(.easeOut(duration: reduceMotion ? 0.15 : 0.25), value: text)
    .allowsHitTesting(action != nil)
    .task(id: text) {
      guard let shown = text else { return }
      AccessibilityNotification.Announcement(shown).post()
      try? await Task.sleep(for: .seconds(action == nil ? 2.4 : 5))
      if !Task.isCancelled { text = nil }
    }
  }
}
