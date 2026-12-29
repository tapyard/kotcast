import SwiftUI

/// Buttons that narrow a list, each with what is chosen: a genre, a country. One under another when they do not fit.
public struct Filters<Content: View>: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  private let content: Content

  /// - Parameter content: `FilterButton`s.
  public init(@ViewBuilder content: () -> Content) { self.content = content() }

  public var body: some View {
    let column = VStack(alignment: .leading, spacing: 9) { content }
    if typeSize.isAccessibilitySize {
      column
    } else {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 9) { content }
        column
      }
    }
  }
}

public struct FilterButton: View {
  @Environment(\.theme) private var theme
  @Environment(\.dynamicTypeSize) private var typeSize
  private let label: LocalizedStringResource
  private let value: String
  private let icon: Icon.Name
  private let action: () -> Void

  /// - Parameters:
  ///   - label: what is chosen here, for VoiceOver: «Жанр».
  ///   - value: what is chosen now.
  public init(_ label: LocalizedStringResource, _ value: String, _ icon: Icon.Name, action: @escaping () -> Void) {
    self.label = label
    self.value = value
    self.icon = icon
    self.action = action
  }

  public var body: some View {
    let isAX = typeSize.isAccessibilitySize
    Button(action: action) {
      HStack(spacing: 8) {
        TextIcon(icon, size: 18)
        Words(value).textRole(TextRole(size: 17, weight: .medium, style: .body)).multilineTextAlignment(.leading)
          .frame(maxWidth: isAX ? .infinity : nil, alignment: .leading)
        TextIcon(.down, size: 13)
      }
      .padding(.vertical, 10)
      .padding(.horizontal, 14)
      .frame(minHeight: 44)
      .foregroundStyle(.accent)
      .plate(.wash, theme.isGlass ? 24 : 11)
      .contentShape(.rect)
    }
    .buttonStyle(PressStyle())
    .accessibilityLabel(Text(label))
    .accessibilityValue(Text(verbatim: value))
  }
}

/// One line above a list that is not whole, with what to do about it.
public struct Notice: View {
  private let text: LocalizedStringResource
  private let button: LocalizedStringResource
  private let action: () -> Void

  public init(_ text: LocalizedStringResource, button: LocalizedStringResource, action: @escaping () -> Void) {
    self.text = text
    self.button = button
    self.action = action
  }

  public var body: some View {
    VStack(spacing: 0) {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 12) {
          Words(text).textRole(.note).lineLimit(1).fixedSize().frame(maxWidth: .infinity, alignment: .leading)
          TextButton(button, isSmall: true, action: action)
        }
        VStack(alignment: .leading, spacing: 0) {
          Words(text).textRole(.note)
          TextButton(button, isSmall: true, action: action)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(.vertical, 4)
      RowLine()
    }
    .padding(.top, 12)
  }
}
