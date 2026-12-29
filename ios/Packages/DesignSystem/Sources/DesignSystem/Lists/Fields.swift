import SwiftUI

public enum FieldKind: Sendable {
  case search, text, url, number, secure
}

/// A field on its own surface: search, a link, a number of minutes.
public struct Field: View {
  @Environment(\.metrics) private var metrics
  @Environment(\.theme) private var theme
  @Environment(\.isGrouped) private var isGrouped
  @FocusState private var isFocused: Bool
  private let prompt: LocalizedStringResource
  @Binding private var text: String
  private let kind: FieldKind
  private let submit: () -> Void

  public init(
    _ prompt: LocalizedStringResource, text: Binding<String>, kind: FieldKind = .text, submit: @escaping () -> Void = {}
  ) {
    self.prompt = prompt
    _text = text
    self.kind = kind
    self.submit = submit
  }

  public var body: some View {
    HStack(spacing: 8) {
      if kind == .search { TextIcon(.search, size: 20).foregroundStyle(.muted) }
      Input(prompt: prompt, text: $text, kind: kind)
        .focused($isFocused)
        .onSubmit(submit)
        .padding(.vertical, 8)
      if kind != .secure, kind != .number, !text.isEmpty {
        Button {
          text = ""
        } label: {
          Icon(.close, size: 13).foregroundStyle(.muted).frame(width: 44, height: 44).contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(Text("Очистить", bundle: .module))
        .padding(.trailing, -13)
      }
    }
    .padding(.horizontal, 13)
    .frame(minHeight: 46)
    .plate(isGrouped && !theme.isGlass ? .panel : .soft, metrics.card)
    .overlay {
      if isFocused { theme.rounded(metrics.card).strokeBorder(.accent, lineWidth: 2) }
    }
    .contentShape(.rect)
    .onTapGesture { isFocused = true }
  }
}

/// A field as a row of a card: the label, then what is typed; under the label at accessibility sizes.
public struct FieldRow: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  @FocusState private var isFocused: Bool
  private let label: LocalizedStringResource
  @Binding private var text: String
  private let kind: FieldKind

  public init(_ label: LocalizedStringResource, text: Binding<String>, kind: FieldKind = .text) {
    self.label = label
    _text = text
    self.kind = kind
  }

  public var body: some View {
    let isAX = typeSize.isAccessibilitySize
    let layout =
      isAX ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 12))
    layout {
      Words(label).textRole(.body).accessibilityHidden(true)
      Input(prompt: "", text: $text, kind: kind)
        .multilineTextAlignment(isAX ? .leading : .trailing)
        .focused($isFocused)
        .accessibilityLabel(Text(label))
    }
    .padding(.vertical, 11)
    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    .contentShape(.rect)
    .onTapGesture { isFocused = true }
  }
}

struct Input: View {
  var prompt: LocalizedStringResource
  @Binding var text: String
  var kind: FieldKind
  var role = TextRole.body

  var body: some View {
    Group {
      if kind == .secure {
        SecureField(text: $text, prompt: hint) { Text(prompt) }
      } else {
        TextField(text: $text, prompt: hint) { Text(prompt) }
      }
    }
    .textFieldStyle(.plain)
    .textRole(role)
    .foregroundStyle(.ink)
    .autocorrectionDisabled()
    .submitLabel(kind == .search ? .search : .done)
    #if os(iOS)
      .textInputAutocapitalization(.never)
      .keyboardType(kind == .url ? .URL : kind == .number ? .numberPad : .default)
      .textContentType(kind == .url ? .URL : nil)
    #endif
  }

  private var hint: Text { Text(prompt).foregroundStyle(.muted) }
}
