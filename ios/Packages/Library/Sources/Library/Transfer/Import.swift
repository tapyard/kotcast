import AudioCore
import Foundation
import GRDB

/// What an import has brought.
public struct ImportResult: Equatable, Sendable {
  /// Shows the listener did not follow before.
  public var shows = 0
  /// Episodes whose history has changed.
  public var listened = 0
  public var queued = 0
  /// Newly saved: their audio is still to be loaded.
  public var saved: [EpisodeID] = []
  /// New ones, for the owner of the transcripts.
  public var transcripts: [TranscriptInfo] = []
  public var notes = 0
  /// There was nothing of the listener's before, so the settings of the file may take their place.
  public var wasEmpty = false

  public init() {}

  public var isNothing: Bool { shows + listened + queued + saved.count + transcripts.count + notes == 0 }
}

extension AppSettings {
  /// The equalizer and the de-esser of a file. What this version does not understand changes nothing.
  public mutating func takeSound(from file: Backup.Settings) {
    if let equalizer = file.equalizer.flatMap(Equalizer.init) { self.equalizer = equalizer }
    if let gains = file.equalizerGains, gains.count == SoundShape.bands.count, gains.allSatisfy({ abs($0) <= SoundShape.limit }) { equalizerGains = gains }
    if let deesser = file.deesser.flatMap(SoundShape.Deesser.init) { self.deesser = deesser }
  }
}

extension AppSettings {
  /// The steps of the buttons «назад» and «вперёд» of a file, and the pitch of the voice; what is not there stays as it is.
  public mutating func takeSteps(from file: Backup.Settings) {
    skipSteps = SkipSteps(back: file.skipBack ?? skipSteps.back, forward: file.skipForward ?? skipSteps.forward)
    if let pitch = file.pitch { self.pitch = SoundShape(pitch: pitch).pitch }
  }
}

extension Library {
  /// Adds what is in the file to what is there; nothing goes away, and the same file a second time changes nothing. A history of the same
  /// episode becomes one, the place is that of the later listening. `playing`: the open episode, whose history the player writes itself.
  ///
  /// Episodes come in small groups, for the player saves its place every second. `progress`: 0...1.
  public func add(
    _ backup: Backup, playing: EpisodeID? = nil, progress: @escaping @Sendable (Double) -> Void = { _ in }
  ) async throws -> ImportResult {
    let (first, shows) = try await pool.write { db in
      var result = ImportResult()
      result.wasEmpty =
        try Bool.fetchOne(db, sql: "SELECT NOT EXISTS (SELECT 1 FROM show WHERE isSubscribed) AND NOT EXISTS (SELECT 1 FROM listening)") ?? false
      var shows: [URL: Show] = [:]
      for show in backup.shows where show.feed.isKept { shows[show.feed] = try Self.add(show, db, &result) }
      return (result, shows)
    }
    var result = first
    var queue: [(place: Int, id: EpisodeID)] = []
    var done = 0
    for start in stride(from: 0, to: backup.episodes.count, by: 10) {
      try Task.checkCancellation()
      let group = backup.episodes[start..<min(start + 10, backup.episodes.count)]
      // Before the transaction, as in `append`.
      let words = group.map { episode in
        episode.transcript.map { text in Self.indexed(text.phrases.map { Phrase(number: 0, start: 0, end: 0, text: $0.text) }, language: text.language) }
      }
      (result, queue) = try await pool.write { [result, queue] db in
        var (result, queue) = (result, queue)
        for (episode, words) in zip(group, words) {
          guard let show = shows[episode.feed], let id = try Self.add(episode, to: show, words, db, playing: playing, &result) else { continue }
          if let place = episode.queue { queue.append((place, id)) }
        }
        return (result, queue)
      }
      done += group.count
      progress(Double(done) / Double(backup.episodes.count))
    }
    return try await pool.write { [result, queue] db in
      var result = result
      for (_, id) in queue.sorted(by: { $0.place < $1.place }) {
        try db.execute(
          sql: """
            INSERT INTO queueItem (episodeID, place) VALUES (?, (SELECT COALESCE(MAX(place), -1) + 1 FROM queueItem)) ON CONFLICT DO NOTHING
            """, arguments: [id.rawValue])
        result.queued += db.changesCount
      }
      return result
    }
  }

  // MARK: - Shows

