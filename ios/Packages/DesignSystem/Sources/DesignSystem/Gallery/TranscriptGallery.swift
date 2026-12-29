#if DEBUG
  import SwiftUI

  /// Every state of the transcript button and of the work on a transcript.
  struct TranscriptStatesGallery: View {
    var body: some View {
      let states: [TranscriptTool.State] = [
        .none, .running(share: 0.61, text: "Модель · 61%"), .running(share: 0.61, text: "Загрузка · 61%"),
        .running(share: 0.4, text: "Расшифровка 40%"), .running(share: 0.4, text: "Ждёт очереди"), .paused(share: 0.4), .failed, .ready,
      ]
      ForEach(Array(states.enumerated()), id: \.offset) { index, state in
        ToolsRow(
          transcript: TranscriptTool(state) {}, timeLeft: index % 3 == 1 ? 1700 : nil, openTimer: {},
          openChapters: index % 4 == 2 ? nil : {})
      }
      TranscriptStatus("Готовим модель…", share: 0.3, hint: "В первый раз это займёт несколько минут.")
      TranscriptStatus("Распознаём речь · 40%", share: 0.4)
    }
  }

  #if canImport(UIKit)
    /// The page of a transcript with a clock instead of a player: a short one with everything in it, or one of three hours.
    struct TranscriptGallery: View {
      var isLong: Bool
      @State private var clock = DemoClock()
      @State private var isPlaying = true
      @State private var isFollowing = true
      @State private var marks = TranscriptMarks()
      @State private var target: TranscriptText.Target?
      @State private var phrases: [TranscriptPhrase] = []
      @State private var query = ""
      @State private var note: String?

      var body: some View {
        ReaderPage("Расшифровка", subtitle: note ?? "Радио-Т 1043") {
          Field("Найти в выпуске", text: $query, kind: .search)
          if !query.isEmpty { MatchRow(index: 0, count: marks.hits.count, previous: {}, next: {}) }
        } content: { covered in
          let chapters = Self.chapters(phrases.count)
          TranscriptText(
            phrases, chapters: chapters, currentChapter: marks.current.flatMap { now in chapters.lastIndex { $0.phrase <= now } }, voiceNames: [1: "Умпутун"], marks: marks, isFollowing: isFollowing, target: target, bottomInset: covered,
            actions: TranscriptText.Actions(
              play: {
                marks.flag = marks.current.map { TranscriptMarks.Flag(phrase: $0, time: clock.position) }
                clock.position = phrases[$0].start
                isFollowing = true
              }, nameVoice: { note = "voice \($0)" }, openNotes: { note = "notes \($0)" }, save: { marks.saved.append($0) },
              dragged: { isFollowing = false }))
        } dock: {
          Dock(clock: clock, isPlaying: $isPlaying, isFollowing: $isFollowing, flag: marks.flag == nil ? nil : 1200)
        }
        .onAppear {
          phrases = Self.phrases(isLong ? 2500 : 40)
          clock.position = isLong ? 7200 : 40
          marks.saved = [TranscriptPlace(phrase: 5, offset: 10)..<TranscriptPlace(phrase: 6, offset: 30)]
          marks.hits = [7: [0..<5, 12..<20], 8: [3..<9]]
          marks.chosenHit = TranscriptPlace(phrase: 7, offset: 12)..<TranscriptPlace(phrase: 7, offset: 20)
        }
        .onChange(of: phrases.lastIndex { $0.start <= clock.position }, initial: true) { _, new in
          marks.current = new
          marks.heard = new.map { [0..<$0] } ?? []
        }
        .task(id: isPlaying) {
          while isPlaying, (try? await Task.sleep(for: .milliseconds(250))) != nil { clock.position += 0.25 }
        }
      }

      private static func phrases(_ count: Int) -> [TranscriptPhrase] {
        let texts = [
          "Это Радио-Т, выпуск тысяча сорок третий.", "Давайте поговорим о циклах и заводах. Что у них общего?",
          "Если пройти весь цикл на заводе, то сразу видно, где приходится ждать. Пока один станок работает, следующая деталь уже стоит в очереди, и никто её не трогает.",
          "А у нас в цехе был такой смешной случай. Можно я расскажу?", "Давай. Ты только скажи, что вы там делали.",
          "Мы точили втулки. Представь себе короткую трубочку, вот такую, с палец. И каждую надо было проверить.",
        ]
        return (0..<count).map {
          TranscriptPhrase(start: Double($0) * 4.4, text: texts[$0 % texts.count], voice: ($0 / 2) % 3 + 1)
        }
      }

      private static func chapters(_ count: Int) -> [TranscriptChapter] {
        let titles = ["Вступление", "О циклах и заводах", "Google придумали, как снизить расход токенов в два раза, и рассказали об этом всем", "Темы слушателей"]
        return stride(from: 0, to: count, by: count > 100 ? 150 : 9).enumerated().map {
          TranscriptChapter(title: titles[$0.offset % titles.count], phrase: $0.element)
        }
      }

      private struct Dock: View {
        var clock: DemoClock
        @Binding var isPlaying: Bool
        @Binding var isFollowing: Bool
        var flag: TimeInterval?

        var body: some View {
          ReaderDock(
            TimelineData(
              position: clock.position, duration: DemoClock.duration, heard: [0..<clock.position / DemoClock.duration], loaded: [0..<0.8],
              chapters: [], flag: flag, levels: []),
            isPlaying: isPlaying, follow: isFollowing ? nil : { isFollowing = true }, seek: { clock.position = $0 }, returnToFlag: {},
            back: { clock.position -= 15 }, toggle: { isPlaying.toggle() }, forward: { clock.position += 30 })
        }
      }
    }
  #endif
#endif
