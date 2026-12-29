import AudioCore
import Foundation
import GRDB

/// What leaves the app as files. Each is written as one moment of the library.
extension Library {
  /// Everything the listener has put into the app, with the transcripts.
  public func exportBackup(to file: URL) async throws {
    try await write(to: file) { db, write in
      try write(BackupLine.header())
      try write(BackupLine.settings(Backup.Settings(AppSettings.read(db))))
      for row in try Row.fetchAll(db, sql: "SELECT * FROM show WHERE isSubscribed OR id IN (SELECT showID FROM episode WHERE \(Self.isUsed)) ORDER BY title, id") {
        if let show = try Backup.Show(db, row) { try write(BackupLine.show(show)) }
      }
      // One after another: transcripts are long.
      let ids = try String.fetchAll(db, sql: "SELECT id FROM episode WHERE \(Self.isUsed) ORDER BY showID, publishedAt, rowid")
      for id in ids {
        if let episode = try Backup.Episode(db, EpisodeID(rawValue: id)) { try write(BackupLine.episode(episode)) }
      }
    }
  }

  /// OPML. Returns how many there are, as the next two.
  @discardableResult public func exportSubscriptions(to file: URL) async throws -> Int {
    try await write(to: file) { db, write in
      // Other apps cannot ask the server of the listener.
      let shows = try Row.fetchAll(db, sql: "SELECT * FROM show WHERE isSubscribed ORDER BY title, id").compactMap(Show.init).filter(\.feedURL.isWeb)
      try write(Data(OPML.text(shows).utf8))
      return shows.count
    }
  }

  /// CSV, the latest stretch first.
  @discardableResult public func exportHistory(to file: URL) async throws -> Int {
    try await write(to: file) { db, write in
      // By this mark programs for tables know the encoding.
      try write(Data([0xEF, 0xBB, 0xBF]) + Data(HistoryCSV.line(HistoryCSV.columns).utf8))
      let rows = try Row.fetchCursor(
        db,
        sql: """
          SELECT s.firstFeedURL, s.title AS showTitle, e.guid, e.title, e.audioURL, e.publishedAt,
            COALESCE(e.learnedDuration, e.duration) AS duration, l.position, l.finished, g.startedAt, g.start, g.stop
          FROM listening l JOIN episode e ON e.id = l.episodeID JOIN show s ON s.id = e.showID LEFT JOIN segment g ON g.episodeID = l.episodeID
          WHERE g.startedAt IS NOT NULL OR l.finished OR l.position > 0 ORDER BY g.startedAt DESC, e.publishedAt DESC
          """)
      var count = 0
      while let row = try rows.next() {
        guard let feed = URL(stored: row["firstFeedURL"]), let audio = URL(stored: row["audioURL"]) else { continue }
        let line = HistoryCSV.Row(
          feed: feed, show: row["showTitle"], guid: row["guid"], title: row["title"], audio: audio,
          publishedAt: Date(stored: row["publishedAt"]), duration: row["duration"], position: row["position"], isFinished: row["finished"],
          session: Date(stored: row["startedAt"]).map { ListeningSegment(startedAt: $0, from: row["start"], to: row["stop"]) })
        try write(Data(HistoryCSV.line(line).utf8))
        count += 1
      }
      return count
    }
  }

  /// Markdown
  @discardableResult public func exportNotes(to file: URL) async throws -> Int {
    try await write(to: file) { db, write in
      let notes = try EpisodeNote.fetch(db, "", [])
      for note in notes { try write(Data(NoteText.markdown(note).utf8)) }
      return notes.count
    }
  }

  /// WebVTT, a file for each episode with the whole text. Returns the files.
  public func exportTranscripts(to folder: URL) async throws -> [URL] {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return try await pool.read { db in
      let ids = try String.fetchAll(
        db, sql: "SELECT episodeID FROM transcript WHERE state = ? ORDER BY startedAt", arguments: [TranscriptInfo.State.complete.rawValue])
      var files: [URL] = []
      for id in ids {
        guard let text = try TranscriptText(db, EpisodeID(rawValue: id)) else { continue }
        files.append(try Self.save(text.vtt, text.fileName, "vtt", in: folder))
      }
      return files
    }
  }

