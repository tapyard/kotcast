import SwiftUI

/// How far the work on a transcript is: words, a hint, and a bar.
public struct TranscriptStatus: View {
  private let text: String
  private let share: Double?
  private let hint: LocalizedStringResource?

  /// - Parameter share: 0...1; `nil` shows no bar.
  public init(_ text: String, share: Double?, hint: LocalizedStringResource? = nil) {
    self.text = text
    self.share = share
    self.hint = hint
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Words(text).textRole(.note).monospacedDigit().foregroundStyle(.sub)
      if let share {
        ShareBar(share: share, height: 5).accessibilityHidden(true)
      }
      if let hint { Note(hint) }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.vertical, 8)
    .accessibilityElement(children: .combine)
  }
}