  private static func add(_ new: Backup.Show, _ db: Database, _ result: inout ImportResult) throws -> Show? {
    let own = [new.feed, new.currentFeed, new.archiveFeed].compactMap(\.self).filter(\.isKept).map { FeedAddress.key($0) }
    let keys = own + (new.addresses ?? [])
    var known: ShowID?
    for key in keys where known == nil { known = try FeedAddress.show(db, at: key) }
    let id = known ?? ShowID(feedURL: new.feed)
    if known == nil {
      let current = new.currentFeed.flatMap { $0.isKept ? $0 : nil } ?? new.feed
      try db.execute(
        sql: """
          INSERT INTO show (id, firstFeedURL, feedURL, archiveURL, title, author, summary, artworkURL, siteURL) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
          """,
        arguments: [
          id.rawValue, new.feed.absoluteString, current.absoluteString, new.archiveFeed.flatMap { $0.isKept ? $0.absoluteString : nil }, new.title,
          new.author ?? "", new.summary ?? "", new.artwork?.absoluteString, new.site?.absoluteString,
        ])
    }
    for key in keys {
      try db.execute(sql: "INSERT INTO feedAddress (key, showID) VALUES (?, ?) ON CONFLICT DO NOTHING", arguments: [key, id.rawValue])
    }
    if new.isSubscribed == true {
      try db.execute(sql: "UPDATE show SET isSubscribed = 1 WHERE id = ? AND NOT isSubscribed", arguments: [id.rawValue])
      result.shows += db.changesCount
    }
    // What the listener has chosen here stays.
    if let rule = EndRule(named: new.endRule) {
      try db.execute(sql: "UPDATE show SET endRule = ? WHERE id = ? AND endRule IS NULL", arguments: [rule.rawValue, id.rawValue])
    }
    if let rate = new.rate, (0.5...3).contains(rate) {
      let pitch = SoundShape(pitch: new.pitch ?? 0).pitch
      try db.execute(sql: "UPDATE show SET rate = ?, pitch = ? WHERE id = ? AND rate IS NULL", arguments: [rate, pitch, id.rawValue])
    }
    if new.declinesSpeed == true { try db.execute(sql: "UPDATE show SET declinesSpeed = 1 WHERE id = ?", arguments: [id.rawValue]) }
    if let rule = AutoDownload(named: new.autoDownload) {
      try db.execute(sql: "UPDATE show SET autoDownload = ? WHERE id = ? AND autoDownload IS NULL", arguments: [rule.rawValue, id.rawValue])
    }
    if new.speechLanguage != nil || new.transcribesNew == true {
      let now = Date.now.stored
      try db.execute(
        sql: """
          INSERT INTO showSpeech (showID, language, chosenAt, transcribesNewSince) VALUES (?, ?, ?, ?)
          ON CONFLICT DO UPDATE SET language = COALESCE(language, excluded.language), chosenAt = COALESCE(chosenAt, excluded.chosenAt),
            transcribesNewSince = COALESCE(transcribesNewSince, excluded.transcribesNewSince)
          """, arguments: [id.rawValue, new.speechLanguage, new.speechLanguage == nil ? nil : now, new.transcribesNew == true ? now : nil])
    }
    if new.isLeftOutOfTranscripts == true {
      try db.execute(
        sql: "INSERT INTO showSpeech (showID, isLeftOut) VALUES (?, 1) ON CONFLICT DO UPDATE SET isLeftOut = 1 WHERE transcribesNewSince IS NULL",
        arguments: [id.rawValue])
    }
    return try Show.fetch(db, id)
  }

  // MARK: - Episodes

