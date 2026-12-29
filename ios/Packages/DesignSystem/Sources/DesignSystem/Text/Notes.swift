import SwiftUI

extension LocalizedStringResource {
  /// For names and other data where a component takes a text of the interface: `Sheet(.verbatim(episode.title))`.
  public static func verbatim(_ text: String) -> LocalizedStringResource { "\(text)" }
}

/// Muted text under something: a hint, a total.
public struct Note: View {
  private let text: LocalizedStringResource
  public init(_ text: LocalizedStringResource) { self.text = text }

  public var body: some View {
    Words(text).textRole(.note).foregroundStyle(.muted).frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// The description of an episode or a show; links are pressed.
public struct Prose: View {
  private let text: AttributedString
  public init(_ text: AttributedString) { self.text = text }

  public var body: some View {
    Text(text)
      .textRole(TextRole(size: 14, style: .subheadline, tracking: -0.02, leading: 0.25))
      .foregroundStyle(.muted)
      .tint(Paint(name: .accent))
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// A short error under a field or a card.
public struct InlineError: View {
  private let text: LocalizedStringResource
  public init(_ text: LocalizedStringResource) { self.text = text }

  public var body: some View {
    Words(text).textRole(.footnote).foregroundStyle(.danger).padding(.top, 6)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}