  /// To read: with the names of the voices and the times. `nil`: no whole text.
  public func exportTranscript(of id: EpisodeID, to folder: URL) async throws -> URL? {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return try await pool.read { db in
      guard let text = try TranscriptText(db, id) else { return nil }
      return try Self.save(text.plain, text.fileName, "txt", in: folder)
    }
  }

  private static func save(_ text: String, _ name: String, _ ending: String, in folder: URL) throws -> URL {
    var file = folder.appending(path: "\(name).\(ending)")
    var number = 2
    while FileManager.default.fileExists(atPath: file.path) {
      file = folder.appending(path: "\(name) \(number).\(ending)")
      number += 1
    }
    try Data(text.utf8).write(to: file)
    return file
  }

  private func write<Value: Sendable>(
    to file: URL, _ body: @escaping @Sendable (Database, (Data) throws -> Void) throws -> Value
  ) async throws -> Value {
    try await pool.read { db in
      try Data().write(to: file)
      let handle = try FileHandle(forWritingTo: file)
      defer { try? handle.close() }
      return try body(db) { try handle.write(contentsOf: $0) }
    }
  }

  private static let isUsed = """
    id IN (SELECT episodeID FROM listening UNION SELECT episodeID FROM queueItem UNION SELECT episodeID FROM savedEpisode
      UNION SELECT episodeID FROM transcript WHERE state = \(TranscriptInfo.State.complete.rawValue) UNION SELECT episodeID FROM clip)
    """
}

// MARK: - From the database

extension Backup.Settings {
  init(_ settings: AppSettings) {
    self.init(
      theme: settings.theme, appearance: settings.appearance, accent: settings.accent, rate: settings.rate, pitch: settings.pitch == 0 ? nil : settings.pitch,
      equalizer: settings.equalizer.rawValue, equalizerGains: settings.equalizerGains.isEmpty ? nil : settings.equalizerGains,
      deesser: settings.deesser.rawValue, endRule: "\(settings.endRule)", usesMobileData: settings.usesMobileData,
      loadsNew: settings.loadsNew, loadsNewOverMobileData: settings.loadsNewOverMobileData, audioLimit: settings.audioLimit.name,
      transcribesAll: settings.transcribesAll, transcribesOnCharger: settings.transcribesOnCharger, showsCalendar: settings.showsCalendar, country: settings.country,
      skipBack: settings.skipSteps.back, skipForward: settings.skipSteps.forward)
  }
}

extension Backup.Show {
  init?(_ db: Database, _ row: Row) throws {
    guard let show = Show(row) else { return nil }
    let speech = try ShowSpeech.fetch(db, show.id)
    let addresses = try String.fetchAll(db, sql: "SELECT key FROM feedAddress WHERE showID = ? ORDER BY key", arguments: [show.id.rawValue])
    self.init(
      feed: show.firstFeedURL, currentFeed: show.feedURL == show.firstFeedURL ? nil : show.feedURL, archiveFeed: show.archiveURL,
      addresses: addresses, title: show.title, author: show.author, summary: show.summary, artwork: show.artworkURL, site: show.siteURL,
      isSubscribed: show.isSubscribed, endRule: show.endRule.map { "\($0)" },
      autoDownload: show.autoDownload == .ifListening ? nil : "\(show.autoDownload)", rate: show.speed?.rate,
      pitch: show.speed.map { $0.pitch == 0 ? nil : $0.pitch } ?? nil, declinesSpeed: show.declinesSpeed ? true : nil, speechLanguage: speech.language,
      transcribesNew: speech.transcribesNew ? true : nil, isLeftOutOfTranscripts: speech.isLeftOut ? true : nil)
  }
}

