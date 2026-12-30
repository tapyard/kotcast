#if DEBUG
  import AudioCore
  import Foundation
  import Library
  import Synchronization
  import os

  private let demoLog = Logger(subsystem: "com.tapyard.kotcast", category: "demo")

  /// `-demo`: the whole app over a folder made by `scripts/demo.sh`, the same at every start: its library is made anew each time.
  @MainActor struct Demo {
    private struct State: Decodable {
      struct Stretch: Decodable {
        var at: TimeInterval
        var from: TimeInterval
        var to: TimeInterval
      }
      struct Listening: Decodable {
        var id: String
        var position: TimeInterval
        var finished: Bool
        var segments: [Stretch]
      }
      /// Feeds, in the order of their first letters in the ids of the episodes.
      var follow: [URL]
      var last: String
      var queue: [String]
      var listening: [Listening]
      /// Shares of the file.
      var stored: [String: [[Double]]]
      /// Of the pictures with real podcasts: made by `TranscriptTrial`, by the ids of the episodes.
      var transcripts: [String: String]?
      var voices: [String: [Int: String]]?
      var clips: [Clip]?
      /// `gb20`
      var limit: String?
      struct Clip: Decodable {
        var id: String
        var first, last: Int
        var comment: String?
      }
    }

    /// `-demo-background`: the app does not hear that it is in front, as in a start by the system that makes a window.
    static let isInBackground = CommandLine.arguments.contains("-demo-background")

    private static let welcomes = CommandLine.arguments.contains("-demo-welcome")

    private let folder: URL
    private let isStale: Bool
    private let isEmpty: Bool
    private let isSilent: Bool
    private let path: NetworkPath
    /// The audio comes to its head and no further, as from a host that the home network silences.
    private let isServerSilent: Bool
    private let places: [String]
    /// `-app-run` comes in by the same door.
    private let run: AppRun?
    /// `-demo-ready <file>`: written when all of `-demo-open` is done. For the UI tests, which must not guess how long that takes.
    private let readyFile: URL?
    /// `-demo-server`, or a place that needs it: a server of audiobooks is entered; `-demo-server expired`: a login is needed.
    private let server: ServerAccount.State
    /// Not that of the Keychain.
    private final class Key { var text: String? }

    init?(_ arguments: [String]) {
      run = AppRun(arguments)
      guard run != nil || arguments.contains("-demo") || arguments.contains("-demo-empty") || arguments.contains("-demo-welcome") else { return nil }
      func value(_ name: String) -> String? {
        arguments.firstIndex(of: name).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
      }
      folder = value("-demo-folder").map { URL(filePath: $0) } ?? .documentsDirectory.appending(path: "demo")
      isServerSilent = value("-demo-net") == "silent"
      readyFile = value("-demo-ready").map { URL(filePath: $0) }
      isStale = arguments.contains("-demo-stale")
      // `-demo-welcome`: a new listener, who is welcomed; `-demo-empty` goes past that.
      isEmpty = arguments.contains("-demo-empty") || arguments.contains("-demo-welcome")
      isSilent = !arguments.contains("-demo-sound")
      places = value("-demo-open")?.split(separator: ",").map(String.init) ?? []
      let needsServer = places.contains { ($0.hasPrefix("server") && $0 != "server-login") || $0.hasPrefix("book") }
      server =
        places.contains("server-expired") || value("-demo-server") == "expired"
        ? .needsLogin : needsServer || arguments.contains("-demo-server") ? .ready : .none
      path =
        switch value("-demo-net") {
        case "none": NetworkPath(isSatisfied: false)
        case "cellular": NetworkPath(isSatisfied: true, interfaces: ["cellular"])
        default: NetworkPath(isSatisfied: true, interfaces: ["wifi"])
        }
    }

    func makeApp() async throws -> AppModel {
      if let run { return try run.makeApp() }
      let place = URL.applicationSupportDirectory.appending(path: "KotcastDemo")
      // `-demo-again`: another start of the app over what the last one has left.
      let isAgain = CommandLine.arguments.contains("-demo-again")
      if !isAgain, FileManager.default.fileExists(atPath: place.path) { try FileManager.default.removeItem(at: place) }
      let transport = try FolderTransport(folder)
      if !isEmpty, !isAgain { try await seed(place, transport) }
      let key = Key()
      if server == .ready { key.text = DemoServer.key }
      if CommandLine.arguments.contains("-demo-live") { return try AppModel(folder: place, baseVolume: isSilent ? 0 : 1, mayWelcome: Self.welcomes) }
      transport.setOnline(path.isSatisfied)
      transport.setSilent(isServerSilent)
      return try AppModel(
        folder: place, transport: transport, status: FixedNetwork(path: path), baseVolume: isSilent ? 0 : 1, mayWelcome: Self.welcomes,
        serverKey: ({ key.text }, { key.text = $0 }))
    }

    /// `-demo-open player,queue`: goes there one after another, as a finger would; the names are in this function. `play` plays the
    /// episode of the last time.
    func open(in app: AppModel) async {
      if let run { return await run.start() }
      defer { if let readyFile { try? Data().write(to: readyFile) } }
      guard !places.isEmpty else { return }
      var shows: [Show] = []
      for await all in app.library.shows() {
        shows = all
        break
      }
      let router = app.router
      let sound = app.playback.item
      for place in places {
        switch place {
        case "podcasts": router.select(.podcasts)
        case "library": router.select(.library)
        case "calendar": app.playback.change { $0.showsCalendar = true }
        case "saved": router.push(.saved)
        case "recent": router.push(.recent)
        case "downloaded": router.push(.downloaded)
        case "save": if let sound { app.toggleSaved(sound.id, isSaved: false) }
        // Without the keyboard, whose look depends on the simulator.
        case "search":
          router.openSearch()
          router.search?.isTyping = false
        case "search-directories": router.search?.scope = .directories
        case "search-library": router.search?.scope = .library
        case "search-words", "search-junk":
          router.search?.words = place == "search-junk" ? "щщщщ" : "радио"
          router.search?.isTyping = false
        case "search-radio-t":
          router.search?.words = "radio-t"
          router.search?.isTyping = false
        case "search-education", "search-science-us":
          let isRussian = place == "search-education"
          app.setCountry(DirectoryCountry(isRussian ? "RU" : "US"))
          router.search?.genre = isRussian ? 1304 : 1533
        case "search-transcripts":
          router.search?.scope = .transcripts
          router.search?.words = "циклы"
        case "search-type": router.search?.isTyping = true
        case "search-close": router.closeSearch()
        case "genres": if let search = router.search { router.sheet = .genres(search) }
        case "countries": router.sheet = .countries
        case "player": router.openPlayer()
        case "play": app.playback.openSaved()
        // As the button of a row does it.
        case "press-last": if let sound { app.play(sound.id) }
        case "press-other": if let other = await second(in: app, but: sound?.id) { app.play(other) }
        // «Загрузить» on another episode, as a finger would, and its page; with `-demo-again` only the page.
        case "press-load", "other-episode":
          guard let other = await unloaded(in: app, but: sound?.id, isBegun: place == "other-episode") else { continue }
          if place == "press-load" { app.performDownloadAction(for: other) }
          router.push(.episode(other))
        case "end": if let sound { app.setFinished(sound.id, true) }
        case "empty-queue":
          for await rows in app.library.queue() {
            for row in rows { try? await app.library.remove(row.id) }
            break
          }
        case "queue": router.push(.queue)
        case "pick": router.push(.pick)
        case "settings": router.push(.settings)
        case "proxy": router.push(.proxy)
        case "equalizer": router.push(.equalizer)
        case "skip-steps": router.push(.skipSteps)
        case "loudness": app.playback.change { $0.equalizer = .loudness }
        case "storage": router.push(.storage)
        case "stored-actions": if let sound { router.sheet = .storedActions(sound.id) }
        case "limit": await app.setLimit(.gb10)
        case "limit-own": router.sheet = .audioLimit
        case "limit-20": await app.setLimit(.gigabytes(20))
        case "show", "show-actions", "archive", "rule-show", "link-found", "auto", "stored-show", "many":
          guard let show = shows.first(where: { $0.title == "Радио-Т" })?.id else { continue }
          switch place {
          case "show": router.push(.show(show))
          case "archive": router.push(.archive(show))
          case "many": router.push(.many(show))
          case "auto": router.sheet = .autoDownload(show)
          case "stored-show": router.push(.storedEpisodes(show))
          case "rule-show": router.sheet = .endRule(.show(show))
          case "link-found": router.sheet = .linkFound(show)
          default: router.sheet = .showActions(show)
          }
        case "found":
          let feed = URL(string: "https://demo.example/science.xml")!
          let cover = URL(string: "https://directory.example/covers/science.jpg")
          router.push(.found(DirectoryShow(title: "Пять минут науки", author: "Демо", feedURL: feed, artworkURL: cover)))
        case "episode": if let sound { router.push(.episode(sound.id)) }
        case "next-episode": if let next = app.playback.next { router.push(.episode(next.id)) }
        case "episode-actions": if let sound { router.sheet = .episodeActions(sound.id) }
        case "history": if let sound { router.sheet = .history(sound.id) }
        case "rule": router.sheet = .endRule(.everywhere)
        case "rule-once": router.sheet = .endRule(.once)
        case "loaded": if let id = app.playback.item?.id { router.sheet = .loaded(id) }
        case "add": router.sheet = .addByLink
        case "no-space": router.sheet = .noSpace
        case "chapters": router.sheet = .chapters
        // Far down the list of chapters, so that the sheet has to scroll to it.
        case "late-chapter": if let last = app.playback.chapters.dropLast(1).last { app.playback.seek(to: last.start + 1) }
        case "speed": router.sheet = .speed
        // As if the speed had just been changed in the sheet.
        case "speed-offer":
          if let item = app.playback.item {
            let common = app.playback.speed
            app.speedOffer = OfferedSpeed(
              episode: item.id, show: item.episode.showID, title: item.row.showTitle, speed: ShowSpeed(rate: 1.5, pitch: 1), common: common)
          }
        case "show-speeds": router.push(.showSpeeds)
        case "timer": router.sheet = .sleepTimer
        case "minutes": router.sheet = .sleepMinutes
        case "timer-on": app.playback.startSleepTimer(.minutes(30))
        case "classic": app.setTheme(.classic)
        case "glass": app.setTheme(.glass)
        case "terminal": app.setTheme(.terminal)
        case "pixel": app.setTheme(.pixel)
        case "refresh": await app.refresh()
        case "unsubscribe": if let show = sound?.row.showID { try? await app.library.unsubscribe(show) }
        case "offline": app.setOffline(true)
        case "mobile-off": app.setMobileData(false)
        case "mobile-on": app.setMobileData(true)
        case "gap": app.playback.seek(to: 4963)
        case "watch": await watch(app)
        case "notes": router.push(.notes)
        case "note", "clip", "clip-comment":
          guard let sound, let clip = await lastClip(of: sound.id, in: app) else { continue }
          switch place {
          case "note": router.push(.note(sound.id, clip: clip))
          case "clip": router.sheet = .clipActions(sound.id, clip, inNote: false)
          default: router.sheet = .clipComment(sound.id, clip)
          }
        case "transcript": if let sound { router.push(.transcript(sound.id, at: nil)) }
        // The text comes while it is read.
        case "transcript-grows":
          if let sound, let info = try? await DemoTranscript.grow(app.library, sound.id) {
            app.transcription.adopt([info])
            router.push(.transcript(sound.id, at: nil))
          }
        case "transcript-start": if let sound { router.push(.transcript(sound.id, at: 20)) }
        // As when they are read from the audio while the text is on the screen already.
        case "transcript-chapters":
          if let sound {
            let chapters = [(0, "Вступление"), (14, "О заводах"), (35, "Объявления"), (323, "О циклах")].map { Chapter(start: $0, title: $1) }
            Task {
              try? await Task.sleep(for: .seconds(8))
              try? await app.library.setChapters(chapters, for: sound.id)
            }
          }
        case "transcript-jump": if let sound { app.jump(to: 1949, in: sound.id) }
        case "transcribe": if let sound { router.sheet = .transcribe(sound.id) }
        case "voice": if let sound { router.sheet = .voiceName(sound.id, voice: 2) }
        case "speech-model": router.push(.speechModel)
        case "transcripts": router.push(.transcripts)
        case "journal-send":
          JournalKeeper.shared.set(true)
          do { app.share([try JournalKeeper.shared.makeFile(in: AppModel.exportFolder())]) } catch { demoLog.error("\(String(describing: error), privacy: .public)") }
        case "journal": router.push(.journal)
        case "transcribing": router.push(.transcribing)
        case "transcribed-shows": router.push(.transcribedShows)
        case "transfer": router.push(.transfer)
        // As from «Файлы».
        case "open-list": app.openFile(folder.appending(path: "import.opml"))
        case "open-backup":
          let file = URL.temporaryDirectory.appending(path: "demo.kotcast")
          try? await app.library.exportBackup(to: file)
          app.openFile(file)
        case "welcome-value": app.welcome?.go(to: .value)
        case "welcome-text":
          app.welcome?.go(to: .value)
          app.welcome?.slide = 1
        case "welcome-move": app.welcome?.go(to: .move)
        // As if the file had been chosen in the picker of the system.
        case "welcome-list": app.bring(folder.appending(path: "import.opml"))
        case "welcome-pick": app.welcome?.go(to: .pick)
        case "welcome-genre":
          app.welcome?.search.genre = 1533
          app.welcome?.go(to: .pick)
        // After «Подписаться» on what is ticked: the slides with a podcast of the listener.
        case "welcome-own":
          guard let all = try? await app.directory.popular(country: "RU", genre: nil), let show = all.first(where: { $0.title == "Радио-Т" }) ?? all.first else { continue }
          app.welcome?.toggle(show)
          app.add([OPML.Feed(title: show.title, url: show.feedURL.absoluteString)])
          app.welcome?.go(to: .value)
        // «Попробовать со звуком»
        case "welcome-try":
          for _ in 0..<80 where !app.canPlayShown { try? await Task.sleep(for: .milliseconds(100)) }
          app.playShown()
        case "welcome-loads": app.welcome?.go(to: .loads)
        case "language": if let show = sound?.row.showID { router.sheet = .speechLanguage(show, then: nil) }
        case "server-login": router.push(.serverLogin)
        case "server": router.push(.server)
        case "server-expired": router.select(.library)
        case "server-libraries": router.push(.serverLibraries)
        case "server-begun": router.push(.serverBegun)
        case "server-library", "server-podcasts":
          let id = place == "server-library" ? "books" : "podcasts"
          for await all in app.library.serverLibraries() {
            if let library = all.first(where: { $0.id == id }) { router.push(.serverLibrary(library)) }
            break
          }
        case "server-order": router.sheet = .serverOrder("books")
        case "server-leave": app.askToLeaveServer()
        case "book", "book-long", "book-digits", "book-many", "book-one", "book-heard":
          let ids = ["book": "treasure", "book-long": "crusoe", "book-digits": "around", "book-many": "monte", "book-one": "nose", "book-heard": "prince"]
          for await all in app.library.serverItems(of: "books") {
            if let item = all.first(where: { $0.id == ids[place] }) { router.push(.serverItem(item)) }
            break
          }
        case "book-actions": if let book = await book("treasure", in: app) { router.sheet = .bookActions(book) }
        case "book-load": if let book = await book("treasure", in: app) { _ = await app.load(book: book) }
        // Paused, so that a picture does not depend on when it is taken.
        case "book-player", "book-far", "book-play":
          guard let book = await book(place == "book-far" ? "monte" : "treasure", in: app) else { continue }
          app.play(book: book)
          if place == "book-play" { continue }
          for _ in 0..<50 where app.playback.status != .playing { try? await Task.sleep(for: .milliseconds(100)) }
          app.playback.pause()
          app.playback.seek(to: 492)
        case "book-parts": router.sheet = .chapters
        case "wait": try? await Task.sleep(for: .seconds(3))
        default: router.toast = "Нет такого места: \(place)"
        }
        try? await Task.sleep(for: .milliseconds(700))
        let (now, playback) = (app.player.diagnostics, app.playback)
        demoLog.info(
          """
          \(place, privacy: .public): \(playback.item?.row.title ?? "-", privacy: .public) \(String(describing: playback.status), privacy: .public) at \(playback.position), \
          engine \(String(describing: now.engine.status), privacy: .public), rebuilds \(now.rebuilds), nudges \(now.nudges), \
          bytes \(sound.flatMap { app.downloads.stored[$0.id]?.bytes } ?? 0), \
          state \(String(describing: sound.map { app.downloadState(of: $0.id) }), privacy: .public), \
          theme \(app.theme.rawValue, privacy: .public), next \(playback.next?.title ?? "-", privacy: .public)
          """)
      }
    }

    /// Every change of what the player says, for three minutes.
    private func watch(_ app: AppModel) async {
      var last = ""
      for _ in 0..<3600 {
        let now = app.player.diagnostics
        let line = """
          \(app.player.status), \(app.downloadState(of: app.player.current ?? EpisodeID(rawValue: ""))), engine \(now.engine.status) \
          at \((now.engine.time * 10).rounded() / 10), seeking \(now.engine.isSeeking), ahead \((now.engine.loadedAhead * 100).rounded() / 100), \
          need \(now.engine.needFrom ?? -1), on disk \(now.secondsOnDisk.rounded()), rebuilds \(now.rebuilds), \
          nudges \(now.nudges), repairs \(now.repairs), fetcher \(now.fetchState)
          """
        if line != last { demoLog.info("watch: \(line, privacy: .public)") }
        last = line
        try? await Task.sleep(for: .milliseconds(50))
      }
    }

    private func book(_ id: String, in app: AppModel) async -> ShowID? {
      await app.readBooks()
      for await all in app.library.serverItems(of: "books") { return all.first { $0.id == id }?.showID }
      return nil
    }

    private func second(in app: AppModel, but id: EpisodeID?) async -> EpisodeID? {
      for await rows in app.library.timeline(limit: 9) { return rows.last { $0.id != id }?.id }
      return nil
    }

    /// The newest one with nothing on disk, or with a part of it (`isBegun`): the one pressed before `-demo-again`.
    private func unloaded(in app: AppModel, but id: EpisodeID?, isBegun: Bool) async -> EpisodeID? {
      for await rows in app.library.timeline(limit: 20) {
        return rows.first { row in
          let stored = app.downloads.stored[row.id]
          return row.id != id && (isBegun ? stored?.isComplete == false : stored == nil)
        }?.id
      }
      return nil
    }

    private func lastClip(of id: EpisodeID, in app: AppModel) async -> Clip.ID? {
      for await note in app.library.note(of: id) { return note?.clips.last?.id }
      return nil
    }

    private func seed(_ place: URL, _ transport: FolderTransport) async throws {
      let state = try JSONDecoder().decode(State.self, from: Data(contentsOf: folder.appending(path: "state.json")))
      let library = try Library(directory: place.appending(path: "Library"))
      let network = AppNetwork(
        transport: transport, status: FixedNetwork(path: NetworkPath(isSatisfied: true)), policy: HostPolicyStore(),
        clock: ContinuousClock())
      let refresher = FeedRefresher(library: library, bodies: network.bodies)
      var ids: [String: EpisodeID] = [:]
      for feed in state.follow {
        let show = try await refresher.add(feed.absoluteString)
        _ = try await refresher.refreshArchive(show)
        try await library.subscribe(show)
        for await items in library.episodes(of: show) {
          for item in items {
            if let guid = try await library.currentEpisode(item.id)?.guid { ids[guid] = item.id }
          }
          break
        }
      }
      for listening in state.listening {
        guard let id = ids[listening.id] else { continue }
        let segments = listening.segments.map {
          ListeningSegment(startedAt: Date(timeIntervalSince1970: $0.at), from: $0.from, to: $0.to)
        }
        try await library.listening.save(
          ListeningState(
            position: listening.position, segments: segments, finished: listening.finished,
            heard: [HeardRange(from: segments.map(\.from).min() ?? 0, to: segments.map(\.to).max() ?? 0)]), for: id)
        try await library.updateListedPosition(of: id)
      }
      for guid in state.queue { if let id = ids[guid] { try await library.enqueue(id) } }
      let last = ids[state.last]
      if let last, let other = ids["r1042"] { try await DemoTranscript.seed(library, last, other) }
      for (guid, file) in state.transcripts ?? [:] {
        guard let id = ids[guid] else { continue }
        try await DemoTranscript.add(library, Data(contentsOf: folder.appending(path: file)), to: id)
        for (voice, name) in state.voices?[guid] ?? [:] { try await library.setVoiceName(name, voice: voice, of: id) }
      }
      for clip in state.clips ?? [] {
        guard let id = ids[clip.id] else { continue }
        let places = TextPlace(phrase: clip.first, offset: 0)..<TextPlace(phrase: clip.last, offset: 10_000)
        if let saved = try await library.saveClip(places, of: id), let comment = clip.comment { try await library.setComment(comment, for: saved.id) }
      }
      try await library.updateSettings { [isStale] in
        if let limit = AudioLimit(named: state.limit) { $0.audioLimit = limit }
        $0.lastEpisode = last
        $0.lastRefresh = isStale ? nil : .now
      }
      let files = EpisodeFiles(directory: place.appending(path: "Episodes"))
      for (guid, shares) in state.stored {
        guard let id = ids[guid], let episode = try await library.currentEpisode(id) else { continue }
        try await store(shares, of: episode.audioURL, in: files.file(for: id), transport)
      }
      guard server != .none else { return }
      let settings = ServerSettings(address: DemoServer.address, userName: "anna")
      let account = ServerAccount(network: network, settings: settings, readKey: { DemoServer.key }, writeKey: { _ in })
      try await transport.server.seed(library, account.client) { id, url, shares in
        try await store(shares, of: url, in: files.file(for: id), transport)
      }
      try await library.updateSettings { [server] in
        $0.server = settings
        $0.server?.needsLogin = server == .needsLogin
      }
    }

    @concurrent private nonisolated func store(
      _ shares: [[Double]], of url: URL, in file: EpisodeFile, _ transport: FolderTransport
    ) async throws {
      guard let answer = transport.answer(to: url) else { return }
      try file.begin(answer.info)
      for share in shares {
        var place = Int64(share[0] * Double(answer.info.total))
        let end = Int64(share[1] * Double(answer.info.total))
        while place < end {
          let data = answer.bytes(place..<min(end, place + 1 << 20))
          try file.write(data, at: place, version: file.version)
          place += Int64(data.count)
        }
      }
      try file.flush()
    }
  }

  private struct FixedNetwork: NetworkStatus {
    var path: NetworkPath
    func paths() -> AsyncStream<NetworkPath> { AsyncStream { $0.yield(path) } }
  }

  /// Answers from the folder by address. An address that is not in its manifest is a 404.
  final class FolderTransport: Transport {
    private struct Entry: Decodable {
      var url: String
      var file: String
      var type: String
      /// Of an episode: `file` is repeated for so long, after `tag`.
      var seconds: Int?
      var tag: String?
    }

    struct Answer: Sendable {
      var info: RemoteInfo
      fileprivate var tag: Data
      fileprivate var body: Data

      func bytes(_ range: Range<Int64>) -> Data {
        var data = Data(capacity: range.count)
        var place = range.lowerBound
        while place < range.upperBound {
          let inTag = place < tag.count
          let source = inTag ? tag : body
          let start = inTag ? Int(place) : Int((place - Int64(tag.count)) % Int64(body.count))
          let count = min(source.count - start, Int(range.upperBound - place))
          data += source[start..<start + count]
          place += Int64(count)
        }
        return data
      }
    }

    /// Of `sound.mp3`. `-demo-real-size`: as much as episodes really take, for a picture of «Хранилище»; they cannot be played then.
    private static let bytesPerSecond = CommandLine.arguments.contains("-demo-real-size") ? 16_000 : 1000
    /// Slow enough to see a download move; with `-demo-slow` so slow that a picture does not depend on when it is taken.
    private static let audioBytesPerSecond = CommandLine.arguments.contains("-demo-slow") ? 1_000 : 40_000

    let server: DemoServer
    private let folder: URL
    private let entries: [String: Entry]
    private let online = Flag(true)
    private let silent = Flag(false)

    init(_ folder: URL) throws {
      self.folder = folder
      let list = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: folder.appending(path: "manifest.json")))
      entries = Dictionary(list.map { ($0.url, $0) }) { first, _ in first }
      server = try DemoServer(folder)
    }

    func setOnline(_ isOnline: Bool) { online.set(isOnline) }

    func setSilent(_ isSilent: Bool) { silent.set(isSilent) }

    func answer(to url: URL) -> Answer? {
      // Whatever way the address was written, and without the question to the directory.
      var key = url.absoluteString.replacing("http://", with: "https://", maxReplacements: 1)
      if let mark = key.firstIndex(of: "?") { key = String(key[..<mark]) }
      if key.contains("/toppodcasts/") { key = "https://itunes.apple.com/toppodcasts" }
      guard let entry = entries[key], var body = try? Data(contentsOf: folder.appending(path: entry.file)) else { return nil }
      if url.path() == "/search" || url.path() == "/lookup" { body = Self.found(url, in: body) }
      let tag = entry.tag.flatMap { try? Data(contentsOf: folder.appending(path: $0)) } ?? Data()
      let total = entry.seconds.map { $0 * Self.bytesPerSecond } ?? body.count
      let info = RemoteInfo(total: Int64(tag.count + total), validator: "\"demo\"", mimeType: entry.type, acceptsRanges: true)
      return Answer(info: info, tag: tag, body: body)
    }

    /// The shows whose name has the words that were asked for.
    private static func found(_ url: URL, in body: Data) -> Data {
      if url.path() == "/lookup" { return body }
      let term = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "term" }?.value ?? ""
      guard var answer = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
        let all = answer["results"] as? [[String: Any]]
      else { return body }
      func plain(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
      answer["results"] = all.filter { plain($0["collectionName"] as? String ?? "").contains(plain(term)) && !plain(term).isEmpty }
      return (try? JSONSerialization.data(withJSONObject: answer)) ?? body
    }

    func send(_ request: RangeRequest) -> AsyncThrowingStream<TransportEvent, any Error> {
      let (stream, continuation) = AsyncThrowingStream.makeStream(of: TransportEvent.self)
      demoLog.info("asked for \(request.url.path(), privacy: .public)")
      let work = Task.detached { [self] in
        try? await Task.sleep(for: .milliseconds(60))
        guard online.isOn else { return continuation.finish(throwing: URLError(.notConnectedToInternet)) }
        if request.url.host() == DemoServer.host, let (status, body) = server.answer(request) {
          let info = RemoteInfo(total: Int64(body.count), validator: nil, mimeType: "application/json", acceptsRanges: false)
          continuation.yield(.head(ResponseHead(status: status, info: info, rangeStart: 0, finalURL: request.url)))
          continuation.yield(.data(body))
          return continuation.finish()
        }
        guard let answer = answer(to: request.url) else {
          let info = RemoteInfo(total: 0, validator: nil, mimeType: "text/plain", acceptsRanges: false)
          continuation.yield(.head(ResponseHead(status: 404, info: info, rangeStart: 0, finalURL: request.url)))
          return continuation.finish()
        }
        let range = (request.range ?? 0..<answer.info.total).clamped(to: 0..<answer.info.total)
        let status = request.range == nil ? 200 : 206
        continuation.yield(
          .head(ResponseHead(status: status, info: answer.info, rangeStart: range.lowerBound, finalURL: request.url)))
        let isAudio = answer.info.mimeType == "audio/mpeg"
        if isAudio, silent.isOn {
          try? await Task.sleep(for: .seconds(3600))
          return
        }
        var place = range.lowerBound
        while place < range.upperBound, !Task.isCancelled {
          let end = min(range.upperBound, place + Int64(isAudio ? Self.audioBytesPerSecond / 10 : 1 << 20))
          continuation.yield(.data(answer.bytes(place..<end)))
          place = end
          if isAudio { try? await Task.sleep(for: .milliseconds(100)) }
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in work.cancel() }
      return stream
    }
  }

  private final class Flag: Sendable {
    private let value: Mutex<Bool>
    init(_ value: Bool) { self.value = Mutex(value) }
    var isOn: Bool { value.withLock { $0 } }
    func set(_ new: Bool) { value.withLock { $0 = new } }
  }
#endif
