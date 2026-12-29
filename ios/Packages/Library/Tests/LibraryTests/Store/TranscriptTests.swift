import AudioCore
import Foundation
import GRDB
import Testing

@testable import Library

private let texts = [
  "Привет, это первая фраза.", "Мы говорили о циклах и сборке.", "Да, сборка идёт долго.", "А теперь о другом: люди и звери.",
]

private func phrases(_ texts: [String] = texts, voices: [Int?] = []) -> [Phrase] {
  texts.enumerated().map { index, text in
    Phrase(
      number: 0, start: Double(index) * 10, end: Double(index) * 10 + 9, text: text,
      voice: index < voices.count ? voices[index] : nil)
  }
}

private func place(_ phrase: Int, _ offset: Int) -> TextPlace { TextPlace(phrase: phrase, offset: offset) }

@Suite struct TranscriptTests {
  let test: TestLibrary
  let id = episodeID(1)
  let date = Date(timeIntervalSinceReferenceDate: 1000)
  var library: Library { test.library }

  init() throws { test = try TestLibrary() }

  private func begin(
    _ id: EpisodeID? = nil, _ phrases: [Phrase] = phrases(), language: String = "ru", at date: Date? = nil,
    state: TranscriptInfo.State = .complete
  ) async throws {
    let id = id ?? self.id
    let date = date ?? self.date
    try await library.beginTranscript(TranscriptInfo(id: id, language: language, model: "m", startedAt: date))
    try await library.append(phrases, to: id, startedAt: date, doneUntil: 40, duration: 40)
    try await library.setState(state, ofTranscript: id)
  }

  // MARK: - Schema

  @Test func aDatabaseOfTheFirstVersionKeepsItsData() async throws {
    let directory = test.directory.appending(path: "old")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    do {
      let pool = try DatabasePool(path: directory.appending(path: "library.sqlite").path)
      try Schema.migrator.migrate(pool, upTo: "v1")
      try await pool.write {
        try $0.execute(
          sql: """
            INSERT INTO show (id, firstFeedURL, feedURL, title, author, summary, isSubscribed, etag, lastModified)
              VALUES ('s', 'https://example.com/f', 'https://example.com/f', 'Старый', '', '', 1, 'tag', 'day');
            INSERT INTO episode (id, showID, guid, title, audioURL, chapters, notes)
              VALUES ('e', 's', 'g', 'Выпуск', 'https://example.com/a.mp3', '[]', '');
            INSERT INTO listening VALUES ('e', 100, '[]', 100, 50, 0, 100);
            INSERT INTO queueItem VALUES ('e', 0);
            """)
      }
      try pool.close()
    }
    let library = try Library(directory: directory)
    let show = try #require(await library.shows().current.first)
    #expect(show.title == "Старый")
    #expect(show.validator == nil)
    #expect(await library.queue().current.first?.listedPosition == 100)
    #expect(await library.transcripts().current.isEmpty)
  }

  // MARK: - Transcripts

  @Test func partsAreNumberedAndAnOldOneIsIgnored() async throws {
    try await library.merge(feed([item(1)]), from: mainURL)
    try await library.beginTranscript(TranscriptInfo(id: id, language: "ru", model: "m", startedAt: date))
    try await library.append(Array(phrases()[..<2]), to: id, startedAt: date, doneUntil: 20, duration: 40)
    try await library.append(Array(phrases()[2...]), to: id, startedAt: date, doneUntil: 40, duration: nil)
    try await library.append(phrases(), to: id, startedAt: date + 1, doneUntil: 80, duration: nil)
    #expect(await library.phrases(of: id).current.map(\.number) == [0, 1, 2, 3])
    let info = try #require(await library.transcripts().current.first)
    #expect(info == TranscriptInfo(id: id, language: "ru", model: "m", doneUntil: 40, duration: 40, startedAt: date))
    let row = try #require(await library.transcriptRows().current.first)
    #expect(row.title == "Выпуск 1" && row.showTitle == "Подкаст")
    #expect(row.byteCount == Int64(texts.reduce(0) { $0 + $1.utf8.count }))
  }