extension Backup.Episode {
  init?(_ db: Database, _ id: EpisodeID) throws {
    let key: StatementArguments = [id.rawValue]
    guard let episode = try Episode.fetch(db, id),
      let feed = URL(stored: try String.fetchOne(db, sql: "SELECT firstFeedURL FROM show WHERE id = ?", arguments: [episode.showID.rawValue]))
    else { return nil }
    self.init(
      feed: feed, guid: episode.guid, title: episode.title, audio: episode.audioURL, byteCount: episode.byteCount, mimeType: episode.mimeType,
      publishedAt: episode.publishedAt, duration: episode.duration, artwork: episode.artworkURL,
      description: episode.notes.isEmpty ? nil : episode.notes, chapters: episode.chapters.isEmpty ? nil : episode.chapters,
      chaptersFile: episode.chaptersURL, isGone: episode.isGone ? true : nil)
    if let row = try Row.fetchOne(db, sql: "SELECT position, finished, flag, furthest, heard FROM listening WHERE episodeID = ?", arguments: key) {
      let sessions = try Row.fetchAll(
        db, sql: "SELECT episodeID, startedAt, start, stop FROM segment WHERE episodeID = ? ORDER BY number", arguments: key)
      listening = Backup.Listening(
        position: row[0], isFinished: row[1], flag: row[2], furthest: row[3], heard: try? JSON.value(row[4]),
        sessions: sessions.map { ListeningSegment($0) })
    }
    queue = try Int.fetchOne(db, sql: "SELECT place FROM queueItem WHERE episodeID = ?", arguments: key)
    savedAt = Date(stored: try Double.fetchOne(db, sql: "SELECT savedAt FROM savedEpisode WHERE episodeID = ?", arguments: key))
    let made = try Row.fetchOne(
      db, sql: "SELECT * FROM transcript WHERE episodeID = ? AND state = ?", arguments: key + [TranscriptInfo.State.complete.rawValue])
    if let info = made.map(TranscriptInfo.init) {
      let names = try Library.voiceNames(db, id)
      transcript = Backup.Transcript(
        language: info.language, model: info.model, duration: info.duration, madeAt: info.startedAt,
        voices: names.isEmpty ? nil : Dictionary(uniqueKeysWithValues: names.map { (String($0.key), $0.value) }),
        phrases: try Phrase.fetch(db, id).map { Backup.Transcript.Phrase(start: $0.start, end: $0.end, voice: $0.voice, text: $0.text) })
    }
    let clips = try Clip.fetch(db, "WHERE c.episodeID = ?", key)
    if !clips.isEmpty {
      notes = clips.reversed().map {
        Backup.Note(text: $0.text, comment: $0.comment, start: $0.start, end: $0.end, voices: $0.voices, createdAt: $0.createdAt)
      }
    }
  }
}

// MARK: - Texts

enum NoteText {
  static func markdown(_ note: EpisodeNote) -> String {
    var text = "## \(line(note.title))\n\n"
    let about = [line(note.showTitle), note.publishedAt?.formatted(.iso8601.year().month().day()) ?? ""].filter { !$0.isEmpty }
    if !about.isEmpty { text += about.joined(separator: ", ") + "\n\n" }
    // As they were said.
    for clip in note.clips.sorted(by: { ($0.start, $0.createdAt) < ($1.start, $1.createdAt) }) {
      text += "**" + [TranscriptText.clock(clip.start), clip.voices.map(line) ?? ""].filter { !$0.isEmpty }.joined(separator: " · ") + "**\n\n"
      text += clip.text.split(whereSeparator: \.isNewline).map { "> \($0)" }.joined(separator: "\n>\n") + "\n\n"
      if let comment = clip.comment { text += comment + "\n\n" }
    }
    return text
  }

  private static func line(_ text: String) -> String { text.split(whereSeparator: \.isNewline).joined(separator: " ") }
}

