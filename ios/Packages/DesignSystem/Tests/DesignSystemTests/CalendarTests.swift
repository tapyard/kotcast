import Foundation
import Testing

@testable import DesignSystem

struct CalendarTests {
  private let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Moscow")!
    // A phone whose week begins on Sunday changes nothing.
    calendar.firstWeekday = 1
    return calendar
  }()

  private func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
    calendar.date(from: DateComponents(year: year, month: month, day: day))!
  }

  @Test func weeksBeginOnMonday() {
    // 1 December 2026 is a Tuesday, 1 November a Sunday, 1 February 2027 a Monday.
    #expect(MonthGrid(day(2026, 12, 25), calendar: calendar).weeks.map { $0.count { $0 != nil } } == [6, 7, 7, 7, 4])
    #expect(MonthGrid(day(2026, 11, 3), calendar: calendar).offset == 6)
    let february = MonthGrid(day(2027, 2, 28), calendar: calendar)
    #expect(february.weeks.count == 4)
    #expect(february.weeks[0][0] == day(2027, 2, 1))
    #expect(february.days.last == day(2027, 2, 28))
  }

  @Test func daysOfAMonthWithAChangeOfTheClock() {
    var berlin = calendar
    berlin.timeZone = TimeZone(identifier: "Europe/Berlin")!
    let march = MonthGrid(berlin.date(from: DateComponents(year: 2026, month: 3, day: 5))!, calendar: berlin)
    #expect(march.days.count == 31)
    #expect(march.days.allSatisfy { berlin.startOfDay(for: $0) == $0 })
  }

  @Test func anotherMonth() {
    let today = day(2026, 12, 25)
    func moved(_ date: Date, _ months: Int) -> Date { MonthGrid.day(date, movedBy: months, today: today, calendar: calendar) }
    #expect(moved(day(2026, 12, 25), -1) == day(2026, 11, 25))
    #expect(moved(day(2026, 10, 31), -1) == day(2026, 9, 30))
    #expect(moved(day(2026, 11, 30), 1) == today)
  }

  @Test func words() {
    let now = day(2026, 12, 25) + 3600
    #expect(Format.month(now, calendar: calendar) == "Декабрь 2026")
    #expect(Format.weekday(now, now: now, calendar: calendar) == "Сегодня, 25 декабря")
    #expect(Format.weekday(day(2026, 12, 18), now: now, calendar: calendar) == "Пятница, 18 декабря")
    #expect(Format.spokenDay(day(2026, 12, 25), now: now, calendar: calendar).hasPrefix("Сегодня, пятница, 25 декабря 2026"))
  }

  @Test func howManyCovers() {
    #expect([1, 3, 4, 11, 12].map(DayReleases.shown) == [1, 3, 2, 2, 1])
  }
}