  @Test func deletingTakesTheTextTheNamesAndTheIndex() async throws {
    try await library.merge(feed([item(1)]), from: mainURL)
    try await begin()
    try await library.setVoiceName("Умпутун", voice: 1, of: id)
    var values = library.phrases(of: id).makeAsyncIterator()
    #expect(await values.next()?.count == 4)
    try await library.deleteTranscript(id)
    #expect(await values.next() == [])
    #expect(await library.voiceNames(of: id).current.isEmpty)
    #expect(try await library.pool.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM phraseWords") } == 0)
  }

  @Test(.timeLimit(.minutes(1))) func anOpenTranscriptSeesANewName() async throws {
    try await library.merge(feed([item(1)]), from: mainURL)
    try await begin()
    var names = library.voiceNames(of: id).makeAsyncIterator()
    #expect(await names.next() == [:])
    try await library.setVoiceName("Умпутун", voice: 1, of: id)
    #expect(await names.next() == [1: "Умпутун"])
    try await library.setVoiceName("", voice: 1, of: id)
    #expect(await names.next() == [:])
  }

  @Test func voices() async throws {
    try await library.merge(feed([item(1)]), from: mainURL)
    try await begin()
    try await library.setVoiceName(" Умпутун ", voice: 1, of: id)
    let saved = try #require(try await library.saveClip(place(0, 0)..<place(1, 2), of: id))
    try await library.setVoices([0: 1, 1: 2, 2: 2], of: id, startedAt: date + 1)
    #expect(await library.phrases(of: id).current.allSatisfy { $0.voice == nil })
    try await library.setVoices([0: 1, 1: 2, 2: 2], of: id, startedAt: date)
    #expect(await library.phrases(of: id).current.map(\.voice) == [1, 2, 2, nil])
    #expect(await library.voiceNames(of: id).current == [1: "Умпутун"])
    #expect(await library.note(of: id).current?.clips.first { $0.id == saved.id }?.voices == "Умпутун, Голос 2")
    try await library.setVoiceName("", voice: 1, of: id)
    #expect(await library.voiceNames(of: id).current.isEmpty)
  }

  // MARK: - Search

