import SwiftUI

/// The inside of a sheet: title, close button and scrolling content. As tall as the content, up to the whole screen.
public struct Sheet<Content: View>: View {
  @Environment(\.theme) private var theme
  @Environment(\.metrics) private var metrics
  @Environment(\.closeSheet) private var close
  private let title: LocalizedStringResource
  private let content: Content

  /// The content stands in a column with the margins of the theme.
  public init(_ title: LocalizedStringResource, @ViewBuilder content: () -> Content) {
    self.title = title
    self.content = content()
  }

  public var body: some View {
    VStack(spacing: 0) {
      header
        .onGeometryChange(for: CGFloat.self) {
          $0.size.height
        } action: {
          headerHeight = $0
        }
      ScrollView {
        VStack(alignment: .leading, spacing: 0) { content }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, metrics.margin)
          .padding(.bottom, theme.isGlass ? 16 : 8)
          .onGeometryChange(for: CGFloat.self) {
            $0.size.height
          } action: {
            contentHeight = $0
          }
      }
      .scrollBounceBehavior(.basedOnSize)
      .scrollDismissesKeyboard(.interactively)
      .frame(maxHeight: !theme.isGlass && contentHeight > 0 ? contentHeight : nil)
    }
    .preference(key: SheetHeight.self, value: contentHeight > 0 ? headerHeight + contentHeight : 0)
    .foregroundStyle(.ink)
    .tint(Paint(name: .accent))
    .environment(\.isInSheet, true)
  }

  @State private var headerHeight: CGFloat = 0
  @State private var contentHeight: CGFloat = 0

  private var header: some View {
    HStack(alignment: .top, spacing: 12) {
      Words(title).textRole(.section).accessibilityAddTraits(.isHeader)
        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
      Button(action: close) {
        Icon(.close, size: 17)
          .frame(width: 36, height: 36)
          .plate(.soft, in: Circle())
          .frame(width: 44, height: 44)
          .contentShape(.rect)
      }
      .buttonStyle(PressStyle())
      .accessibilityLabel(Text("Закрыть", bundle: .module))
      .padding(-4)
    }
    .padding(.horizontal, metrics.margin)
    .padding(.top, 26)
    .padding(.bottom, 17)
    // Never squeezed: a cut title would then count as its natural height.
    .fixedSize(horizontal: false, vertical: true)
  }
}

struct SheetHeight: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

extension EnvironmentValues {
  @Entry var closeSheet: @MainActor () -> Void = {}
}

extension View {
  /// Shows a `Sheet` while `item` is there. Another item changes the open sheet in place.
  public func designSheet<Item: Identifiable, Content: View>(
    _ item: Binding<Item?>, @ViewBuilder content: @escaping (Item) -> Content
  ) -> some View {
    modifier(SheetPresenter(item: item, sheet: content))
  }

  /// Asks before something is lost.
  public func confirmation(_ confirmation: Binding<Confirmation?>) -> some View {
    designSheet(confirmation) { question in
      Sheet(question.title) {
        Words(question.message).textRole(.prose).padding(.bottom, 18)
        VStack(spacing: 8) {
          ActionButton(question.button, kind: question.isDangerous ? .danger : .primary, isWide: true) {
            confirmation.wrappedValue = nil
            question.action()
          }
          ActionButton(LocalizedStringResource("Отмена", bundle: .module), isWide: true) {
            confirmation.wrappedValue = nil
          }
        }
      }
    }
  }
}

public struct Confirmation: Identifiable {
  public let id = UUID()
  var title: LocalizedStringResource
  var message: LocalizedStringResource
  var button: LocalizedStringResource
  var isDangerous: Bool
  var action: @MainActor () -> Void

  /// - Parameter isDangerous: something goes away: the button is red.
  public init(
    _ title: LocalizedStringResource, message: LocalizedStringResource, button: LocalizedStringResource, isDangerous: Bool = true,
    action: @escaping @MainActor () -> Void
  ) {
    self.title = title
    self.message = message
    self.button = button
    self.isDangerous = isDangerous
    self.action = action
  }
}

private struct SheetPresenter<Item: Identifiable, SheetContent: View>: ViewModifier {
  @Environment(\.theme) private var theme
  @Environment(\.dynamicTypeSize) private var typeSize
  @Binding var item: Item?
  @ViewBuilder var sheet: (Item) -> SheetContent
  /// Stays while the sheet goes away.
  @State private var last: Item?
  @State private var height: CGFloat = 0
  @State private var isCovered = false
  /// The sheet has slid in. A height that comes before that is ignored by the system, for good.
  @State private var isSettled = false
  /// How high the sheets were the last time: one that reads its content opens at once as it will be.
  @State private var known: [Item.ID: CGFloat] = [:]

  func body(content: Content) -> some View {
    #if os(iOS)
      content
        .sheet(isPresented: isGlassPresented, onDismiss: { isSettled = false }) {
          inside
            .presentationDetents(detents)
            .background { AppearanceReader { isSettled = true } }
            .presentationDragIndicator(.visible)
            .presentationContentInteraction(.scrolls)
            // Glass would let the page show through the words.
            .presentationBackground(.panel)
        }
        .fullScreenCover(isPresented: $isCovered) {
          ClassicSheet(isOpen: item != nil, close: { item = nil }, closed: { if item == nil { cover(false) } }) { inside }
            .presentationBackground(.clear)
        }
        .onChange(of: isSettled ? height : 0) { _, new in
          if new > 0, let item { known[item.id] = new }
        }
        .onChange(of: item?.id, initial: true) {
          if let item { last = item }
          if !theme.isGlass, item != nil { cover(true) }
        }
    #else
      content.sheet(isPresented: isAnyPresented) { inside }
    #endif
  }

