import AudioCore
import Foundation
import Testing

@testable import Library

private let day = Date(timeIntervalSinceReferenceDate: 700_000_000.123)

/// A library with everything a file can hold: two shows, of which one is only listened to.
private func filled() async throws -> TestLibrary {
  let test = try TestLibrary()
  let library = test.library
  var main = feed("Радио & \"Т\"", [item(1), item(2), item(3), item(4)])
  main.language = "ru"
  let show = try await library.merge(main, from: mainURL)
  try await library.subscribe(show)
  try await library.setEndRule(.newest, for: show)
  try await library.setAutoDownload(.always, for: show)
  try await library.setSpeechLanguage("ru", for: show)
  try await library.setSpeed(ShowSpeed(rate: 1.3, pitch: 1.5), for: show)
  try await library.merge(feed("Другой", [item(9, audio: "https://cdn.example.com/other.mp3")]), from: secondURL)
  try await library.setDeclinesSpeed(true, for: ShowID(feedURL: secondURL))

  let heard = [HeardRange(from: 0, to: 100), HeardRange(from: 200, to: 300)]
  let sessions = [
    ListeningSegment(startedAt: day, from: 0, to: 100.25), ListeningSegment(startedAt: day + 5000, from: 200, to: 300),
  ]
  try await library.listening.save(
    ListeningState(position: 300, flag: 900, segments: sessions, heard: heard, furthest: 900), for: episodeID(1))
  try await library.updateListedPosition(of: episodeID(1))
  try await library.setFinished(episodeID(2), true)
  try await library.listening.save(
    ListeningState(position: 50, segments: [ListeningSegment(startedAt: day, from: 0, to: 50)], heard: [HeardRange(from: 0, to: 50)]),
    for: episodeID(9, secondURL))
  try await library.enqueue(episodeID(3))
  try await library.enqueue(episodeID(9, secondURL))
  try await library.setSaved(episodeID(4), true, at: day)

  // Signs that end a line for some readers.
  let phrases = [
    Phrase(number: 0, start: 0, end: 4, text: "Мы говорили о\u{2028}циклах.", voice: 1), Phrase(number: 1, start: 5, end: 9, text: "Да & нет <вот>", voice: 2),
  ]
  try await library.beginTranscript(TranscriptInfo(id: episodeID(1), language: "ru", model: "small", startedAt: day))
  try await library.append(phrases, to: episodeID(1), startedAt: day, doneUntil: 9, duration: 10)
  try await library.setState(.complete, ofTranscript: episodeID(1))
  try await library.setVoiceName("Умпутун", voice: 1, of: episodeID(1))
  let clip = try #require(try await library.saveClip(TextPlace(phrase: 1, offset: 0)..<TextPlace(phrase: 1, offset: 8), of: episodeID(1)))
  try await library.setComment("Мой текст", for: clip.id)
  try await library.updateSettings { ($0.rate, $0.pitch, $0.appearance, $0.accent) = (1.5, -1, "dark", "green") }
  return test
}

private let secondURL = url("https://other.example.com/feed?a=1&b=2")

private func file(_ test: TestLibrary, _ name: String) -> URL { test.directory.appending(path: name) }

private func backup(of test: TestLibrary) async throws -> Backup {
  let file = file(test, "all.kotcast")
  try await test.library.exportBackup(to: file)
  guard case .backup(let backup) = try await TransferFile.read(Data(contentsOf: file)) else { throw TransferError.unknownFormat }
  return backup
}