  @Test func theTableOfExamples() async throws {
    struct Table: Decodable {
      struct Case: Decodable {
        var query: String
        var found: [String: [String]]
      }
      var language: String
      var phrases: [String]
      var cases: [Case]
    }
    let table = try contract("transcript-search.json", as: Table.self)
    try await library.merge(feed([item(1)]), from: mainURL)
    try await begin(id, phrases(table.phrases), language: table.language)
    // Another language beside it must not take a word form away.
    try await library.merge(feed([item(2)]), from: url("https://example.com/en"))
    try await begin(episodeID(2, url("https://example.com/en")), phrases(["The mice were running."]), language: "en")
    let all = await library.phrases(of: id).current
    func cut(_ marks: [Range<Int>], _ text: String) -> [String] { marks.map { String(decoding: Array(text.utf16)[$0], as: UTF16.self) } }
    for example in table.cases {
      let hits = await library.phrases(matching: example.query).current
      let found = Dictionary(uniqueKeysWithValues: hits.map { ("\($0.phrase.number)", cut($0.marks, $0.phrase.text)) })
      #expect(found == example.found, "\(example.query)")
      let inside = await Library.marks(of: example.query, language: table.language, in: all)
      #expect(
        Dictionary(uniqueKeysWithValues: inside.map { ("\($0)", cut($1, all[$0].text)) }) == example.found, "\(example.query), inside")
    }
    #expect(await library.phrases(matching: "mouse run").current.first?.marks == [4..<8, 14..<21][...].map { $0 })
  }

  @Test func theNewestEpisodesComeFirst() async throws {
    try await library.merge(feed([item(1), item(2)]), from: mainURL)
    try await begin()
    try await begin(episodeID(2))
    try await library.setVoices([1: 1], of: id, startedAt: date)
    try await library.setVoiceName("Бобук", voice: 1, of: id)
    let hits = await library.phrases(matching: "сборка").current
    #expect(hits.map(\.id.episode) == [episodeID(2), episodeID(2), id, id])
    #expect(hits.map(\.phrase.number) == [1, 2, 1, 2])
    #expect(hits[2].voiceName == "Бобук")
    #expect(await library.phrases(matching: "сборка", limit: 1).current.count == 1)
  }

  // MARK: - Shows

  @Test func whisperCodes() {
    let codes = ["ru-RU": "ru", "ru": "ru", "en-us": "en", "en_GB": "en", "iw": "he", "rus": "ru", "nb-NO": "no", "zh-Hans": "zh"]
    for (language, code) in codes { #expect(WhisperCode.of(language) == code, "\(language)") }
    for language in ["", "xx", "Russian", "-", "tlh"] { #expect(WhisperCode.of(language) == nil, "\(language)") }
  }

  @Test func theLanguageOfAShow() async throws {
    let xml = """
      <rss version="2.0"><channel><title>Подкаст</title><language> ru-RU </language>
      <item><title>1</title><enclosure url="https://example.com/1.mp3" type="audio/mpeg"/></item></channel></rss>
      """
    let show = try await library.merge(FeedParser.parse(Data(xml.utf8)), from: mainURL)
    #expect(try await library.currentSpeech(of: show).feedLanguage == "ru")
    #expect(try await library.currentSpeech(of: show).language == nil)
    let other = try await library.merge(feed([item(2)]), from: url("https://example.com/other"))
    try await library.setSpeechLanguage("en", for: show)
    try await library.setSpeechLanguage("de", for: other)
    #expect(await library.recentSpeechLanguages().current == ["de", "en"])
    try await library.setSpeechLanguage("de", for: show)
    #expect(await library.recentSpeechLanguages().current == ["de"])
  }

  /// A host that calls every feed English, and a text that says otherwise.
  @Test func theLanguageIsTakenFromTheText() async throws {
    var russian = feed("Разговоры о заводах", (1...4).map { item($0) })
    russian.summary = "Как люди делают вещи: заводы, программы и мосты. Новый выпуск каждую субботу."
    russian.language = "en-us"
    let show = try await library.merge(russian, from: mainURL)
    let speech = try await library.currentSpeech(of: show)
    #expect(speech.language == nil && speech.feedLanguage == "en" && speech.used == "ru")
    // The listener knows better, until they give it back.
    try await library.setSpeechLanguage("uk", for: show)
    #expect(try await library.currentSpeech(of: show).used == "uk")
    try await library.resetSpeechLanguage(for: show)
    #expect(try await library.currentSpeech(of: show).used == "ru")
    // The number of the episode and the name of the show are no text.
    var numbered = feed("Радио-Т", (1...15).map { item($0) })
    for index in numbered.episodes.indices { numbered.episodes[index].title = "Радио-Т \(1000 + index)" }
    numbered.summary = "Еженедельные импровизации на хай-тек темы"
    #expect(LanguageGuess.of(numbered) == "ru")
    // Too little text to tell: what the feed says.
    var short = feed("Hi", [])
    #expect(LanguageGuess.of(short) == nil)
    short.language = "de-DE"
    #expect(LanguageGuess.of(short) == "de")
  }

  /// Of these the system knows only some, and is sure of a wrong neighbour for the others.
  @Test(arguments: [
    ("ru", "Подкаст о том, как люди делают вещи: заводы, программы и мосты. Новый выпуск каждую субботу."),
    ("ru", "Разработка и DevOps: Kubernetes, Docker, CI/CD, Terraform, AWS. Говорим про Senior Backend Engineer и Machine Learning, а ещё про карьеру."),
    ("ru", "Тихий час. Полчаса без новостей. Утро без будильника. Письма с дачи. Дождь на полчаса"),
    ("bg", "Подкаст за това как хората правят неща: заводи, програми и мостове. Нов епизод всяка събота."),
    ("uk", "Подкаст про те, як люди роблять речі: заводи, програми та мости. Новий випуск щосуботи."),
    ("be", "Падкаст пра тое, як людзі робяць рэчы: заводы, праграмы і масты. Аўтар і вядоўца чытаюць пра ўсё."),
    ("kk", "Адамдардың заттарды қалай жасайтыны туралы подкаст: зауыттар, бағдарламалар. Ұлы көпірлер мен ұсыныстар."),
    ("uz", "Одамлар қандай қилиб нарсалар ясаши ҳақида подкаст: заводлар, дастурлар ва кўприклар. Кўпроқ маълумот."),
    ("sr", "Подкаст о томе како људи праве ствари: фабрике и мостови. Свака нова епизода ће бити суботом, а већ је ту пета."),
    ("en", "Two friends talk about how everyday things are made: factories, programs and bridges, every Saturday."),
    ("de", "Ein Podcast darüber, wie Menschen Dinge herstellen: Fabriken, Programme und Brücken. Jeden Samstag eine Folge."),
    ("et", "Podcast sellest, kuidas inimesed asju teevad: tehased, programmid ja sillad. Kõik õhtud, uus osa igal laupäeval."),
    ("lv", "Raidījums par to, kā cilvēki izgatavo lietas: rūpnīcas, programmas un tilti. Ņemam līdzi ķieģeļus."),
    ("lt", "Tinklalaidė apie tai, kaip žmonės gamina daiktus: gamyklos, programos ir tiltai. Naujas epizodas kiekvieną šeštadienį, nė minutės tylos."),
    ("az", "İnsanların əşyaları necə hazırladığı haqqında podkast: zavodlar, proqramlar və körpülər."),
    // In doubt the listener is asked.
    (nil, "Podkast o tome kako ljudi prave stvari: fabrike, programi i mostovi. Nova epizoda svake subote."),
    (nil, "Адамдар кантип буюмдарды жасай тургандыгы жөнүндө подкаст: заводдор, программалар жана көпүрөлөр."),
    (nil, "Радио-Т"),
  ] as [(String?, String)])
  func tellsTheLanguage(code: String?, text: String) { #expect(LanguageGuess.of(text) == code) }

  @Test func theAuthorKnowsBetterThanTheText() {
    #expect(LanguageGuess.choose(text: "ru", feed: "en") == "ru" && LanguageGuess.choose(text: "uk", feed: "ru") == "uk")
    #expect(LanguageGuess.choose(text: "id", feed: "tl") == "tl" && LanguageGuess.choose(text: "ru", feed: "uk") == "uk")
    #expect(LanguageGuess.choose(text: nil, feed: "sr") == "sr" && LanguageGuess.choose(text: nil, feed: nil) == nil)
  }

  @Test func newEpisodesNeedNoChosenLanguage() async throws {
    var new = feed("Разговоры о заводах", [item(1)])
    new.summary = "Как люди делают вещи: заводы, программы и мосты. Новый выпуск каждую субботу."
    new.episodes[0].publishedAt = .now + 3600
    let show = try await library.merge(new, from: mainURL)
    try await library.subscribe(show)
    try await library.setTranscribesNew(true, for: show)
    #expect(await library.automaticTranscripts(stored: nil).current.waiting.map(\.id) == [episodeID(1)])
  }

  @Test func newEpisodesToTranscribe() async throws {
    var new = (1...4).map { item($0) }
    let now = Date.now
    for (index, hours) in [-1.0, 1, 2, 3].enumerated() { new[index].publishedAt = now + hours * 3600 }
    let show = try await library.merge(feed(new), from: mainURL)
    try await library.subscribe(show)
    try await library.setTranscribesNew(true, for: show)
    try await library.setSpeechLanguage("ru", for: show)
    #expect(await library.automaticTranscripts(stored: nil).current.waiting.map(\.id) == [2, 3, 4].map { episodeID($0) })
    try await library.setFinished(episodeID(2), true)
    try await begin(episodeID(3))
    #expect(await library.automaticTranscripts(stored: nil).current.waiting.map(\.id) == [episodeID(4)])
    // What the listener deleted does not come back by itself.
    try await library.deleteTranscript(episodeID(3))
    #expect(await library.automaticTranscripts(stored: nil).current.waiting.map(\.id) == [episodeID(4)])
    try await library.setTranscribesNew(false, for: show)
    #expect(await library.automaticTranscripts(stored: nil).current.waiting.isEmpty)
  }

  // MARK: - Notes

  @Test func savesAFragment() async throws {
    try await library.merge(feed([item(1)]), from: mainURL)
    try await begin(id, phrases(voices: [1, 1, 2, 2]))
    let saved = try #require(try await library.saveClip(place(0, 7)..<place(2, 3), of: id))
    #expect(saved.isNew)
    let note = try #require(await library.note(of: id).current)
    #expect(note.title == "Выпуск 1" && note.showTitle == "Подкаст" && note.hasTranscript)
    let clip = try #require(note.clips.first)
    #expect(clip.text == "это первая фраза. Мы говорили о циклах и сборке.\nДа,")
    #expect(clip.start == 0 && clip.end == 29 && clip.voices == "Голос 1, Голос 2")
    #expect(clip.marked == place(0, 8)..<place(2, 3))
    // The same with a space at its beginning, and over the end of the phrase before.
    let again = try await library.saveClip(place(0, 8)..<place(2, 4), of: id)
    #expect(again?.id == saved.id && again?.isNew == false)
    #expect(try await library.saveClip(place(0, 6)..<place(0, 8), of: id) == nil)
    #expect(try await library.saveClip(place(0, 0)..<place(0, 5), of: episodeID(9)) == nil)
    let whole = try #require(try await library.saveClip(place(1, 31)..<place(3, 0), of: id))
    #expect(await library.note(of: id).current?.clips.first { $0.id == whole.id }?.marked == place(2, 0)..<place(2, 22))
  }

  @Test func aClipOutlivesTheTranscriptAndFindsItsPlaceInANewOne() async throws {
    try await library.merge(feed([item(1)]), from: mainURL)
    try await begin()
    let exact = try #require(try await library.saveClip(place(1, 12)..<place(1, 20), of: id))
    let changed = try #require(try await library.saveClip(place(2, 0)..<place(2, 22), of: id))
    let lost = try #require(try await library.saveClip(place(3, 18)..<place(3, 32), of: id))
    func marked(_ id: Clip.ID) async -> Range<TextPlace>? {
      await library.note(of: self.id).current?.clips.first { $0.id == id }?.marked
    }
    try await library.deleteTranscript(id)
    #expect(await library.note(of: id).current?.clips.count == 3)
    #expect(await library.note(of: id).current?.hasTranscript == false)
    #expect(await marked(exact.id) == nil)
    let new = [
      Phrase(number: 0, start: 0, end: 19, text: "Привет. Мы говорили о циклах и о сборке."),
      Phrase(number: 1, start: 20.5, end: 29, text: "Да, та сборка идёт долго."),
      Phrase(number: 2, start: 30, end: 39, text: "Музыка."),
    ]
    try await begin(id, new, at: date + 5)
    #expect(await marked(exact.id) == place(0, 20)..<place(0, 28))
    #expect(await marked(changed.id) == place(1, 0)..<place(1, 25))
    #expect(await marked(lost.id) == nil)
  }

  @Test func notesAreGroupedAndSearched() async throws {
    try await library.merge(feed([item(1), item(2)]), from: mainURL)
    try await begin()
    try await begin(episodeID(2))
    let first = try #require(try await library.saveClip(place(1, 0)..<place(1, 30), of: id))
    try await library.saveClip(place(0, 0)..<place(0, 24), of: episodeID(2))
    let last = try #require(try await library.saveClip(place(3, 0)..<place(3, 32), of: id))
    #expect(await library.notes().current.map(\.id) == [id, episodeID(2)])
    #expect(await library.notes().current.first?.clips.map(\.id) == [last.id, first.id])
    try await library.setComment("  Вернуться ещё раз \n", for: first.id)
    #expect(await library.notes(matching: "ВЕРН еще").current.flatMap(\.clips).map(\.comment) == ["Вернуться ещё раз"])
    #expect(await library.notes(matching: "выпуск 2").current.map(\.id) == [episodeID(2)])
    #expect(await library.notes(matching: "ернуться").current.isEmpty)
    #expect(await library.notes(matching: "\"").current.isEmpty)
    #expect(await library.notes(matching: " ").current.count == 2)
    try await library.setComment(" ", for: first.id)
    #expect(await library.note(of: id).current?.clips.last?.comment == nil)
    try await library.deleteClip(last.id)
    try await library.deleteNote(of: episodeID(2))
    #expect(await library.notes().current.map(\.clips.count) == [1])
    try await library.deleteClip(first.id)
    #expect(await library.note(of: id).current == nil)
  }

  @Test func ticksWakeNoList() async throws {
    try await library.merge(feed([item(1)]), from: mainURL)
    try await begin()
    try await library.saveClip(place(0, 0)..<place(0, 5), of: id)
    let search = library.phrases(matching: "циклы")
    let notes = library.notes()
    let tasks = [Task { for await _ in search {} }, Task { for await _ in notes {} }]
    defer { tasks.forEach { $0.cancel() } }
    try await Task.sleep(for: .milliseconds(300))
    test.statements.clear()
    try await library.pool.write {
      try $0.execute(
        sql: "INSERT INTO listening (episodeID, position, heard, finished, listedPosition) VALUES (?, 0, '[]', 0, 0)",
        arguments: [episodeID(1).rawValue])
    }
    try await Task.sleep(for: .milliseconds(300))
    test.statements.clear()
    for second in 1...3 {
      try await library.pool.write { try $0.execute(sql: "UPDATE listening SET position = ?", arguments: [second]) }
      try await Task.sleep(for: .milliseconds(100))
    }
    #expect(test.statements.containing("phraseWords").isEmpty)
    #expect(test.statements.containing("FROM clip").isEmpty)
  }

  /// A hundred episodes with a thousand phrases each.
  @Test func aLargeLibraryIsSearchedQuickly() async throws {
    let episodes = (0..<100).map { item($0) }
    try await library.merge(feed(episodes), from: mainURL)
    let texts = (0..<1000).map { "Фраза \($0): мы говорили о циклах, сборке и о том, как люди слушают подкасты в дороге." }
    for number in 0..<100 { try await begin(episodeID(number), phrases(texts)) }
    let clock = ContinuousClock()
    for query in ["циклы", "к", "фраза 999"] {
      let time = await clock.measure { _ = await library.phrases(matching: query).current }
      print("search \(query): \(time)")
      #expect(time < .seconds(2))
    }
    let phrases = await library.phrases(of: episodeID(0)).current
    print("inside: \(await clock.measure { _ = await Library.marks(of: "циклы", in: phrases) })")
  }

  /// «Все загруженные выпуски», and a show that is left out of it.
  @Test func whatIsOnThePhoneIsTranscribed() async throws {
    let test = try TestLibrary()
    let library = test.library
    let (now, other) = (Int(Date.now.timeIntervalSinceReferenceDate / 86400), url("https://example.com/other"))
    let show = try await library.merge(feed([item(1, day: now - 3), item(2, day: now - 2), item(3, day: now - 1), item(4, day: now + 1)]), from: mainURL)
    let second = try await library.merge(feed("Другой", [item(7, day: now - 9), item(8, day: now - 8)]), from: other)
    try await library.subscribe(show)
    try await library.setSpeechLanguage("ru", for: show)
    let stored = [episodeID(1), episodeID(2), episodeID(7, other)]
    func waiting(_ stored: [EpisodeID]?) async -> [EpisodeID] { await library.automaticTranscripts(stored: stored.map(Set.init)).current.waiting.map(\.id) }
    // Without a language nobody can begin; also one that is not followed counts.
    #expect(await waiting(stored) == [episodeID(2), episodeID(1)])
    try await library.setSpeechLanguage("en", for: second)
    #expect(await waiting(stored) == [episodeID(2), episodeID(1), episodeID(7, other)])
    #expect(await waiting(nil) == [])

    // New ones of a chosen show come first. Finished ones on the phone count, others do not.
    try await library.setTranscribesNew(true, for: show)
    try await library.setFinished(episodeID(2), true)
    #expect(await waiting(stored) == [episodeID(4), episodeID(2), episodeID(1), episodeID(7, other)])
    try await library.setLeftOut(true, for: show)
    #expect(await waiting(stored) == [episodeID(7, other)])
    #expect(await waiting(nil) == [])
    #expect(try await library.currentSpeech(of: show).goesByItself(all: true) == false)

    // One that was begun waits while no rule wants it.
    try await library.beginTranscript(TranscriptInfo(id: episodeID(7, other), language: "en", model: "m", isAutomatic: true))
    #expect(await library.automaticTranscripts(stored: Set(stored)).current.begun == [episodeID(7, other)])
    #expect(await library.automaticTranscripts(stored: nil).current.begun == [])
    // Chosen again, it is not left out any more.
    try await library.setTranscribesNew(true, for: show)
    #expect(await waiting(nil) == [episodeID(4)])
    #expect(await library.speeches().current[show]?.goesByItself(all: false) == true)
  }

}
