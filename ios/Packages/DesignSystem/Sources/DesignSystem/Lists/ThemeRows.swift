import SwiftUI

/// The themes one under another, each with a small sample of itself. Stands in a `Card`.
public struct ThemeRows: View {
  @Environment(\.colorScheme) private var scheme
  @Environment(\.dynamicTypeSize) private var typeSize
  private let options: [Choice<Theme>]
  private let selection: Theme
  private let unavailable: LocalizedStringResource
  private let choose: (Theme) -> Void

  /// - Parameters:
  ///   - unavailable: under a theme this system does not have. It can be pressed all the same: `choose` says why.
  public init(
    _ options: [Choice<Theme>], selection: Theme, unavailable: LocalizedStringResource, choose: @escaping (Theme) -> Void
  ) {
    self.options = options
    self.selection = selection
    self.unavailable = unavailable
    self.choose = choose
  }

  public var body: some View {
    ForEach(options, id: \.value) { option in
      let isOn = option.value == selection
      let isThere = Theme.available.contains(option.value)
      Button {
        choose(option.value)
      } label: {
        RowBody {
          if !typeSize.isAccessibilitySize { ThemeSample().environment(\.theme, option.value).accessibilityHidden(true) }
          VStack(alignment: .leading, spacing: 4) {
            Words(option.title).textRole(.body)
            if !isThere { Words(unavailable).textRole(.note).foregroundStyle(.muted) }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          if isOn { TextIcon(.check, size: 17) }
        }
        .foregroundStyle(isOn ? .accent : isThere ? .ink : .muted)
      }
      .buttonStyle(PressStyle())
      .accessibilityAddTraits(isOn ? .isSelected : [])
    }
  }
}

/// A corner of the app in its theme: letters, a button, a share.
private struct ThemeSample: View {
  @Environment(\.theme) private var theme

  var body: some View {
    HStack(spacing: 7) {
      VStack(alignment: .leading, spacing: 4) {
        Text(verbatim: Format.isEnglish ? "Aa" : "Аа").font(theme.font(16, .bold)).foregroundStyle(.ink).lineLimit(1).fixedSize()
        ShareBar(share: 0.6, height: 3).frame(width: 27)
      }
      Icon(.play, size: 11).foregroundStyle(theme == .classic ? .ink : .page).frame(width: 24, height: 24)
        .plate(theme.isGlass ? .ink : theme == .classic ? .soft : .accent, in: Circle())
    }
    .frame(width: 76, height: 48)
    .plate(.page, 11)
    .overlay { if !theme.isDrawn { RoundedRectangle(cornerRadius: 11).strokeBorder(.line, lineWidth: 1) } }
  }
}
