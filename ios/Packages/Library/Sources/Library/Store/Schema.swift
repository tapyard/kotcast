import Foundation
import GRDB

/// Strict tables: a column always holds what its type says, so reading a row cannot trap. Dates are seconds since the reference
/// date, which come back exactly as they were.
enum Schema {
  static var migrator: DatabaseMigrator {
    var migrator = DatabaseMigrator()
    migrator.registerMigration("v1") { try $0.execute(sql: v1) }
    migrator.registerMigration("v2-library") { try $0.execute(sql: v2Library) }
    migrator.registerMigration("v3-storage") { try $0.execute(sql: v3Storage) }
    migrator.registerMigration("v4-transcripts") { try $0.execute(sql: v4) }
    migrator.registerMigration("v5-language") { try $0.execute(sql: v5Language) }
    migrator.registerMigration("v6-many") { try $0.execute(sql: v6Many) }
    migrator.registerMigration("v7-automatic") { try $0.execute(sql: "ALTER TABLE showSpeech ADD COLUMN isLeftOut INTEGER NOT NULL DEFAULT 0") }
    migrator.registerMigration("v8-server") { try $0.execute(sql: v8Server) }
    // «Загрузить», «Продолжить загрузку»: asked for until the load is stopped, also after another start of the app.
    migrator.registerMigration("v9-asked") { try $0.execute(sql: "ALTER TABLE download ADD COLUMN isAsked INTEGER NOT NULL DEFAULT 0") }
    migrator.registerMigration("v10-speed") { try $0.execute(sql: v10Speed) }
    return migrator
  }

  private static let v1 = """
    CREATE TABLE show (
      id TEXT PRIMARY KEY NOT NULL,
      firstFeedURL TEXT NOT NULL,
      feedURL TEXT NOT NULL,
      archiveURL TEXT,
      title TEXT NOT NULL,
      author TEXT NOT NULL,
      summary TEXT NOT NULL,
      artworkURL TEXT,
      siteURL TEXT,
      isSubscribed INTEGER NOT NULL DEFAULT 0,
      endRule INTEGER,
      refreshedAt REAL,
      archiveLoadedAt REAL,
      etag TEXT,
      lastModified TEXT
    ) STRICT;

    -- Every address a show is known by, and its podcast:guid.
    CREATE TABLE feedAddress (
      key TEXT PRIMARY KEY NOT NULL,
      showID TEXT NOT NULL REFERENCES show(id) ON DELETE CASCADE
    ) STRICT;

    -- `notes` is last: lists do not read it, and it is long.
    CREATE TABLE episode (
      id TEXT PRIMARY KEY NOT NULL,
      showID TEXT NOT NULL REFERENCES show(id) ON DELETE CASCADE,
      guid TEXT NOT NULL,
      title TEXT NOT NULL,
      audioURL TEXT NOT NULL,
      byteCount INTEGER,
      mimeType TEXT,
      publishedAt REAL,
      feedOrder INTEGER,
      duration REAL,
      learnedDuration REAL,
      artworkURL TEXT,
      isGone INTEGER NOT NULL DEFAULT 0,
      isInOtherFeed INTEGER NOT NULL DEFAULT 0,
      chaptersURL TEXT,
      chapters TEXT NOT NULL,
      ownChapters TEXT,
      notes TEXT NOT NULL
    ) STRICT;
    CREATE INDEX episodeOfShow ON episode(showID, publishedAt);
    CREATE INDEX episodeByDate ON episode(publishedAt);
    CREATE INDEX episodeByGUID ON episode(guid);

    -- No reference to `episode`: what was heard is kept, whatever is known of the episode.
    CREATE TABLE listening (
      episodeID TEXT PRIMARY KEY NOT NULL,
      position REAL NOT NULL,
      heard TEXT NOT NULL,
      furthest REAL,
      flag REAL,
      finished INTEGER NOT NULL,
      listedPosition REAL NOT NULL
    ) STRICT;

    CREATE TABLE segment (
      episodeID TEXT NOT NULL REFERENCES listening(episodeID) ON DELETE CASCADE,
      number INTEGER NOT NULL,
      startedAt REAL NOT NULL,
      start REAL NOT NULL,
      stop REAL NOT NULL,
      PRIMARY KEY (episodeID, number)
    ) STRICT, WITHOUT ROWID;

    CREATE TABLE queueItem (
      episodeID TEXT PRIMARY KEY NOT NULL REFERENCES episode(id) ON DELETE CASCADE,
      place INTEGER NOT NULL
    ) STRICT;

    CREATE TABLE setting (key TEXT PRIMARY KEY NOT NULL, value TEXT NOT NULL) STRICT;
    """

