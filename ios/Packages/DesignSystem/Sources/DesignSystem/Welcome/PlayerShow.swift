import SwiftUI

/// The controls of the real player at work, without a finger and without a sound: for the first launch. A script moves them by the same
/// values the app gives them.
///
/// It takes the room it gets and keeps the usual size of its text. VoiceOver passes by: what it shows must stand in words beside it.
public struct PlayerShow: View {
  public enum Scene: Sendable {
    /// The network goes away and comes back; the sound goes on.
    case offline
    /// Words are found in the transcript, and the phrase goes into the note.
    case transcript
    /// Another speed and pitch, kept for the podcast; then a place is found on the zoomed track.
    case sound
  }

  @Environment(\.theme) private var theme
  @Environment(\.metrics) private var metrics
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private let scene: Scene
  private let episode: Episode
  private let isRunning: Bool

  /// - Parameters:
  ///   - episode: what plays; `.transcript` has a text of its own and says so.
  ///   - isRunning: it is on the screen. It begins anew each time; with Reduce Motion it shows one moment and stands still.
  public init(_ scene: Scene, episode: Episode, isRunning: Bool) {
    self.scene = scene
    self.episode = episode
    self.isRunning = isRunning
  }

  public var body: some View {
    GeometryReader { area in
      let scale = min(1, area.size.height / (scene.height + (episode.title.count > 25 ? 28 : 0)), area.size.width / 330)
      Group {
        switch scene {
        case .offline: OfflineScene(episode: episode, isRunning: isRunning && !reduceMotion)
        case .transcript:
          #if canImport(UIKit)
            TranscriptScene(isRunning: isRunning && !reduceMotion)
          #endif
        case .sound: SoundScene(episode: episode, isRunning: isRunning && !reduceMotion)
        }
      }
      .frame(width: area.size.width / max(scale, 0.1), height: area.size.height / max(scale, 0.1))
      .scaleEffect(scale)
      .frame(width: area.size.width, height: area.size.height)
    }
    .foregroundStyle(.ink)
    .tint(Paint(name: .accent))
    .clipShape(theme.rounded(metrics.card))
    .plate(.page, metrics.card, hasShadow: true)
    // The frame of the drawn themes is under the scene; the shadow is only that of the paper, not of all that lies on it.
    .overlay { theme.rounded(metrics.card).strokeBorder(theme.isDrawn ? .frame : .line, lineWidth: theme == .pixel ? 2 : 1) }
    .background { if !theme.isDrawn { theme.rounded(metrics.card).fill(.page).shadow(color: .black.opacity(0.1), radius: 14, y: 5) } }
    .dynamicTypeSize(.large)
    .environment(\.isShow, true)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

extension PlayerShow.Scene {
  /// Less than this makes everything smaller.
  fileprivate var height: CGFloat {
    switch self {
    case .offline: 392
    case .transcript: 330
    case .sound: 372
    }
  }
}

extension EnvironmentValues {
  /// Nobody touches it: no ticks for the finger, nothing for VoiceOver.
  @Entry var isShow = false
  /// Where the finger of a script stands on the timeline, as a share of its width; `nil`: it has let go.
  @Entry var showHand: Double?
}

/// A soft shadow of its own under a plate.
private struct Paper: View {
  @Environment(\.theme) private var theme
  var corner: CGFloat

  var body: some View { if !theme.isDrawn { theme.rounded(corner).fill(.panel).shadow(color: .black.opacity(0.16), radius: 9, y: 2) } }
}

/// Where a script presses.
struct ShowFinger: View {
  static let side: CGFloat = 44
  @Environment(\.theme) private var theme
  var isDown: Bool

  var body: some View {
    theme.form(Circle()).fill(Color.gray.opacity(0.32))
      .overlay { theme.form(Circle()).strokeBorder(.white.opacity(0.75), lineWidth: 2) }
      .frame(width: Self.side, height: Self.side)
      .shadow(color: .black.opacity(theme.isDrawn ? 0 : 0.2), radius: 5, y: 2)
      .scaleEffect(isDown ? 0.82 : 1.15)
      .allowsHitTesting(false)
  }
}

// MARK: - The episode

extension PlayerShow {
  /// What the player seems to play: one of the listener, or `invented`.
  public struct Episode: Equatable, Sendable {
    public var title: String
    public var show: String
    public var cover: CoverArt?
    public var duration: TimeInterval
    var chapters: [ChapterItem]

    /// - Parameter duration: more than a minute.
    public init(title: String, show: String, cover: CoverArt?, duration: TimeInterval, chapters: [ChapterItem] = []) {
      self.title = title
      self.show = show
      self.cover = cover
      self.duration = duration
      self.chapters = chapters
    }

    /// One that does not exist: no podcast is used without its authors.
    @MainActor public static var invented: Episode {
      Episode(
        title: String(localized: "Как лифт изменил города", bundle: .module), show: String(localized: "Городские истории", bundle: .module),
        cover: house, duration: 2520,
        chapters: [
          ChapterItem(start: 0, title: String(localized: "С чего всё началось", bundle: .module)),
          ChapterItem(start: 372, title: String(localized: "Дом без лифта", bundle: .module)),
          ChapterItem(start: 880, title: String(localized: "Первый лифт с тормозом", bundle: .module)),
          ChapterItem(start: 1374, title: String(localized: "Гонка небоскрёбов", bundle: .module)),
          ChapterItem(start: 2010, title: String(localized: "Вопросы слушателей", bundle: .module)),
        ])
    }

    /// As loud as speech is: words, and a pause now and then. Of an episode that is not here yet nobody knows better.
    @MainActor private static let levels: [Float] = (0..<Timeline.barCount).map { index in
      let x = Double(index)
      let voice = 0.5 + 0.28 * sin(x * 1.7) * cos(x * 0.61) + 0.2 * sin(x * 3.9 + 1)
      return Float(index % 17 == 11 ? 0.16 : min(max(voice, 0.14), 0.96))
    }

    /// - Parameter loaded: up to this share.
    @MainActor func timeline(at position: TimeInterval, loaded: Double, rate: Double = 1) -> TimelineData {
      TimelineData(
        position: position, duration: duration, heard: [0..<max(position / duration, 0.001)], loaded: [0..<max(loaded, 0.001)],
        chapters: chapters.map { $0.start / duration }, chapterNames: chapters.map(\.title),
        levels: Self.levels.enumerated().map { Double($0.offset) / Double(Self.levels.count) < loaded ? $0.element : nil }, rate: rate)
    }

    /// Where the finger of a script goes: near this share, and on the zoomed track on to `end`, the beginning of a chapter if there is one.
    var drag: (rough: Double, end: Double) {
      let span = TimelineGeometry.zoomSpan(duration) / duration
      let starts = chapters.map { $0.start / duration }.filter { (0.4...0.75).contains($0) }
      guard let start = starts.min(by: { abs($0 - 0.55) < abs($1 - 0.55) }) else { return (0.5, 0.7) }
      return (start - 0.2 * span, start + 0.2 * (1 - span))
    }
  }
}

extension PlayerShow.Episode {
  /// A house in the evening, with its lift.
  @MainActor fileprivate static let house = CoverArt(
    Image(size: CGSize(width: 180, height: 180), opaque: true) { context in
      let all = CGRect(x: 0, y: 0, width: 180, height: 180)
      let sky = Gradient(colors: [Color(red: 0.16, green: 0.13, blue: 0.42), Color(red: 0.93, green: 0.45, blue: 0.4)])
      context.fill(Path(all), with: .linearGradient(sky, startPoint: .zero, endPoint: CGPoint(x: 0, y: 180)))
      context.fill(Path(ellipseIn: CGRect(x: 124, y: 22, width: 30, height: 30)), with: .color(Color(red: 1, green: 0.9, blue: 0.7)))
      let wall = Color(red: 0.09, green: 0.08, blue: 0.2), light = Color(red: 1, green: 0.82, blue: 0.42)
      context.fill(Path(CGRect(x: 10, y: 104, width: 44, height: 76)), with: .color(wall.opacity(0.75)))
      context.fill(Path(CGRect(x: 126, y: 84, width: 46, height: 96)), with: .color(wall.opacity(0.75)))
      context.fill(Path(CGRect(x: 48, y: 40, width: 84, height: 140)), with: .color(wall))
      for floor in 0..<6 {
        for window in 0..<3 where (floor * 2 + window) % 4 != 1 {
          let x: CGFloat = window == 2 ? 112 : 56 + CGFloat(window) * 16
          context.fill(Path(CGRect(x: x, y: 52 + CGFloat(floor) * 21, width: 9, height: 11)), with: .color(light))
        }
      }
      context.fill(Path(CGRect(x: 90, y: 40, width: 15, height: 140)), with: .color(.white.opacity(0.16)))
      context.fill(Path(CGRect(x: 90, y: 72, width: 15, height: 22)), with: .color(.white))
    })
}

private struct EpisodeOfShow: View {
  var episode: PlayerShow.Episode

  var body: some View {
    PlayerHeader(title: episode.title, show: episode.show, cover: episode.cover) {
      Note(LocalizedStringResource.verbatim(Format.duration(episode.duration)))
    } openShow: {
    } openEpisode: {
    }
  }
}

/// Runs a script over and over. The scene goes out between two runs, and `begin` puts everything back while nobody sees it.
private struct Playing: ViewModifier {
  var isRunning: Bool
  var begin: @MainActor () -> Void
  /// What is seen when nothing moves.
  var still: @MainActor () -> Void
  /// Throws when the scene is left.
  var script: @MainActor () async throws -> Void
  @State private var isOut = false

  func body(content: Content) -> some View {
    content
      .opacity(isOut ? 0 : 1)
      .task(id: isRunning) {
        guard isRunning else {
          isOut = false
          return still()
        }
        do {
          while true {
            begin()
            withAnimation(.easeOut(duration: 0.25)) { isOut = false }
            try await script()
            withAnimation(.easeIn(duration: 0.25)) { isOut = true }
            try await pause(0.3)
          }
        } catch {}
      }
  }
}

/// Throws when the scene is left.
@MainActor private func pause(_ seconds: Double) async throws { try await Task.sleep(for: .seconds(seconds)) }

// MARK: - Without a network

/// A moment of the first scene, `time` seconds after its beginning. The sound goes by faster than it would.
struct OfflineMoment: Equatable {
  enum Network: Equatable { case there, gone, back }

  static let length = 11.5
  /// Of the whole episode.
  var share: Double
  var loaded: Double
  var network: Network

  init(at time: Double) {
    let (gone, back) = (2.4, 6.4)
    network = time < gone ? .there : time < back ? .gone : .back
    share = 0.22 + time * 0.0167
    let before = 0.33 + min(time, gone) * 0.05
    loaded = min(1, before + max(0, time - back) * 0.17)
  }

  var download: DownloadState {
    network == .gone ? .waitingForNetwork(loaded) : loaded < 1 ? .loading(loaded) : .downloaded
  }
}

private struct OfflineScene: View {
  var episode: PlayerShow.Episode
  var isRunning: Bool
  @State private var moment = OfflineMoment(at: 4.5)

  var body: some View {
    VStack(spacing: 0) {
      NetworkSign(network: moment.network).padding(.bottom, 12)
      EpisodeOfShow(episode: episode)
      Timeline(episode.timeline(at: moment.share * episode.duration, loaded: moment.loaded), seek: { _ in }, returnToFlag: {})
      DownloadStatus(moment.download).frame(maxWidth: .infinity, minHeight: 44)
      TransportRow(isPlaying: true, rate: 1, openSpeed: {}, back: {}, toggle: {}, forward: {})
    }
    .environment(\.isTight, true)
    .padding(.horizontal, 24)
    .modifier(
      Playing(isRunning: isRunning) {
        moment = OfflineMoment(at: 0)
      } still: {
        moment = OfflineMoment(at: 4.5)
      } script: {
        let start = ContinuousClock.now
        while true {
          let time = (ContinuousClock.now - start) / .seconds(1)
          guard time < OfflineMoment.length else { return }
          moment = OfflineMoment(at: time)
          try await pause(0.04)
        }
      })
  }
}

/// What the scene is about, over the player.
private struct NetworkSign: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  var network: OfflineMoment.Network

  var body: some View {
    let isGone = network == .gone
    HStack(spacing: 6) {
      TextIcon(isGone ? .close : .check, size: isGone ? 12 : 15)
      Text(text)
    }
    .textRole(.smallStrong)
    .foregroundStyle(isGone ? .page : .accent)
    .padding(.horizontal, 14)
    .frame(height: 34)
    .plate(isGone ? .ink : .wash, in: Capsule())
    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: network)
  }

