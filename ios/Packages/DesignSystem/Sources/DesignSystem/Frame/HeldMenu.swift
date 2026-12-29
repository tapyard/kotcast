import SwiftUI

extension View {
  /// The menu of the system over a held row, of `MenuButton`s and `SubMenu`s. The cover in the row opens itself when it is held.
  ///
  /// An open menu blinks each time it is made anew, so `menu` carries all that it shows as plain values, equal as long as its rows are
  /// the same, and observes nothing by itself: a download or the place of the player may change behind it every second.
  public func heldMenu(_ menu: some View & Equatable) -> some View {
    // Paper under it: lifted from the page, the row would show the others through its words. Not above and below, where the lines are.
    background { Rectangle().fill(.page).padding(.horizontal, -10) }
      #if os(iOS)
        .contentShape(.contextMenuPreview, Lifted())
      #endif
      .contextMenu { menu.equatable() }
  }
}

private struct Lifted: Shape {
  func path(in rect: CGRect) -> Path { Path(roundedRect: rect.insetBy(dx: -10, dy: 0), cornerRadius: 16) }
}

public struct MenuButton: View {
  @Environment(\.theme) private var theme
  private let title: LocalizedStringResource
  private let icon: Icon.Name?
  private let isDangerous: Bool
  private let action: () -> Void

  /// - Parameter isDangerous: red.
  public init(_ title: LocalizedStringResource, _ icon: Icon.Name? = nil, isDangerous: Bool = false, action: @escaping () -> Void) {
    self.title = title
    self.icon = icon
    self.isDangerous = isDangerous
    self.action = action
  }

  public var body: some View {
    Button(role: isDangerous ? .destructive : nil, action: action) {
      Label { Text(title) } icon: { MenuIcon(name: icon) }
    }
  }
}

/// «Автозагрузка ›»
public struct SubMenu<Items: View>: View {
  private let title: LocalizedStringResource
  private let icon: Icon.Name?
  private let items: Items

  public init(_ title: LocalizedStringResource, _ icon: Icon.Name? = nil, @ViewBuilder items: () -> Items) {
    self.title = title
    self.icon = icon
    self.items = items()
  }

  public var body: some View {
    Menu {
      items
    } label: {
      Label { Text(title) } icon: { MenuIcon(name: icon) }
    }
  }
}

/// A menu takes only pictures.
private struct MenuIcon: View {
  @Environment(\.theme) private var theme
  @Environment(\.displayScale) private var scale
  var name: Icon.Name?

  var body: some View {
    #if canImport(UIKit)
      if let name, let image = GlyphImage.image(name, theme: theme, size: 20, scale: scale) { Image(uiImage: image) }
    #endif
  }
}
