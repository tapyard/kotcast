import SwiftUI

/// What the button of the transcript shows.
public struct TranscriptTool {
  public enum State: Equatable, Sendable {
    /// «Расшифровать»
    case none
    /// «Расшифровка 40%», «Модель · 61%», «Ждёт очереди»; a press stops it.
    case running(share: Double, text: String)
    /// A press goes on.
    case paused(share: Double)
    case failed
    /// The text is there.
    case ready
  }

  var state: State
  var action: () -> Void

  public init(_ state: State, action: @escaping () -> Void) {
    self.state = state
    self.action = action
  }
}

/// The transcript, the sleep timer and the chapters below the transport.
public struct ToolsRow: View {
  @Environment(\.theme) private var theme
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.isTight) private var isTight
  private let transcript: TranscriptTool?
  private let timeLeft: TimeInterval?
  private let openTimer: () -> Void
  private let openChapters: (() -> Void)?

  /// - Parameters:
  ///   - timeLeft: of the running sleep timer, `nil` without one.
  ///   - openChapters: `nil` when the episode has no chapters; the timer takes the whole width then.
  public init(
    transcript: TranscriptTool? = nil, timeLeft: TimeInterval?, openTimer: @escaping () -> Void, openChapters: (() -> Void)?
  ) {
    self.transcript = transcript
    self.timeLeft = timeLeft
    self.openTimer = openTimer
    self.openChapters = openChapters
  }

  public var body: some View {
    let isGlass = theme.isGlass
    Group {
      if typeSize.isAccessibilitySize {
        column
      } else {
        ViewThatFits(in: .horizontal) {
          if let transcript {
            HStack(spacing: isGlass ? 8 : 0) {
              TranscriptToolButton(tool: transcript, isNarrow: true)
              if !isGlass { Hairline(axis: .vertical) }
              timer(isStacked: true).environment(\.isToolNarrow, true).fixedSize(horizontal: true, vertical: false)
              if let openChapters {
                if !isGlass { Hairline(axis: .vertical) }
                chapters(openChapters).environment(\.isToolNarrow, true).fixedSize(horizontal: true, vertical: false)
              }
            }
            .fixedSize(horizontal: false, vertical: true)
          }
          VStack(spacing: isGlass ? 8 : 0) {
            transcriptLine
            HStack(spacing: isGlass ? 8 : 0) {
              timer(isStacked: false)
              if let openChapters {
                if !isGlass { Hairline(axis: .vertical) }
                chapters(openChapters)
              }
            }
            .fixedSize(horizontal: false, vertical: true)
          }
          column
        }
      }
    }
    .overlay(alignment: .top) { if !isGlass { Hairline() } }
    .overlay(alignment: .bottom) { if !isGlass { Hairline() } }
    // The rest of the gap is that of the transport row.
    .padding(.top, isTight ? 0 : 1)
    .padding(.bottom, 8)
  }

  @ViewBuilder private var transcriptLine: some View {
    if let transcript {
      TranscriptToolButton(tool: transcript, isNarrow: false)
      if !theme.isGlass { Hairline() }
    }
  }

  private var column: some View {
    VStack(spacing: theme.isGlass ? 8 : 0) {
      transcriptLine
      ViewThatFits(in: .horizontal) {
        timer(isStacked: false)
        timer(isStacked: true)
      }
      if let openChapters {
        if !theme.isGlass { Hairline() }
        chapters(openChapters)
      }
    }
  }

  private func timer(isStacked: Bool) -> some View {
    let layout = isStacked ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 6))
    let isOn = timeLeft != nil
    return Button(action: openTimer) {
      layout {
        TextIcon(.moon, size: 22)
        if let timeLeft {
          Text(verbatim: Format.clock(timeLeft)).textRole(.strong).monospacedDigit().lineLimit(1).fixedSize()
        }
      }
      .modifier(ToolSurface(isOn: isOn))
    }
    .buttonStyle(PressStyle())
    .accessibilityLabel(Text("Таймер сна", bundle: .module))
    .accessibilityValue(Text(verbatim: timeLeft.map(Format.spoken) ?? ""))
  }

  private func chapters(_ action: @escaping () -> Void) -> some View {
    Button(action: action) { TextIcon(.list, size: 23).modifier(ToolSurface(isOn: false)) }
      .buttonStyle(PressStyle())
      .accessibilityLabel(Text("Главы", bundle: .module))
  }
}