  private var text: LocalizedStringResource {
    switch network {
    case .there: LocalizedStringResource("Сеть есть", bundle: .module)
    case .gone: LocalizedStringResource("Вы в лифте, сети нет", bundle: .module)
    case .back: LocalizedStringResource("Сеть вернулась", bundle: .module)
    }
  }
}

// MARK: - The transcript

#if canImport(UIKit)
  private struct TranscriptScene: View {
    var isRunning: Bool
    @State private var query = ""
    @State private var marks = TranscriptMarks()
    @State private var target: TranscriptText.Target?
    @State private var isFollowing = true
    /// A finger on the field: `nil`, over it, on it.
    @State private var press: Bool?
    @State private var isSaved = false

    private static let word = String(localized: "небоскрёб", bundle: .module)
    private static let found = 6

    var body: some View {
      VStack(spacing: 0) {
        VStack(spacing: 0) {
          // As on its page. Not one of the listener: nobody has transcribed that yet.
          VStack(spacing: 1) {
            Text("Пример расшифровки", bundle: .module).textRole(.strong)
            Text(verbatim: PlayerShow.Episode.invented.show).textRole(.note).foregroundStyle(.muted)
          }
          .padding(.bottom, 10)
          Field(LocalizedStringResource("Найти в выпуске", bundle: .module), text: .constant(query), kind: .search)
            .overlay { if let press { ShowFinger(isDown: press).transition(.opacity) } }
          if !marks.hits.isEmpty { MatchRow(index: 0, count: marks.hits.count, previous: {}, next: {}) }
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 10)
        .background(.page)
        .overlay(alignment: .bottom) { Hairline() }
        TranscriptText(
          Self.phrases, voiceNames: [1: String(localized: "Аня", bundle: .module), 2: String(localized: "Лев", bundle: .module)],
          marks: marks, isFollowing: isFollowing, target: target, bottomInset: 8,
          actions: TranscriptText.Actions(play: { _ in }, nameVoice: { _ in }, openNotes: { _ in }, save: { _ in }, dragged: {}))
      }
      .overlay(alignment: .bottom) {
        if isSaved {
          HStack(spacing: 8) {
            TextIcon(.notes, size: 18).foregroundStyle(.accent)
            Text("Добавлено в заметку", bundle: .module)
          }
          .textRole(.smallStrong)
          .padding(.horizontal, 16)
          .frame(height: 44)
          .plate(.panel, 22, hasShadow: true)
          .background { Paper(corner: 22) }
          .padding(.bottom, 14)
          .transition(.move(edge: .bottom).combined(with: .opacity))
        }
      }
      .modifier(
        Playing(isRunning: isRunning) {
          (query, marks, isFollowing, press, isSaved) = ("", TranscriptMarks(), true, nil, false)
          go(to: 0)
          hear(0)
        } still: {
          (query, press, isSaved, isFollowing) = (Self.word, nil, true, false)
          find()
          save()
        } script: {
          // Once the row of the matches is gone.
          try await pause(0.05)
          go(to: 0)
          for phrase in 1...2 {
            try await pause(1)
            hear(phrase)
          }
          try await pause(0.7)
          withAnimation(.easeOut(duration: 0.2)) { press = false }
          try await pause(0.35)
          withAnimation(.easeOut(duration: 0.12)) { press = true }
          try await pause(0.25)
          withAnimation(.easeOut(duration: 0.2)) { press = nil }
          isFollowing = false
          for letter in Self.word {
            query.append(letter)
            try await pause(0.11)
          }
          find()
          try await pause(1.5)
          hear(Self.found)
          try await pause(1)
          save()
          withAnimation(.easeOut(duration: 0.25)) { isSaved = true }
          try await pause(2.6)
        })
    }

    private func go(to phrase: Int) { target = TranscriptText.Target(TranscriptPlace(phrase: phrase, offset: 0), id: (target?.id ?? 0) + 1) }

    private func hear(_ phrase: Int) {
      marks.current = phrase
      marks.heard = [0..<phrase]
    }

    private func find() {
      marks.hits = Self.hits
      if let first = Self.hits[Self.found]?.first {
        marks.chosenHit = TranscriptPlace(phrase: Self.found, offset: first.lowerBound)..<TranscriptPlace(phrase: Self.found, offset: first.upperBound)
      }
      go(to: Self.found)
    }

    private func save() {
      marks.saved = [
        TranscriptPlace(phrase: Self.found, offset: 0)..<TranscriptPlace(phrase: Self.found, offset: Self.phrases[Self.found].text.utf16.count)
      ]
    }

    private static let hits: [Int: [Range<Int>]] = Dictionary(
      uniqueKeysWithValues: phrases.enumerated().compactMap { index, phrase in
        let found = (phrase.text as NSString).range(of: word, options: [.caseInsensitive, .diacriticInsensitive])
        return found.length == 0 ? nil : (index, [found.location..<found.location + found.length])
      })

    private static let phrases: [TranscriptPhrase] = [
      (1, String(localized: "До лифта верхние этажи сдавали дешевле всех.", bundle: .module)),
      (2, String(localized: "То есть пентхаус был чердаком для бедных?", bundle: .module)),
      (1, String(localized: "Именно. Кому охота пешком на шестой, да ещё с углём?", bundle: .module)),
      (2, String(localized: "А потом появился лифт.", bundle: .module)),
      (1, String(localized: "Лифт с тормозом. Старых люди боялись: оборвётся трос – и всё.", bundle: .module)),
      (2, String(localized: "И вид из окна вдруг стал стоить денег.", bundle: .module)),
      (1, String(localized: "Да, дом перевернулся. Без лифта не было бы ни одного небоскрёба.", bundle: .module)),
      (2, String(localized: "Выходит, самый важный транспорт в городе ездит вверх и вниз.", bundle: .module)),
      (1, String(localized: "И он до сих пор самый безопасный.", bundle: .module)),
      (2, String(localized: "Давайте теперь о том, кто его придумал.", bundle: .module)),
    ].enumerated().map { TranscriptPhrase(start: Double($0.offset) * 5, text: $0.element.1, voice: $0.element.0) }
  }
