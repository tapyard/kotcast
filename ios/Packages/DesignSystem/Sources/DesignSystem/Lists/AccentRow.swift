import SwiftUI

/// The accent colors side by side, the name of the chosen one above them. Stands in a `Card`.
public struct AccentRow: View {
  @Environment(\.theme) private var theme
  @Environment(\.dynamicTypeSize) private var typeSize
  private let title: LocalizedStringResource
  private let options: [Choice<Accent?>]
  private let selection: Accent?
  private let choose: (Accent?) -> Void

  /// - Parameter options: `nil` is the color of the theme.
  public init(_ title: LocalizedStringResource, _ options: [Choice<Accent?>], selection: Accent?, choose: @escaping (Accent?) -> Void) {
    self.title = title
    self.options = options
    self.selection = selection
    self.choose = choose
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
      layout {
        Words(title).textRole(.body).foregroundStyle(.ink).frame(maxWidth: .infinity, alignment: .leading)
        if let chosen = options.first(where: { $0.value == selection }) { Words(chosen.title).textRole(.body).foregroundStyle(.muted) }
      }
      .accessibilityHidden(true)
      HStack(spacing: 0) { ForEach(options, id: \.value, content: swatch) }
        // The first circle stands below the first letter.
        .padding(.horizontal, -6)
    }
    .padding(.top, 13).padding(.bottom, 8)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text(title))
  }

  private func swatch(_ option: Choice<Accent?>) -> some View {
    let isOn = option.value == selection
    let shape = theme.form(Circle(), radius: 10)
    return Button {
      choose(option.value)
    } label: {
      shape.fill(.accent).frame(width: 32, height: 32)
        .overlay { if isOn { Icon(.check, size: 17).foregroundStyle(.page) } }
        .environment(\.accent, option.value)
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(.rect)
    }
    .buttonStyle(PressStyle())
    .accessibilityLabel(Text(option.title))
    .accessibilityAddTraits(isOn ? .isSelected : [])
  }
}
