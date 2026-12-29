import SwiftUI

public struct TabItem<ID: Hashable>: Identifiable {
  public var id: ID
  var title: LocalizedStringResource
  var icon: Icon.Name

  public init(_ id: ID, _ title: LocalizedStringResource, _ icon: Icon.Name) {
    self.id = id
    self.title = title
    self.icon = icon
  }
}

struct TabBar<ID: Hashable>: View {
  @Environment(\.theme) private var theme
  var tabs: [TabItem<ID>]
  var selection: ID
  var select: (ID) -> Void
  /// `nil`: no search.
  var openSearch: (() -> Void)?

  var body: some View {
    let isGlass = theme.isGlass
    HStack(spacing: 12) {
      bar
      if isGlass, let openSearch {
        let title = String(localized: ShellSearch.title)
        Button(action: openSearch) {
          Icon(.search, size: 27).frame(width: 66, height: 66).modifier(Floating(shape: Circle(), isInteractive: true))
            .contentShape(.circle)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(Text(verbatim: title))
        .largeContent(title, icon: .search)
      }
    }
  }

  private var bar: some View {
    let isGlass = theme.isGlass
    return HStack(spacing: 0) {
      ForEach(tabs) { tab in
        let isOn = tab.id == selection
        let title = String(localized: tab.title)
        tabButton(title, tab.icon, isOn: isOn) { select(tab.id) }
      }
      if !isGlass, let openSearch {
        tabButton(String(localized: ShellSearch.title), .search, isOn: false, action: openSearch)
      }
    }
    .padding(5)
    .frame(height: isGlass ? 66 : 56)
    .modifier(Floating(shape: Capsule()))
    .accessibilityElement(children: .contain)
    .accessibilityAddTraits(.isTabBar)
  }

  private func tabButton(_ title: String, _ icon: Icon.Name, isOn: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      VStack(spacing: 3) {
        Icon(icon, size: 24)
        Text(verbatim: title).textRole(.tab).lineLimit(1).fixedSize()
      }
      .foregroundStyle(isOn ? (theme.isDrawn ? .page : .accent) : .ink)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background {
        if isOn { if theme.isGlass { Capsule().fill(.wash) } else if theme.isDrawn { theme.rounded(12).fill(.accent) } }
      }
      .modifier(ChosenOutline(isOn: isOn, shape: theme.form(Capsule())))
      .contentShape(.rect)
    }
    .buttonStyle(PressStyle())
    .accessibilityAddTraits(isOn ? .isSelected : [])
    .largeContent(title, icon: icon)
  }
}

/// The episode in the player, above the tabs. The app gives it to `Shell`.
///
/// «Назад» and «вперёд», held for half a second, turn into the chapter before and the one after, name it above the bar, and go there when
/// the finger leaves.
public struct MiniPlayer: View {
  @Environment(\.theme) private var theme
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.openPlayer) private var open
  @Environment(\.skipSeconds) private var steps
  private let title: String
  private let status: String
  private let cover: CoverArt?
  private let isPlaying: Bool
  private let toggle: () -> Void
  private let back: () -> Void
  private let skip: () -> Void
  private let kind: ChapterLine.Kind
  private let previous: Step?
  private let next: Step?
  /// The name of the chapter a held button goes to.
  @State private var aimed: String?

  /// A chapter or a part that a held button goes to.
  public struct Step {
    let name: String
    let go: () -> Void

    public init(_ name: String, go: @escaping () -> Void) {
      self.name = name
      self.go = go
    }
  }

  /// - Parameters:
  ///   - status: the chapter, the time, «Ожидание сети»: one short line.
  ///   - previous: to the chapter before, or the part of a book; `nil` in the first one or without chapters, then holding does nothing more.
  ///   - next: `nil` in the last one.
  public init(
    title: String, status: String, cover: CoverArt?, isPlaying: Bool, toggle: @escaping () -> Void, back: @escaping () -> Void,
    skip: @escaping () -> Void, kind: ChapterLine.Kind = .chapters, previous: Step? = nil, next: Step? = nil
  ) {
    self.title = title
    self.status = status
    self.cover = cover
    self.isPlaying = isPlaying
    self.toggle = toggle
    self.back = back
    self.skip = skip
    self.kind = kind
    self.previous = previous
    self.next = next
  }

  public var body: some View {
    let isGlass = theme.isGlass
    let isParts = kind == .parts
    HStack(spacing: 0) {
      Button(action: open) {
        HStack(spacing: 10) {
          if !typeSize.isAccessibilitySize { Cover(cover, side: 44, corner: isGlass ? 11 : 6) }
          VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title).textRole(.miniTitle)
            Text(verbatim: status).textRole(.miniNote).monospacedDigit().foregroundStyle(.muted)
          }
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(.rect)
      }
      .buttonStyle(PressStyle())
      .accessibilityLabel(Text(verbatim: "\(title), \(status)"))
      .accessibilityHint(Text("Открыть плеер", bundle: .module))
      .largeContent(title, icon: .waves)
      .padding(.trailing, 2)
      HoldButton(
        icon: .skipBack, label: PlayerLabel.back(steps.back), action: back,
        held: previous.map {
          HoldButton.Held(
            icon: .previousChapter,
            label: isParts ? String(localized: "Предыдущая часть", bundle: .module) : String(localized: "Предыдущая глава", bundle: .module),
            name: $0.name, action: $0.go)
        }, aimed: $aimed)
      MiniButton(icon: isPlaying ? .pause : .play, size: 25, label: PlayerLabel.toggle(isPlaying), action: toggle)
      HoldButton(
        icon: .skipForward, label: PlayerLabel.forward(steps.forward), action: skip,
        held: next.map {
          HoldButton.Held(
            icon: .nextChapter,
            label: isParts ? String(localized: "Следующая часть", bundle: .module) : String(localized: "Следующая глава", bundle: .module),
            name: $0.name, action: $0.go)
        }, aimed: $aimed)
    }
    .padding(
      isGlass
        ? EdgeInsets(top: 8, leading: 11, bottom: 8, trailing: 12) : EdgeInsets(top: 7, leading: 17, bottom: 7, trailing: 17)
    )
    .frame(minHeight: 61)
    .modifier(Floating(shape: RoundedRectangle(cornerRadius: typeSize.isAccessibilitySize ? 26 : 32)))
    .overlay(alignment: .top) { AimedName(name: aimed).alignmentGuide(.top) { $0[.bottom] + 8 } }
  }
}

