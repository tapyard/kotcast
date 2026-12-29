import AudioCore
import Foundation
import GRDB

/// Notes: fragments of transcripts, grouped by episode.
extension Library {
  /// All notes, the one with the latest clip first. `query`: in the text, the comment, the names of voices, the titles of the episode
  /// and of the show; every word from its beginning, letter case and «ё» do not matter. Empty: all. With a query a note has only the
  /// clips that match.
  public func notes(matching query: String = "") -> AsyncStream<[EpisodeNote]> {
    let words = WordForms.words(in: query).map { Self.fold($0.text) }
    // Signs alone find nothing.
    let isEmpty = words.isEmpty && query.contains { !$0.isWhitespace }
    return stream { isEmpty ? [] : try EpisodeNote.fetch($0, "", [], words) }
  }

  /// `nil`: nothing was saved from this episode.
  public func note(of id: EpisodeID) -> AsyncStream<EpisodeNote?> {
    stream { try EpisodeNote.fetch($0, "WHERE c.episodeID = ?", [id.rawValue]).first }
  }

  /// Text, times, voices come from the phrases of the transcript. `isNew` is `false` when exactly this was saved before.
  /// `nil` when the range holds no letter or the transcript is not there.
  @discardableResult
  public func saveClip(_ range: Range<TextPlace>, of id: EpisodeID) async throws -> (id: Clip.ID, isNew: Bool)? {
    try await pool.write { db in
      let phrases = try Phrase.fetch(db, id, range.lowerBound.phrase...range.upperBound.phrase)
      guard let range = ClipPlace.trimmed(range, in: phrases) else { return nil }
      let inside = phrases.filter { (range.lowerBound.phrase...range.upperBound.phrase).contains($0.number) }
      let text = ClipPlace.text(range, in: inside)
      guard text.contains(where: { $0.isLetter || $0.isNumber }), let first = inside.first, let last = inside.last else { return nil }
      if let old = try Clip.fetch(db, "WHERE c.episodeID = ?", [id.rawValue]).first(where: { $0.marked == range }) {
        return (old.id, false)
      }
      try db.execute(
        sql: """
          INSERT INTO clip (episodeID, text, start, stop, voices, createdAt, title, showTitle, publishedAt, artworkURL,
            firstPhrase, firstOffset, lastPhrase, lastOffset)
          SELECT t.episodeID, ?, ?, ?, ?, ?, COALESCE(e.title, t.title), COALESCE(s.title, t.showTitle), e.publishedAt,
            COALESCE(e.artworkURL, s.artworkURL), ?, ?, ?, ?
          FROM transcript t LEFT JOIN episode e ON e.id = t.episodeID LEFT JOIN show s ON s.id = e.showID WHERE t.episodeID = ?
          """,
        arguments: [
          text, first.start, last.end, Self.voices(db, of: inside, id), Date.now.stored, range.lowerBound.phrase,
          range.lowerBound.offset, range.upperBound.phrase, range.upperBound.offset, id.rawValue,
        ])
      return (Clip.ID(rawValue: db.lastInsertedRowID), true)
    }
  }

  /// Empty or only spaces: takes it away.
  public func setComment(_ comment: String, for id: Clip.ID) async throws {
    let comment = comment.trimmingCharacters(in: .whitespacesAndNewlines)
    try await pool.write {
      try $0.execute(
        sql: "UPDATE clip SET comment = ? WHERE id = ?", arguments: [comment.isEmpty ? nil : comment, id.rawValue])
    }
  }

  public func deleteClip(_ id: Clip.ID) async throws {
    try await pool.write { try $0.execute(sql: "DELETE FROM clip WHERE id = ?", arguments: [id.rawValue]) }
  }

  /// All clips of an episode.
  public func deleteNote(of id: EpisodeID) async throws {
    try await pool.write { try $0.execute(sql: "DELETE FROM clip WHERE episodeID = ?", arguments: [id.rawValue]) }
  }
}

extension Clip {
  /// Of `clip c`, the latest first.
  static func fetch(_ db: Database, _ rest: String, _ arguments: StatementArguments) throws -> [Clip] {
    try Row.fetchAll(db, sql: "SELECT c.* FROM clip c \(rest) ORDER BY c.createdAt DESC, c.id DESC", arguments: arguments)
      .map(Clip.init)
  }

  init(_ row: Row) {
    self.init(
      id: ID(rawValue: row["id"]), episode: EpisodeID(rawValue: row["episodeID"]), text: row["text"], comment: row["comment"],
      start: row["start"], end: row["stop"], voices: row["voices"],
      createdAt: Date(timeIntervalSinceReferenceDate: row["createdAt"]))
    if let phrase = row["firstPhrase"] as Int?, let offset = row["firstOffset"] as Int?, let last = row["lastPhrase"] as Int?,
      let end = row["lastOffset"] as Int?
    {
      let first = TextPlace(phrase: phrase, offset: offset)
      let last = TextPlace(phrase: last, offset: end)
      if first < last { marked = first..<last }
    }
  }
}

extension EpisodeNote {
  static func fetch(
    _ db: Database, _ condition: String, _ arguments: StatementArguments, _ words: [String] = []
  ) throws -> [EpisodeNote] {
    let rows = try Row.fetchAll(
      db,
      sql: """
        SELECT c.*, COALESCE(e.title, c.title) AS nowTitle, COALESCE(s.title, c.showTitle) AS nowShowTitle,
          COALESCE(e.publishedAt, c.publishedAt) AS nowPublishedAt, COALESCE(e.artworkURL, s.artworkURL, c.artworkURL) AS nowArtworkURL,
          COALESCE(t.state = \(TranscriptInfo.State.complete.rawValue), 0) AS hasTranscript
        FROM clip c LEFT JOIN episode e ON e.id = c.episodeID LEFT JOIN show s ON s.id = e.showID
          LEFT JOIN transcript t ON t.episodeID = c.episodeID
        \(condition) ORDER BY c.createdAt DESC, c.id DESC
        """, arguments: arguments)
    var notes: [EpisodeNote] = []
    var places: [EpisodeID: Int] = [:]
    for row in rows {
      let clip = Clip(row)
      let title: String = row["nowTitle"]
      let showTitle: String = row["nowShowTitle"]
      if !words.isEmpty {
        let text = [clip.text, clip.comment, clip.voices, title, showTitle].compactMap { $0 }.joined(separator: "\n")
        let there = WordForms.words(in: Library.fold(text)).map(\.text)
        guard words.allSatisfy({ word in there.contains { $0.hasPrefix(word) } }) else { continue }
      }
      if let place = places[clip.episode] {
        notes[place].clips.append(clip)
      } else {
        places[clip.episode] = notes.count
        notes.append(
          EpisodeNote(
            id: clip.episode, title: title, showTitle: showTitle, publishedAt: Date(stored: row["nowPublishedAt"]),
            artworkURL: URL(stored: row["nowArtworkURL"]), hasTranscript: row["hasTranscript"], clips: [clip]))
      }
    }
    return notes
  }
}
