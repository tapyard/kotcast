import SwiftUI

/// The search of the app. In «Стекло» a round button beside the tabs, in «Классика» one more tab. On its own page a field stands in
/// place of the tabs, above the keyboard when there is one.
public struct ShellSearch {
  public struct Field {
    var prompt: String
    @Binding var text: String
    @Binding var isTyping: Bool

    /// - Parameters:
    ///   - prompt: where it searches: «В подписках».
    ///   - isTyping: the keyboard is there; set it to open or to close it.
    public init(prompt: String, text: Binding<String>, isTyping: Binding<Bool>) {
      self.prompt = prompt
      _text = text
      _isTyping = isTyping
    }
  }

  var field: Field?
  var open: () -> Void
  var close: () -> Void

  /// - Parameter field: only while the page of the search is in front.
  public init(field: Field?, open: @escaping () -> Void, close: @escaping () -> Void) {
    self.field = field
    self.open = open
    self.close = close
  }

  static var title: LocalizedStringResource { LocalizedStringResource("Поиск", bundle: .module) }
}

struct SearchBar: View {
  @Environment(\.theme) private var theme
  @FocusState private var isFocused: Bool
  var field: ShellSearch.Field
  var close: () -> Void

  var body: some View {
    let isGlass = theme.isGlass
    HStack(spacing: isGlass ? 10 : 12) {
      HStack(spacing: 8) {
        Icon(.search, size: 20).foregroundStyle(isFocused ? .accent : .muted)
        Input(prompt: .verbatim(field.prompt), text: field.$text, kind: .search, role: .bar)
          .focused($isFocused)
          .onSubmit { field.isTyping = false }
          .padding(.vertical, 8)
        if !field.text.isEmpty {
          Button {
            field.text = ""
            field.isTyping = true
          } label: {
            Icon(.close, size: 13).foregroundStyle(.muted).frame(width: 44, height: 44).contentShape(.rect)
          }
          .buttonStyle(PressStyle())
          .accessibilityLabel(Text("Очистить", bundle: .module))
          .padding(.trailing, -13)
        }
      }
      .padding(.horizontal, isGlass ? 17 : 11)
      .frame(minHeight: isGlass ? 52 : 44)
      .modifier(Floating(shape: Capsule()))
      .plate(isGlass ? nil : .soft, 12, isFramed: !isGlass)
      .contentShape(.rect)
      .onTapGesture { isFocused = true }
      if isGlass {
        Button(action: close) {
          Icon(.close, size: 19).frame(width: 52, height: 52).modifier(Floating(shape: Circle(), isInteractive: true))
            .contentShape(.circle)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(Text("Закрыть поиск", bundle: .module))
      } else {
        Button(action: close) {
          Text("Отмена", bundle: .module).textRole(.bar).foregroundStyle(.accent).lineLimit(1).fixedSize()
            .frame(minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(PressStyle())
      }
    }
    .padding(.vertical, isGlass ? 2 : 0)
    .padding(.top, isGlass ? 0 : 8)
    // The bar may come before its window can take the keyboard.
    .task { isFocused = field.isTyping }
    .onChange(of: field.isTyping) { isFocused = field.isTyping }
    .onChange(of: isFocused) { if field.isTyping != isFocused { field.isTyping = isFocused } }
  }
}

extension TextRole {
  /// Text of a bar that stays on the screen.
  static let bar = TextRole(size: 17, style: .body, limit: 21)
}