/// A whole transcript as a file for other programs or for a person.
struct TranscriptText {
  var title: String
  var show: String
  var language: String
  var names: [Int: String]
  var phrases: [Phrase]

  init(title: String, show: String, language: String, names: [Int: String], phrases: [Phrase]) {
    (self.title, self.show, self.language, self.names, self.phrases) = (title, show, language, names, phrases)
  }

  init?(_ db: Database, _ id: EpisodeID) throws {
    let row = try Row.fetchOne(
      db,
      sql: """
        SELECT COALESCE(e.title, t.title), COALESCE(s.title, t.showTitle), t.language
        FROM transcript t LEFT JOIN episode e ON e.id = t.episodeID LEFT JOIN show s ON s.id = e.showID
        WHERE t.episodeID = ? AND t.state = ?
        """, arguments: [id.rawValue, TranscriptInfo.State.complete.rawValue])
    guard let row else { return nil }
    self.init(title: row[0], show: row[1], language: row[2], names: try Library.voiceNames(db, id), phrases: try Phrase.fetch(db, id))
  }

  /// Without the signs that mean something in a path.
  var fileName: String {
    let name = [show, title].filter { !$0.isEmpty }.joined(separator: " – ")
    let clean = String(name.map { "/\\:*?\"<>|".contains($0) || $0.isNewline ? " " : $0 }).split(separator: " ").joined(separator: " ")
    // A name has 255 bytes at most, and a letter may take several.
    var short = ""
    for character in clean where short.utf8.count + String(character).utf8.count <= 200 { short.append(character) }
    while short.hasPrefix(".") { short.removeFirst() }
    return short.isEmpty ? "kotcast" : short
  }

  private func name(_ voice: Int) -> String { names[voice] ?? InterfaceLanguage.text("Голос \(voice)", "Speaker \(voice)") }

  var vtt: String {
    var text = "WEBVTT\nLanguage: \(language)\n\nNOTE\n\(Self.cue([show, title].filter { !$0.isEmpty }.joined(separator: " – ")))\n\n"
    for phrase in phrases {
      let voice = phrase.voice.map { "<v \(Self.cue(name($0)))>" } ?? ""
      text += "\(Self.stamp(phrase.start)) --> \(Self.stamp(max(phrase.end, phrase.start + 0.001)))\n\(voice)\(Self.cue(phrase.text))\n\n"
    }
    return text
  }

  /// A paragraph for each turn to speak, at most a minute long.
  var plain: String {
    var text = [show, title].filter { !$0.isEmpty }.joined(separator: "\n") + "\n"
    var last: (voice: Int?, start: TimeInterval)?
    for phrase in phrases {
      if let last, last.voice == phrase.voice, phrase.start - last.start < 60 {
        text += " " + phrase.text
      } else {
        text += "\n\n" + [Self.clock(phrase.start), phrase.voice.map(name)].compactMap(\.self).joined(separator: " · ") + "\n" + phrase.text
        last = (phrase.voice, phrase.start)
      }
    }
    return text + "\n"
  }

  private static func cue(_ text: String) -> String {
    text.split(whereSeparator: \.isNewline).joined(separator: " ")
      .replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;")
  }

  private static func stamp(_ seconds: TimeInterval) -> String {
    let all = Int((max(0, seconds) * 1000).rounded())
    return "\(two(all / 3_600_000)):\(two(all / 60_000 % 60)):\(two(all / 1000 % 60)).\(String(1000 + all % 1000).dropFirst())"
  }

  static func clock(_ seconds: TimeInterval) -> String {
    let all = Int(max(0, seconds))
    return all >= 3600 ? "\(all / 3600):\(two(all / 60 % 60)):\(two(all % 60))" : "\(all / 60):\(two(all % 60))"
  }

  private static func two(_ number: Int) -> String { number < 10 ? "0\(number)" : String(number) }
}