  /// Half a point more at rest: only another value makes the system look at the height again.
  private var detent: CGFloat {
    isSettled ? height + 0.5 : max(height, item.flatMap { known[$0.id] } ?? 0)
  }

  /// One that grows to the whole screen while it slides in would be told `.large` twice, and the system would never look: until it rests it
  /// is a little less.
  private var detents: Set<PresentationDetent> {
    let isWhole = detent <= 0 || detent >= 700
    if isWhole, !isSettled, height > 0, item.flatMap({ known[$0.id] }) ?? 0 < 700 { return [.height(699)] }
    return isWhole ? [.large] : [.height(detent)]
  }

  /// The cover itself comes and goes at once; the panel inside moves.
  private func cover(_ isOn: Bool) {
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction) { isCovered = isOn }
  }

  private var isGlassPresented: Binding<Bool> { Binding(get: { item != nil && theme.isGlass }, set: { if !$0 { item = nil } }) }
  private var isAnyPresented: Binding<Bool> { Binding(get: { item != nil }, set: { if !$0 { item = nil } }) }

  @ViewBuilder private var inside: some View {
    if let shown = item ?? last {
      sheet(shown)
        .id(shown.id)
        .environment(\.closeSheet, { item = nil })
        // A presentation starts with the text size of the system, not of its presenter.
        .environment(\.dynamicTypeSize, typeSize)
        .onPreferenceChange(SheetHeight.self) { [$height] value in $height.wrappedValue = value }
    }
  }
}

#if os(iOS)
  /// Tells when the presentation it stands in has come to rest.
  private struct AppearanceReader: UIViewControllerRepresentable {
    var appeared: () -> Void

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) { controller.appeared = appeared }

    final class Controller: UIViewController {
      var appeared: () -> Void = {}

      override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        appeared()
      }
    }
  }

  private struct SheetPaper: View {
    @Environment(\.theme) private var theme
    @Environment(\.metrics) private var metrics

    var body: some View {
      if theme.isDrawn {
        // Its lower corners lie below the screen.
        Color.clear.plate(.panel, metrics.sheet).padding(.bottom, -20)
      } else {
        UnevenRoundedRectangle(topLeadingRadius: metrics.sheet, topTrailingRadius: metrics.sheet).fill(.panel)
      }
    }
  }

  /// The sheet of all themes but «Стекло»: the same on every system.
  private struct ClassicSheet<Content: View>: View {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.metrics) private var metrics
    var isOpen: Bool
    var close: () -> Void
    var closed: () -> Void
    @ViewBuilder var content: Content
    @State private var isShown = false
    @State private var drag: CGFloat = 0
    @State private var height: CGFloat = 0
    /// Of the home indicator, without the keyboard.
    @State private var homeInset: CGFloat = 0

    var body: some View {
      GeometryReader { window in
        let hasKeyboard = window.safeAreaInsets.bottom > homeInset + 1
        ZStack(alignment: .bottom) {
          Color(red: 0.03, green: 0.035, blue: 0.075)
            .opacity(isShown ? 0.33 : 0)
            .ignoresSafeArea()
            .onTapGesture(perform: close)
            .accessibilityHidden(true)
          content
            .overlay(alignment: .top) {
              theme.form(Capsule()).fill(theme.isDrawn ? .frame : .line).frame(width: 36, height: theme.isDrawn ? 4 : 5).padding(.top, 9)
                .accessibilityHidden(true)
            }
            // Over the keyboard the panel already stands above it.
            .padding(.bottom, hasKeyboard ? 12 : max(homeInset, 12))
            .background { SheetPaper() }
            .onGeometryChange(for: CGFloat.self) {
              $0.size.height
            } action: {
              height = $0
            }
            .frame(
              maxHeight: hasKeyboard ? window.size.height : (window.size.height + window.safeAreaInsets.top) * 0.88,
              alignment: .bottom
            )
            .frame(maxHeight: .infinity, alignment: .bottom)
            .ignoresSafeArea(.container, edges: .bottom)
            .offset(y: reduceMotion ? 0 : isShown ? drag : max(height, 1) + 40)
            .opacity(reduceMotion && !isShown ? 0 : 1)
            .onPan(.down) { value in
              drag = max(value.translation.height, 0)
            } ended: { value in
              if let value, DragRule.commits(distance: value.translation.height, of: height, speed: value.velocity.height) {
                close()
              } else {
                withAnimation(motion) { drag = 0 }
              }
            }
        }
      }
      .background {
        InsetReader { homeInset = $0 }.ignoresSafeArea(.keyboard)
      }
      .accessibilityAction(.escape, close)
      .onChange(of: isOpen, initial: true) {
        withAnimation(motion) {
          isShown = isOpen
        } completion: {
          if !isOpen { closed() }
        }
      }
    }

    private var motion: Animation { .easeOut(duration: reduceMotion ? 0.15 : 0.3) }
  }
#endif
