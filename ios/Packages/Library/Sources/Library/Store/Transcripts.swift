import AudioCore
import Foundation
import GRDB

/// Transcripts. Reads are streams, as everywhere in `Library`.
extension Library {
  // MARK: - Reads

  /// Every transcript begun, for the state in lists and in the player. Read by one owner, the `TranscriptionCenter`.
  public func transcripts() -> AsyncStream<[TranscriptInfo]> {
    stream { try TranscriptInfo.fetch($0) }
  }

  /// For «Хранилище» → «Расшифровки», the newest first.
  public func transcriptRows() -> AsyncStream<[TranscriptRow]> {
    stream { db in
      try Row.fetchAll(
        db,
        sql: """
          SELECT t.*, COALESCE(e.title, t.title) AS nowTitle, COALESCE(s.title, t.showTitle) AS nowShowTitle,
            (SELECT COALESCE(SUM(LENGTH(CAST(p.text AS BLOB))), 0) FROM phrase p WHERE p.episodeID = t.episodeID) AS byteCount
          FROM transcript t LEFT JOIN episode e ON e.id = t.episodeID LEFT JOIN show s ON s.id = e.showID
          ORDER BY t.startedAt DESC
          """
      ).map { TranscriptRow(info: TranscriptInfo($0), title: $0["nowTitle"], showTitle: $0["nowShowTitle"], byteCount: $0["byteCount"]) }
    }
  }

  /// Those with the whole text, the newest first.
  public func transcribedEpisodes() -> AsyncStream<[EpisodeRow]> {
    stream {
      try EpisodeRow.fetch(
        $0, "JOIN transcript t ON t.episodeID = e.id WHERE t.state = ? ORDER BY \(EpisodeRow.newestFirst)",
        [TranscriptInfo.State.complete.rawValue])
    }
  }

  /// The text as far as it is, in order.
  public func phrases(of id: EpisodeID) -> AsyncStream<[Phrase]> {
    stream { try Phrase.fetch($0, id) }
  }

  /// The names the listener gave the voices of an episode, by the number of the voice.
  public func voiceNames(of id: EpisodeID) -> AsyncStream<[Int: String]> {
    stream { try Self.voiceNames($0, id) }
  }

  /// In all transcripts, the newest episodes first, at most `limit` phrases. Word forms count: «циклы» finds «о циклах».
  /// All words of the query must be in the phrase. An empty query finds nothing.
  public func phrases(matching query: String, limit: Int = 200) -> AsyncStream<[PhraseHit]> {
    guard !PhraseQuery(query, forms: []).isEmpty else { return stream { _ in [] } }
    return stream { db in
      let languages = try String.fetchAll(db, sql: "SELECT DISTINCT language FROM transcript ORDER BY language")
      let forms = Dictionary(uniqueKeysWithValues: languages.map { ($0, WordForms(language: $0)) })
      let search = PhraseQuery(query, forms: Array(forms.values))
      let rows = try Row.fetchAll(
        db,
        sql: """
          SELECT p.*, v.name, t.language
          FROM phraseWords w JOIN phrase p ON p.id = w.rowid JOIN transcript t ON t.episodeID = p.episodeID
            JOIN episode e ON e.id = p.episodeID LEFT JOIN voiceName v ON v.episodeID = p.episodeID AND v.voice = p.voice
          WHERE phraseWords MATCH ? ORDER BY \(EpisodeRow.newestFirst), p.number LIMIT ?
          """, arguments: [search.match, limit])
      let ids = try JSON.text(Set(rows.map { $0["episodeID"] as String }))
      let episodes = try EpisodeRow.fetch(db, "WHERE e.id IN (SELECT value FROM json_each(?))", [ids])
      let byID = Dictionary(uniqueKeysWithValues: episodes.map { ($0.id, $0) })
      return rows.compactMap { row in
        let phrase = Phrase(row)
        guard let episode = byID[EpisodeID(rawValue: row["episodeID"])], let forms = forms[row["language"]] else { return nil }
        let marks = search.marks(in: phrase.text, forms: forms)
        return marks.isEmpty ? nil : PhraseHit(episode: episode, phrase: phrase, voiceName: row["name"], marks: marks)
      }
    }
  }