  private static let v4 = """
    -- No reference to `episode` here and in `clip`: they outlive it. The titles are for an episode that is gone.
    CREATE TABLE transcript (
      episodeID TEXT PRIMARY KEY NOT NULL,
      language TEXT NOT NULL,
      model TEXT NOT NULL,
      state INTEGER NOT NULL,
      doneUntil REAL NOT NULL,
      duration REAL,
      isAutomatic INTEGER NOT NULL,
      startedAt REAL NOT NULL,
      voicesDone INTEGER NOT NULL DEFAULT 0,
      title TEXT NOT NULL,
      showTitle TEXT NOT NULL
    ) STRICT;

    CREATE TABLE phrase (
      id INTEGER PRIMARY KEY NOT NULL,
      episodeID TEXT NOT NULL REFERENCES transcript(episodeID) ON DELETE CASCADE,
      number INTEGER NOT NULL,
      start REAL NOT NULL,
      stop REAL NOT NULL,
      text TEXT NOT NULL,
      voice INTEGER,
      UNIQUE (episodeID, number)
    ) STRICT;

    -- `rowid` is `phrase.id`. Both columns hold what `WordForms` makes of the text.
    CREATE VIRTUAL TABLE phraseWords USING fts5(word, lemma, tokenize = "unicode61 remove_diacritics 0");
    CREATE TRIGGER phraseDeleted AFTER DELETE ON phrase BEGIN DELETE FROM phraseWords WHERE rowid = old.id; END;

    CREATE TABLE voiceName (
      episodeID TEXT NOT NULL REFERENCES transcript(episodeID) ON DELETE CASCADE,
      voice INTEGER NOT NULL,
      name TEXT NOT NULL,
      PRIMARY KEY (episodeID, voice)
    ) STRICT, WITHOUT ROWID;

    -- Deleted by the listener: not to be made again by itself.
    CREATE TABLE unwantedTranscript (episodeID TEXT PRIMARY KEY NOT NULL) STRICT;

    -- The four last: the place in the transcript that is there now, or nothing.
    CREATE TABLE clip (
      id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
      episodeID TEXT NOT NULL,
      text TEXT NOT NULL,
      comment TEXT,
      start REAL NOT NULL,
      stop REAL NOT NULL,
      voices TEXT,
      createdAt REAL NOT NULL,
      title TEXT NOT NULL,
      showTitle TEXT NOT NULL,
      publishedAt REAL,
      artworkURL TEXT,
      firstPhrase INTEGER,
      firstOffset INTEGER,
      lastPhrase INTEGER,
      lastOffset INTEGER
    ) STRICT;
    CREATE INDEX clipOfEpisode ON clip(episodeID);

    CREATE TABLE showSpeech (
      showID TEXT PRIMARY KEY NOT NULL REFERENCES show(id) ON DELETE CASCADE,
      language TEXT,
      chosenAt REAL,
      feedLanguage TEXT,
      transcribesNewSince REAL
    ) STRICT;

    -- The language of the feed is new: every feed is to come as a whole once more, not as «not modified».
    UPDATE show SET etag = NULL, lastModified = NULL;
    """

