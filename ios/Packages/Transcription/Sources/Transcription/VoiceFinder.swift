import Foundation
import Library
import SpeakerKit

/// Somebody speaks.
struct VoiceSpan: Equatable, Sendable {
  var start: TimeInterval
  var end: TimeInterval
  /// Within its block.
  var speaker: Int
}

/// A few minutes of an episode: who speaks when, and what each voice is like.
struct VoiceBlock: Sendable {
  var spans: [VoiceSpan]
  var prints: [Int: [Float]]
}

/// Tells the voices apart. Replaceable in tests.
protocol VoiceFinding: Sendable {
  /// `start`: of these samples in the episode.
  func block(_ samples: [Float], from start: TimeInterval) async throws -> VoiceBlock
}

extension VoiceFinding {
  /// The voice of each phrase. `known`: the first blocks, from a search that was stopped; `keep` gets each new one. `rest` is called before
  /// every block.
  func voices(
    of phrases: [Phrase], audio url: URL, mimeType: String?, blockLength: Int = VoiceJoiner.blockLength, known: [VoiceBlock] = [],
    rest: @Sendable () async throws -> Void, keep: @Sendable (VoiceBlock) async -> Void = { _ in }
  ) async throws -> [Int: Int] {
    let audio = try SpeechAudio(url: url, mimeType: mimeType)
    let (length, overlap) = (blockLength * SpeechAudio.rate, VoiceJoiner.overlap * SpeechAudio.rate)
    var blocks = known
    if !known.isEmpty { try audio.seek(to: Double(known.count * blockLength)) }
    var samples: [Float] = []
    while true {
      samples += try audio.read(length + overlap - samples.count)
      // Less than a second says nothing.
      guard samples.count > SpeechAudio.rate else { break }
      try await rest()
      let start = Double(blocks.count * blockLength)
      var block = try await self.block(samples, from: start)
      try Task.checkCancellation()
      let isLast = samples.count < length + overlap
      if !isLast {
        // The end of a block is heard once more in the next one. What the model makes of a cut in the middle of a word is not a voice.
        let end = start + Double(blockLength)
        block.spans = block.spans.filter { $0.start < end }.map { VoiceSpan(start: $0.start, end: min($0.end, end), speaker: $0.speaker) }
      }
      blocks.append(block)
      if isLast { break }
      await keep(block)
      samples.removeFirst(length)
    }
    return VoiceJoiner.voices(of: phrases, in: blocks)
  }
}

/// SpeakerKit, one block after the other: a whole episode at once would take half a gigabyte of memory.
final class SpeakerKitVoices: VoiceFinding {
  private let kit: SpeakerKit

  init(folder: URL) async throws {
    kit = try await SpeakerKit(
      PyannoteConfig(
        modelFolder: folder.path, download: false, load: true, verbose: false, concurrentSegmenterWorkers: 2, concurrentEmbedderWorkers: 2))
  }

  func block(_ samples: [Float], from start: TimeInterval) async throws -> VoiceBlock {
    let result = try await kit.diarize(audioArray: samples, options: PyannoteDiarizationOptions(centroidSource: .finalAssignment))
    let spans = result.segments.compactMap { segment in
      segment.speaker.speakerId.map {
        VoiceSpan(start: start + Double(segment.startTime), end: start + Double(segment.endTime), speaker: $0)
      }
    }
    return VoiceBlock(spans: spans, prints: result.speakerCentroidEmbeddings)
  }
}

/// Makes the voices of an episode of those of its blocks.
enum VoiceJoiner {
  /// Seconds.
  /// Short enough for the background: about 10 s of the processor on an iPhone 13. Over 163 minutes of Радио-Т the voices are those of blocks of
  /// ten minutes in 97 of 100 places.
  static let blockLength = 180
  static let overlap = 10
  /// Cosine distance under which two voices of different blocks are one person. In 163 minutes of Радио-Т one person was at most 0.2 from
  /// itself, two people at least 0.37 from each other.
  static let sameVoice: Float = 0.3
  /// Who speaks less than this in the whole episode is nobody: a jingle, a laugh.
  static let leastSeconds = 12.0

