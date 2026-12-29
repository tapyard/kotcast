import AVFAudio
import Accelerate
import AudioToolbox

/// The header of an MPEG Layer III frame.
struct MP3Frame {
  /// Of the longest frame: MPEG 1, 320 kbit/s, 32 kHz, padded.
  static let mostBytes = 1441

  var sampleRate: Double
  var channels: UInt32
  var samples: UInt32
  var byteCount: Int

  /// `nil` when no frame begins at `index`.
  init?(_ bytes: [UInt8], at index: Int) {
    guard index + 4 <= bytes.count, bytes[index] == 0xFF, bytes[index + 1] & 0xE6 == 0xE2 else { return nil }
    let version = bytes[index + 1] >> 3 & 3  // 3 is MPEG 1, 2 MPEG 2, 0 MPEG 2.5, 1 is reserved
    let rate = Int(bytes[index + 2] >> 2 & 3)
    let bits = Int(bytes[index + 2] >> 4)
    guard version != 1, rate < 3, (1...14).contains(bits) else { return nil }
    let isFirst = version == 3
    let bitRates =
      isFirst
      ? [32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
      : [8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]
    let hertz = [44_100, 48_000, 32_000][rate] / (isFirst ? 1 : version == 2 ? 2 : 4)
    sampleRate = Double(hertz)
    channels = bytes[index + 3] >> 6 == 3 ? 1 : 2
    samples = isFirst ? 1152 : 576
    byteCount = Int(samples) / 8 * bitRates[bits - 1] * 1000 / hertz + Int(bytes[index + 2] >> 1 & 1)
  }

  func isSameKind(as other: MP3Frame) -> Bool {
    sampleRate == other.sampleRate && channels == other.channels && samples == other.samples
  }
}

/// Decodes a piece cut out of an MP3 anywhere. Not a file API: those want the file from its start, and it has holes.
final class MP3SliceDecoder {
  private var converter: AVAudioConverter?

  /// `nil` when there is no MP3 in it.
  func rms(of slice: Data) -> Float? {
    let bytes = [UInt8](slice)
    // Two bytes that look like a header are common in the audio itself: three frames in a row are not.
    guard
      let start = bytes.indices.first(where: { index in
        guard let first = MP3Frame(bytes, at: index), let second = MP3Frame(bytes, at: index + first.byteCount),
          let third = MP3Frame(bytes, at: index + first.byteCount + second.byteCount)
        else { return false }
        return first.isSameKind(as: second) && first.isSameKind(as: third)
      }), let kind = MP3Frame(bytes, at: start)
    else { return nil }

    var packets: [AudioStreamPacketDescription] = []
    var end = start
    while let frame = MP3Frame(bytes, at: end), frame.isSameKind(as: kind), end + frame.byteCount <= bytes.count {
      packets.append(
        AudioStreamPacketDescription(mStartOffset: Int64(end - start), mVariableFramesInPacket: 0, mDataByteSize: UInt32(frame.byteCount)))
      end += frame.byteCount
    }
    return decode(bytes[start..<end], packets, kind).flatMap { sound in
      // The first frames lean on bytes of the ones before the cut, and come out silent.
      loudness(sound, from: min(4 * Int(kind.samples), Int(sound.frameLength) / 2))
    }
  }

  private func decode(_ bytes: ArraySlice<UInt8>, _ packets: [AudioStreamPacketDescription], _ kind: MP3Frame) -> AVAudioPCMBuffer? {
    guard let converter = converter(for: kind),
      let sound = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: AVAudioFrameCount(packets.count) * kind.samples)
    else { return nil }
    let input = AVAudioCompressedBuffer(
      format: converter.inputFormat, packetCapacity: AVAudioPacketCount(packets.count), maximumPacketSize: MP3Frame.mostBytes)
    bytes.withUnsafeBytes { input.data.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
    input.byteLength = UInt32(bytes.count)
    input.packetCount = AVAudioPacketCount(packets.count)
    for (index, packet) in packets.enumerated() { input.packetDescriptions?[index] = packet }

    // The block runs only inside this call, on this thread.
    nonisolated(unsafe) var rest: AVAudioCompressedBuffer? = input
    var error: NSError?
    let status = converter.convert(to: sound, error: &error) { _, status in
      defer { rest = nil }
      status.pointee = rest == nil ? .endOfStream : .haveData
      return rest
    }
    converter.reset()
    return status == .error ? nil : sound
  }

