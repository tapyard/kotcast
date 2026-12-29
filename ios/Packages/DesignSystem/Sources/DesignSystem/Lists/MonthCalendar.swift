import SwiftUI

/// The days of one month in weeks from Monday.
public struct MonthGrid: Equatable, Sendable {
  /// The start of every day.
  public let days: [Date]
  /// Empty places before the first day.
  let offset: Int

  public init(_ date: Date, calendar: Calendar) {
    let start = calendar.dateInterval(of: .month, for: date)?.start ?? calendar.startOfDay(for: date)
    let count = calendar.range(of: .day, in: .month, for: date)?.count ?? 0
    days = (0..<count).compactMap { calendar.date(byAdding: .day, value: $0, to: start).map(calendar.startOfDay) }
    offset = (calendar.component(.weekday, from: start) + 5) % 7
  }

  /// Seven places each, `nil` where another month stands.
  var weeks: [[Date?]] {
    let places = [Date?](repeating: nil, count: offset) + days
    return stride(from: 0, to: places.count, by: 7).map { start in (start..<start + 7).map { $0 < places.count ? places[$0] : nil } }
  }

  /// The same day so many months away, or the last one there is; never after `today`.
  public static func day(_ day: Date, movedBy months: Int, today: Date, calendar: Calendar) -> Date {
    let moved = calendar.date(byAdding: .month, value: months, to: day) ?? day
    return min(calendar.startOfDay(for: moved), calendar.startOfDay(for: today))
  }
}

/// What came out on a day.
public struct DayReleases {
  var covers: [CoverArt?]
  var count: Int

  /// - Parameter covers: of the first episodes, three are enough.
  public init(covers: [CoverArt?], count: Int) {
    self.covers = covers
    self.count = count
  }

  /// So many covers have room beside the number of the others.
  public static func shown(of count: Int) -> Int { count > 11 ? 1 : count > 3 ? 2 : count }
}

/// A month with the covers of what came out under its days. The days to come cannot be chosen.
public struct MonthCalendar: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  private let selected: Date
  private let today: Date
  private let releases: [Date: DayReleases]
  private let calendar: Calendar
  private let select: (Date) -> Void
  private let move: (Int) -> Void

  /// - Parameters:
  ///   - selected: the start of the chosen day; its month is shown.
  ///   - releases: by the start of the day.
  ///   - move: to another month, by -1 or 1.
  public init(
    selected: Date, today: Date, releases: [Date: DayReleases], calendar: Calendar, select: @escaping (Date) -> Void,
    move: @escaping (Int) -> Void
  ) {
    self.selected = selected
    self.today = today
    self.releases = releases
    self.calendar = calendar
    self.select = select
    self.move = move
  }

  public var body: some View {
    let grid = MonthGrid(selected, calendar: calendar)
    VStack(spacing: 4) {
      header(hasNext: (grid.days.last ?? today) < today)
      VStack(spacing: 0) {
        HStack(spacing: 0) {
          ForEach(Self.weekdays, id: \.self) {
            Text(verbatim: $0).textRole(Self.weekdayRole).foregroundStyle(.muted).lineLimit(1).frame(maxWidth: .infinity)
          }
        }
        .padding(.bottom, 7)
        .accessibilityHidden(true)
        ForEach(grid.weeks, id: \.self) { week in
          HStack(spacing: 0) {
            ForEach(week.indices, id: \.self) { index in
              if let day = week[index] { cell(day) } else { Color.clear.frame(maxWidth: .infinity).frame(height: 1) }
            }
          }
        }
      }
      .padding(.horizontal, -6)
    }
    .padding(.top, 6)
  }

  private static let weekdays =
    Format.isEnglish ? ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"] : ["Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Вс"]
  private static let weekdayRole = TextRole(size: 14, weight: .medium, style: .subheadline, tracking: -0.02, limit: 20)
  private static let dayRole = TextRole(size: 18, style: .body, tracking: -0.025, limit: 26)

  private func header(hasNext: Bool) -> some View {
    let title = Words(Format.month(selected, calendar: calendar)).textRole(.section).accessibilityAddTraits(.isHeader)
    return Group {
      if typeSize > .xxLarge {
        VStack(spacing: 4) {
          title.multilineTextAlignment(.center).frame(maxWidth: .infinity)
          HStack(spacing: 0) {
            arrow(.back, LocalizedStringResource("Предыдущий месяц", bundle: .module), -1)
            Spacer(minLength: 0)
            todayButton
            Spacer(minLength: 0)
            arrow(.forward, LocalizedStringResource("Следующий месяц", bundle: .module), 1, isEnabled: hasNext)
          }
        }
      } else {
        HStack(spacing: 0) {
          title.lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity, alignment: .leading)
          arrow(.back, LocalizedStringResource("Предыдущий месяц", bundle: .module), -1)
          todayButton
          arrow(.forward, LocalizedStringResource("Следующий месяц", bundle: .module), 1, isEnabled: hasNext)
        }
        .padding(.trailing, -10)
      }
    }
  }

  private var todayButton: some View {
    TextButton(LocalizedStringResource("Сегодня", bundle: .module)) { select(today) }
  }

  private func arrow(
    _ icon: Icon.Name, _ label: LocalizedStringResource, _ months: Int, isEnabled: Bool = true
  ) -> some View {
    Button {
      move(months)
    } label: {
      Icon(icon, size: 20).foregroundStyle(isEnabled ? .accent : .muted).frame(width: 44, height: 48).contentShape(.rect)
    }
    .buttonStyle(PressStyle(isDimmed: false))
    .disabled(!isEnabled)
    .accessibilityLabel(Text(label))
  }

  private func cell(_ day: Date) -> some View {
    let releases = releases[day]
    let isSelected = day == selected
    return Button {
      select(day)
    } label: {
      DayCell(
        number: calendar.component(.day, from: day), role: Self.dayRole, isToday: day == today, isSelected: isSelected,
        isPast: day <= today, releases: releases)
    }
    .buttonStyle(PressStyle(isDimmed: false))
    .disabled(day > today)
    .accessibilityLabel(Text(verbatim: label(day, releases?.count ?? 0)))
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }

  private func label(_ day: Date, _ count: Int) -> String {
    let name = Format.spokenDay(day, now: today, calendar: calendar)
    return day > today ? name : name + ", " + Format.plural(count, "выпуск", "выпуска", "выпусков", english: "episode")
  }
}