  private static func add(
    _ new: Backup.Episode, to show: Show, _ words: [(word: String, lemma: String)]?, _ db: Database, playing: EpisodeID?, _ result: inout ImportResult
  ) throws -> EpisodeID? {
    guard new.audio.isKept, !new.guid.isEmpty else { return nil }
    let known = try String.fetchOne(
      db, sql: "SELECT id FROM episode WHERE showID = ? AND guid = ?", arguments: [show.id.rawValue, new.guid])
    let id =
      known.map(EpisodeID.init(rawValue:))
      ?? Episode(showID: show.id, firstFeedURL: show.firstFeedURL, guid: new.guid, title: new.title, audioURL: new.audio).id
    if known == nil {
      // The next refresh of the feed brings the rest.
      try db.execute(
        sql: """
          INSERT INTO episode (id, showID, guid, title, audioURL, byteCount, mimeType, publishedAt, duration, artworkURL, isGone, chaptersURL,
            chapters, notes)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT DO NOTHING
          """,
        arguments: [
          id.rawValue, show.id.rawValue, new.guid, new.title, new.audio.absoluteString, new.byteCount.flatMap { $0 > 0 ? $0 : nil }, new.mimeType,
          new.publishedAt?.stored, new.duration.flatMap { $0 > 0 ? $0 : nil }, new.artwork?.absoluteString, new.isGone ?? false,
          new.chaptersFile?.absoluteString, JSON.text(new.chapters ?? []), new.description ?? "",
        ])
    }
    if let listening = new.listening, id != playing, try add(listening, to: id, db) { result.listened += 1 }
    if let savedAt = new.savedAt {
      try db.execute(
        sql: "INSERT INTO savedEpisode (episodeID, savedAt) VALUES (?, ?) ON CONFLICT DO NOTHING", arguments: [id.rawValue, savedAt.stored])
      if db.changesCount > 0 { result.saved.append(id) }
    }
    if let text = new.transcript, let words, let info = try add(text, words, to: id, db) { result.transcripts.append(info) }
    for note in new.notes ?? [] where try add(note, to: id, new, show, db) { result.notes += 1 }
    if new.notes?.isEmpty == false || new.transcript != nil { try ClipPlace.findLost(db, id, until: .infinity) }
    return id
  }

  private static func add(_ new: Backup.Listening, to id: EpisodeID, _ db: Database) throws -> Bool {
    let state = ListeningState(
      position: max(0, new.position), flag: new.flag, segments: new.sessions.filter { $0.to > $0.from && $0.from >= 0 }, finished: new.isFinished,
      heard: new.heard ?? [], furthest: new.furthest)
    let row = try Row.fetchOne(
      db, sql: "SELECT position, flag, finished, heard, furthest FROM listening WHERE episodeID = ?", arguments: [id.rawValue])
    var old: ListeningState?
    if let row {
      let segments = try Row.fetchAll(
        db, sql: "SELECT episodeID, startedAt, start, stop FROM segment WHERE episodeID = ? ORDER BY number", arguments: [id.rawValue])
      old = ListeningState(
        position: row[0], flag: row[1], segments: segments.map { ListeningSegment($0) }, finished: row[2], heard: (try? JSON.value(row[3])) ?? [],
        furthest: row[4])
    }
    let both = ListeningMerge.join(old, state, hasHeard: new.heard != nil)
    guard both != old else { return false }
    try db.execute(
      sql: """
        INSERT INTO listening (episodeID, position, heard, furthest, flag, finished, listedPosition) VALUES (?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT DO UPDATE SET position = excluded.position, heard = excluded.heard, furthest = excluded.furthest, flag = excluded.flag,
          finished = excluded.finished, listedPosition = excluded.listedPosition
        """,
      arguments: [id.rawValue, both.position, JSON.text(both.heard), both.furthest, both.flag, both.finished, both.position])
    try db.execute(sql: "DELETE FROM segment WHERE episodeID = ?", arguments: [id.rawValue])
    for (number, segment) in both.segments.enumerated() {
      try db.execute(
        sql: "INSERT INTO segment (episodeID, number, startedAt, start, stop) VALUES (?, ?, ?, ?, ?)",
        arguments: [id.rawValue, number, segment.startedAt.stored, segment.from, segment.to])
    }
    return true
  }

  /// `nil`: there is one already, or it is being made.
  private static func add(
    _ new: Backup.Transcript, _ words: [(word: String, lemma: String)], to id: EpisodeID, _ db: Database
  ) throws -> TranscriptInfo? {
    let state = try Int.fetchOne(db, sql: "SELECT state FROM transcript WHERE episodeID = ?", arguments: [id.rawValue])
    guard !new.phrases.isEmpty, state == nil || state == TranscriptInfo.State.paused.rawValue else { return nil }
    try removeTranscript(db, id)
    try db.execute(sql: "DELETE FROM unwantedTranscript WHERE episodeID = ?", arguments: [id.rawValue])
    let end = new.phrases.last?.end ?? 0
    var info = TranscriptInfo(
      id: id, language: new.language, model: new.model, state: .complete, doneUntil: max(new.duration ?? end, end), duration: new.duration,
      startedAt: new.madeAt)
    // Its audio may not be here: nobody looks for voices once more.
    info.hasVoicesDone = true
    try db.execute(
      sql: """
        INSERT INTO transcript (episodeID, language, model, state, doneUntil, duration, isAutomatic, startedAt, voicesDone, title, showTitle)
        SELECT e.id, ?, ?, ?, ?, ?, 0, ?, ?, e.title, s.title FROM episode e JOIN show s ON s.id = e.showID WHERE e.id = ?
        """,
      arguments: [
        info.language, info.model, info.state.rawValue, info.doneUntil, info.duration, info.startedAt.stored, info.hasVoicesDone, id.rawValue,
      ])
    let insert = try db.makeStatement(sql: "INSERT INTO phrase (episodeID, number, start, stop, text, voice) VALUES (?, ?, ?, ?, ?, ?)")
    let index = try db.makeStatement(sql: "INSERT INTO phraseWords (rowid, word, lemma) VALUES (?, ?, ?)")
    for (number, phrase) in new.phrases.enumerated() {
      try insert.execute(arguments: [id.rawValue, number, phrase.start, phrase.end, phrase.text, phrase.voice])
      try index.execute(arguments: [db.lastInsertedRowID, words[number].word, words[number].lemma])
    }
    for (voice, name) in new.voices ?? [:] {
      guard let voice = Int(voice), !name.isEmpty else { continue }
      try db.execute(sql: "INSERT INTO voiceName (episodeID, voice, name) VALUES (?, ?, ?)", arguments: [id.rawValue, voice, name])
    }
    return info
  }