  /// Audiobookshelf. `serverLibrary` and `serverItem`: the lists as they were last seen, `content` is `ServerItem`. `serverPlace`: how far the
  /// listener is, here or elsewhere, whatever is later; `episode` is empty for a book. `serverSession`: what the server has yet to hear of.
  /// `book`: the show of a book that was opened. `partID`: the file where the listener is, which stands for the book in the queue and the lists.
  private static let v8Server = """
    CREATE TABLE serverLibrary (
      id TEXT PRIMARY KEY NOT NULL,
      place INTEGER NOT NULL,
      name TEXT NOT NULL,
      kind TEXT NOT NULL
    ) STRICT;

    CREATE TABLE serverItem (
      id TEXT PRIMARY KEY NOT NULL,
      libraryID TEXT NOT NULL,
      content TEXT NOT NULL
    ) STRICT;
    CREATE INDEX serverItemOfLibrary ON serverItem(libraryID);

    CREATE TABLE serverPlace (
      item TEXT NOT NULL,
      episode TEXT NOT NULL,
      position REAL NOT NULL,
      duration REAL NOT NULL,
      isFinished INTEGER NOT NULL,
      isHidden INTEGER NOT NULL,
      updatedAt REAL NOT NULL,
      PRIMARY KEY (item, episode)
    ) STRICT, WITHOUT ROWID;

    CREATE TABLE serverSession (
      id TEXT PRIMARY KEY NOT NULL,
      updatedAt REAL NOT NULL,
      content TEXT NOT NULL
    ) STRICT;

    CREATE TABLE book (
      showID TEXT PRIMARY KEY NOT NULL REFERENCES show(id) ON DELETE CASCADE,
      item TEXT NOT NULL UNIQUE,
      partID TEXT NOT NULL,
      count INTEGER NOT NULL,
      duration REAL NOT NULL,
      year TEXT,
      content TEXT NOT NULL
    ) STRICT;

    CREATE TABLE bookPart (
      episodeID TEXT PRIMARY KEY NOT NULL REFERENCES episode(id) ON DELETE CASCADE,
      showID TEXT NOT NULL REFERENCES book(showID) ON DELETE CASCADE,
      number INTEGER NOT NULL,
      start REAL NOT NULL
    ) STRICT;
    CREATE INDEX bookPartOfShow ON bookPart(showID, number);
    """

  /// What `LanguageGuess` makes of the feed. Every feed is to come as a whole once more, not as «not modified».
  private static let v5Language = """
    ALTER TABLE showSpeech ADD COLUMN detectedLanguage TEXT;
    UPDATE show SET etag = NULL, lastModified = NULL;
    """

  /// «Сохранить». A table of its own: a column of `episode` would lie behind its long notes, which lists do not read.
  private static let v2Library = """
    CREATE TABLE savedEpisode (
      episodeID TEXT PRIMARY KEY NOT NULL REFERENCES episode(id) ON DELETE CASCADE,
      savedAt REAL NOT NULL
    ) STRICT;
    """

  /// What is remembered of the audio of an episode, also when it is gone. No reference to `episode`, as in `listening`.
  /// `finishedAt`: when it was first seen that the episode is finished while its audio is here. `isCleared`: 1 by the listener,
  /// 2 by the app, to make room.
  /// «Загрузить выпуски». `kept`: 1 until it is heard, 2 also after that (it was heard before). `place`: in the order they load, until the
  /// load is stopped; what is complete on disk is not asked for again.
  private static let v6Many = """
    ALTER TABLE download ADD COLUMN kept INTEGER NOT NULL DEFAULT 0;
    ALTER TABLE download ADD COLUMN place INTEGER;
    """

  private static let v3Storage = """
    ALTER TABLE show ADD COLUMN autoDownload INTEGER;

    CREATE TABLE download (
      episodeID TEXT PRIMARY KEY NOT NULL,
      isAutomatic INTEGER NOT NULL,
      addedAt REAL NOT NULL,
      finishedAt REAL,
      isCleared INTEGER NOT NULL DEFAULT 0
    ) STRICT;
    """

  /// The speed and the pitch of a show, and «Больше не спрашивать».
  private static let v10Speed = """
    ALTER TABLE show ADD COLUMN rate REAL;
    ALTER TABLE show ADD COLUMN pitch REAL;
    ALTER TABLE show ADD COLUMN declinesSpeed INTEGER NOT NULL DEFAULT 0;
    """
}

extension Date {
  var stored: Double { timeIntervalSinceReferenceDate }

  init?(stored: Double?) {
    guard let stored else { return nil }
    self.init(timeIntervalSinceReferenceDate: stored)
  }
}

extension URL {
  init?(stored: String?) {
    guard let stored else { return nil }
    self.init(string: stored)
  }
}

enum JSON {
  static func text(_ value: some Encodable) throws -> String {
    String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
  }

  static func value<Value: Decodable>(_ text: String) throws -> Value {
    try JSONDecoder().decode(Value.self, from: Data(text.utf8))
  }
}