private struct DayCell: View {
  @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
  @Environment(\.theme) private var theme
  var number: Int
  var role: TextRole
  var isToday: Bool
  var isSelected: Bool
  var isPast: Bool
  var releases: DayReleases?

  var body: some View {
    let scale = min(max(scale, 1), 1.4)
    VStack(spacing: 2) {
      Text(verbatim: String(number))
        .textRole(TextRole(size: role.size, weight: weight, style: role.style, tracking: role.tracking, limit: role.limit))
        .monospacedDigit()
        .foregroundStyle(isSelected ? .page : isToday ? .accent : isPast ? .ink : .muted)
        .lineLimit(1).fixedSize()
        .frame(width: 30 * scale, height: 30 * scale)
        .background { if isSelected { theme.form(Circle(), radius: 12).fill(.accent) } }
        .overlay { if isToday, !isSelected { theme.form(Circle(), radius: 12).strokeBorder(.accent, lineWidth: theme == .pixel ? 2 : 1.5) } }
      marks.frame(height: 18)
    }
    .frame(maxWidth: .infinity)
    .frame(height: 26 + 30 * scale)
    .contentShape(.rect)
  }

  private var weight: Font.Weight { isSelected || isToday || releases != nil ? .semibold : .regular }

  @ViewBuilder private var marks: some View {
    if let releases, releases.count > 0 {
      let shown = min(DayReleases.shown(of: releases.count), releases.covers.count)
      HStack(spacing: 1) {
        ForEach(0..<shown, id: \.self) {
          Cover(releases.covers[$0], side: releases.count == 1 ? 18 : releases.count == 2 ? 17 : 14, corner: 4)
        }
        if releases.count > shown {
          Text(verbatim: "+\(releases.count - shown)").font(theme.font(theme == .terminal ? 10 : theme == .pixel ? 13 : 11, .bold)).foregroundStyle(.accent).fixedSize()
            .padding(.leading, 1)
        }
      }
    }
  }
}
