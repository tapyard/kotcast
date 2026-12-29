import SwiftUI

/// Opens a cover over everything there is, sheets too. One for the app: `.environment(\.coverViewer, …)` above `Shell`.
@MainActor public final class CoverViewer {
  /// The large picture of an address, or `nil` until it is there. Asked again when it comes.
  let full: @MainActor (URL) -> Image?

  public init(full: @escaping @MainActor (URL) -> Image?) { self.full = full }

  #if canImport(UIKit)
    func show(_ art: CoverArt, from place: CGRect, corner: CGFloat, theme: Theme) {
      guard let top = UIApplication.shared.topController, !(top is CoverController) else { return }
      UIImpactFeedbackGenerator(style: .medium).impactOccurred()
      let controller = CoverController(
        rootView: AnyView(
          CoverPage(art: art, place: place, corner: corner, full: full) { [weak top] in top?.dismiss(animated: false) }
            .environment(\.theme, theme)))
      controller.modalPresentationStyle = .overFullScreen
      controller.view.backgroundColor = .clear
      top.present(controller, animated: false)
    }
  #endif
}

extension EnvironmentValues {
  @Entry public var coverViewer: CoverViewer?
}

#if canImport(UIKit)
  private final class CoverController: UIHostingController<AnyView> {}

  extension UIApplication {
    /// What is in front, for what the system or this package shows over it.
    public var topController: UIViewController? {
      // Just back from the background no window has the keyboard yet.
      let windows = connectedScenes.compactMap { $0 as? UIWindowScene }.compactMap { $0.keyWindow ?? $0.windows.first }
      var top = windows.first?.rootViewController
      // One that is on its way out cannot show another.
      while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
      return top
    }
  }

  /// The cover grows from its place to the width of the screen. A tap, a drag down or the button takes it back.
  private struct CoverPage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var art: CoverArt
    var place: CGRect
    var corner: CGFloat
    var full: @MainActor (URL) -> Image?
    var close: @MainActor () -> Void
    @State private var isOpen = false
    @State private var drag: CGFloat = 0

    var body: some View {
      GeometryReader { screen in
        let size = screen.size
        let whole = CGRect(x: 0, y: (size.height - size.width) / 2 + drag, width: size.width, height: size.width)
        let frame = isOpen || reduceMotion ? whole : place
        Rectangle().fill(.page).opacity(isOpen ? 1 - min(drag / 500, 0.6) : 0)
        (art.url.flatMap(full) ?? art.image).resizable().scaledToFill()
          .frame(width: frame.width, height: frame.height)
          .clipShape(.rect(cornerRadius: isOpen ? 0 : corner, style: .continuous))
          .position(x: frame.midX, y: frame.midY)
          .opacity(isOpen || !reduceMotion ? 1 : 0)
          .accessibilityElement()
          .accessibilityLabel(Text("Обложка", bundle: .module))
          .accessibilityAddTraits(.isImage)
      }
      .ignoresSafeArea()
      .contentShape(.rect)
      .onTapGesture(perform: leave)
      .onPan(.down) { value in
        drag = max(value.translation.height, 0)
      } ended: { value in
        if let value, DragRule.commits(distance: value.translation.height, of: 400, speed: value.velocity.height) {
          leave()
        } else {
          withAnimation(.spring(duration: 0.3)) { drag = 0 }
        }
      }
      .overlay(alignment: .topTrailing) {
        RoundButton(.close, LocalizedStringResource("Закрыть", bundle: .module), action: leave)
          .padding(.trailing, 16).padding(.top, 8).opacity(isOpen ? 1 : 0)
      }
      .accessibilityAction(.escape, leave)
      .onAppear { withAnimation(motion) { isOpen = true } }
    }

    private var motion: Animation { reduceMotion ? .easeInOut(duration: 0.15) : .spring(duration: 0.35, bounce: 0) }

    private func leave() {
      guard isOpen else { return }
      withAnimation(motion) {
        isOpen = false
        drag = 0
      } completion: {
        close()
      }
    }
  }
#endif