@Suite struct TransferTests {
  @Test func anEmptyLibraryBecomesTheSame() async throws {
    let old = try await filled()
    let new = try TestLibrary()
    let backup = try await backup(of: old)
    #expect(backup.skipped == 0)
    let result = try await new.library.add(backup)
    #expect(result.wasEmpty)
    #expect((result.shows, result.listened, result.queued, result.notes) == (1, 3, 2, 1))
    #expect(result.saved == [episodeID(4)])
    #expect(result.transcripts.map(\.id) == [episodeID(1)])
    #expect(backup.settings?.rate == 1.5)
    #expect(backup.settings?.appearance == "dark")
    #expect(backup.settings?.accent == "green")

    let library = new.library
    let show = try #require(await library.shows().current.first)
    #expect(show.title == "Радио & \"Т\"")
    #expect((show.endRule, show.autoDownload) == (.newest, .always))
    #expect(show.speed == ShowSpeed(rate: 1.3, pitch: 1.5) && !show.declinesSpeed)
    #expect(backup.settings?.pitch == -1)
    let speeds = await library.speedShows().current
    #expect(speeds.map(\.title) == ["Другой", "Радио & \"Т\""] && speeds[0].speed == nil)
    #expect(try await library.currentSpeech(of: show.id).language == "ru")
    #expect(await library.queue().current.map(\.id) == [episodeID(3), episodeID(9, secondURL)])
    let (before, after) = (try await old.library.listening.load(episodeID(1)), try await library.listening.load(episodeID(1)))
    #expect(after?.position == 300 && after?.flag == 900 && after?.heard == before?.heard)
    #expect(after?.segments.map(\.to) == [100.25, 300])
    #expect(await library.row(episodeID(2)).current?.isFinished == true)
    #expect(await library.row(episodeID(1)).current?.listedPosition == 300)
    #expect(await library.phrases(of: episodeID(1)).current == (await old.library.phrases(of: episodeID(1)).current))
    #expect(await library.voiceNames(of: episodeID(1)).current == [1: "Умпутун"])
    #expect(await library.phrases(matching: "цикл").current.count == 1)
    let clip = try #require(await library.note(of: episodeID(1)).current?.clips.first)
    #expect(clip.comment == "Мой текст" && clip.text == "Да & нет")
    #expect(clip.marked == TextPlace(phrase: 1, offset: 0)..<TextPlace(phrase: 1, offset: 8))

    // The feed finds the episodes again and adds the others.
    try await library.merge(feed("Новое имя", (1...6).map { item($0) }), from: mainURL)
    #expect(await library.episodes(of: show.id).current.count == 6)
    #expect(await library.shows().current.map(\.title) == ["Новое имя"])
  }