/// Above the mini player: where a held button goes.
private struct AimedName: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  var name: String?

  var body: some View {
    ZStack {
      if let name {
        Text(verbatim: name)
          .textRole(TextRole(size: 14, weight: .medium, style: .subheadline, tracking: -0.02))
          .lineLimit(7)
          .multilineTextAlignment(.center)
          .foregroundStyle(.page)
          .padding(.vertical, 10)
          .padding(.horizontal, 14)
          .plate(.ink, 18)
          .padding(.horizontal, 24)
          .transition(reduceMotion ? .opacity : .scale(scale: 0.9, anchor: .bottom).combined(with: .opacity))
          .accessibilityHidden(true)
      }
    }
    .animation(.easeOut(duration: 0.18), value: name)
    .allowsHitTesting(false)
  }
}

private struct MiniButton: View {
  var icon: Icon.Name
  var size: CGFloat
  var label: String
  var action: () -> Void

  var body: some View {
    Button(action: action) { Icon(icon, size: size).frame(width: 44, height: 44).contentShape(.rect) }
      .buttonStyle(PressStyle())
      .accessibilityLabel(Text(verbatim: label))
      .largeContent(label, icon: icon)
  }
}

/// A tap does `action`. Held, it turns into `held` and does that when the finger leaves it; one that slides off does nothing. Without
/// `held` it is a plain button.
private struct HoldButton: View {
  struct Held {
    var icon: Icon.Name
    var label: String
    /// Of the chapter it goes to, shown while it is held.
    var name: String
    var action: () -> Void
  }

  var icon: Icon.Name
  var label: String
  var action: () -> Void
  var held: Held?
  /// Of the mini player: the name above it.
  @Binding var aimed: String?
  @State private var isHeld = false

  var body: some View {
    Button {
      if isHeld, let held { held.action() } else { action() }
      isHeld = false
    } label: {
      Group {
        if isHeld, let held { Icon(held.icon, size: 22).transition(.scale(scale: 0.6).combined(with: .opacity)) } else { Icon(icon, size: 30) }
      }
      .frame(width: 44, height: 44)
      .contentShape(.rect)
    }
    .buttonStyle(HoldStyle(isHeld: $isHeld, canHold: held != nil))
    .sensoryFeedback(.impact(weight: .medium), trigger: isHeld) { !$0 && $1 }
    .onChange(of: isHeld) { _, isHeld in
      if isHeld { aimed = held?.name } else if aimed == held?.name { aimed = nil }
    }
    .accessibilityLabel(Text(verbatim: label))
    .accessibilityActions {
      if let held { Button(held.label, action: held.action) }
    }
    .largeContent(label, icon: icon)
  }
}

private struct HoldStyle: ButtonStyle {
  @Binding var isHeld: Bool
  var canHold: Bool

  func makeBody(configuration: Configuration) -> some View { HoldBody(configuration: configuration, isHeld: $isHeld, canHold: canHold) }
}

private struct HoldBody: View {
  private static let delay: Duration = .milliseconds(500)
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let configuration: ButtonStyleConfiguration
  @Binding var isHeld: Bool
  var canHold: Bool

  var body: some View {
    let isPressed = configuration.isPressed
    configuration.label
      .opacity(isPressed && !isHeld ? 0.62 : 1)
      .scaleEffect(reduceMotion ? 1 : isHeld ? 1.12 : isPressed ? 0.976 : 1)
      .animation(.easeOut(duration: 0.15), value: isPressed)
      .animation(reduceMotion ? nil : .spring(duration: 0.25), value: isHeld)
      .task(id: isPressed) {
        if isPressed {
          isHeld = false
          guard canHold else { return }
          try? await Task.sleep(for: Self.delay)
          if !Task.isCancelled { isHeld = true }
        } else if isHeld {
          // The action of a lifted finger has come by now; a finger that slid off brings none.
          try? await Task.sleep(for: .milliseconds(300))
          if !Task.isCancelled { isHeld = false }
        }
      }
  }
}

/// How far the buttons «назад» and «вперёд» go, in seconds. The app sets it once, beside the theme: the icons and their names follow.
public struct SkipSeconds: Equatable, Sendable {
  public var back: Int
  public var forward: Int

  public init(back: Int = 15, forward: Int = 30) {
    self.back = back
    self.forward = forward
  }
}

extension EnvironmentValues {
  @Entry public var skipSeconds = SkipSeconds()
}

enum PlayerLabel {
  static func toggle(_ isPlaying: Bool) -> String {
    isPlaying ? String(localized: "Пауза", bundle: .module) : String(localized: "Воспроизвести", bundle: .module)
  }
  // Each of the choices ends in 0 or 5: «секунд» fits all.
  static func forward(_ seconds: Int) -> String { String(localized: "Вперёд \(seconds) секунд", bundle: .module) }
  static func back(_ seconds: Int) -> String { String(localized: "Назад \(seconds) секунд", bundle: .module) }
}
