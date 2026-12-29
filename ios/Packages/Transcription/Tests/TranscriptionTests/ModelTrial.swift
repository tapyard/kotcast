import Foundation
import Library
import Testing

@testable import Transcription

/// By hand: `KOTCAST_SPEECH_MODEL=<folder> KOTCAST_SPEECH_AUDIO=<file> scripts/test.sh Transcription --filter ModelTrial`.
@Test(.enabled(if: ProcessInfo.processInfo.environment["KOTCAST_SPEECH_MODEL"] != nil))
func ModelTrial() async throws {
  let values = ProcessInfo.processInfo.environment
  let text = try await SpeechTrial.run(
    model: URL(filePath: values["KOTCAST_SPEECH_MODEL"]!), audio: URL(filePath: values["KOTCAST_SPEECH_AUDIO"]!),
    language: values["KOTCAST_SPEECH_LANGUAGE"] ?? "ru", workers: Int(values["KOTCAST_SPEECH_WORKERS"] ?? "1")!) { print($0) }
  print(text)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["KOTCAST_VOICE_MODELS"] != nil))
func VoiceTrial() async throws {
  let values = ProcessInfo.processInfo.environment
  print(
    try await SpeechTrial.voices(
      folder: URL(filePath: values["KOTCAST_VOICE_MODELS"]!), audio: URL(filePath: values["KOTCAST_SPEECH_AUDIO"]!),
      blockLength: values["KOTCAST_VOICE_BLOCK"].flatMap(Int.init) ?? VoiceJoiner.blockLength) { print($0) })
}

/// The transcript of an episode as the app makes it, with voices, for the demo library of the pictures: `KOTCAST_TRANSCRIPT=<file.json>`
/// beside the three variables above.
@Test(.enabled(if: ProcessInfo.processInfo.environment["KOTCAST_TRANSCRIPT"] != nil))
func TranscriptTrial() async throws {
  struct Line: Encodable {
    var start, end: Double
    var text: String
    var voice: Int?
  }
  let values = ProcessInfo.processInfo.environment
  let audio = URL(filePath: values["KOTCAST_SPEECH_AUDIO"]!)
  let whisper = try await WhisperRecognizer(folder: URL(filePath: values["KOTCAST_SPEECH_MODEL"]!))
  let sound = try SpeechAudio(url: audio)
  var (rest, base, phrases): ([Float], Double, [Phrase]) = ([], 0, [])
  while true {
    rest += try sound.read(SpeechCutter.longest + SpeechAudio.rate - rest.count)
    if rest.isEmpty { break }
    let count = SpeechCutter.cut(rest)
    for phrase in PhraseMaker.phrases(try await whisper.recognize(Array(rest[..<count]), language: values["KOTCAST_SPEECH_LANGUAGE"] ?? "ru", tries: 3), at: base) {
      phrases.append(Phrase(number: phrases.count, start: phrase.start, end: phrase.end, text: phrase.text))
    }
    rest.removeFirst(count)
    base += Double(count) / Double(SpeechAudio.rate)
  }
  let voices = try await SpeakerKitVoices(folder: URL(filePath: values["KOTCAST_VOICE_MODELS"]!))
    .voices(of: phrases, audio: audio, mimeType: nil, rest: {})
  let lines = phrases.map { Line(start: $0.start, end: $0.end, text: $0.text, voice: voices[$0.number]) }
  try JSONEncoder().encode(lines).write(to: URL(filePath: values["KOTCAST_TRANSCRIPT"]!))
}
