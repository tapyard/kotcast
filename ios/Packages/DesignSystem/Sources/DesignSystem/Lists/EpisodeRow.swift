import SwiftUI

/// What a row shows of an episode. Unknown dates and lengths are left out.
public struct EpisodeRowData: Equatable, Sendable {
  public enum Progress: Equatable, Sendable {
    /// Not begun; the length, if known.
    case fresh(TimeInterval?)
    /// Begun; what is left.
    case left(TimeInterval)
    case finished
  }

  public var title: String
  public var cover: CoverArt?
  public var date: Date?
  /// «Часть 5»: stands where an episode has its date, also in the small rows.
  public var label: String?
  public var progress: Progress
  public var download: DownloadState
  /// «Сохранить»: a small bookmark beside the mark of the download.
  public var isSaved: Bool
  /// The whole text is there, also without the audio.
  public var hasTranscript: Bool
  public var isQueued: Bool
  /// «Расшифровка · 42%»: what is being done with it now. Under the title.
  public var work: String?

  public init(
    title: String, cover: CoverArt?, date: Date?, label: String? = nil, progress: Progress, download: DownloadState, isSaved: Bool = false,
    hasTranscript: Bool = false, isQueued: Bool = false, work: String? = nil
  ) {
    self.title = title
    self.cover = cover
    self.date = date
    self.label = label
    self.progress = progress
    self.download = download
    self.isSaved = isSaved
    self.hasTranscript = hasTranscript
    self.isQueued = isQueued
    self.work = work
  }

  /// The words after the marks. `saysWaiting`: «Ожидание сети» takes their place.
  func details(withDate: Bool, saysWaiting: Bool = false, now: Date = .now, calendar: Calendar = .current) -> String {
    if saysWaiting, let waiting = download.waiting { return waiting }
    let length: String? =
      switch progress {
      case .fresh(let seconds): seconds.map(Format.duration)
      case .left(let seconds): Format.left(seconds)
      case .finished: String(localized: "прослушано", bundle: .module)
      }
    let day = label ?? (withDate ? date.map { Format.shortDate($0, now: now, calendar: calendar) } : nil)
    return Format.joined([day, length])
  }

  func accessibilityLabel(withDate: Bool, withTitle: Bool = true) -> String {
    let mark = download.waiting == nil ? download.label : nil
    let text = hasTranscript ? String(localized: "Есть расшифровка", bundle: .module) : nil
    let queued = isQueued ? String(localized: "В очереди", bundle: .module) : nil
    let saved = isSaved ? String(localized: "Сохранено", bundle: .module) : nil
    return [withTitle ? title : nil, mark, text, queued, saved, details(withDate: withDate), download.waiting, work]
      .compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ", ")
  }
}

/// An episode in a list.
public struct EpisodeRow: View {
  /// The button at the end of the row and the size of the row.
  public enum Variant: Equatable, Sendable {
    /// Play or pause. `isPlaying`: this very episode sounds now.
    case list(isPlaying: Bool)
    /// «Дальше» and «Сейчас»: smaller, without a date.
    case next(isPlaying: Bool)
    /// Remove, and the grip when the row stands in `ReorderableRows`.
    case queue
    /// Add to the queue; again takes it away.
    case pick(isChosen: Bool)
    /// «Хранилище»: what it takes on the phone, and «Управление выпуском».
    case storage(size: String)
  }

