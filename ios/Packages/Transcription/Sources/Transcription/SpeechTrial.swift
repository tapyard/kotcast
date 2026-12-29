#if DEBUG
  import Foundation
  import Library

  /// Measures a model on a phone: `ios/App/Debug/SpeechTry.swift`.
  public enum SpeechTrial {
    /// Who speaks when in the whole file, and how alike the voices of its blocks are.
    public static func voices(folder: URL, audio: URL, blockLength: Int = 180, log: @escaping @Sendable (String) -> Void) async throws -> String {
      let clock = ContinuousClock()
      var mark = clock.now
      let finder = try await SpeakerKitVoices(folder: folder)
      log("LOADED in \((clock.now - mark) / .seconds(1)) s")
      let duration = try SpeechAudio(url: audio).duration
      mark = clock.now
      // One phrase for every five seconds, to see the voices over the whole.
      let phrases = (0..<Int(duration / 5)).map { Phrase(number: $0, start: Double($0) * 5, end: Double($0) * 5 + 5, text: "") }
      let voices = try await finder.voices(of: phrases, audio: audio, mimeType: nil, blockLength: blockLength, rest: {})
      log("VOICES in \((clock.now - mark) / .seconds(1)) s")
      var text = ""
      for index in phrases.indices {
        if index % 120 == 0 { text += "\n\(index / 12) min " }
        text += voices[index].map { String($0) } ?? "-"
      }
      return text
    }

    public static func run(
      model: URL, audio: URL, language: String, workers: Int, log: @escaping @Sendable (String) -> Void
    ) async throws -> String {
      let clock = ContinuousClock()
      func seconds(_ from: ContinuousClock.Instant) -> Double { (clock.now - from) / .seconds(1) }
      var mark = clock.now
      let whisper = try await WhisperRecognizer(folder: model)
      log("LOADED in \(seconds(mark)) s")
      mark = clock.now
      let sound = try SpeechAudio(url: audio)
      log("OPENED \(sound.duration) s, in \(seconds(mark)) s")
      var (rest, base): ([Float], Double) = ([], 0)
      var pieces: [(base: Double, samples: [Float])] = []
      mark = clock.now
      while true {
        rest += try sound.read(SpeechCutter.longest + SpeechAudio.rate - rest.count)
        if rest.isEmpty { break }
        let count = SpeechCutter.cut(rest)
        pieces.append((base, Array(rest[..<count])))
        rest.removeFirst(count)
        base += Double(count) / Double(SpeechAudio.rate)
      }
      log("READ \(pieces.count) pieces in \(seconds(mark)) s")
      mark = clock.now
      var texts: [Int: [HeardText]] = [:]
      try await withThrowingTaskGroup(of: (Int, [HeardText], Double).self) { group in
        var next = 0
        func add() {
          guard next < pieces.count else { return }
          let (number, piece) = (next, pieces[next].samples)
          next += 1
          group.addTask {
            let start = ContinuousClock.now
            let text = try await whisper.recognize(piece, language: language, tries: 3)
            return (number, text, (ContinuousClock.now - start) / .seconds(1))
          }
        }
        for _ in 0..<workers { add() }
        while let (number, text, took) = try await group.next() {
          texts[number] = text
          let done = texts.keys.reduce(0) { $0 + Double(pieces[$1].samples.count) / 16_000 }
          log(String(format: "PIECE %d took %.2f, speed so far %.2f", number, took, done / seconds(mark)))
          add()
        }
      }
      return texts.keys.sorted().flatMap { number in
        texts[number]!.map { String(format: "%7.2f %7.2f  ", pieces[number].base + $0.start, pieces[number].base + $0.end) + $0.text }
      }.joined(separator: "\n")
    }
  }
#endif
