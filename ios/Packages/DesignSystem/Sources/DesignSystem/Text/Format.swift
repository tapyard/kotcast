import Foundation

/// All texts with numbers and dates, in the language of the app, whatever the region of the phone.
/// A number and its unit are joined by a no-break space.
public enum Format {
  /// iOS shows the app in English. `swift test` does not compile the catalog, so the tests read Russian.
  public static let isEnglish = Bundle.module.localizations.contains("ru") && Bundle.module.preferredLocalizations.first == "en"
  public static let locale = Locale(identifier: isEnglish ? "en_US" : "ru_RU")

  /// `33:18`, `1:05:08`.
  public static func clock(_ seconds: TimeInterval) -> String {
    let t = whole(abs(seconds))
    let tail = "\(two(t / 60 % 60)):\(two(t % 60))"
    return t >= 3600 ? "\(t / 3600):\(tail)" : tail
  }

  /// `−2:12:09`: what is left to the end.
  public static func clockLeft(_ seconds: TimeInterval) -> String { "−" + clock(max(seconds, 0)) }

  /// Length of an episode, rounded down: `2 ч 45 мин`.
  public static func duration(_ seconds: TimeInterval) -> String { minutes(whole(seconds) / 60) }

  /// Time that was listened to or is left, rounded: `15 мин`, `меньше минуты`.
  public static func spent(_ seconds: TimeInterval) -> String { minutes(whole((seconds / 60).rounded())) }

  /// `осталось 2 ч 12 мин`.
  public static func left(_ seconds: TimeInterval) -> String {
    String(localized: "осталось \(spent(seconds))", bundle: .module, locale: locale)
  }

  /// `33 минуты 18 секунд`, for VoiceOver.
  public static func spoken(_ seconds: TimeInterval) -> String {
    let t = whole(abs(seconds))
    let parts = [
      (t / 3600, "час", "часа", "часов", "hour"),
      (t / 60 % 60, "минута", "минуты", "минут", "minute"),
      (t % 60, "секунда", "секунды", "секунд", "second"),
    ].filter { $0.0 > 0 }.map { plural($0.0, $0.1, $0.2, $0.3, english: $0.4) }
    return parts.isEmpty ? (isEnglish ? "0 seconds" : "0 секунд") : parts.joined(separator: " ")
  }

  /// `1 выпуск`, `2 выпуска`, `5 выпусков`; `1 episode`, `2 episodes`. `englishMany`: when it is not `english` with an s.
  public static func plural(_ n: Int, _ one: String, _ few: String, _ many: String, english: String, _ englishMany: String? = nil) -> String {
    if isEnglish { return "\(n) \(n == 1 ? english : englishMany ?? english + "s")" }
    let (tens, units) = (abs(n) % 100, abs(n) % 10)
    let word = (11...14).contains(tens) ? many : units == 1 ? one : (2...4).contains(units) ? few : many
    return "\(n) \(word)"
  }

  /// `162 МБ`, `2,09 ГБ`; a megabyte is a million bytes, as everywhere on iPhone.
  public static func size(bytes: Int64) -> String {
    let megabytes = (Double(max(bytes, 0)) / 1_000_000).rounded(.up)
    if megabytes < 1000 { return "\(Int(megabytes))\u{A0}\(isEnglish ? "MB" : "МБ")" }
    let style = FloatingPointFormatStyle<Double>(locale: locale).precision(.fractionLength(0...2)).grouping(.never)
    return (Double(bytes) / 1_000_000_000).formatted(style) + "\u{A0}\(isEnglish ? "GB" : "ГБ")"
  }

  /// `12 КБ`: for texts, which are seldom a megabyte.
  public static func smallSize(bytes: Int64) -> String {
    bytes < 1_000_000 ? "\(max((bytes + 999) / 1000, 0))\u{A0}\(isEnglish ? "KB" : "КБ")" : size(bytes: bytes)
  }

  /// `2,4 МБ/с`, `640 КБ/с`
  public static func speed(bytesPerSecond: Double) -> String {
    let kilobytes = max(bytesPerSecond, 0) / 1000
    if kilobytes < 1000 { return "\(Int(kilobytes.rounded(.up)))\u{A0}\(isEnglish ? "KB/s" : "КБ/с")" }
    let style = FloatingPointFormatStyle<Double>(locale: locale).precision(.fractionLength(kilobytes < 10_000 ? 1 : 0)).grouping(.never)
    return (kilobytes / 1000).formatted(style) + "\u{A0}\(isEnglish ? "MB/s" : "МБ/с")"
  }

  /// `61%`. Shows 100 only when everything is there, and never 0 when something is.
  public static func percent(_ share: Double) -> String {
    guard share > 0 else { return "0%" }
    return share >= 1 ? "100%" : "\(min(max(Int(share * 100), 1), 99))%"
  }

  /// `1×`, `1,5×`.
  public static func rate(_ rate: Double) -> String { short(rate) + "×" }