  @Environment(\.theme) private var theme
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.rowGrip) private var grip
  @Environment(\.isInPlayer) private var isInPlayer
  private let episode: EpisodeRowData
  private let variant: Variant
  private let open: () -> Void
  private let action: () -> Void

  /// - Parameters:
  ///   - open: a press on the row.
  ///   - action: a press on the button of the variant.
  public init(_ episode: EpisodeRowData, variant: Variant, open: @escaping () -> Void, action: @escaping () -> Void) {
    self.episode = episode
    self.variant = variant
    self.open = open
    self.action = action
  }

  public var body: some View {
    Group {
      if typeSize.isAccessibilitySize {
        ZStack(alignment: .topTrailing) {
          main {
            VStack(alignment: .leading, spacing: 12) {
              Cover(episode.cover, side: side).frame(minHeight: target)
              info
            }
          }
          HStack(spacing: 4) { buttons }.padding(.top, padding)
        }
      } else {
        // The two targets of the queue need the room more than the gap before them.
        HStack(spacing: variant == .queue ? 0 : 7) {
          main {
            HStack(spacing: 13) {
              Cover(episode.cover, side: side)
              info
            }
          }
          HStack(spacing: 0) { buttons }
        }
      }
    }
  }

  private var target: CGFloat { isInPlayer ? 52 : typeSize.isAccessibilitySize ? 50 : 44 }
  private var isSmall: Bool { if case .next = variant { true } else { false } }
  private var side: CGFloat { isSmall ? 48 : 57 }
  private var padding: CGFloat { isSmall ? 10 : theme.isGlass ? 15 : 12 }

  private func main(@ViewBuilder label: () -> some View) -> some View {
    Button(action: open) {
      label()
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, padding)
        .contentShape(.rect)
    }
    .buttonStyle(PressStyle())
    .accessibilityLabel(Text(verbatim: spoken))
    .modifier(MoveActions(grip: grip))
  }

  private var spoken: String {
    guard case .storage = variant else {
      var episode = shown
      if case .list(true) = variant { episode.title += ", " + String(localized: "сейчас играет", bundle: .module) }
      return episode.accessibilityLabel(withDate: !isSmall)
    }
    return Format.joined([episode.title, details])
  }

  /// Without what the list says by itself: everything in the queue is in the queue.
  private var shown: EpisodeRowData {
    var shown = episode
    switch variant {
    case .list: break
    case .next, .queue, .pick: shown.isQueued = false
    case .storage: (shown.isQueued, shown.hasTranscript, shown.work) = (false, false, nil)
    }
    return shown
  }

  private var details: String {
    guard case .storage(let size) = variant else { return episode.details(withDate: !isSmall) }
    return Format.joined([episode.label ?? episode.date.map { Format.shortDate($0) }, size])
  }

  private var info: some View {
    VStack(alignment: .leading, spacing: 5) {
      if !details.isEmpty { Text(verbatim: details).textRole(.note).foregroundStyle(.muted) }
      Words(title: episode.title).textRole(isInPlayer ? .strong : .title).multilineTextAlignment(.leading)
        .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
      // On a line of its own: beside the date there is room for two.
      EpisodeFacts(episode: shown, words: Format.joined([shown.work, episode.download.waiting]), style: .accent)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder private var buttons: some View {
    switch variant {
    case .storage: RoundButton(.more, LocalizedStringResource("Управление выпуском", bundle: .module), action: action)
    case .list(let isPlaying), .next(let isPlaying):
      RoundButton(
        isPlaying ? .pause : .play,
        label: isPlaying
          ? LocalizedStringResource("Пауза", bundle: .module)
          : LocalizedStringResource("Слушать \(episode.title)", bundle: .module),
        isOn: isPlaying, isQuiet: true, side: target, action: action)
    case .queue:
      RoundButton(
        .close, label: LocalizedStringResource("Убрать из очереди: \(episode.title)", bundle: .module), isOn: false,
        isQuiet: true, side: target, action: action)
      // Its glyph stands at the margin of the page.
      if let grip { GripHandle(grip: grip, title: episode.title).padding(.trailing, -12) }
    case .pick(let isChosen):
      RoundButton(
        isChosen ? .check : .plus,
        label: isChosen
          ? LocalizedStringResource("Убрать из очереди: \(episode.title)", bundle: .module)
          : LocalizedStringResource("Добавить в очередь: \(episode.title)", bundle: .module),
        isOn: isChosen, isQuiet: true, side: target, action: action)
    }
  }
}

/// What is true of an episode, in small pictures of a fixed order, then the words. When both do not fit in one line, the words go below.
struct EpisodeFacts: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  var episode: EpisodeRowData
  var words: String
  var style = Paint.muted

  var body: some View {
    let hasMarks = episode.download.mark != .none || episode.isSaved || episode.hasTranscript || episode.isQueued
    if hasMarks, !words.isEmpty {
      if typeSize.isAccessibilitySize {
        below
      } else {
        ViewThatFits(in: .horizontal) {
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            marks
            text.lineLimit(1)
          }
          below
        }
      }
    } else if hasMarks {
      marks
    } else if !words.isEmpty {
      text
    }
  }

  private var below: some View {
    VStack(alignment: .leading, spacing: 4) {
      marks
      text
    }
  }

  private var text: some View { Text(verbatim: words).textRole(.note).monospacedDigit().foregroundStyle(style) }

  private var marks: some View {
    HStack(alignment: .firstTextBaseline, spacing: 5) {
      DownloadMark(state: episode.download, size: 15)
      if episode.hasTranscript { FactMark(name: .transcript, size: 17) }
      if episode.isQueued { FactMark(name: .queue, size: 17) }
      if episode.isSaved { SavedMark() }
    }
  }
}