  /// The same rules inside one episode, for «Найти в выпуске»: the marks of every phrase that has any, in order.
  /// Reads nothing: works on the phrases the screen has. `language`: `TranscriptInfo.language`.
  @concurrent public nonisolated static func marks(
    of query: String, language: String = "ru", in phrases: [Phrase]
  ) async -> [Int: [Range<Int>]] {
    let forms = WordForms(language: language)
    let search = PhraseQuery(query, forms: [forms])
    guard !search.isEmpty else { return [:] }
    var marks: [Int: [Range<Int>]] = [:]
    for phrase in phrases {
      if Task.isCancelled { return [:] }
      let found = search.marks(in: phrase.text, forms: forms)
      if !found.isEmpty { marks[phrase.number] = found }
    }
    return marks
  }

  // MARK: - Writes

  /// Begins anew: an older text of this episode goes away, saved clips stay.
  public func beginTranscript(_ info: TranscriptInfo) async throws {
    try await pool.write { db in
      try Self.removeTranscript(db, info.id)
      try db.execute(sql: "DELETE FROM unwantedTranscript WHERE episodeID = ?", arguments: [info.id.rawValue])
      try db.execute(
        sql: """
          INSERT INTO transcript (episodeID, language, model, state, doneUntil, duration, isAutomatic, startedAt, title, showTitle)
          SELECT ?, ?, ?, ?, ?, ?, ?, ?, COALESCE(MAX(e.title), ''), COALESCE(MAX(s.title), '')
          FROM episode e JOIN show s ON s.id = e.showID WHERE e.id = ?
          """,
        arguments: [
          info.id.rawValue, info.language, info.model, info.state.rawValue, info.doneUntil, info.duration, info.isAutomatic,
          info.startedAt.stored, info.id.rawValue,
        ])
    }
  }

