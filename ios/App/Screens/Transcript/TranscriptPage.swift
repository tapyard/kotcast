import AudioCore
import DesignSystem
import Library
import SwiftUI
import Transcription

/// The text of an episode with the player below it: it follows the sound until the listener scrolls.
struct TranscriptPage: View {
  var id: EpisodeID
  /// Opens here instead of at the place of the episode, and stays.
  var place: TimeInterval?

  @Environment(AppModel.self) private var app
  @State private var item: EpisodeItem?
  @State private var history: ListeningHistory?
  /// Both `nil` until read.
  @State private var text: TranscriptBody?
  @State private var chapters: [Chapter]?
  /// The start of the one that sounds.
  @State private var soundingChapter: TimeInterval?
  @State private var names: [Int: String] = [:]
  @State private var clips: [Clip] = []
  @State private var marks = TranscriptMarks()
  @State private var isFollowing = true
  @State private var target: TranscriptText.Target?
  /// Where an episode that is not in the player is to begin, chosen at the bottom.
  @State private var chosenPlace: TimeInterval?
  @State private var query = ""
  @State private var search = TranscriptSearch()

  var body: some View {
    let state = app.transcription.state(of: id)
    ReaderPage("Расшифровка", subtitle: item?.title ?? "") {
      Field("Найти в выпуске", text: $query, kind: .search) { go(1) }
      if search.isDone { MatchRow(index: search.index, count: search.hits.count, previous: { go(-1) }, next: { go(1) }) }
      if let end = text?.phrases.last?.end, state != .complete {
        Note("Готово до \(Format.clock(end)). \(state.text ?? "")").padding(.top, 8)
      }
    } content: { covered in
      if let text, let chapters, !text.phrases.isEmpty {
        let places = chapters.places(in: text.phrases)
        TranscriptText(
          text.shown, chapters: places.map { TranscriptChapter(title: $0.title, phrase: $0.phrase) },
          currentChapter: places.firstIndex { $0.start == soundingChapter }, voiceNames: names, marks: marks, isFollowing: isFollowing,
          target: target, bottomInset: covered,
          actions: TranscriptText.Actions(
            play: play, nameVoice: { app.router.sheet = .voiceName(id, voice: $0) }, openNotes: openNotes,
            save: { app.saveClip($0, of: id) }, dragged: { isFollowing = false }))
      } else if text != nil {
        NoText(id: id, state: state)
      }
    } dock: {
      TranscriptDock(
        id: id, item: item, history: history, chosenPlace: $chosenPlace, isFollowing: $isFollowing, hasText: text?.phrases.isEmpty == false)
    }
    .background {
      if let text {
        PlaceWatch(
          id: id, starts: text.starts, chapters: chapters ?? [], savedPlace: chosenPlace ?? item?.listedPosition, history: history
        ) { new in
          (marks.current, marks.heard, marks.flag) = (new.current, new.heard, new.flag)
          soundingChapter = new.chapter
        }
      }
    }
    .task { for await new in app.library.row(id) { item = new } }
    .task { await app.readChapters(of: id) }
    .task { for await new in app.library.episode(id) { chapters = new.map(ChapterResolver.resolve) ?? [] } }
    .task { for await new in app.library.history(of: id) { history = new } }
    .task { for await new in app.library.voiceNames(of: id) { names = new } }
    .task {
      for await new in app.library.note(of: id) {
        clips = new?.clips ?? []
        marks.saved = clips.compactMap { $0.marked.map { TranscriptPlace($0.lowerBound)..<TranscriptPlace($0.upperBound) } }
      }
    }
    .task {
      if place != nil { isFollowing = false }
      for await new in app.library.phrases(of: id) {
        let isFirst = text?.phrases.isEmpty ?? true
        let new = await TranscriptBody.read(new)
        text = new
        if isFirst, let place, let phrase = new.phrase(at: place) { scroll(to: TranscriptPlace(phrase: phrase, offset: 0)) }
      }
    }
    .task(id: SearchKey(query: query, count: text?.phrases.count ?? 0)) { await find() }
  }

  private func scroll(to place: TranscriptPlace) {
    isFollowing = false
    target = TranscriptText.Target(place, id: (target?.id ?? 0) + 1)
  }

