import Foundation
import Testing

@testable import DesignSystem

struct FormatTests {
  private let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
  }()

  /// The space before "г." is another one in every version of the system.
  private func plain(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

  private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
    utc.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
  }

  @Test(
    arguments: [
      (0, "00:00"), (59.9, "00:59"), (1998, "33:18"), (3600, "1:00:00"), (7929, "2:12:09"), (-65, "01:05"),
      (.nan, "00:00"), (.infinity, "00:00"),
    ] as [(Double, String)])
  func clock(seconds: Double, text: String) {
    #expect(Format.clock(seconds) == text)
  }

  @Test func timeLeftHasAMinusAndNeverGoesBelowZero() {
    #expect(Format.clockLeft(7929) == "−2:12:09")
    #expect(Format.clockLeft(-3) == "−00:00")
  }

  @Test(
    arguments: [
      (9927, "2 ч 45 мин"), (3600, "1 ч"), (358, "5 мин"), (30, "меньше минуты"),
    ] as [(Double, String)])
  func duration(seconds: Double, text: String) {
    #expect(plain(Format.duration(seconds)) == text)
  }

  @Test(
    arguments: [
      (913, "15 мин"), (20, "меньше минуты"), (31, "1 мин"), (3590, "1 ч"), (7929, "2 ч 12 мин"),
    ] as [(Double, String)])
  func spent(seconds: Double, text: String) {
    #expect(plain(Format.spent(seconds)) == text)
  }

  @Test func theSound() {
    #expect([3, 0, -4.5, 12, -12].map { Format.gain($0) } == ["+3", "0", "−4,5", "+12", "−12"])
    #expect(Format.decibels(-3) == "−3\u{A0}дБ")
    #expect([60, 400, 1000, 2500, 8000].map { plain(Format.frequency($0)) } == ["60 Гц", "400 Гц", "1 кГц", "2,5 кГц", "8 кГц"])
  }

  @Test func aNumberStaysWithItsUnit() {
    #expect(Format.duration(9927) == "2\u{A0}ч\u{A0}45\u{A0}мин")
    #expect(Format.joined(["19 дек.", nil, "", "5 мин"]) == "19 дек.\u{A0}· 5 мин")
  }

  @Test func left() {
    #expect(plain(Format.left(7929)) == "осталось 2 ч 12 мин")
    #expect(plain(Format.left(10)) == "осталось меньше минуты")
  }

  @Test(
    arguments: [
      (0, "0 секунд"), (1, "1 секунда"), (1998, "33 минуты 18 секунд"), (3661, "1 час 1 минута 1 секунда"),
      (11 * 3600 + 12 * 60, "11 часов 12 минут"), (22 * 3600, "22 часа"),
    ] as [(Double, String)])
  func spoken(seconds: Double, text: String) {
    #expect(Format.spoken(seconds) == text)
  }

  @Test(arguments: [
    (0, "0 выпусков"), (1, "1 выпуск"), (4, "4 выпуска"), (5, "5 выпусков"), (11, "11 выпусков"), (14, "14 выпусков"),
    (21, "21 выпуск"), (112, "112 выпусков"), (122, "122 выпуска"),
  ])
  func plural(count: Int, text: String) {
    #expect(Format.plural(count, "выпуск", "выпуска", "выпусков", english: "episode") == text)
  }

  @Test(
    arguments: [
      (0, "0 МБ"), (158_875_971, "159 МБ"), (161_200_000, "162 МБ"), (999_000_001, "1 ГБ"), (2_094_000_000, "2,09 ГБ"),
      (5_000_000_000, "5 ГБ"), (-4, "0 МБ"),
    ] as [(Int64, String)])
  func size(bytes: Int64, text: String) {
    #expect(plain(Format.size(bytes: bytes)) == text)
  }

  @Test(arguments: [(0, "0%"), (0.0001, "1%"), (0.619, "61%"), (0.9999, "99%"), (1, "100%")] as [(Double, String)])
  func percent(share: Double, text: String) {
    #expect(Format.percent(share) == text)
  }

  @Test(arguments: [(1, "1×"), (1.5, "1,5×"), (0.5, "0,5×"), (2.9999999, "3×")] as [(Double, String)])
  func rate(rate: Double, text: String) {
    #expect(Format.rate(rate) == text)
  }

  @Test func whenNamesTodayAndYesterday() {
    let now = date(2026, 12, 22, 9, 41)
    func when(_ date: Date) -> String { plain(Format.when(date, now: now, calendar: utc)) }
    #expect(when(date(2026, 12, 22, 9, 26)) == "Сегодня, 9:26")
    #expect(when(date(2026, 12, 21, 22, 47)) == "Вчера, 22:47")
    #expect(when(date(2026, 12, 14, 8, 2)) == "14 декабря, 8:02")
    #expect(when(date(2025, 12, 14, 8, 2)) == "14 декабря 2025 г., 8:02")
  }

  @Test func datesNameAnotherYear() {
    let now = date(2026, 12, 22)
    #expect(Format.date(date(2026, 12, 19), now: now, calendar: utc) == "19 декабря")
    #expect(Format.shortDate(date(2026, 12, 5), now: now, calendar: utc) == "5 дек.")
    #expect(plain(Format.shortDate(date(2025, 11, 28), now: now, calendar: utc)) == "28 нояб. 2025 г.")
  }

  @Test(arguments: [(0, "0 КБ/с"), (640_200, "641 КБ/с"), (2_440_000, "2,4 МБ/с"), (23_400_000, "23 МБ/с")] as [(Double, String)])
  func speed(bytes: Double, text: String) {
    #expect(Format.speed(bytesPerSecond: bytes).replacing("\u{A0}", with: " ") == text)
  }
}