  /// `+3`, `0`, `−4,5`: how much louder or quieter, in decibels.
  public static func gain(_ decibels: Double) -> String {
    let number = short(abs(decibels))
    return number == "0" ? number : (decibels < 0 ? "−" : "+") + number
  }

  /// `+1 полутон`, `−0,5 полутона`: the voice higher or lower.
  public static func pitch(_ semitones: Double) -> String {
    let isOne = abs(semitones) == 1
    let unit = isEnglish ? (isOne ? "semitone" : "semitones") : isOne ? "полутон" : "полутона"
    return "\(gain(semitones))\u{A0}\(unit)"
  }

  /// `+3 дБ`
  public static func decibels(_ gain: Double) -> String { "\(self.gain(gain))\u{A0}\(isEnglish ? "dB" : "дБ")" }

  /// `15 с`: of the buttons «назад» and «вперёд».
  public static func seconds(_ seconds: Int) -> String { "\(seconds)\u{A0}\(isEnglish ? "sec" : "с")" }

  /// `60 Гц`, `2,5 кГц`
  public static func frequency(_ hertz: Double) -> String {
    let isHigh = hertz >= 1000
    let unit = isEnglish ? (isHigh ? "kHz" : "Hz") : isHigh ? "кГц" : "Гц"
    return "\(short(isHigh ? hertz / 1000 : hertz))\u{A0}\(unit)"
  }

  /// At most one digit after the comma.
  private static func short(_ number: Double) -> String {
    number.formatted(FloatingPointFormatStyle<Double>(locale: locale).precision(.fractionLength(0...1)).grouping(.never))
  }

  /// `Сегодня, 9:26`, `Вчера, 22:47`, `14 декабря, 8:12`.
  public static func when(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
    let days = calendar.dateComponents(
      [.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)
    ).day
    let time = calendar.dateComponents([.hour, .minute], from: date)
    let day =
      switch days {
      case 0: String(localized: "Сегодня", bundle: .module)
      case 1: String(localized: "Вчера", bundle: .module)
      default: self.date(date, now: now, calendar: calendar)
      }
    // `9:26 AM` or `9:26`, as the phone has it.
    if isEnglish { return "\(day), \(date.formatted(Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).hour().minute()))" }
    return "\(day), \(time.hour ?? 0):\(two(time.minute ?? 0))"
  }

  /// `19 декабря`; another year is named: `19 декабря 2025 г.`
  public static func date(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
    day(date, .wide, now, calendar)
  }

  /// `Декабрь 2026`
  public static func month(_ date: Date, calendar: Calendar = .current) -> String {
    let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    return capitalized(date.formatted(style.month(.wide).locale(locale))) + " \(calendar.component(.year, from: date))"
  }

  /// `Пятница, 19 декабря`; today: `Сегодня, 25 декабря`.
  public static func weekday(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
    let day = calendar.isDate(date, inSameDayAs: now) ? String(localized: "Сегодня", bundle: .module) : capitalized(weekdayName(date, calendar))
    return "\(day), \(self.date(date, now: now, calendar: calendar))"
  }

  /// For VoiceOver: `Сегодня, пятница, 25 декабря 2026 г.`
  static func spokenDay(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
    let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).day().month(.wide).year()
    let day = "\(weekdayName(date, calendar)), \(date.formatted(style))"
    return calendar.isDate(date, inSameDayAs: now) ? String(localized: "Сегодня", bundle: .module) + ", " + day : capitalized(day)
  }

  private static func weekdayName(_ date: Date, _ calendar: Calendar) -> String {
    date.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).weekday(.wide))
  }

  private static func capitalized(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

  /// `19 дек.`; another year is named: `19 дек. 2025 г.`
  public static func shortDate(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
    day(date, .abbreviated, now, calendar)
  }

  private static func day(
    _ date: Date, _ month: Date.FormatStyle.Symbol.Month, _ now: Date, _ calendar: Calendar
  ) -> String {
    var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).day().month(month)
    if calendar.component(.year, from: date) != calendar.component(.year, from: now) { style = style.year() }
    return date.formatted(style)
  }

  private static func minutes(_ total: Int) -> String {
    let (h, m) = (total / 60, total % 60)
    if total < 1 { return String(localized: "меньше минуты", bundle: .module) }
    let (hours, rest) = isEnglish ? ("\(h)\u{A0}hr", "\(m)\u{A0}min") : ("\(h)\u{A0}ч", "\(m)\u{A0}мин")
    return h == 0 ? rest : m == 0 ? hours : hours + "\u{A0}" + rest
  }

  /// Parts of one line: a dot stays at the end of what is before it.
  static func joined(_ parts: [String?]) -> String {
    parts.compactMap(\.self).filter { !$0.isEmpty }.joined(separator: "\u{A0}· ")
  }

  private static func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }

  /// Whole seconds; a feed or the player may give anything.
  private static func whole(_ seconds: TimeInterval) -> Int {
    seconds.isFinite ? Int(min(max(seconds, 0), 1e9)) : 0
  }
}