  /// One finished part, in one transaction: the phrases, numbered after those that are there, and how far the text is now.
  /// Ignored when the transcript was deleted or begun anew meanwhile (`startedAt`).
  public func append(
    _ phrases: [Phrase], to id: EpisodeID, startedAt: Date, doneUntil: TimeInterval, duration: TimeInterval?
  ) async throws {
    let isCurrent = "episodeID = ? AND startedAt = ?"
    let current: StatementArguments = [id.rawValue, startedAt.stored]
    let language = try await pool.read {
      try String.fetchOne($0, sql: "SELECT language FROM transcript WHERE \(isCurrent)", arguments: current)
    }
    guard let language else { return }
    // Before the transaction: the player writes a tick every second.
    let words = Self.indexed(phrases, language: language)
    try await pool.write { db in
      try db.execute(
        sql: "UPDATE transcript SET doneUntil = ?, duration = COALESCE(?, duration) WHERE \(isCurrent)",
        arguments: [doneUntil, duration] + current)
      guard db.changesCount > 0 else { return }
      let first =
        try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(number), -1) + 1 FROM phrase WHERE episodeID = ?", arguments: [id.rawValue]) ?? 0
      let insert = try db.makeStatement(
        sql: "INSERT INTO phrase (episodeID, number, start, stop, text, voice) VALUES (?, ?, ?, ?, ?, ?)")
      let index = try db.makeStatement(sql: "INSERT INTO phraseWords (rowid, word, lemma) VALUES (?, ?, ?)")
      for (offset, phrase) in phrases.enumerated() {
        try insert.execute(arguments: [id.rawValue, first + offset, phrase.start, phrase.end, phrase.text, phrase.voice])
        try index.execute(arguments: [db.lastInsertedRowID, words[offset].word, words[offset].lemma])
      }
      try ClipPlace.findLost(db, id, until: doneUntil)
    }
  }

  static func indexed(_ phrases: [Phrase], language: String) -> [(word: String, lemma: String)] {
    let forms = WordForms(language: language)
    return phrases.map { phrase in
      let words = WordForms.words(in: phrase.text).map { forms.forms(of: $0.text) }
      return (words.map(\.word).joined(separator: " "), words.compactMap(\.lemma).joined(separator: " "))
    }
  }

  public func setState(_ state: TranscriptInfo.State, ofTranscript id: EpisodeID) async throws {
    try await pool.write {
      try $0.execute(
        sql: "UPDATE transcript SET state = ? WHERE episodeID = ? AND state <> ?",
        arguments: [state.rawValue, id.rawValue, state.rawValue])
      // The last clip may end where the recognizer heard nothing more.
      if state == .complete { try ClipPlace.findLost($0, id, until: .infinity) }
    }
  }

  /// `false` from the moment the listener asks for it.
  public func setAutomatic(_ isAutomatic: Bool, ofTranscript id: EpisodeID) async throws {
    try await pool.write {
      try $0.execute(sql: "UPDATE transcript SET isAutomatic = ? WHERE episodeID = ?", arguments: [isAutomatic, id.rawValue])
    }
  }

  /// Voices by the number of the phrase, all at once; empty when nobody could be told apart. They are not looked for again.
  public func setVoices(_ voices: [Int: Int], of id: EpisodeID, startedAt: Date) async throws {
    try await pool.write { db in
      let isCurrent = "SELECT EXISTS (SELECT 1 FROM transcript WHERE episodeID = ? AND startedAt = ?)"
      guard try Bool.fetchOne(db, sql: isCurrent, arguments: [id.rawValue, startedAt.stored]) == true else { return }
      try db.execute(sql: "UPDATE transcript SET voicesDone = 1 WHERE episodeID = ?", arguments: [id.rawValue])
      let update = try db.makeStatement(sql: "UPDATE phrase SET voice = ? WHERE episodeID = ? AND number = ?")
      for (number, voice) in voices { try update.execute(arguments: [voice, id.rawValue, number]) }
      // Saved before the voices were told apart.
      let clips = try Clip.fetch(db, "WHERE c.episodeID = ? AND c.voices IS NULL AND c.firstPhrase IS NOT NULL", [id.rawValue])
      for clip in clips {
        guard let marked = clip.marked else { continue }
        let names = try Self.voices(db, of: Phrase.fetch(db, id, marked.lowerBound.phrase...marked.upperBound.phrase), id)
        try db.execute(sql: "UPDATE clip SET voices = ? WHERE id = ?", arguments: [names, clip.id.rawValue])
      }
    }
  }

  /// An empty name takes it away.
  public func setVoiceName(_ name: String, voice: Int, of id: EpisodeID) async throws {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    try await pool.write {
      if name.isEmpty {
        try $0.execute(sql: "DELETE FROM voiceName WHERE episodeID = ? AND voice = ?", arguments: [id.rawValue, voice])
      } else {
        try $0.execute(
          sql: """
            INSERT INTO voiceName (episodeID, voice, name) SELECT episodeID, ?, ? FROM transcript WHERE episodeID = ?
            ON CONFLICT DO UPDATE SET name = excluded.name
            """, arguments: [voice, name, id.rawValue])
      }
      // SQLite says nothing of what changes in a table without rowids, and the open transcript waits for the name.
      try $0.notifyChanges(in: Table("voiceName"))
    }
  }

  /// The audio and the clips stay.
  public func deleteTranscript(_ id: EpisodeID) async throws {
    try await pool.write { db in
      try Self.removeTranscript(db, id)
      try db.execute(
        sql: "INSERT INTO unwantedTranscript (episodeID) VALUES (?) ON CONFLICT DO NOTHING", arguments: [id.rawValue])
    }
  }

  static func removeTranscript(_ db: Database, _ id: EpisodeID) throws {
    try db.execute(sql: "DELETE FROM transcript WHERE episodeID = ?", arguments: [id.rawValue])
    try db.execute(
      sql: """
        UPDATE clip SET (firstPhrase, firstOffset, lastPhrase, lastOffset) = (NULL, NULL, NULL, NULL)
        WHERE episodeID = ? AND firstPhrase IS NOT NULL
        """, arguments: [id.rawValue])
  }

  static func voiceNames(_ db: Database, _ id: EpisodeID) throws -> [Int: String] {
    let rows = try Row.fetchAll(db, sql: "SELECT voice, name FROM voiceName WHERE episodeID = ?", arguments: [id.rawValue])
    return Dictionary(uniqueKeysWithValues: rows.map { ($0[0], $0[1]) })
  }

  /// «Умпутун, Голос 2», in the order they speak; `nil` without voices.
  static func voices(_ db: Database, of phrases: [Phrase], _ id: EpisodeID) throws -> String? {
    let names = try voiceNames(db, id)
    var voices: [String] = []
    for voice in phrases.compactMap(\.voice) {
      let name = names[voice] ?? InterfaceLanguage.text("Голос \(voice)", "Speaker \(voice)")
      if !voices.contains(name) { voices.append(name) }
    }
    return voices.isEmpty ? nil : voices.joined(separator: ", ")
  }

  // MARK: - Shows

  public func speech(of id: ShowID) -> AsyncStream<ShowSpeech> { stream { try ShowSpeech.fetch($0, id) } }

  public func currentSpeech(of id: ShowID) async throws -> ShowSpeech {
    try await pool.read { try ShowSpeech.fetch($0, id) }
  }

  /// Transcripts that are there do not change.
  public func setSpeechLanguage(_ language: String, for id: ShowID) async throws {
    try await pool.write {
      try $0.execute(
        sql: """
          INSERT INTO showSpeech (showID, language, chosenAt) VALUES (?, ?, ?)
          ON CONFLICT DO UPDATE SET language = excluded.language, chosenAt = excluded.chosenAt
          """, arguments: [id.rawValue, language, Date.now.stored])
    }
  }

  /// «Автоматически»
  public func resetSpeechLanguage(for id: ShowID) async throws {
    try await pool.write {
      try $0.execute(sql: "UPDATE showSpeech SET language = NULL, chosenAt = NULL WHERE showID = ?", arguments: [id.rawValue])
    }
  }

  /// Only episodes that come out after this moment.
  public func setTranscribesNew(_ isOn: Bool, for id: ShowID) async throws {
    try await pool.write {
      try $0.execute(
        sql: """
          INSERT INTO showSpeech (showID, transcribesNewSince) VALUES (?, ?)
          ON CONFLICT DO UPDATE SET isLeftOut = 0, transcribesNewSince = CASE
            WHEN (transcribesNewSince IS NULL) = (excluded.transcribesNewSince IS NULL) THEN transcribesNewSince
            ELSE excluded.transcribesNewSince END
          WHERE (transcribesNewSince IS NULL) <> (excluded.transcribesNewSince IS NULL) OR isLeftOut
          """, arguments: [id.rawValue, isOn ? Date.now.stored : nil])
    }
  }

  /// While «Все загруженные выпуски» is on. The choice of new episodes stays for the time after it.
  public func setLeftOut(_ isLeftOut: Bool, for id: ShowID) async throws {
    try await pool.write {
      try $0.execute(
        sql: "INSERT INTO showSpeech (showID, isLeftOut) VALUES (?, ?) ON CONFLICT DO UPDATE SET isLeftOut = excluded.isLeftOut",
        arguments: [id.rawValue, isLeftOut])
    }
  }

  /// Of every show the listener follows, by its id.
  public func speeches() -> AsyncStream<[ShowID: ShowSpeech]> {
    stream { db in
      let ids = try String.fetchAll(db, sql: "SELECT id FROM show WHERE isSubscribed").map(ShowID.init)
      return try Dictionary(uniqueKeysWithValues: ids.map { ($0, try ShowSpeech.fetch(db, $0)) })
    }
  }

  /// The languages chosen for shows, the latest first, without repetitions.
  public func recentSpeechLanguages() -> AsyncStream<[String]> {
    stream {
      try String.fetchAll(
        $0, sql: "SELECT language FROM showSpeech WHERE language IS NOT NULL GROUP BY language ORDER BY MAX(chosenAt) DESC, language")
    }
  }

  /// What is to be transcribed by itself. `stored`: with «Все загруженные выпуски» the episodes that are complete on disk, else `nil`.
  public func automaticTranscripts(stored: Set<EpisodeID>?) -> AsyncStream<AutomaticTranscripts> {
    // «Расшифровывать новые выпуски»: published after it was switched on.
    let isNew = "(s.isSubscribed AND e.publishedAt > h.transcribesNewSince)"
    let isStored = "e.id IN (SELECT value FROM json_each(:stored))"
    // A book would keep the phone busy for days: only by hand, a file at a time.
    let isBook = "e.id IN (SELECT episodeID FROM bookPart)"
    let mayGo = "(\(isNew) OR \(isStored)) AND NOT COALESCE(h.isLeftOut, 0) AND NOT \(isBook)"
    return stream { db in
      let arguments: StatementArguments = ["stored": try JSON.text((stored ?? []).map(\.rawValue).sorted())]
      var automatic = AutomaticTranscripts()
      // The new ones first, the oldest of them before the others; then what is on the phone, the newest first.
      automatic.waiting = try EpisodeRow.fetch(
        db,
        """
        LEFT JOIN showSpeech h ON h.showID = e.showID
        WHERE \(mayGo) AND (\(isStored) OR NOT \(EpisodeRow.isFinished))
          AND COALESCE(h.language, h.detectedLanguage, h.feedLanguage) IS NOT NULL
          AND e.id NOT IN (SELECT episodeID FROM transcript) AND e.id NOT IN (SELECT episodeID FROM unwantedTranscript)
        ORDER BY COALESCE(\(isNew), 0) DESC, CASE WHEN \(isNew) THEN e.publishedAt ELSE -e.publishedAt END, e.rowid
        """, arguments)
      automatic.begun = Set(
        try String.fetchAll(
          db,
          sql: """
            SELECT t.episodeID FROM transcript t JOIN episode e ON e.id = t.episodeID JOIN show s ON s.id = e.showID
              LEFT JOIN showSpeech h ON h.showID = e.showID
            WHERE t.isAutomatic AND \(mayGo)
            """, arguments: arguments
        ).map { EpisodeID(rawValue: $0) })
      return automatic
    }
  }
}