  private func play(_ phrase: Int) {
    guard let text, text.phrases.indices.contains(phrase) else { return }
    if let hit = search.hits.firstIndex(where: { $0.lowerBound.phrase == phrase }) { choose(hit) }
    marks.current = phrase
    isFollowing = true
    chosenPlace = nil
    app.jump(to: text.starts[phrase], in: id)
  }

  private func openNotes(_ phrase: Int) {
    let here = clips.filter { $0.marked.map { $0.lowerBound.phrase <= phrase && phrase <= $0.upperBound.phrase } ?? false }
    guard let first = here.first else { return }
    if here.count == 1 {
      app.router.sheet = .clipActions(id, first.id, inNote: false)
    } else {
      app.router.push(.note(id, clip: first.id))
    }
  }

  // MARK: - Search

  private struct SearchKey: Equatable {
    var query: String
    var count: Int
  }

  private func find() async {
    let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !words.isEmpty, let text else {
      search = TranscriptSearch()
      (marks.hits, marks.chosenHit) = ([:], nil)
      return
    }
    try? await Task.sleep(for: .milliseconds(250))
    guard !Task.isCancelled else { return }
    let found = await Library.marks(of: words, language: app.transcription.language(of: id) ?? "ru", in: text.phrases)
    guard !Task.isCancelled else { return }
    let isNew = search.query != words
    let old = search.index
    search = TranscriptSearch(query: words, marks: found)
    marks.hits = found
    if isNew {
      let first = search.hits.firstIndex { $0.lowerBound.phrase >= marks.current ?? 0 } ?? 0
      if search.hits.isEmpty { marks.chosenHit = nil } else { choose(first, scrolls: true) }
    } else {
      search.index = old
    }
  }

  private func go(_ step: Int) {
    guard !search.hits.isEmpty else { return }
    let count = search.hits.count
    choose(((search.index ?? 0) + step + count) % count, scrolls: true)
  }

  private func choose(_ index: Int, scrolls: Bool = false) {
    search.index = index
    marks.chosenHit = search.hits[index]
    if scrolls { scroll(to: search.hits[index].lowerBound) }
  }
}

/// The phrases, and what the page asks of them again and again.
private struct TranscriptBody {
  var phrases: [Phrase]
  var shown: [TranscriptPhrase]
  var starts: [TimeInterval]

  @concurrent static func read(_ phrases: [Phrase]) async -> TranscriptBody {
    TranscriptBody(
      phrases: phrases, shown: phrases.map { TranscriptPhrase(start: $0.start, text: $0.text, voice: $0.voice) },
      starts: phrases.map(\.start))
  }

  func phrase(at time: TimeInterval) -> Int? { starts.phrase(at: time) }
}

extension [TimeInterval] {
  /// The first one that begins at this second or later.
  fileprivate func first(from time: TimeInterval) -> Int {
    var (low, high) = (0, count)
    while low < high {
      let middle = (low + high) / 2
      if self[middle] < time { low = middle + 1 } else { high = middle }
    }
    return low
  }

  /// The one that sounds then. A jump may land a little before its phrase.
  fileprivate func phrase(at time: TimeInterval) -> Int? {
    let next = first(from: time + 0.3)
    return next > 0 ? next - 1 : nil
  }
}

private struct TranscriptSearch {
  var query = ""
  var hits: [Range<TranscriptPlace>] = []
  var index: Int?
  var isDone: Bool { !query.isEmpty }

  init() {}

  init(query: String, marks: [Int: [Range<Int>]]) {
    self.query = query
    hits = marks.keys.sorted().flatMap { phrase in
      marks[phrase, default: []].map {
        TranscriptPlace(phrase: phrase, offset: $0.lowerBound)..<TranscriptPlace(phrase: phrase, offset: $0.upperBound)
      }
    }
  }
}

extension TranscriptPlace {
  fileprivate init(_ place: TextPlace) { self.init(phrase: place.phrase, offset: place.offset) }
}

/// Reads the position, and tells the page only when another phrase sounds.
private struct PlaceWatch: View {
  struct Moment: Equatable {
    var current: Int?
    var heard: [Range<Int>]
    var flag: TranscriptMarks.Flag?
    var chapter: TimeInterval?
  }