private struct TranscriptToolButton: View {
  @Environment(\.theme) private var theme
  @Environment(\.dynamicTypeSize) private var typeSize
  var tool: TranscriptTool
  /// Beside the other tools: the words must stand on one line, or the row takes its other form.
  var isNarrow: Bool

  var body: some View {
    Button(action: tool.action) {
      HStack(spacing: 7) {
        switch tool.state {
        case .none, .ready: TextIcon(.transcript, size: 23)
        case .failed: TextIcon(.restore, size: 21)
        case .running(let share, _):
          // The pause inside the ring: beside it the words would need a second line. Four blocks have no inside.
          if theme.isDrawn || typeSize.isAccessibilitySize {
            TextIcon(.pause, size: 16)
          } else {
            ProgressRing(share: share, size: 26).overlay { Icon(.pause, size: 10) }
          }
        case .paused: TextIcon(.play, size: 19)
        }
        words(title).textRole(.strong).monospacedDigit()
      }
      .modifier(ToolSurface(isOn: false))
    }
    .buttonStyle(PressStyle())
    .accessibilityElement(children: .ignore)
    .accessibilityAddTraits(.isButton)
    .accessibilityLabel(Text(verbatim: tool.state == .failed ? String(localized: "Не удалось расшифровать, повторить", bundle: .module) : title))
    .accessibilityHint(hint)
  }

  @ViewBuilder private func words(_ text: String) -> some View {
    if isNarrow { Text(verbatim: text).lineLimit(1).fixedSize() } else { Words(text) }
  }

  private var title: String {
    switch tool.state {
    case .none: String(localized: "Расшифровать", bundle: .module)
    case .ready: String(localized: "Расшифровка", bundle: .module)
    case .running(_, let text): text
    case .paused(let share): String(localized: "На паузе · \(Format.percent(share))", bundle: .module)
    case .failed: String(localized: "Повторить", bundle: .module)
    }
  }

  private var hint: Text {
    switch tool.state {
    case .running: Text("Приостановить", bundle: .module)
    case .paused: Text("Продолжить", bundle: .module)
    default: Text(verbatim: "")
    }
  }
}

extension EnvironmentValues {
  /// As narrow as its icon.
  @Entry fileprivate var isToolNarrow = false
}

private struct ToolSurface: ViewModifier {
  @Environment(\.theme) private var theme
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.isToolNarrow) private var isNarrow
  var isOn: Bool

  func body(content: Content) -> some View {
    let isGlass = theme.isGlass
    content
      .foregroundStyle(isOn || !isGlass ? .accent : .ink)
      .padding(.vertical, typeSize.isAccessibilitySize ? 12 : 8)
      .padding(.horizontal, 12)
      .frame(minWidth: isNarrow ? 56 : nil, maxWidth: isNarrow ? nil : .infinity, minHeight: minHeight, maxHeight: .infinity)
      .plate(isGlass ? isOn ? .wash : .soft : nil, in: Capsule(), isFramed: false)
      .modifier(ChosenOutline(isOn: isOn && isGlass, shape: Capsule()))
      .contentShape(.rect)
  }

  private var minHeight: CGFloat { typeSize.isAccessibilitySize ? 64 : typeSize > .large ? 60 : 52 }
}

/// Under the tools while the sleep timer runs: what is left and «+15 минут».
public struct SleepTimerLine: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  private let timeLeft: TimeInterval
  private let extend: () -> Void

  public init(timeLeft: TimeInterval, extend: @escaping () -> Void) {
    self.timeLeft = timeLeft
    self.extend = extend
  }

  public var body: some View {
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 12))
    layout {
      Note(
        timeLeft < 16
          ? LocalizedStringResource("Звук затихает", bundle: .module)
          : LocalizedStringResource("До остановки \(Format.clock(timeLeft))", bundle: .module)
      )
      .monospacedDigit()
      TextButton(LocalizedStringResource("+15 минут", bundle: .module), action: extend).frame(minHeight: 52)
    }
  }
}
