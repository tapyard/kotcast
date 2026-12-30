import Foundation
import GRDB

/// One row per setting, so that a later version adds and drops settings without a migration.
extension AppSettings {
  private struct Field: Sendable {
    let key: String
    let text: @Sendable (AppSettings) throws -> String?
    let set: @Sendable (inout AppSettings, String) throws -> Void

    init<Value: Codable & Sendable>(_ key: String, _ path: WritableKeyPath<AppSettings, Value> & Sendable) {
      self.key = key
      text = { try JSON.text($0[keyPath: path]) }
      set = { $0[keyPath: path] = try JSON.value($1) }
    }
  }

  private static let fields = [
    Field("theme", \.theme), Field("appearance", \.appearance), Field("accent", \.accent),
    Field("rate", \.rate), Field("pitch", \.pitch), Field("endRule", \.endRule), Field("onceRule", \.onceRule),
    Field("equalizer", \.equalizer), Field("equalizerGains", \.equalizerGains), Field("deesser", \.deesser), Field("skipSteps", \.skipSteps),
    Field("isOffline", \.isOffline), Field("loadsNew", \.loadsNew), Field("usesMobileData", \.usesMobileData),
    Field("loadsNewOverMobileData", \.loadsNewOverMobileData),
    Field("transcribesAll", \.transcribesAll), Field("transcribesOnCharger", \.transcribesOnCharger),
    Field("audioLimit", \.audioLimit), Field("proxy", \.proxy), Field("server", \.server), Field("serverOrders", \.serverOrders), Field("lastEpisode", \.lastEpisode),
    Field("lastRefresh", \.lastRefresh), Field("sleepBookmark", \.sleepBookmark),
    Field("showsCalendar", \.showsCalendar), Field("country", \.country), Field("recentCountries", \.recentCountries),
    Field("isWelcomed", \.isWelcomed),
  ]

  static func read(_ db: Database) throws -> AppSettings {
    var settings = AppSettings()
    let rows = try Row.fetchAll(db, sql: "SELECT key, value FROM setting")
    let values = Dictionary(uniqueKeysWithValues: rows.map { ($0[0] as String, $0[1] as String) })
    for field in fields {
      // One that this version does not understand keeps its default and does not spoil the others.
      if let value = values[field.key] { try? field.set(&settings, value) }
    }
    return settings
  }

  func write(_ db: Database, over old: AppSettings) throws {
    for field in Self.fields {
      let text = try field.text(self)
      guard text != (try field.text(old)) else { continue }
      try db.execute(
        sql: "INSERT INTO setting (key, value) VALUES (?, ?) ON CONFLICT DO UPDATE SET value = excluded.value",
        arguments: [field.key, text])
    }
  }
}