#endif

// MARK: - Speed, pitch and the zoomed track

private struct SoundScene: View {
  private enum Press: Equatable { case speed, wheel, pitch, remember }

  var episode: PlayerShow.Episode
  var isRunning: Bool
  @State private var position: TimeInterval = 0
  @State private var rate = 1.0
  @State private var pitch = 0.0
  @State private var isSheetOpen = false
  @State private var isOffered = false
  @State private var press: Press?
  @State private var isDown = false
  @State private var hand: Double?
  @State private var row = CGRect.zero

  var body: some View {
    VStack(spacing: 0) {
      EpisodeOfShow(episode: episode)
      ZStack(alignment: .top) {
        // As high as with the line of the other speed, or the buttons would jump when it comes.
        Timeline(episode.timeline(at: 0, loaded: 1, rate: 1.5), seek: { _ in }, returnToFlag: {}).hidden()
        Timeline(episode.timeline(at: position, loaded: 1, rate: rate), seek: { position = $0 }, returnToFlag: {})
          .environment(\.showHand, hand)
      }
      .padding(.bottom, 10)
      TransportRow(
        isPlaying: true, rate: rate, speedOffer: isOffered ? offer : nil, openSpeed: {}, back: {}, toggle: {}, forward: {}
      )
      .onGeometryChange(for: CGRect.self) {
        $0.frame(in: .named(Self.space))
      } action: {
        row = $0
      }
    }
    .environment(\.isTight, true)
    .padding(.horizontal, 24)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .overlay(alignment: .topLeading) {
      // Both stand at the left end of the row: the speed in it, «Запомнить» above it.
      if press == .speed { finger.position(x: row.minX + 21, y: row.midY) }
      if press == .remember { finger.position(x: row.minX + 64, y: row.minY - 36) }
    }
    .coordinateSpace(.named(Self.space))
    .overlay {
      if isSheetOpen { Color.black.opacity(0.22).transition(.opacity) }
    }
    .overlay(alignment: .bottom) { if isSheetOpen { sheet.transition(.move(edge: .bottom)) } }
    .modifier(
      Playing(isRunning: isRunning) {
        (position, rate, pitch, isSheetOpen, isOffered, press, hand) = (episode.duration * 0.28, 1, 0, false, false, nil, nil)
      } still: {
        (position, rate, pitch, isSheetOpen, isOffered, press, hand) = (episode.duration * 0.28, 1.5, -1, false, true, nil, nil)
      } script: {
        try await script()
      })
    .task(id: isRunning) {
      // It plays all the while.
      while isRunning, (try? await pause(0.25)) != nil { if hand == nil { position += 0.25 * rate } }
    }
  }