private struct FactMark: View {
  @ScaledMetric private var side: CGFloat
  private let name: Icon.Name

  init(name: Icon.Name, size: CGFloat) {
    self.name = name
    _side = ScaledMetric(wrappedValue: size, relativeTo: .subheadline)
  }

  var body: some View { Icon(name, size: side).foregroundStyle(.accent).modifier(OnFirstLine()) }
}

/// The mark of the table in section 9: on the phone, partly, being loaded. Grows with the text beside it.
struct DownloadMark: View {
  @ScaledMetric private var side: CGFloat
  private let state: DownloadState
  private let loaded: Paint

  init(state: DownloadState, size: CGFloat, loaded: Paint = .accent) {
    self.state = state
    self.loaded = loaded
    _side = ScaledMetric(wrappedValue: size, relativeTo: .subheadline)
  }

  var body: some View { mark.modifier(OnFirstLine()) }

  @ViewBuilder private var mark: some View {
    switch state.mark {
    case .none: EmptyView()
    case .loaded: Icon(.loaded, size: side).foregroundStyle(loaded)
    case .ring(let share): ProgressRing(share: share, size: side)
    }
  }
}

struct SavedMark: View {
  @ScaledMetric(relativeTo: .subheadline) private var side: CGFloat = 14

  var body: some View { Icon(.marked, size: side).foregroundStyle(.accent).modifier(OnFirstLine()) }
}

/// Puts the middle of a mark at the middle of the first line of the note beside it.
private struct OnFirstLine: ViewModifier {
  /// From the baseline to the middle of a capital letter.
  @ScaledMetric(relativeTo: .subheadline) private var rise: CGFloat = 5

  func body(content: Content) -> some View {
    content.alignmentGuide(.firstTextBaseline) { [rise] in $0[VerticalAlignment.center] + rise }
  }
}

/// The state of the download in words: in the player and on the page of an episode. Nothing when there is nothing to say.
public struct DownloadStatus: View {
  @ScaledMetric(relativeTo: .subheadline) private var catWidth: CGFloat = 23
  private let state: DownloadState
  private let size: String?
  private let whole: LocalizedStringResource?

  /// - Parameters:
  ///   - size: `Format.size(bytes:)`, shown after the state.
  ///   - whole: instead of «Загружено» when all is there: «Часть загружена».
  public init(_ state: DownloadState, size: String? = nil, whole: LocalizedStringResource? = nil) {
    self.state = state
    self.size = size
    self.whole = whole
  }

  public var body: some View {
    if let text = state == .downloaded ? whole.map({ String(localized: $0) }) ?? state.text : state.text {
      HStack(alignment: .firstTextBaseline, spacing: 5) {
        if state.waiting != nil {
          CatView(.waiting, width: min(catWidth, 31)).modifier(OnFirstLine())
        } else {
          DownloadMark(state: state, size: 16, loaded: .sub)
        }
        Words(Format.joined([text, size])).textRole(.note).monospacedDigit()
      }
      .foregroundStyle(state == .downloaded ? .sub : .accent)
      .accessibilityElement(children: .combine)
    }
  }
}
