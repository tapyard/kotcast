#if DEBUG
  import DesignSystem
  import Library
  import SwiftUI
  import Transcription
  @testable import AudioCore

  private let feeds = [URL(string: "https://radio-t.com/podcast.rss")!, URL(string: "https://zavtracast.ru/feed/podcast")!]
  /// The sound may lose this much against the clock on the wall in one stretch, as in the lab.
  private let mostStood = 0.3
  /// A look this late means that the app did not run.
  private let longestGapAllowed = 2.0
  /// Never decoded, in one stretch.
  private let mostUnheard = 0.1
  private let longestWayBack = 2.5
  private let outageCount = 5

  /// A stretch of playing, as it was.
  private struct Stretch {
    var from = 0.0
    var to = 0.0
    var seconds = 0.0
    var longestGap = 0.0
    var wentBack = 0.0
    var rebuilds = 0
    var dark = 0.0
    /// Status of the player, each once.
    var statuses: Set<String> = []
    /// `nil`: the probe heard nothing of it, only the clock tells.
    var unheard: Double?
    /// Where, with what is silent.
    var gaps: [ClosedRange<Double>] = []
    /// Exact zeros in the recording itself, with the data on disk.
    var silent = 0.0
    var faults: [String] = []

    private var places: String {
      gaps.isEmpty ? "" : " at " + gaps.prefix(5).map { "\(AppRun.seconds($0.lowerBound))-\(AppRun.seconds($0.upperBound))" }.joined(separator: " ")
    }

    var text: String {
      "\(AppRun.seconds(from))-\(AppRun.seconds(to)) in \(AppRun.seconds(seconds)) s,"
        + " judged by \(unheard.map { "sound, never sounded \(AppRun.seconds($0)) s, silent \(AppRun.seconds(silent)) s\(places)" } ?? "the clock only"),"
        + " rebuilds \(rebuilds), \(statuses.sorted().joined(separator: "+")), longest gap \(AppRun.seconds(longestGap)) s"
    }
  }

  extension AppRun {
    struct Outcome {
      var text = ""
      var faults: [String] = []
      var isSkipped = false
    }

    func perform(_ step: Step) async -> Outcome {
      switch step {
      case .feeds: await addAndRefresh()
      case .play: await playNewest()
      case .theme: await switchTheme()
      case .follow: await followAndUnfollow()
      case .outages: await outages()
      case .background: await background()
      case .end: await endOfEpisode()
      case .timer: await sleepTimer()
      case .restart: await afterRestart()
      case .proxy: await proxy()
      case .speech, .speechbase: await speech()
      case .speechsmall: await speechWhileAnotherPlays()
      case .limit: await smallLimit()
      case .auto: await automatic()
      case .equalizer: await equalizer()
      case .server: await serverBook()
      }
    }

    // MARK: - Equalizer

    /// What it costs on this phone: the wait at a start and after a seek, the moment it is switched on, and the processor. Without the probe,
    /// whose own tap would hide all that. It stays on for the steps after this one, and the probe listens again.
    private func equalizer() async -> Outcome {
      var outcome = Outcome()
      let shape = SoundShape(gains: [-4, -1, 1, 3, 4, 1], deesser: .strong)
      engine.sound = .flat
      engine.onItem = nil
      app.playback.pause()
      guard let row = await newest(of: feeds[1]) else {
        outcome.faults.append("nothing to play: run feeds first")
        return outcome
      }
      app.playback.play(row.id)
      guard await playSomething(&outcome, onDisk: 400) else { return outcome }
      // A download works the processor more than all the rest.
      guard await wait(for: 600, { app.player.fetchState == .complete }) else {
        outcome.faults.append("not loaded after 600 s")
        return outcome
      }
      /// Until the clock of the player has moved on from there.
      func delay(_ act: () -> Void, from place: Double? = nil) async -> Double {
        let start = ContinuousClock.now
        let before = place ?? engine.player?.currentTime().seconds ?? 0
        act()
        while ContinuousClock.now - start < .seconds(10) {
          let now = engine.player?.currentTime().seconds ?? 0
          if now > before + 0.01, now < before + 5 { break }
          try? await Task.sleep(for: .milliseconds(3))
        }
        return (ContinuousClock.now - start) / .seconds(1)
      }
      func measure(_ name: String) async {
        var seeks: [Double] = []
        for place in [120.0, 200, 60, 260, 150] {
          seeks.append(await delay({ engine.seek(to: place) }, from: place))
          try? await Task.sleep(for: .seconds(2))
        }
        let before = SpeechTry.processorSample()
        let start = ContinuousClock.now
        try? await Task.sleep(for: .seconds(30))
        let used = SpeechTry.processorSample().used - before.used
        let share = used / ((ContinuousClock.now - start) / .seconds(1)) * 100
        write("EQUALIZER \(name): moves \(seeks.map(Self.seconds).joined(separator: " ")) s after a seek, processor \(String(format: "%.1f", share)) %, volume \(engine.volume)")
        outcome.text += "\(name): seek \(Self.seconds(seeks.sorted()[2])) s, processor \(String(format: "%.1f", share)) %; "
      }
      await measure("off")
      let on = await delay { engine.sound = shape }
      let stretch = await follow(atLeast: 5)
      write("EQUALIZER switched on: \(Self.seconds(on)) s until the clock moves, then \(stretch.text)")
      outcome.faults += stretch.faults
      await measure("on")
      if app.player.diagnostics.rebuilds > 0 { outcome.faults.append("rebuilt \(app.player.diagnostics.rebuilds) times") }
      // The next step goes on with an episode the probe hears.
      probe.listen(to: engine)
      if let other = await newest(of: feeds[0]) { await begin(other, &outcome) }
      return outcome
    }

    // MARK: - Audiobookshelf

    /// A book that the listener has not begun, from their server: the end of its second file, the change to the third, a jump, a download, and
    /// what the server knows of it afterwards. Its login comes in the environment of this one start and is taken away at the end. Whoever
    /// starts this deletes the place on the server: the line "SERVER item" names it.
    private func serverBook() async -> Outcome {
      var outcome = Outcome()
      let environment = ProcessInfo.processInfo.environment
      guard let address = environment["KOTCAST_RUN_SERVER"], let user = environment["KOTCAST_RUN_SERVER_USER"],
        let password = environment["KOTCAST_RUN_SERVER_PASSWORD"]
      else {
        outcome.faults.append("no server in the environment")
        return outcome
      }
      do {
        var start = ContinuousClock.now
        try await app.server.connect(address: address, user: user, password: password)
        write("SERVER login \(Self.seconds(since: start)) s")
        start = .now
        await app.sync.refresh()
        if let error = app.sync.error { outcome.faults.append("refresh: \(error)") }
        let libraries = await current(app.library.serverLibraries()) ?? []
        var books: [ServerItem] = []
        for library in libraries where library.kind == .books { books += await current(app.library.serverItems(of: library.id)) ?? [] }
        let begun = await current(app.library.bookPlaces()) ?? [:]
        write("SERVER lists \(Self.seconds(since: start)) s, \(libraries.count) libraries, \(books.count) books, \(begun.count) with a place")
        let fresh = books.filter { begun[$0.id] == nil && (4...40).contains($0.count) && (90...900).contains(($0.duration ?? 0) / Double($0.count)) }
        guard let item = fresh.min(by: { $0.bytes ?? .max < $1.bytes ?? .max }) else {
          outcome.faults.append("no book to try")
          return outcome
        }
        let id = try await app.sync.open(item)
        guard let book = await current(app.library.book(id)) ?? nil, book.parts.count >= 4 else {
          outcome.faults.append("the book has no parts")
          return outcome
        }
        write("SERVER item \(item.id) \(book.parts.count) parts, \(Self.seconds(book.duration)) s")
        let (second, third, fourth) = (book.parts[1], book.parts[2], book.parts[3])
        start = .now
        app.playback.play(second.id, at: second.duration - 25)
        let isBegun = await wait(for: 60) { app.player.current == second.id && engine.snapshot.status == .playing && engine.snapshot.time > second.duration - 24 }
        guard isBegun else {
          outcome.faults.append("no sound after \(Self.seconds(since: start)) s, status \(app.player.status)")
          return outcome
        }
        write("SERVER sound after \(Self.seconds(since: start)) s")
        let end = await follow(atLeast: 12)
        outcome.faults += end.faults
        start = .now
        let isNext = await wait(for: 60) { app.player.current == third.id && engine.snapshot.status == .playing && engine.snapshot.time > 0.2 }
        if !isNext { outcome.faults.append("the third file does not follow: \(app.player.status)") }
        write("SERVER next file \(isNext), \(Self.seconds(since: start)) s after the last look, stands for the book: \(await current(app.library.book(id))??.partID == third.id)")
        let next = await follow(atLeast: 20)
        outcome.faults += next.faults
        write("SERVER end of file \(end.text) | next \(next.text)")
        engine.seek(to: third.duration / 2)
        _ = await wait(for: 30) { engine.snapshot.status == .playing && engine.snapshot.time > third.duration / 2 + 2 }
        outcome.faults += await follow(atLeast: 5).faults
        app.downloads.load(fourth.id)
        app.playback.pause()
        try? await Task.sleep(for: .seconds(4))
        let here = third.start + app.playback.position
        let there = try await app.server.client.places().first { $0.item == item.id }
        write("SERVER place here \(Self.seconds(here)), there \(there.map { Self.seconds($0.position) } ?? "none")")
        if abs((there?.position ?? -100) - here) > 3 { outcome.faults.append("the server has another place") }
        let isLoaded = await wait(for: 120) { app.downloads.stored[fourth.id]?.isComplete == true }
        if !isLoaded { outcome.faults.append("the fourth file is not loaded") }
        outcome.text = "file after file, \(Self.seconds(here)) s known to the server, download \(isLoaded)"
      } catch { outcome.faults.append("\(error)") }
      await app.server.disconnect()
      return outcome
    }

    // MARK: - Storage and new episodes

    /// Three episodes one after another under a limit that has room for one: the folder never takes more.
    private func smallLimit() async -> Outcome {
      var outcome = Outcome()
      let rows = Array(await episodes(of: feeds[1]).filter { ($0.byteCount ?? 0) > 50_000_000 }.prefix(3))
      guard rows.count == 3, let largest = rows.compactMap(\.byteCount).max() else {
        outcome.faults.append("no three episodes: run feeds first")
        return outcome
      }
      let limit = largest + 30_000_000
      await app.storage.setLimit(limit)
      var most: Int64 = 0
      for row in rows {
        app.downloads.load(row.id)
        let start = ContinuousClock.now
        while app.downloads.stored[row.id]?.isComplete != true, ContinuousClock.now - start < .seconds(400) {
          most = max(most, await app.files.usedBytes())
          try? await Task.sleep(for: .milliseconds(200))
        }
        let isThere = app.downloads.stored[row.id]?.isComplete == true
        write("LIMIT \(row.id.rawValue.prefix(6)) complete \(isThere) after \(Self.seconds(since: start)) s, on disk \(await app.files.usedBytes()), episodes \(app.downloads.stored.count)")
        if !isThere { outcome.faults.append("not loaded") }
      }
      outcome.text = "limit \(limit), most on disk \(most)"
      // The maps and the blocks of the file system come on top of the bytes.
      if most > limit + 2_000_000 { outcome.faults.append("over the limit") }
      await app.storage.setLimit(app.settings.audioLimit.bytes)
      return outcome
    }

    /// «Всегда» for Завтракаст: its two newest go to iOS, the app goes to sleep in the background, and they arrive.
    private func automatic() async -> Outcome {
      var outcome = Outcome()
      guard let show = try? await app.library.showID(at: feeds[1]) else {
        outcome.faults.append("run feeds first")
        return outcome
      }
      app.playback.pause()
      let before = Set(app.downloads.stored.filter(\.value.isComplete).keys)
      try? await app.library.setAutoDownload(.always, for: show)
      let start = ContinuousClock.now
      await app.refreshInBackground()
      let given = app.downloads.lentToSystem
      write("AUTO given to iOS \(given.count), here \(app.downloads.queue.automatic.count) after \(Self.seconds(since: start)) s, app \(appState)")
      if given.isEmpty { outcome.faults.append("nothing was given to iOS") }
      guard await goToBackground(&outcome) else { return outcome }
      UIApplication.shared.isIdleTimerDisabled = false
      var last = ContinuousClock.now
      var slept = 0.0
      while ContinuousClock.now - start < .seconds(minutes * 60) {
        let new = Set(app.downloads.stored.filter(\.value.isComplete).keys).subtracting(before)
        let gap = (ContinuousClock.now - last) / .seconds(1)
        if gap > 5 {
          slept += gap
          write("AWAKE after \(Self.seconds(gap)) s of sleep, app \(appState), arrived \(new.count)")
        }
        last = .now
        if new.isSuperset(of: given) { break }
        try? await Task.sleep(for: .seconds(1))
      }
      let arrived = given.filter { app.downloads.stored[$0]?.isComplete == true }
      outcome.text = "arrived \(arrived.count) of \(given.count) in \(Self.seconds(since: start)) s, asleep for \(Self.seconds(slept)) s of it"
      if arrived.count < given.count { outcome.faults.append("not all arrived") }
      return outcome
    }

    // MARK: - 1. Feeds

    private func addAndRefresh() async -> Outcome {
      var outcome = Outcome()
      var added: [URL: String] = [:]
      for feed in feeds {
        let name = feed.host() ?? "-"
        let start = ContinuousClock.now
        func loaded() -> Int { asked.records(since: start).filter { $0.url.host() == name }.reduce(0) { $0 + $1.bytes } }
        do {
          let id = try await app.add(feed.absoluteString)
          added[feed] = Self.seconds(since: start)
          write("FEED \(name) added after \(Self.seconds(since: start)) s, \(loaded()) bytes")
          await app.subscribe(id, title: name)
        } catch {
          outcome.faults.append("\(name) not added after \(Self.seconds(since: start)) s: \(type(of: error))")
        }
      }
      for show in await current(app.library.shows()) ?? [] {
        let name = show.feedURL.host() ?? "-"
        let start = ContinuousClock.now
        let result = await app.feeds.refresh(show.id)
        let bytes = asked.records(since: start).filter { $0.url == show.feedURL }.reduce(0) { $0 + $1.bytes }
        let rows = await episodes(of: show.id)
        write("FEED \(name) refreshed: \(result) after \(Self.seconds(since: start)) s, \(bytes) bytes, \(rows.count) episodes")
        if result != .updated, result != .unchanged { outcome.faults.append("\(name) refreshed: \(result)") }
        if rows.isEmpty { outcome.faults.append("\(name) has no episodes") }
        outcome.text +=
          "\(name) added in \(added[show.firstFeedURL] ?? "-") s, \(result) in \(Self.seconds(since: start)) s, "

        let covers = Set(([show.artworkURL] + rows.prefix(5).map(\.artworkURL)).compactMap(\.self))
        let since = ContinuousClock.now
        var came: [URL: String] = [:]
        let areThere = await wait(for: 90) {
          for cover in covers where came[cover] == nil && app.covers.uiImage(cover, .row) != nil { came[cover] = Self.seconds(since: since) }
          return came.count == covers.count
        }
        let times = came.values.sorted { (Double($0) ?? 0) < (Double($1) ?? 0) }.joined(separator: ", ")
        write("COVERS \(name) \(came.count) of \(covers.count) after \(times) s")
        if !areThere || covers.isEmpty { outcome.faults.append("\(name) covers \(came.count) of \(covers.count)") }
        outcome.text += "covers \(came.count) of \(covers.count) in \(times.isEmpty ? "-" : times) s; "
      }
      return outcome
    }

    // MARK: - 2. Playing

    private func playNewest() async -> Outcome {
      var outcome = Outcome()
      for feed in feeds {
        guard let row = await newest(of: feed) else {
          outcome.faults.append("no episode of \(feed.host() ?? "-"): run feeds first")
          continue
        }
        let faults = outcome.faults.count
        await begin(row, &outcome)
        guard outcome.faults.count == faults else { continue }
        let stretch = await follow(atLeast: 10)
        outcome.text += "then \(stretch.text); "
        outcome.faults += stretch.faults
      }
      return outcome
    }

    /// Plays an episode and says when it sounded.
    private func begin(_ row: EpisodeItem, _ outcome: inout Outcome, limit: Double = 90) async {
      guard hasRoom(for: row) else { return outcome.faults.append("REFUSED: no room for the episode and 1 GB, free \(Self.freeBytes())") }
      let start = ContinuousClock.now
      app.playback.play(row.id)
      await listen(for: row, since: start, &outcome, limit: limit)
    }

    private func listen(
      for row: EpisodeItem, since start: ContinuousClock.Instant, _ outcome: inout Outcome, limit: Double
    ) async {
      var previous = Double.nan
      var first: (place: Double, after: String, onDisk: Double)?
      let isMoving = await wait(for: limit) {
        let now = engine.snapshot
        guard app.player.current == row.id, now.status == .playing, !now.isSeeking else { return false }
        if first == nil, now.time > previous { first = (now.time, Self.seconds(since: start), app.player.diagnostics.secondsOnDisk) }
        previous = now.time
        return first.map { now.time >= $0.place + 3 } ?? false
      }
      guard isMoving, let first else {
        outcome.faults.append("no sound of \(row.showTitle) after \(Self.seconds(since: start)) s")
        return write("NO SOUND \(row.showTitle) after \(Self.seconds(since: start)) s")
      }
      let heard = probe.pieces.filter { $0.at > start && $0.peak > 0 && $0.from >= first.place - 1 }.reduce(0) { $0 + $1.to - $1.from }
      let line =
        "\(heard >= 1.5 ? "SOUND" : "CLOCK ONLY") \(row.showTitle) after \(first.after) s at \(Self.seconds(first.place)),"
        + " \(Self.seconds(first.onDisk)) s on disk, host \(app.player.diagnostics.hostMode)"
      write(line)
      outcome.text += line + "; "
    }

    /// Something plays, and enough of it is on disk: what follows is not about the network.
    private func playSomething(_ outcome: inout Outcome, onDisk: Double = 30) async -> Bool {
      if !app.playback.isPlaying {
        var row: EpisodeItem?
        if let id = app.playback.item?.id { row = await current(app.library.row(id)) ?? nil }
        if row == nil { row = await newest(of: feeds[1]) }
        guard let row else {
          outcome.faults.append("nothing to play: run feeds first")
          return false
        }
        await begin(row, &outcome)
      }
      let isReady = await wait(for: 180) {
        app.player.status == .playing && (app.player.fetchState == .complete || app.player.diagnostics.secondsOnDisk >= onDisk)
      }
      if !isReady { outcome.faults.append("not \(Int(onDisk)) s on disk after 180 s, status \(app.player.status)") }
      return isReady
    }

    // MARK: - 3, 4. While it plays

    private func switchTheme() async -> Outcome {
      guard Theme.available.count > 1 else { return Outcome(text: "this phone has only one theme", isSkipped: true) }
      var outcome = Outcome()
      guard await playSomething(&outcome) else { return outcome }
      if appState != "active" { outcome.faults.append("the app is not in front: nothing was drawn") }
      let old = app.theme
      // Twice around through all of them, back to the one the listener has.
      let themes = Theme.available
      let turns = themes.count * 2
      let start = themes.firstIndex(of: old) ?? 0
      var seen = 0
      let stretch = await follow { [self] in
        for turn in 0..<turns {
          if turn == 0 { app.router.openPlayer() }
          if turn == themes.count { app.router.closePlayer() }
          let new = themes[(start + turn + 1) % themes.count]
          app.setTheme(new)
          if await wait(for: 5, { app.theme == new }) { seen += 1 }
          try? await Task.sleep(for: .seconds(3))
        }
      }
      if seen != turns || app.theme != old { outcome.faults.append("\(seen) of \(turns) switches were made") }
      outcome.text += "\(seen) switches, \(stretch.text)"
      outcome.faults += stretch.faults
      return outcome
    }

    private func followAndUnfollow() async -> Outcome {
      var outcome = Outcome()
      guard await playSomething(&outcome), let item = app.playback.item,
        let show = await current(app.library.show(item.row.showID)) ?? nil
      else { return outcome }
      func isListed() async -> Bool { await current(app.library.shows())?.contains { $0.id == show.id } ?? false }
      var faults: [String] = []
      let stretch = await follow(atLeast: 10) { [self] in
        let start = ContinuousClock.now
        let result = await app.feeds.refreshAll()
        write("FEEDS refreshed while playing: \(result) after \(Self.seconds(since: start)) s")
        if result != .updated, result != .unchanged { faults.append("refresh: \(result)") }
        do {
          try await app.library.unsubscribe(show.id)
          if await isListed() { faults.append("still followed after unsubscribing") }
          try? await Task.sleep(for: .seconds(3))
          await app.subscribe(show.id, title: show.title)
          if !(await isListed()) { faults.append("not followed after subscribing") }
        } catch { faults.append("unsubscribing failed") }
      }
      if app.player.current != item.id { faults.append("another episode is open") }
      outcome.text += stretch.text
      outcome.faults += faults + stretch.faults
      return outcome
    }

    // MARK: - 5. Outages

    /// Of an episode with nothing on disk, at a speed that keeps the buffer short, so that every outage is felt.
    private func outages() async -> Outcome {
      var outcome = Outcome()
      guard let row = await fresh(of: feeds[1]) else {
        outcome.faults.append("no episode with nothing on disk: run feeds first, or clean")
        return outcome
      }
      paced.setLimited(true)
      defer { paced.setLimited(false) }
      paced.limit.letThrough(1_500_000)  // the tag and the first seconds
      await begin(row, &outcome)
      guard outcome.faults.isEmpty else { return outcome }
      for number in 1...outageCount {
        _ = await follow(atLeast: .random(in: 2...8))
        let faults = await cut("\(number)/\(outageCount)", for: .random(in: 2...20))
        outcome.faults += faults.map { "\(number): \($0)" }
        if !app.playback.isPlaying || isOutOfRoom { break }
        outcome.text = "made \(number) of \(outageCount), judged by \(faults.contains("not judged by sound") ? "the clock" : "sound")"
      }
      return outcome
    }

    /// Takes the network away until the player has stood for `length` seconds.
    private func cut(_ name: String, for length: Double) async -> [String] {
      var faults: [String] = []
      let before = app.player.diagnostics
      let start = ContinuousClock.now
      let onDisk = max(before.secondsOnDisk, before.engine.loadedAhead)
      write("OUTAGE \(name) at \(Self.seconds(before.engine.time)), about \(Self.seconds(onDisk)) s to play, then \(Self.seconds(length)) s more")
      outage.setOffline(true)
      var top = before.engine.time
      var enoughAt: ContinuousClock.Instant?
      var back: ContinuousClock.Instant?
      let stretch = await follow { [self] in
        let isFelt = await wait(for: 240) {
          top = max(top, engine.snapshot.time)
          return app.player.status == .waitingForNetwork
        }
        if isFelt { try? await Task.sleep(for: .seconds(length)) } else { faults.append("did not stall") }
        outage.setOffline(false)
        let online = ContinuousClock.now
        let stalledAt = engine.snapshot.time
        let isBack = await wait(for: 60) {
          if enoughAt == nil, app.player.diagnostics.secondsOnDisk >= 4 || app.player.fetchState == .complete { enoughAt = .now }
          if back == nil, app.player.status == .playing, engine.snapshot.time > stalledAt + 0.1 { back = .now }
          return back != nil && engine.snapshot.time >= max(top, stalledAt) + 2
        }
        if !isBack { faults.append("no sound within a minute") }
        let after = back.map { Self.seconds(($0 - online) / .seconds(1)) } ?? "-"
        write("OUTAGE \(name) was \(Self.seconds((online - start) / .seconds(1))) s long, sound \(after) s after the net came back")
      }
      if let back, let enoughAt, back - enoughAt > .seconds(5) { faults.append("late") }
      // The wait is meant; everything else is as in any stretch.
      if stretch.wentBack > longestWayBack { faults.append("went back by \(Self.seconds(stretch.wentBack)) s") }
      if stretch.longestGap > longestGapAllowed { faults.append("the app stood still for \(Self.seconds(stretch.longestGap)) s") }
      if stretch.statuses.contains("paused") || stretch.statuses.contains("empty") { faults.append("the player gave up") }
      if let unheard = stretch.unheard {
        if unheard + stretch.silent > mostUnheard { faults.append("\(Self.seconds(unheard + stretch.silent)) s never sounded") }
      } else {
        faults.append("not judged by sound")
      }
      write("RESULT \(name): \(stretch.text), went back \(Self.seconds(stretch.wentBack)) | \(faults.isEmpty ? "ok" : "FAILED: " + faults.joined(separator: ", "))")
      return faults
    }

    // MARK: - The transcript

    /// An episode of 48 minutes and 46 MB plays while its text is made: first on the screen, then in the background. The model comes over the network
    /// of the app. The sound is judged all the time.
    private func speech() async -> Outcome {
      var outcome = Outcome()
      guard let row = await episodes(of: feeds[1]).first(where: { $0.title.contains("офигительные истории") }) else {
        return Outcome(faults: ["no episode"])
      }
      let center = app.transcription
      write("SPEECH model \(center.model.title), \(center.model.byteCount) bytes, \(center.model.state) | \(SpeechTry.state())")
      await begin(row, &outcome)
      guard outcome.faults.isEmpty else { return outcome }
      // As the listener would: the language of the show first.
      try? await app.library.setSpeechLanguage("ru", for: row.showID)
      app.startTranscript(row.id)
      let start = ContinuousClock.now
      var (last, seen) = ("", Set<String>())
      func look() {
        let state = center.state(of: row.id)
        let name = "\(state)".prefix { $0 != "(" }
        if seen.insert(String(name)).inserted || "\(state)" != last {
          last = "\(state)"
          write("SPEECH \(state) after \(Self.seconds(since: start)) s | \(SpeechTry.state())")
        }
      }
      func isWorking() -> Bool {
        look()
        return if case .recognizing = center.state(of: row.id) { true } else { false }
      }
      let isBegun = await wait(for: 1500) { isWorking() || center.state(of: row.id) == .complete }
      guard isBegun else { return Outcome(text: "\(center.state(of: row.id))", faults: ["did not begin"]) }
      func measure(_ name: String, _ minutes: Int) async {
        let (from, since) = (await currentSecond(row.id), ContinuousClock.now)
        for minute in 1...minutes {
          let stretch = await follow(atLeast: 60)
          look()
          write("MINUTE \(name) \(minute)/\(minutes) \(stretch.text), dark \(Int(stretch.dark * 100)) % | \(stretch.faults.isEmpty ? "ok" : "FAILED")")
          outcome.faults += stretch.faults.map { "\(name) \(minute): \($0)" }
          if center.state(of: row.id) == .complete || isOutOfRoom { break }
        }
        let speed = (await currentSecond(row.id) - from) / ((ContinuousClock.now - since) / .seconds(1))
        write("SPEECH speed \(name) \(Self.seconds(speed)) times real time")
        outcome.text += "\(name) \(Self.seconds(speed))x; "
      }
      await measure("front", 3)
      UIApplication.shared.isIdleTimerDisabled = false
      if center.state(of: row.id) != .complete, await goToBackground(&outcome) { await measure("background", max(1, minutes)) }
      // To the end, with the voices, while the sound goes on.
      let begun = ContinuousClock.now
      while center.state(of: row.id) != .complete || !center.isIdle, ContinuousClock.now - begun < .seconds(2400), !isOutOfRoom {
        let stretch = await follow(atLeast: 60)
        look()
        write("MINUTE rest \(stretch.text) | \(stretch.faults.isEmpty ? "ok" : "FAILED") | \(SpeechTry.state())")
        outcome.faults += stretch.faults.map { "rest: \($0)" }
        if !app.playback.isPlaying { break }
        if case .failed = center.state(of: row.id) { break }
      }
      let voices = Set((await current(app.library.phrases(of: row.id)) ?? []).compactMap(\.voice)).count
      write("SPEECH end \(center.state(of: row.id)), voices \(voices), after \(Self.seconds(since: start)) s")
      outcome.text += "voices \(voices); "
      if center.state(of: row.id) != .complete { outcome.faults.append("not complete") }
      center.pause(row.id)
      for phrase in await current(app.library.phrases(of: row.id)) ?? [] {
        write("TEXT \(Self.seconds(phrase.start)) \(phrase.voice ?? 0) \(phrase.text)")
      }
      return outcome
    }

    /// Whisper small makes the text of an episode of 48 minutes in the background while another episode sounds: how much of the processor is
    /// used in any 60 s? Over about 48 s iOS ends the app, and then there is no PLAN DONE.
    private func speechWhileAnotherPlays() async -> Outcome {
      var outcome = Outcome()
      let rows = await episodes(of: feeds[1])
      guard let row = rows.first(where: { $0.title.contains("офигительные истории") }),
        let other = rows.first(where: { $0.title.contains("Сакагучи") })
      else { return Outcome(faults: ["no episodes"]) }
      let center = app.transcription
      write("SPEECH model \(center.model.title), \(center.model.state) | \(SpeechTry.state())")
      try? await app.library.setSpeechLanguage("ru", for: row.showID)
      // Not `app.startTranscript`: since iOS 26 that asks for a task of the background with a sign on the screen, and this is about the sound alone.
      center.start(row.id, language: "ru")
      func isBegun() -> Bool { if case .recognizing = center.state(of: row.id) { true } else { false } }
      guard await wait(for: 1500, isBegun) else { return Outcome(text: "\(center.state(of: row.id))", faults: ["did not begin"]) }
      write("SPEECH begun, \(center.state(of: row.id)) | \(SpeechTry.state())")
      await begin(other, &outcome)
      guard outcome.faults.isEmpty, await goToBackground(&outcome) else { return outcome }

      var samples = [SpeechTry.processorSample()]
      let sampler = Task {
        while !Task.isCancelled {
          try? await Task.sleep(for: .seconds(1))
          samples.append(SpeechTry.processorSample())
        }
      }
      defer { sampler.cancel() }
      let (from, start) = (await currentSecond(row.id), ContinuousClock.now)
      var (minute, worst, hasFifteen, stuck) = (0, 0.0, false, 0)
      // The text, and after it the voices, which work on the processor most.
      while ContinuousClock.now - start < .seconds(3600), !isOutOfRoom {
        minute += 1
        let first = samples.count - 1
        let stretch = await follow(atLeast: 60)
        let used = samples.last!.used - samples[first].used
        var most = 0.0
        for index in first..<samples.count {
          // Before the first sample the listener had the app in front: that is not the background.
          let before = samples.last { $0.at <= samples[index].at - 60 } ?? samples[0]
          most = max(most, samples[index].used - before.used)
        }
        worst = max(worst, most)
        let done = await currentSecond(row.id) - from
        var faults = stretch.faults
        if most > 44 { faults.append("processor \(Self.seconds(most)) s in 60 s") }
        if appState != "background" { faults.append("the app was in front") }
        write(
          "MINUTE cpu \(minute): \(Self.seconds(used)) s of the processor, most in any 60 s \(Self.seconds(most)), \(center.state(of: row.id)),"
            + " text \(Int(done)) s in the background, idle \(center.isIdle), full power \(center.hasFullPower) | \(stretch.text) | \(faults.isEmpty ? "ok" : "FAILED: " + faults.joined(separator: "; ")) | \(SpeechTry.state())")
        outcome.faults += faults.map { "minute \(minute): \($0)" }
        if done >= 900, !hasFifteen {
          hasFifteen = true
          write("SPEECH 15 minutes of text in the background after \(Self.seconds(since: start)) s")
        }
        stuck = if case .waiting(.screen, _) = center.state(of: row.id) { stuck + 1 } else { 0 }
        if stuck == 5 {
          outcome.faults.append("one piece takes too much of the processor for the background, the text waits for the screen")
          break
        }
        if center.state(of: row.id) == .complete, center.isIdle || !app.playback.isPlaying { break }
        if !app.playback.isPlaying { outcome.faults.append("nothing plays any more"); break }
        if case .failed = center.state(of: row.id) { break }
      }
      let voices = Set((await current(app.library.phrases(of: row.id)) ?? []).compactMap(\.voice)).count
      outcome.text += "most in any 60 s \(Self.seconds(worst)) s of the processor, \(minute) minutes, \(center.state(of: row.id)), voices \(voices)"
      if !hasFifteen { outcome.faults.append("less than 15 minutes of text") }
      center.pause(row.id)
      return outcome
    }

    private func currentSecond(_ id: EpisodeID) async -> Double {
      await current(app.library.transcripts())?.first { $0.id == id }?.doneUntil ?? 0
    }

    // MARK: - 6, 7. In the background

    /// The script puts Settings in front when it reads the word.
    private func goToBackground(_ outcome: inout Outcome) async -> Bool {
      guard appState != "background" else { return true }
      write("READY for the background")
      let isThere = await wait(for: 180) { appState == "background" }
      if !isThere { outcome.faults.append("the app is still in front") }
      return isThere
    }

    private func background() async -> Outcome {
      UIApplication.shared.isIdleTimerDisabled = false  // this one needs the screen dark
      var outcome = Outcome()
      guard await playSomething(&outcome) else { return outcome }
      let needed = Double(minutes) * 60 * Double(app.player.rate) + 300
      if let duration = app.player.duration, duration - app.player.position < needed { app.playback.seek(to: 60) }
      guard await goToBackground(&outcome) else { return outcome }
      #if !targetEnvironment(simulator)
        if !(await wait(for: 300, { screen == "dark" })) { write("the screen did not go dark in 300 s: the minutes start lit") }
      #endif
      let start = engine.snapshot.time
      let processor = SpeechTry.processorSample()
      var (dark, byClock) = (0.0, 0)
      for minute in 1...minutes {
        let stretch = await follow(atLeast: 60)
        write("MINUTE \(minute)/\(minutes) \(stretch.text), dark \(Int(stretch.dark * 100)) % | \(stretch.faults.isEmpty ? "ok" : "FAILED")")
        outcome.faults += stretch.faults.map { "minute \(minute): \($0)" }
        dark += stretch.dark / Double(minutes)
        if stretch.unheard == nil { byClock += 1 }
        if appState != "background" { outcome.faults.append("minute \(minute): the app was in front") }
        if !app.playback.isPlaying || isOutOfRoom { break }
      }
      let now = SpeechTry.processorSample()
      outcome.text +=
        "\(Self.seconds(start))-\(Self.seconds(engine.snapshot.time)), processor \(String(format: "%.1f", (now.used - processor.used) / (now.at - processor.at) * 100)) %, \(minutes) minutes, screen dark \(Int(dark * 100)) %, judged by the clock only: \(byClock)"
      return outcome
    }

    private func endOfEpisode() async -> Outcome {
      var outcome = Outcome()
      guard await playSomething(&outcome), let old = app.playback.item?.row,
        let other = await episode(otherThan: old)
      else {
        if outcome.faults.isEmpty { outcome.faults.append("no second episode: run feeds first") }
        return outcome
      }
      guard hasRoom(for: other) else {
        outcome.faults.append("REFUSED: no room for the next episode and 1 GB, free \(Self.freeBytes())")
        return outcome
      }
      for row in await current(app.library.queue()) ?? [] { try? await app.library.remove(row.id) }
      app.setRule(.queue, for: .everywhere)
      try? await app.library.enqueue(other.id)
      if !(await wait(for: 10) { app.playback.next?.id == other.id }) { outcome.faults.append("the queued episode is not the next one") }
      guard await goToBackground(&outcome), await wait(for: 60, { app.player.fileDuration != nil }), let duration = app.player.duration
      else {
        outcome.faults.append("the length is not known")
        return outcome
      }
      app.playback.seek(to: duration - 40)
      var last = 0.0
      var end = ContinuousClock.now
      let isNext = await wait(for: 180) {
        if app.player.current == old.id, !engine.snapshot.isSeeking { (last, end) = (engine.snapshot.time, .now) }
        return app.player.current == other.id
      }
      guard isNext else {
        outcome.faults.append("the next one did not open, status \(app.player.status) at \(Self.seconds(app.playback.position))")
        return outcome
      }
      // After the end the place goes back to 0, so the last one seen may be that.
      outcome.text += "last seen at \(Self.seconds(last)) of \(Self.seconds(duration)), next: "
      await listen(for: other, since: end, &outcome, limit: 60)
      if !((await current(app.library.row(old.id)) ?? nil)?.isFinished ?? false) { outcome.faults.append("the old one is not marked as heard") }
      if appState != "background" { outcome.faults.append("the app was in front") }
      let stretch = await follow(atLeast: 20)
      outcome.text += stretch.text
      outcome.faults += stretch.faults
      return outcome
    }

    /// One minute: it fades, stops once, and the volume is back for what is played next.
    private func sleepTimer() async -> Outcome {
      var outcome = Outcome()
      guard await playSomething(&outcome), await goToBackground(&outcome) else { return outcome }
      let start = ContinuousClock.now
      guard app.playback.startSleepTimer(.minutes(1)) else {
        outcome.faults.append("the timer did not start")
        return outcome
      }
      var lowest = engine.volume
      let hasStopped = await wait(for: 90) {
        lowest = min(lowest, engine.volume)
        return app.player.status == .paused
      }
      let after = (ContinuousClock.now - start) / .seconds(1)
      outcome.text += "stopped after \(Self.seconds(after)) s, lowest volume \(lowest) of \(Self.volume)"
      guard hasStopped else {
        outcome.faults.append("did not stop in 90 s")
        return outcome
      }
      if abs(after - 60) > 3 { outcome.faults.append("stopped after \(Self.seconds(after)) s") }
      if lowest > Self.volume / 5 { outcome.faults.append("did not fade") }
      if !(await wait(for: 3) { engine.volume == Self.volume }) { outcome.faults.append("the volume stayed at \(engine.volume)") }
      if app.playback.sleep.isRunning { outcome.faults.append("still runs") }
      // At once: iOS puts an app to sleep that is paused in the background.
      app.playback.toggle()
      _ = await wait(for: 10) { app.player.status == .playing }
      let stretch = await follow(atLeast: 45)
      outcome.text += ", played on: \(stretch.text)"
      outcome.faults += stretch.faults
      if engine.volume != Self.volume { outcome.faults.append("the volume is \(engine.volume)") }
      if appState != "background" { outcome.faults.append("the app was in front") }
      return outcome
    }

    // MARK: - 8. After a kill

    private func afterRestart() async -> Outcome {
      var outcome = Outcome()
      let shown = app.playback.position
      guard let last = lastTickBefore(), let id = app.playback.item?.id, let row = await current(app.library.row(id)) ?? nil else {
        outcome.faults.append("no run before this one, or no episode of the last time")
        return outcome
      }
      write("RESTORED position \(Self.seconds(shown)), last tick before the kill \(Self.seconds(last))")
      if abs(shown - last) > 1 { outcome.faults.append("shows \(Self.seconds(shown)) and not \(Self.seconds(last))") }
      try? await Task.sleep(for: .seconds(15))
      let early = asked.records()
      if app.player.current != nil { outcome.faults.append("an episode was opened by itself") }
      let audio = early.count { $0.isAudio }
      if audio > 0 { outcome.faults.append("\(audio) requests for audio by itself") }
      outcome.text += "off by \(Self.seconds(shown - last)) s, requests in 15 s: audio \(audio), feeds and covers \(early.count - audio); "

      let start = ContinuousClock.now
      app.playback.openSaved()
      _ = await wait(for: 30) { app.playback.isOpen }
      let opened = app.player.position
      if abs(opened - last) > 1.5 { outcome.faults.append("opened at \(Self.seconds(opened)) and not \(Self.seconds(last))") }
      await listen(for: row, since: start, &outcome, limit: 90)
      return outcome
    }

    // MARK: - 9. The proxy

    /// Everything of the proxy stays in memory: nothing of it is written, saved or said.
    private func proxy() async -> Outcome {
      var outcome = Outcome()
      guard let text = ProcessInfo.processInfo.environment["KOTCAST_RUN_PROXY"], let (settings, password) = ProxySettings.parse(text)
      else {
        outcome.faults.append("no proxy in the environment, or it cannot be read")
        return outcome
      }
      unsetenv("KOTCAST_RUN_PROXY")
      guard let row = await fresh(of: feeds[0]) else {
        outcome.faults.append("no episode with nothing on disk: run feeds first, or clean")
        return outcome
      }
      // Not `app.setProxy`, which writes to the Keychain and the library.
      network.setProxy(settings, password: password)
      defer { network.setProxy(nil, password: nil) }
      let start = ContinuousClock.now
      let works = await wait(for: 30) { app.network.proxy == .works }
      write("PROXY \(settings.kind) \(app.network.proxy) after \(Self.seconds(since: start)) s")
      guard works else {
        outcome.faults.append("the proxy: \(app.network.proxy)")
        return outcome
      }
      let (before, since) = (audioWasProxied.count, ContinuousClock.now)
      await begin(row, &outcome)
      let stretch = await follow(atLeast: 60)
      let state = app.network.proxy
      let hostMode = app.player.diagnostics.hostMode
      // The way changes: every connection ends, and says how it went.
      network.setProxy(nil, password: nil)
      _ = await wait(for: 10) { audioWasProxied.count > before }
      let proxied = audioWasProxied.dropFirst(before)
      let audio = asked.records(since: since).filter(\.isAudio)
      let largest = audio.map(\.bytes).max() ?? 0
      let isOneStream = hostMode == .normal && largest >= 1_000_000
      outcome.text +=
        "\(settings.kind), \(isOneStream ? "in one stream" : "not in one stream"), the largest of \(audio.count) audio requests \(largest) bytes, \(proxied.count(where: \.self)) of \(proxied.count) connections proxied,"
        + " host \(hostMode); \(stretch.text)"
      if state != .works { outcome.faults.append("the proxy: \(state)") }
      if proxied.isEmpty || proxied.contains(false) { outcome.faults.append("not everything went through the proxy") }
      if !isOneStream { outcome.faults.append("not in one stream") }
      outcome.faults += stretch.faults
      return outcome
    }

    // MARK: - The judge

    /// Follows what plays while `work` runs and for `seconds` at least. The sound may not stand, jump or be rebuilt.
    private func follow(atLeast seconds: Double = 0, _ work: (@MainActor () async -> Void)? = nil) async -> Stretch {
      var stretch = Stretch()
      let rebuilds = app.player.diagnostics.rebuilds
      let id = app.player.current
      let start = ContinuousClock.now
      stretch.from = engine.snapshot.time
      (stretch.to, stretch.statuses) = (stretch.from, ["\(app.player.status)"])
      var isDone = work == nil
      if let work {
        Task {
          await work()
          isDone = true
        }
      }
      var previous = start
      var (looks, darkLooks) = (0.0, 0.0)
      var minimumOnDisk = Double.infinity
      while !isDone || previous - start < .seconds(seconds) {
        try? await Task.sleep(for: .milliseconds(50))
        let now = engine.snapshot
        let at = ContinuousClock.now
        stretch.longestGap = max(stretch.longestGap, (at - previous) / .seconds(1))
        previous = at
        stretch.wentBack = max(stretch.wentBack, stretch.to - now.time)
        stretch.to = now.time
        stretch.statuses.insert("\(app.player.status)")
        let onDisk = app.player.fetchState == .complete ? .infinity : app.player.diagnostics.secondsOnDisk
        minimumOnDisk = min(minimumOnDisk, onDisk)
        looks += 1
        if screen == "dark" { darkLooks += 1 }
      }
      stretch.seconds = (previous - start) / .seconds(1)
      stretch.dark = looks > 0 ? darkLooks / looks : 0
      stretch.rebuilds = app.player.diagnostics.rebuilds - rebuilds

      if stretch.to > stretch.from, let last = probe.lastDecoded, last > start {
        let range = stretch.from...stretch.to
        let gaps = probe.unheard(in: range)
        // The probe calls exact zeros unheard. With the data on disk they are pauses of the recording.
        if minimumOnDisk > 3 {
          let zeros = probe.pieces.filter { $0.peak == 0 && $0.at > start - .seconds(5) }
          for gap in gaps {
            stretch.silent += zeros.reduce(0) { $0 + max(0, min($1.to, gap.upperBound) - max($1.from, gap.lowerBound)) }
          }
        }
        stretch.gaps = gaps
        stretch.unheard = max(0, gaps.reduce(0) { $0 + $1.upperBound - $1.lowerBound } - stretch.silent)
        if gaps.reduce(0, { $0 + $1.upperBound - $1.lowerBound }) > mostUnheard { describe(gaps, since: start) }
      }

      let stood = stretch.seconds - (stretch.to - stretch.from) / Double(app.player.rate)
      if app.player.current != id { stretch.faults.append("another episode is open") }
      if stood > mostStood { stretch.faults.append("the sound stood for \(Self.seconds(stood)) s") }
      if stood < -mostStood { stretch.faults.append("the sound jumped by \(Self.seconds(-stood)) s") }
      if stretch.wentBack > 0.05 { stretch.faults.append("went back by \(Self.seconds(stretch.wentBack)) s") }
      if stretch.rebuilds > 0 { stretch.faults.append("rebuilt \(stretch.rebuilds) times") }
      if stretch.longestGap > longestGapAllowed { stretch.faults.append("the app stood still for \(Self.seconds(stretch.longestGap)) s") }
      if let unheard = stretch.unheard, unheard > mostUnheard { stretch.faults.append("\(Self.seconds(unheard)) s never sounded") }
      return stretch
    }

    /// What the probe got around the gaps, run by run: tells a decoder that gave silence from one that skipped.
    private func describe(_ gaps: [ClosedRange<Double>], since start: ContinuousClock.Instant) {
      var runs: [(from: Double, to: Double, at: ContinuousClock.Instant, isSound: Bool)] = []
      for piece in probe.pieces where piece.at > start && gaps.contains(where: { piece.to > $0.lowerBound - 1 && piece.from < $0.upperBound + 1 }) {
        if let last = runs.last, last.isSound == (piece.peak > 0), abs(last.to - piece.from) < 0.01 {
          runs[runs.count - 1].to = piece.to
        } else {
          runs.append((piece.from, piece.to, piece.at, piece.peak > 0))
        }
      }
      for run in runs.prefix(20) {
        write(
          "PROBE \(run.isSound ? "sound" : "zeros") \(Self.seconds(run.from))-\(Self.seconds(run.to)),"
            + " decoded \(Self.seconds(since: run.at)) s ago")
      }
    }

    // MARK: - Helpers

    /// Looks every 50 ms; `false` when the time is over first.
    private func wait(for seconds: Double, _ isTrue: () -> Bool) async -> Bool {
      let start = ContinuousClock.now
      while !isTrue() {
        guard ContinuousClock.now - start < .seconds(seconds) else { return false }
        try? await Task.sleep(for: .milliseconds(50))
      }
      return true
    }

    private func hasRoom(for row: EpisodeItem) -> Bool {
      let missing = max(0, (row.byteCount ?? 300_000_000) - (app.downloads.stored[row.id]?.bytes ?? 0))
      return Self.freeBytes() >= Self.keptFree + missing
    }

    private func current<Value: Sendable>(_ stream: AsyncStream<Value>) async -> Value? {
      for await value in stream { return value }
      return nil
    }

    private func episodes(of id: ShowID) async -> [EpisodeItem] { await current(app.library.episodes(of: id)) ?? [] }

    private func episodes(of feed: URL) async -> [EpisodeItem] {
      guard let id = try? await app.library.showID(at: feed) else { return [] }
      return await episodes(of: id)
    }

    private func newest(of feed: URL) async -> EpisodeItem? { await episodes(of: feed).first }
    private func fresh(of feed: URL) async -> EpisodeItem? { await episodes(of: feed).first { app.downloads.stored[$0.id] == nil } }

    /// The newest of the other show.
    private func episode(otherThan row: EpisodeItem) async -> EpisodeItem? {
      for feed in feeds { if let first = await newest(of: feed), first.showID != row.showID { return first } }
      return nil
    }
  }
#endif