extension TranscriptInfo {
  static func fetch(_ db: Database) throws -> [TranscriptInfo] {
    try Row.fetchAll(db, sql: "SELECT * FROM transcript ORDER BY startedAt").map(TranscriptInfo.init)
  }

  init(_ row: Row) {
    self.init(
      id: EpisodeID(rawValue: row["episodeID"]), language: row["language"], model: row["model"],
      state: State(rawValue: row["state"]) ?? .paused, doneUntil: row["doneUntil"], duration: row["duration"],
      isAutomatic: row["isAutomatic"], startedAt: Date(timeIntervalSinceReferenceDate: row["startedAt"]))
    hasVoicesDone = row["voicesDone"]
  }
}

extension Phrase {
  static func fetch(_ db: Database, _ id: EpisodeID, _ numbers: ClosedRange<Int> = 0...Int.max) throws -> [Phrase] {
    try Row.fetchAll(
      db, sql: "SELECT * FROM phrase WHERE episodeID = ? AND number BETWEEN ? AND ? ORDER BY number",
      arguments: [id.rawValue, numbers.lowerBound, numbers.upperBound]
    ).map(Phrase.init)
  }

  init(_ row: Row) {
    self.init(number: row["number"], start: row["start"], end: row["stop"], text: row["text"], voice: row["voice"])
  }
}

extension ShowSpeech {
  static func fetch(_ db: Database, _ id: ShowID) throws -> ShowSpeech {
    var speech = ShowSpeech()
    guard let row = try Row.fetchOne(db, sql: "SELECT * FROM showSpeech WHERE showID = ?", arguments: [id.rawValue]) else {
      return speech
    }
    speech.language = row["language"]
    speech.detectedLanguage = row["detectedLanguage"]
    speech.feedLanguage = (row["feedLanguage"] as String?).flatMap(WhisperCode.of)
    speech.transcribesNew = (row["transcribesNewSince"] as Double?) != nil
    speech.isLeftOut = row["isLeftOut"]
    return speech
  }
}