  var id: EpisodeID
  var starts: [TimeInterval]
  var chapters: [Chapter]
  var savedPlace: TimeInterval?
  var history: ListeningHistory?
  var changed: (Moment) -> Void
  @Environment(AppModel.self) private var app

  var body: some View { Color.clear.onChange(of: moment, initial: true) { changed(moment) } }

  private var moment: Moment {
    let isCurrent = app.isOpen(file: id)
    let place = isCurrent ? app.playback.position : savedPlace
    let stretches =
      isCurrent && app.playback.isOpen ? app.playback.listening.heard.map { ($0.from, $0.to) } : history?.segments.map { ($0.from, $0.to) } ?? []
    let heard = stretches.compactMap { from, to in
      let (first, last) = (starts.first(from: from - 0.3), starts.first(from: to - 0.3))
      return first < last ? first..<last : nil
    }
    let flag = isCurrent ? app.flag : nil
    return Moment(
      current: place.flatMap(starts.phrase), heard: heard,
      flag: flag.flatMap { time in starts.phrase(at: time).map { TranscriptMarks.Flag(phrase: $0, time: time) } },
      // As the player has it: by the time, for the text may not have come so far.
      chapter: place.flatMap { place in chapters.last { $0.start <= place + 0.5 }?.start })
  }
}

/// The player of the page. An episode that is not open shows its saved place, and begins there.
private struct TranscriptDock: View {
  var id: EpisodeID
  var item: EpisodeItem?
  var history: ListeningHistory?
  @Binding var chosenPlace: TimeInterval?
  @Binding var isFollowing: Bool
  var hasText: Bool
  @Environment(AppModel.self) private var app

  var body: some View {
    let playback = app.playback
    let isCurrent = app.isOpen(file: id)
    ReaderDock(
      isCurrent && playback.isOpen ? app.timeline() : saved, isPlaying: isCurrent && app.playback.isPlaying, note: isCurrent ? waiting : nil,
      follow: isFollowing || !hasText ? nil : { isFollowing = true },
      seek: { place in
        if isCurrent { app.seek(to: place) } else { chosenPlace = place }
        isFollowing = true
      },
      returnToFlag: {
        app.returnToFlag()
        isFollowing = true
      },
      back: { if isCurrent { playback.skipBack() } else { move(-TimeInterval(app.settings.skipSteps.back)) } },
      toggle: {
        if isCurrent { playback.toggle() } else { playback.play(id, at: chosenPlace) }
        if !isCurrent || !app.playback.isPlaying { isFollowing = true }
      },
      forward: { if isCurrent { playback.skipForward() } else { move(TimeInterval(app.settings.skipSteps.forward)) } })
  }

  private var place: TimeInterval { app.isOpen(file: id) ? app.playback.position : chosenPlace ?? item?.listedPosition ?? 0 }

  private func move(_ seconds: TimeInterval) {
    chosenPlace = min(max(place + seconds, 0), max((item?.duration ?? .infinity) - 1, 0))
  }

  private var saved: TimelineData {
    let duration = item?.duration
    func share(_ time: TimeInterval) -> Double { duration.map { min(max(time / $0, 0), 1) } ?? 0 }
    return TimelineData(
      position: place, duration: duration,
      heard: (history?.segments ?? []).filter { $0.from < $0.to }.map { share($0.from)..<max(share($0.from), share($0.to)) },
      loaded: app.downloadState(of: id) == .downloaded ? [0..<1] : [], chapters: [], flag: nil, levels: [])
  }

  private var waiting: LocalizedStringResource? {
    guard app.playback.status == .waitingForNetwork else { return nil }
    if app.isSoundGone { return "Выпуск недоступен" }
    if app.hasEpisodeNetwork { return nil }
    return app.network.isHeldForWiFi ? "Ожидание Wi-Fi" : "Ожидание сети"
  }
}

/// Nothing to read yet, or not any more.
private struct NoText: View {
  var id: EpisodeID
  var state: TranscriptionCenter.State
  @Environment(AppModel.self) private var app

  var body: some View {
    ScrollView {
      EmptyState("Текста пока нет", text: .verbatim(state.text ?? "")) {
        if !state.isRunning, state != .complete { ActionButton("Расшифровать", icon: .transcript) { app.transcribe(id) } }
      }
      .padding(.horizontal, 20)
    }
  }
}