  /// The steps of the buttons go to another phone; a file without them, or with a number that is none of the choices, does no harm.
  @Test func theStepsOfAFile() async throws {
    let test = try TestLibrary()
    try await test.library.updateSettings { $0.skipSteps = SkipSteps(back: 10, forward: 45) }
    var settings = AppSettings()
    settings.takeSteps(from: try #require(try await backup(of: test).settings))
    #expect(settings.skipSteps == SkipSteps(back: 10, forward: 45))
    #expect(try Library(directory: test.directory).currentSettings().skipSteps == SkipSteps(back: 10, forward: 45))

    for (line, steps) in [
      (#"{"type":"settings","rate":1.5}"#, SkipSteps(back: 10, forward: 45)),
      (#"{"type":"settings","skipForward":31}"#, SkipSteps(back: 10, forward: 30)),
      (#"{"type":"settings","skipBack":"x"}"#, SkipSteps(back: 10, forward: 30)),
    ] {
      let text = #"{"format":"kotcast","version":1,"createdAt":"2026-12-25T08:00:00.000Z"}"# + "\n" + line + "\n"
      guard case .backup(let backup) = try await TransferFile.read(Data(text.utf8)) else { throw TransferError.unknownFormat }
      settings.takeSteps(from: backup.settings ?? Backup.Settings())
      #expect(settings.skipSteps == steps, "\(line)")
    }
  }

  @Test func theSoundOfAFile() async throws {
    let test = try TestLibrary()
    let plain = try #require(try await backup(of: test).settings)
    #expect((plain.equalizer, plain.deesser) == ("off", "off") && plain.equalizerGains == nil)

    try await test.library.updateSettings { ($0.equalizer, $0.equalizerGains, $0.deesser) = (.manual, [-12, -3.5, 0, 1, 2, 12], .strong) }
    let file = try #require(try await backup(of: test).settings)
    var settings = AppSettings()
    settings.takeSound(from: file)
    #expect(settings == (try test.library.currentSettings()))

    // Of an older version, and one that this version does not understand: what was there stays.
    let before = settings
    for line in [
      #"{"type":"settings","rate":1.5}"#,
      #"{"type":"settings","equalizer":"concertHall","equalizerGains":[1,2,3],"deesser":"loud"}"#,
      #"{"type":"settings","equalizerGains":[0,0,0,0,0,13]}"#,
    ] {
      let text = #"{"format":"kotcast","version":1,"createdAt":"2026-12-25T08:00:00.000Z"}"# + "\n" + line + "\n"
      guard case .backup(let backup) = try await TransferFile.read(Data(text.utf8)) else { throw TransferError.unknownFormat }
      #expect(backup.skipped == 0)
      settings.takeSound(from: try #require(backup.settings))
      #expect(settings == before, "\(line)")
    }
  }

  @Test func aSecondTimeChangesNothing() async throws {
    let test = try await filled()
    let backup = try await backup(of: test)
    let before = try await test.library.listening.load(episodeID(1))
    let result = try await test.library.add(backup)
    #expect(result.isNothing)
    #expect(!result.wasEmpty)
    #expect(try await test.library.listening.load(episodeID(1)) == before)
  }

  @Test func twoHistoriesBecomeOne() async throws {
    let old = try await filled()
    let test = try TestLibrary()
    try await test.library.merge(feed([item(1)]), from: mainURL)
    // Later than one stretch of the file, before the other.
    try await test.library.listening.save(
      ListeningState(
        position: 150, segments: [ListeningSegment(startedAt: day + 100, from: 90, to: 150)], heard: [HeardRange(from: 90, to: 150)]),
      for: episodeID(1))
    _ = try await test.library.add(try await backup(of: old))
    let state = try #require(try await test.library.listening.load(episodeID(1)))
    #expect(state.segments.map(\.from) == [0, 90, 200])
    #expect(state.heard == [HeardRange(from: 0, to: 150), HeardRange(from: 200, to: 300)])
    #expect(state.position == 300)
    // And the player goes on writing after them.
    var next = state
    next.segments.append(ListeningSegment(startedAt: day + 9000, from: 300, to: 310))
    try await test.library.listening.save(next, for: episodeID(1))
    #expect(try await test.library.listening.load(episodeID(1))?.segments.count == 4)
  }

  @Test func theOpenEpisodeAndATranscriptThatIsThereStay() async throws {
    let old = try await filled()
    let test = try TestLibrary()
    try await test.library.merge(feed([item(1)]), from: mainURL)
    try await test.library.beginTranscript(TranscriptInfo(id: episodeID(1), language: "en", model: "m", startedAt: day))
    let result = try await test.library.add(try await backup(of: old), playing: episodeID(1))
    #expect(result.transcripts.isEmpty)
    #expect(try await test.library.listening.load(episodeID(1)) == nil)
    #expect(await test.library.transcripts().current.map(\.language) == ["en"])
  }

  /// Known here by another address: the episodes have other ids.
  @Test func aShowThatHasMovedIsKnownAgain() async throws {
    let old = try await filled()
    let test = try TestLibrary()
    let first = url("https://old.example.com/feed")
    var moved = feed([item(1)])
    moved.selfURL = mainURL
    try await test.library.merge(moved, from: first)
    _ = try await test.library.add(try await backup(of: old))
    #expect(await test.library.shows().current.count == 1)
    #expect(await test.library.row(episodeID(1, first)).current?.listedPosition == 300)
  }

  @Test func historyAsATable() async throws {
    let old = try await filled()
    let file = file(old, "history.csv")
    try await old.library.exportHistory(to: file)
    let data = try Data(contentsOf: file)
    let text = String(decoding: data, as: UTF8.self)
    #expect(text.contains("\"Радио & \"\"Т\"\"\""))
    guard case .backup(let backup) = try await TransferFile.read(data) else { return #expect(Bool(false)) }
    #expect(backup.skipped == 0)
    let again = try await old.library.add(backup)
    #expect(again.isNothing)

    let new = try TestLibrary()
    let result = try await new.library.add(backup)
    #expect((result.shows, result.listened) == (0, 3))
    let state = try #require(try await new.library.listening.load(episodeID(1)))
    #expect(state.position == 300 && state.segments.map(\.to) == [100.25, 300])
    #expect(await new.library.row(episodeID(2)).current?.isFinished == true)
  }

  @Test func aTableSavedByAnotherProgram() throws {
    let text = """
      feed_url;guid;audio_url;episode;from_seconds;to_seconds;listened_at;finished
      https://a.example/f;g1;https://a.example/1.mp3;"Один; ""два""\n три";1,5;20;2026-12-01T10:00:00Z;0
      ftp://a.example/f;g2;https://a.example/2.mp3;;;;;1

      """
    let backup = try HistoryCSV.read(text)
    #expect(backup.skipped == 1)
    #expect(backup.episodes.map(\.title) == ["Один; \"два\"\n три"])
    #expect(backup.episodes.first?.listening?.sessions.map(\.from) == [1.5])
    #expect(throws: TransferError.unknownFormat) { try HistoryCSV.read("просто текст") }
  }

  @Test func subscriptions() async throws {
    let test = try await filled()
    let file = file(test, "a.opml")
    try await test.library.exportSubscriptions(to: file)
    #expect(try await TransferFile.read(Data(contentsOf: file)) == .subscriptions([OPML.Feed(title: "Радио & \"Т\"", url: mainURL.absoluteString)]))

    let other = """
      <?xml version="1.0"?><opml version="1.0"><body><outline text="feeds">
      <outline type="rss" text="Q&A" XMLURL="https://a.example/f?x=1&amp;y=2"/><outline text="b" xmlUrl="https://b.example"/>
      <outline text="b снова" xmlUrl="https://b.example"/></outline></body></opml>
      """
    let feeds = [OPML.Feed(title: "Q&A", url: "https://a.example/f?x=1&y=2"), OPML.Feed(title: "b", url: "https://b.example")]
    #expect(try await TransferFile.read(Data(other.utf8)) == .subscriptions(feeds))
  }

  @Test func filesThatAreNotOurs() async throws {
    func error(_ text: String) async -> TransferError? {
      do { _ = try await TransferFile.read(Data(text.utf8)) } catch { return error as? TransferError }
      return nil
    }
    #expect(await error("") == .unknownFormat)
    #expect(await error("<html></html>") == .unknownFormat)
    #expect(await error("<opml><body/></opml>") == .empty)
    #expect(await error("{\"a\": 1}") == .unknownFormat)
    #expect(await error("{\"format\":\"kotcast\",\"version\":2,\"createdAt\":\"2027-01-01T00:00:00Z\"}") == .tooNew)
    #expect(await error("{\"format\":\"kotcast\",\"version\":1,\"createdAt\":\"2027-01-01T00:00:00Z\"}\n") == .empty)
    let cut = """
      {"format":"kotcast","version":1,"createdAt":"2027-01-01T00:00:00Z"}
      {"type":"later","x":1}
      {"type":"show","feed":"https://a.example/f","title":"A"}
      {"type":"episode","feed":"https://a.exa
      """
    guard case .backup(let backup) = try await TransferFile.read(Data(cut.utf8)) else { return #expect(Bool(false)) }
    #expect((backup.shows.count, backup.skipped) == (1, 1))
  }

  @Test func texts() async throws {
    let test = try await filled()
    let folder = file(test, "Расшифровки")
    let files = try await test.library.exportTranscripts(to: folder)
    #expect(files.map(\.lastPathComponent) == ["Радио & Т – Выпуск 1.vtt"])
    let vtt = try String(contentsOf: files[0], encoding: .utf8)
    #expect(vtt.hasPrefix("WEBVTT\n"))
    #expect(vtt.contains("00:00:05.000 --> 00:00:09.000\n<v Голос 2>Да &amp; нет &lt;вот&gt;\n\n"))
    let plain = try #require(try await test.library.exportTranscript(of: episodeID(1), to: folder))
    #expect(try String(contentsOf: plain, encoding: .utf8).contains("0:05 · Голос 2\nДа & нет <вот>"))
    #expect(try await test.library.exportTranscript(of: episodeID(2), to: folder) == nil)
    let notes = file(test, "n.md")
    try await test.library.exportNotes(to: notes)
    #expect(try String(contentsOf: notes, encoding: .utf8).contains("**0:05 · Голос 2**\n\n> Да & нет\n\nМой текст\n"))
  }
}