  nonisolated private static let space = "sound"

  private var finger: some View { ShowFinger(isDown: isDown).transition(.opacity) }

  private var offer: SpeedOffer { SpeedOffer(show: episode.show, rate: rate, pitch: pitch, remember: {}, decline: {}, dismiss: {}) }

  /// «Скорость», smaller than it is: all of it fits over the player.
  private var sheet: some View {
    Shrunk(scale: 0.8) {
      VStack(alignment: .leading, spacing: 14) {
        Text("Скорость", bundle: .module).textRole(.section)
        SpeedWheel(rate: $rate)
          .overlay { if press == .wheel { finger.offset(y: isDown ? -52 : 40) } }
        PitchSlider(semitones: pitch, changed: { _ in }, ended: {})
          .overlay {
            GeometryReader { area in
              // On the knob: the slider is as wide as the block, its middle a little below the title.
              if press == .pitch { finger.position(x: area.size.width / 2 + CGFloat(pitch) / 6 * (area.size.width - 26), y: 52) }
            }
          }
      }
      .padding(.horizontal, 22)
      .padding(.top, 20)
      .padding(.bottom, 6)
      .scaleEffect(0.8)
    }
    // Its lower corners are below the edge.
    .padding(.bottom, 24)
    .plate(.panel, 24)
    .background { Paper(corner: 24) }
    .offset(y: 24)
  }

