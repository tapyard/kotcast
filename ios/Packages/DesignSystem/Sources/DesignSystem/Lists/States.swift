import SwiftUI

/// Nothing to show yet, and what to do about it.
public struct EmptyState<Actions: View>: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  private let title: LocalizedStringResource
  private let text: LocalizedStringResource?
  private let mood: CatView.Mood
  private let actions: Actions

  /// - Parameter actions: an `ActionButton`, a `TextButton` below it, or nothing.
  public init(
    _ title: LocalizedStringResource, text: LocalizedStringResource? = nil, mood: CatView.Mood = .idle,
    @ViewBuilder actions: () -> Actions = { EmptyView() }
  ) {
    self.title = title
    self.text = text
    self.mood = mood
    self.actions = actions()
  }

  public var body: some View {
    VStack(spacing: 14) {
      CatView(mood)
      Words(title).textRole(.empty).accessibilityAddTraits(.isHeader)
      if let text { Words(text).textRole(.prose).foregroundStyle(.muted) }
      actions.environment(\.isAloneOnPage, true)
    }
    .multilineTextAlignment(.center)
    .padding(.top, 56)
    .padding(.horizontal, typeSize.isAccessibilitySize ? 0 : 10)
    .padding(.bottom, 24)
    .frame(maxWidth: .infinity)
  }
}

/// The first load of a list. Quick answers show no spinner at all.
public struct LoadingState: View {
  @State private var isShown = false
  private let height: CGFloat

  /// - Parameter height: less than that of a page where something else stands below.
  public init(height: CGFloat = 320) { self.height = height }

  public var body: some View {
    ProgressView()
      .opacity(isShown ? 1 : 0)
      .frame(maxWidth: .infinity, minHeight: height)
      .accessibilityLabel(Text("Загрузка", bundle: .module))
      .task {
        try? await Task.sleep(for: .milliseconds(300))
        isShown = !Task.isCancelled
      }
  }
}

/// A feed or a search that did not come. In an empty list, or above the episodes that are already there.
public struct FailureState: View {
  private let title: LocalizedStringResource
  private let retry: () -> Void

  public init(_ title: LocalizedStringResource, retry: @escaping () -> Void) {
    self.title = title
    self.retry = retry
  }

  public var body: some View {
    VStack(spacing: 12) {
      Words(title).textRole(.strong).multilineTextAlignment(.center)
      TextButton(LocalizedStringResource("Повторить", bundle: .module), action: retry)
    }
    .padding(.vertical, 24)
    .frame(maxWidth: .infinity)
  }
}