  private func converter(for kind: MP3Frame) -> AVAudioConverter? {
    if let converter, converter.inputFormat.sampleRate == kind.sampleRate, converter.inputFormat.channelCount == kind.channels {
      return converter
    }
    var description = AudioStreamBasicDescription(
      mSampleRate: kind.sampleRate, mFormatID: kAudioFormatMPEGLayer3, mFormatFlags: 0, mBytesPerPacket: 0,
      mFramesPerPacket: kind.samples, mBytesPerFrame: 0, mChannelsPerFrame: kind.channels, mBitsPerChannel: 0, mReserved: 0)
    guard let input = AVAudioFormat(streamDescription: &description),
      let output = AVAudioFormat(standardFormatWithSampleRate: kind.sampleRate, channels: kind.channels)
    else { return nil }
    converter = AVAudioConverter(from: input, to: output)
    return converter
  }
}

/// Reads any format of the system from a file that is complete, by `EpisodeFile`, which has no path to give away.
final class WholeFileDecoder {
  private final class Source {
    let file: EpisodeFile
    let version: Int
    let total: Int64

    init(_ file: EpisodeFile, _ version: Int, _ total: Int64) {
      self.file = file
      self.version = version
      self.total = total
    }
  }

  private let source: Source
  private var audioFile: AudioFileID?
  private var reader: ExtAudioFileRef?
  private var format = AVAudioFormat()
  private var length: Int64 = 0

  init?(_ file: EpisodeFile, version: Int, total: Int64) {
    source = Source(file, version, total)
    // Alive until `deinit` has closed the file.
    let status = AudioFileOpenWithCallbacks(
      Unmanaged.passUnretained(source).toOpaque(),
      { context, offset, count, buffer, done in
        let source = Unmanaged<Source>.fromOpaque(context).takeUnretainedValue()
        guard let data = try? source.file.read(at: offset, count: Int(count), version: source.version) else {
          done.pointee = 0
          return kAudioFileUnspecifiedError
        }
        data.withUnsafeBytes { bytes in
          if let start = bytes.baseAddress { buffer.copyMemory(from: start, byteCount: bytes.count) }
        }
        done.pointee = UInt32(data.count)
        return noErr
      }, nil, { Unmanaged<Source>.fromOpaque($0).takeUnretainedValue().total }, nil, kAudioFileM4AType, &audioFile)
    guard status == noErr, let audioFile, ExtAudioFileWrapAudioFileID(audioFile, false, &reader) == noErr, let reader else { return nil }

    var stored = AudioStreamBasicDescription()
    var size = UInt32(MemoryLayout.size(ofValue: stored))
    guard ExtAudioFileGetProperty(reader, kExtAudioFileProperty_FileDataFormat, &size, &stored) == noErr,
      let format = AVAudioFormat(standardFormatWithSampleRate: stored.mSampleRate, channels: stored.mChannelsPerFrame)
    else { return nil }
    self.format = format
    size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    guard ExtAudioFileSetProperty(reader, kExtAudioFileProperty_ClientDataFormat, size, format.streamDescription) == noErr else { return nil }
    size = UInt32(MemoryLayout.size(ofValue: length))
    guard ExtAudioFileGetProperty(reader, kExtAudioFileProperty_FileLengthFrames, &size, &length) == noErr, length > 0 else { return nil }
  }

  deinit {
    if let reader { ExtAudioFileDispose(reader) }
    if let audioFile { AudioFileClose(audioFile) }
  }

  /// Of the second around `place`, 0...1 of the length.
  func rms(at place: Double) -> Float? {
    let count = min(Int64(format.sampleRate), length)
    let from = min(max(Int64(Double(length) * place) - count / 2, 0), length - count)
    guard let reader, let sound = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
      ExtAudioFileSeek(reader, from) == noErr
    else { return nil }
    sound.frameLength = sound.frameCapacity
    var frames = UInt32(count)
    guard ExtAudioFileRead(reader, &frames, sound.mutableAudioBufferList) == noErr else { return nil }
    sound.frameLength = frames
    return loudness(sound, from: 0)
  }
}

/// RMS of all channels together.
private func loudness(_ sound: AVAudioPCMBuffer, from first: Int) -> Float? {
  let count = Int(sound.frameLength) - first
  guard count > 0, let channels = sound.floatChannelData else { return nil }
  let power = (0..<Int(sound.format.channelCount)).reduce(Float(0)) { sum, channel in
    sum + vDSP.meanSquare(UnsafeBufferPointer(start: channels[channel] + first, count: count))
  }
  return (power / Float(sound.format.channelCount)).squareRoot()
}