  private struct Voice {
    var members: [(block: Int, speaker: Int)]
    var print: [Float]
    var seconds: Double
  }

  /// The voice of each phrase, 1, 2… in the order in which they speak first. Phrases nobody was heard in are left out.
  static func voices(of phrases: [Phrase], in blocks: [VoiceBlock]) -> [Int: Int] {
    var voices: [Voice] = []
    for (index, block) in blocks.enumerated() {
      for (speaker, print) in block.prints.sorted(by: { $0.key < $1.key }) {
        let seconds = block.spans.reduce(0) { $0 + ($1.speaker == speaker ? $1.end - $1.start : 0) }
        if seconds > 0 { voices.append(Voice(members: [(index, speaker)], print: unit(print), seconds: seconds)) }
      }
    }
    // The two that are most alike become one, until nobody is alike. Two of one block were told apart by the model already: they and those that
    // are gone stand at `.infinity`.
    let isApart = { (a: Voice, b: Voice) in a.members.contains { one in b.members.contains { $0.block == one.block } } }
    var distances = voices.map { a in voices.map { b in isApart(a, b) ? Float.infinity : distance(a.print, b.print) } }
    var isGone = Array(repeating: false, count: voices.count)
    while true {
      var (best, a, b) = (sameVoice, 0, 0)
      for row in voices.indices where !isGone[row] {
        for (column, distance) in distances[row].enumerated() where distance < best { (best, a, b) = (distance, row, column) }
      }
      guard best < sameVoice else { break }
      let (one, other) = (voices[min(a, b)], voices[max(a, b)])
      (a, b) = (min(a, b), max(a, b))
      voices[a].print = unit(zip(one.print, other.print).map { $0 * Float(one.seconds) + $1 * Float(other.seconds) })
      voices[a].members += other.members
      voices[a].seconds += other.seconds
      isGone[b] = true
      for index in voices.indices {
        let isFar = isGone[index] || index == a || distances[a][index] == .infinity || distances[b][index] == .infinity
        let new = isFar ? .infinity : distance(voices[a].print, voices[index].print)
        (distances[a][index], distances[index][a]) = (new, new)
        (distances[b][index], distances[index][b]) = (.infinity, .infinity)
      }
    }
    voices = voices.indices.filter { !isGone[$0] }.map { voices[$0] }

    var owner: [[Int: Int]] = Array(repeating: [:], count: blocks.count)
    for (index, voice) in voices.enumerated() where voice.seconds >= leastSeconds {
      for member in voice.members { owner[member.block][member.speaker] = index }
    }
    let spans = blocks.indices.flatMap { block in
      blocks[block].spans.compactMap { span in owner[block][span.speaker].map { (start: span.start, end: span.end, voice: $0) } }
    }.sorted { $0.start < $1.start }

    var numbers: [Int: Int] = [:]
    var result: [Int: Int] = [:]
    var first = 0
    let longest = spans.map { $0.end - $0.start }.max() ?? 0
    for phrase in phrases {
      while first < spans.count, spans[first].start < phrase.start - longest { first += 1 }
      var shares: [Int: Double] = [:]
      for span in spans[first...].prefix(while: { $0.start < phrase.end }) {
        let shared = min(span.end, phrase.end) - max(span.start, phrase.start)
        if shared > 0 { shares[span.voice, default: 0] += shared }
      }
      guard let voice = shares.max(by: { ($0.value, $1.key) < ($1.value, $0.key) })?.key else { continue }
      if numbers[voice] == nil { numbers[voice] = numbers.count + 1 }
      result[phrase.number] = numbers[voice]
    }
    // One voice for everything says nothing.
    return numbers.count > 1 ? result : [:]
  }

  static func distance(_ a: [Float], _ b: [Float]) -> Float {
    guard a.count == b.count else { return 2 }
    return 1 - zip(a, b).reduce(0) { $0 + $1.0 * $1.1 }
  }

  static func unit(_ values: [Float]) -> [Float] {
    let length = values.reduce(0) { $0 + $1 * $1 }.squareRoot()
    return length > 0 ? values.map { $0 / length } : values
  }
}