  private static func add(_ new: Backup.Note, to id: EpisodeID, _ episode: Backup.Episode, _ show: Show, _ db: Database) throws -> Bool {
    // A date in a file is exact to the millisecond.
    try db.execute(
      sql: """
        INSERT INTO clip (episodeID, text, comment, start, stop, voices, createdAt, title, showTitle, publishedAt, artworkURL)
        SELECT :id, :text, :comment, :start, :stop, :voices, :at, :title, :show, :published, :artwork
        WHERE NOT EXISTS (SELECT 1 FROM clip WHERE episodeID = :id AND text = :text AND ABS(createdAt - :at) < 1)
        """,
      arguments: [
        "id": id.rawValue, "text": new.text, "comment": new.comment, "start": new.start, "stop": new.end, "voices": new.voices,
        "at": new.createdAt.stored, "title": episode.title, "show": show.title, "published": episode.publishedAt?.stored,
        "artwork": (episode.artwork ?? show.artworkURL)?.absoluteString,
      ])
    return db.changesCount > 0
  }
}

/// Two histories of one episode, as of two phones, made one.
enum ListeningMerge {
  /// Gives back `old` itself when `new` says nothing more. `hasHeard`: else what was heard is taken from the stretches that are new here,
  /// though something may have been skipped in them.
  static func join(_ old: ListeningState?, _ new: ListeningState, hasHeard: Bool) -> ListeningState {
    func ranges(_ segments: [ListeningSegment]) -> [HeardRange] {
      hasHeard ? new.heard : segments.map { HeardRange(from: $0.from, to: $0.to) }
    }
    guard let old else {
      var new = new
      new.segments.sort { $0.startedAt < $1.startedAt }
      new.heard = heard([], ranges(new.segments))
      return new
    }
    // Known again by when it began: a date in a file is exact to the millisecond, and here it may have gone on since.
    let added = new.segments.filter { segment in !old.segments.contains { abs($0.startedAt.timeIntervalSince(segment.startedAt)) < 1 } }
    var both = old
    let last = old.segments.map(\.startedAt).max() ?? .distantPast
    if !added.isEmpty {
      both.segments = (old.segments + added).sorted { $0.startedAt < $1.startedAt }
      if let latest = added.map(\.startedAt).max(), latest > last {
        (both.position, both.flag, both.furthest) = (new.position, new.flag, new.furthest)
      }
    }
    // Only opened here, and there the place is known without its history.
    if old.segments.isEmpty, added.isEmpty, old.position == 0 { both.position = new.position }
    both.finished = old.finished || new.finished
    // A thousandth more is rounding.
    let all = heard(old.heard, ranges(added))
    if length(all) - length(old.heard) > 0.1 { both.heard = all }
    return both
  }

  private static func length(_ heard: [HeardRange]) -> TimeInterval { heard.reduce(0) { $0 + $1.to - $1.from } }

  /// Sorted and merged as the player does it.
  private static func heard(_ one: [HeardRange], _ other: [HeardRange]) -> [HeardRange] {
    var all: [HeardRange] = []
    for range in (one + other).filter({ $0.from >= 0 && $0.to > $0.from }).sorted(by: { $0.from < $1.from }) {
      if let last = all.last, range.from <= last.to + 0.5 {
        all[all.count - 1].to = max(last.to, range.to)
      } else {
        all.append(range)
      }
    }
    return all
  }
}
