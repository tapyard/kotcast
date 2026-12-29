import DesignSystem
import Library
import SwiftUI

/// «Календарь»: a month of what the podcasts have brought out, and the episodes of the chosen day under it.
struct ReleaseCalendar: View {
  @Environment(AppModel.self) private var app
  @Environment(\.showOnPage) private var showOnPage
  /// `nil`: today, also after midnight.
  @State private var chosen: Date?
  @State private var today = Calendar.releases.startOfDay(for: .now)
  /// Of the month `loaded`.
  @State private var releases: [Date: [EpisodeItem]] = [:]
  @State private var loaded: DateInterval?
  /// The title of the day and its first episode.
  @ScaledMetric private var top: CGFloat = 160

  var body: some View {
    let calendar = Calendar.releases
    let day = min(chosen ?? today, today)
    let month = calendar.dateInterval(of: .month, for: day) ?? DateInterval(start: day, duration: 86400)
    let items = releases[day] ?? []
    MonthCalendar(
      selected: day, today: today, releases: releases.mapValues(summary), calendar: calendar,
      select: {
        chosen = $0 == today ? nil : $0
        reveal()
      },
      move: { chosen = MonthGrid.day(day, movedBy: $0, today: today, calendar: calendar) })
    VStack(alignment: .leading, spacing: 0) {
      PageSection(.verbatim(Format.weekday(day, now: today, calendar: calendar))) {
        if !items.isEmpty {
          EpisodeRows(items) { EpisodeCell($0) }
        } else if loaded == month {
          Note("Нет выпусков")
        }
      }
    }
    .overlay(alignment: .top) { Color.clear.frame(height: top).allowsHitTesting(false).id(Self.first) }
    .task(id: month) {
      for await new in app.library.releases(in: month) {
        let now = Date.now
        releases = Dictionary(grouping: new.filter { ($0.publishedAt ?? .distantFuture) <= now }) {
          calendar.startOfDay(for: $0.publishedAt ?? now)
        }
        loaded = month
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
      today = calendar.startOfDay(for: .now)
    }
    .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
      today = calendar.startOfDay(for: .now)
    }
  }

  private static let first = "first release of the day"

  private func summary(_ items: [EpisodeItem]) -> DayReleases {
    DayReleases(
      covers: items.prefix(DayReleases.shown(of: items.count)).map { app.covers.image($0.artworkURL) }, count: items.count)
  }

  /// On a small phone the first episode of the day lies under the dock.
  private func reveal() {
    Task { showOnPage(AnyHashable(Self.first), nil) }
  }
}

extension Calendar {
  /// Months and weeks as people here know them, whatever the phone is set to; the days are those of the phone.
  static var releases: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    calendar.locale = Format.locale
    return calendar
  }
}