  private func script() async throws {
    try await pause(1)
    // The speed
    try await tap(.speed)
    withAnimation(.smooth(duration: 0.35)) { isSheetOpen = true }
    try await pause(0.6)
    withAnimation(.easeOut(duration: 0.2)) { (press, isDown) = (.wheel, false) }
    try await pause(0.3)
    withAnimation(.easeInOut(duration: 0.9)) { isDown = true }
    for step in 11...15 {
      rate = Double(step) / 10
      try await pause(0.18)
    }
    withAnimation(.easeOut(duration: 0.2)) { press = nil }
    try await pause(0.4)
    // The pitch
    withAnimation(.easeOut(duration: 0.2)) { (press, isDown) = (.pitch, true) }
    try await pause(0.4)
    for step in 1...2 {
      withAnimation(.easeOut(duration: 0.18)) { pitch = -Double(step) / 2 }
      try await pause(0.35)
    }
    withAnimation(.easeOut(duration: 0.2)) { press = nil }
    try await pause(0.7)
    withAnimation(.smooth(duration: 0.35)) { isSheetOpen = false }
    try await pause(0.45)
    // Kept for the podcast
    isOffered = true
    try await pause(1.5)
    try await tap(.remember)
    isOffered = false
    try await pause(1)
    // To the beginning of a chapter: roughly, then on the zoomed track, where the finger sticks to it.
    let (rough, end) = episode.drag
    try await drag(from: position / episode.duration, to: rough, in: 1.3)
    try await pause(1.7)
    try await drag(from: rough, to: end, in: 1.5)
    try await pause(0.8)
    hand = nil
    try await pause(1.6)
  }

  private func tap(_ place: Press) async throws {
    isDown = false
    withAnimation(.easeOut(duration: 0.2)) { press = place }
    try await pause(0.35)
    withAnimation(.easeOut(duration: 0.12)) { isDown = true }
    try await pause(0.22)
    withAnimation(.easeOut(duration: 0.2)) { press = nil }
  }

  /// As a finger goes: it starts and ends slowly.
  private func drag(from: Double, to: Double, in seconds: Double) async throws {
    let start = ContinuousClock.now
    while true {
      let share = min((ContinuousClock.now - start) / .seconds(seconds), 1)
      hand = from + (to - from) * share * share * (3 - 2 * share)
      if share == 1 { return }
      try await pause(0.02)
    }
  }
}

/// Gives its one view more room and takes less: with `scaleEffect(scale)` on the view everything in it is smaller.
private struct Shrunk: Layout {
  var scale: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let view = subviews.first else { return .zero }
    let size = view.sizeThatFits(ProposedViewSize(width: proposal.width.map { $0 / scale }, height: nil))
    return CGSize(width: size.width * scale, height: size.height * scale)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(
      at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center,
      proposal: ProposedViewSize(width: bounds.width / scale, height: bounds.height / scale))
  }
}
