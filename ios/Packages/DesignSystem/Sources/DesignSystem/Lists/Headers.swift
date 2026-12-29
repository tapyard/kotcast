import SwiftUI

/// The top of a show page: cover, name, the subscription, a few words about it.
public struct ShowHeader: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  private let name: String
  private let about: String?
  private let cover: CoverArt?
  private let isSubscribed: Bool
  private let toggle: () -> Void

  public init(name: String, about: String?, cover: CoverArt?, isSubscribed: Bool, toggle: @escaping () -> Void) {
    self.name = name
    self.about = about
    self.cover = cover
    self.isSubscribed = isSubscribed
    self.toggle = toggle
  }

  public var body: some View {
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
    VStack(alignment: .leading, spacing: 8) {
      layout {
        Cover(cover, side: 78)
        VStack(alignment: .leading, spacing: 0) {
          Words(name).textRole(.section).accessibilityAddTraits(.isHeader)
          TextButton(
            isSubscribed
              ? LocalizedStringResource("Вы подписаны", bundle: .module)
              : LocalizedStringResource("Подписаться", bundle: .module), action: toggle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      if let about, !about.isEmpty { Note(.verbatim(about)) }
    }
  }
}

/// The podcast of an episode as a line that opens it, then the title.
public struct EpisodeHeader: View {
  private let title: String
  private let show: String
  private let cover: CoverArt?
  private let date: Date?
  private let duration: TimeInterval?
  private let openShow: () -> Void

  public init(
    title: String, show: String, cover: CoverArt?, date: Date?, duration: TimeInterval?, openShow: @escaping () -> Void
  ) {
    self.title = title
    self.show = show
    self.cover = cover
    self.date = date
    self.duration = duration
    self.openShow = openShow
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 19) {
      ShowLine(show: show, cover: cover, coverSide: 54, isWide: false, details: { EpisodeDetails(date: date, duration: duration) }, action: openShow)
      Words(title: title).textRole(.episode(title)).accessibilityAddTraits(.isHeader)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.bottom, 21)
  }
}

/// «19 декабря · 2 ч 45 мин»
public struct EpisodeDetails: View {
  var date: Date?
  var duration: TimeInterval?

  public var body: some View {
    let details = Format.joined([date.map { Format.date($0) }, duration.map(Format.duration)])
    if !details.isEmpty { Words(details).textRole(.note).foregroundStyle(.muted) }
  }
}

struct ShowLine<Details: View>: View {
  var show: String
  var cover: CoverArt?
  var coverSide: CGFloat
  /// The arrow at the far end instead of beside the name.
  var isWide: Bool
  var isTight = false
  @ViewBuilder var details: Details
  var action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 12) {
        Cover(cover, side: coverSide)
        VStack(alignment: .leading, spacing: 5) {
          Words(show).textRole(isTight ? .smallStrong : .strong).multilineTextAlignment(.leading)
          if !isTight { details }
        }
        .frame(maxWidth: isWide ? .infinity : nil, alignment: .leading)
        TextIcon(.forward, size: 16)
      }
      .frame(minHeight: 52)
      .contentShape(.rect)
    }
    .buttonStyle(PressStyle())
  }
}
