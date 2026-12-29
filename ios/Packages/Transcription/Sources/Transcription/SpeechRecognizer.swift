import CoreML
import Foundation
import WhisperKit

/// A part of the text as it was heard, in seconds from the start of the piece.
struct HeardText: Equatable, Sendable {
  var start: TimeInterval
  var end: TimeInterval
  var text: String
}

/// Turns sound into text. Replaceable in tests.
protocol SpeechRecognizing: Sendable {
  /// Up to 30 s of sound at 16 kHz. `tries`: how often a part that came out badly is heard again.
  func recognize(_ samples: [Float], language: String, tries: Int) async throws -> [HeardText]
}

/// Whisper on the Neural Engine. One piece at a time, or as many as `transcribe` is called with.
final class WhisperRecognizer: SpeechRecognizing {
  // `WhisperKit` is not marked `Sendable`; its `transcribe` keeps the state of a call in the call, and nothing else is used here.
  private nonisolated(unsafe) let whisper: WhisperKit

  /// The first time on a phone, and after an update of iOS, Core ML fits the model to the chip, which takes minutes.
  /// One model after the other: together they would need the memory of both.
  /// `isFitted`: that was done before.
  init(folder: URL, isFitted: Bool = false) async throws {
    let config = WhisperKitConfig(
      modelFolder: folder.path, tokenizerFolder: folder,
      computeOptions: ModelComputeOptions(
        melCompute: .cpuOnly, audioEncoderCompute: .cpuAndNeuralEngine, textDecoderCompute: .cpuAndNeuralEngine),
      verbose: false, prewarm: !isFitted, load: true, download: false)
    whisper = try await WhisperKit(config)
  }

  func recognize(_ samples: [Float], language: String, tries: Int) async throws -> [HeardText] {
    let options = DecodingOptions(
      task: .transcribe, language: language, temperatureFallbackCount: tries, usePrefillPrompt: true, detectLanguage: false,
      skipSpecialTokens: true, wordTimestamps: false, windowClipTime: 2, suppressBlank: true)
    let results = try await whisper.transcribe(audioArray: samples, decodeOptions: options)
    let length = Double(samples.count) / Double(SpeechAudio.rate)
    return results.flatMap(\.segments).compactMap { segment in
      let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
      let start = min(max(0, Double(segment.start)), length)
      guard !text.isEmpty else { return nil }
      return HeardText(start: start, end: min(max(start, Double(segment.end)), length), text: text)
    }
  }
}
