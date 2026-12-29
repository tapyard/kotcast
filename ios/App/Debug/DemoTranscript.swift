#if DEBUG
  import AudioCore
  import Foundation
  import Library

  /// A transcript for the demo library: the beginning of the episode, then the minutes around its saved place, 33:18.
  enum DemoTranscript {
    /// The voice and what it says, seven seconds each.
    private static let beginning: [(Int, String)] = [
      (1, "Добро пожаловать! Это Радио-Т, выпуск тысяча сорок третий."),
      (1, "Сегодня у нас длинный список тем, и начнём мы с заводов."),
      (2, "С заводов? Я думал, у нас подкаст про компьютеры."),
      (1, "Подожди, сейчас всё станет понятно."),
      (2, "Хорошо, я слушаю."),
      (1, "Но сначала пара объявлений и один вопрос от слушателей."),
      (1, "Спрашивают, как мы готовимся к выпуску."),
      (2, "Никак. То есть очень тщательно."),
    ]
    private static let middle: [(Int, String)] = [
      (1, "Давайте поговорим о циклах и заводах. Что у них общего?"),
      (2, "Пока ничего не приходит в голову."),
      (1, "Если пройти весь цикл на заводе, то сразу видно, где приходится ждать."),
      (1, "Пока один станок работает, следующая деталь уже стоит в очереди."),
      (2, "То есть узкое место видно по очереди перед ним."),
      (1, "Именно. И ускорять что-то ещё бессмысленно."),
      (2, "А у нас в цехе был такой смешной случай. Можно я расскажу?"),
      (1, "Давай. Ты только скажи, что вы там делали."),
      (2, "Мы точили втулки. Представь себе короткую трубочку, вот такую, с палец."),
      (2, "И каждую надо было проверить."),
      (1, "Каждую? Руками?"),
      (2, "Руками, штангенциркулем. Один человек сидел и мерил."),
      (2, "Станок делал втулку за минуту, а проверка занимала три."),
      (1, "И что, рядом росла гора?"),
      (2, "Гора росла до обеда, потом кончались ящики."),
      (1, "Вот это и есть очередь. У нас с тестами то же самое."),
      (2, "Рассказывай."),
      (1, "Мы купили сервер. И ещё месяц ждали, пока его привезут."),
      (1, "А всё это время сборка ждала, пока освободится одна тестовая база."),
      (2, "Одна база на всех?"),
      (1, "Одна на всех. Люди просто стояли в очереди к ней."),
      (2, "И сервер, конечно, не помог."),
      (1, "Сервер не помог совсем. Зато помогла вторая база, за десять минут."),
      (2, "Прекрасно. А нейронка у вас эти сборки не чинит?"),
      (1, "Нейронка пишет код быстрее, чем мы успеваем его проверять."),
      (2, "То есть опять проверка, опять один человек со штангенциркулем."),
      (1, "Да, и вот теперь человек с штангенциркулем – это я."),
      (2, "Поздравляю с новой должностью."),
      (1, "Спасибо. Так что сначала найдите, где у вас ждут, а потом покупайте."),
      (2, "Хороший совет. Запишем."),
      (1, "Идём дальше. Следующая тема – подкасты и как их слушают."),
      (2, "Ушами, я надеюсь."),
    ]

    private static func phrases(_ lines: [(Int, String)], from start: TimeInterval) -> [Phrase] {
      lines.enumerated().map { index, line in
        let start = start + Double(index) * 7
        return Phrase(number: 0, start: start, end: start + 6.8, text: line.1, voice: line.0)
      }
    }

    /// `other` gets a short one, so that there are notes of two episodes.
    static func seed(_ library: Library, _ id: EpisodeID, _ other: EpisodeID) async throws {
      try await add(library, phrases(beginning, from: 3) + phrases(middle, from: 1900), to: id)
      try await add(library, phrases(Array(beginning.prefix(4)), from: 3), to: other)
      try await library.setVoiceName("Умпутун", voice: 1, of: id)
      func save(_ first: Int, _ last: Int, _ length: Int, of id: EpisodeID) async throws -> Clip.ID? {
        try await library.saveClip(TextPlace(phrase: first, offset: 0)..<TextPlace(phrase: last, offset: length), of: id)?.id
      }
      _ = try await save(1, 1, 200, of: other)
      if let clip = try await save(10, 12, 200, of: id) {
        try await library.setComment("Померить, где ждёт наша сборка.", for: clip)
      }
      _ = try await save(36, 36, 200, of: id)
      if let show = try await library.currentEpisode(id)?.showID { try await library.setSpeechLanguage("ru", for: show) }
    }

    /// Begins anew without a word; every second brings four phrases, some of them long, as the recognizer does.
    static func grow(_ library: Library, _ id: EpisodeID) async throws -> TranscriptInfo {
      let info = TranscriptInfo(id: id, language: "ru", model: "demo", startedAt: .now)
      let all = (0..<120).map { number in
        let words = (0...number % 4).map { middle[(number + $0) % middle.count].1 }.joined(separator: " ")
        return Phrase(number: 0, start: Double(number) * 7, end: Double(number) * 7 + 6.8, text: "Фраза \(number). \(words)")
      }
      func append(_ range: Range<Int>) async throws {
        try await library.append(
          Array(all[range]), to: id, startedAt: info.startedAt, doneUntil: all[range.upperBound - 1].end, duration: 9927)
      }
      try await library.beginTranscript(info)
      Task {
        for start in stride(from: 0, to: all.count, by: 4) {
          try await Task.sleep(for: .seconds(1))
          try await append(start..<start + 4)
        }
      }
      return info
    }

    static func add(_ library: Library, _ file: Data, to id: EpisodeID) async throws {
      struct Line: Decodable {
        var start, end: Double
        var text: String
        var voice: Int?
      }
      let lines = try JSONDecoder().decode([Line].self, from: file)
      try await add(library, lines.map { Phrase(number: 0, start: $0.start, end: $0.end, text: $0.text, voice: $0.voice) }, to: id)
    }

    private static func add(_ library: Library, _ phrases: [Phrase], to id: EpisodeID) async throws {
      let duration = try await library.currentEpisode(id)?.duration ?? 7200
      let info = TranscriptInfo(id: id, language: "ru", model: "demo", startedAt: .now)
      try await library.beginTranscript(info)
      try await library.append(phrases, to: id, startedAt: info.startedAt, doneUntil: duration, duration: duration)
      try await library.setState(.complete, ofTranscript: id)
    }
  }
#endif
