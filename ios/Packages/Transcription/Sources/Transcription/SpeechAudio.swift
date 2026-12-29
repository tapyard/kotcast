import AudioToolbox
import Foundation

/// Reads an audio file from the disk as Whisper wants it: 16 kHz, one channel. Holds only what is asked for.
final class SpeechAudio {
  static let rate = 16_000

  enum Failure: Error { case cannotRead(OSStatus) }

  let duration: TimeInterval
  private let audio: AudioFileID
  private let file: ExtAudioFileRef
  private let channels: Int
  private let fileRate: Double

  /// `mimeType` helps where neither the name nor the first bytes say what it is.
  init(url: URL, mimeType: String? = nil) throws {
    let hints: [AudioFileTypeID] =
      mimeType.map { $0.contains("mpeg") || $0.contains("mp3") } == true
      ? [kAudioFileMP3Type, 0, kAudioFileM4AType] : [0, kAudioFileMP3Type, kAudioFileM4AType, kAudioFileAAC_ADTSType]
    var audio: AudioFileID?
    var status = noErr
    for hint in hints where audio == nil {
      status = AudioFileOpenURL(url as CFURL, .readPermission, hint, &audio)
    }
    guard let audio else { throw Failure.cannotRead(status) }
    var file: ExtAudioFileRef?
    status = ExtAudioFileWrapAudioFileID(audio, false, &file)
    guard let file else {
      AudioFileClose(audio)
      throw Failure.cannotRead(status)
    }
    self.audio = audio
    self.file = file

    var format = AudioStreamBasicDescription()
    var size = UInt32(MemoryLayout.size(ofValue: format))
    ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileDataFormat, &size, &format)
    channels = max(1, min(2, Int(format.mChannelsPerFrame)))
    fileRate = format.mSampleRate
    var frames: Int64 = 0
    size = UInt32(MemoryLayout.size(ofValue: frames))
    ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileLengthFrames, &size, &frames)
    duration = fileRate > 0 ? Double(frames) / fileRate : 0

    let bytes = UInt32(4 * channels)
    var client = AudioStreamBasicDescription(
      mSampleRate: Double(Self.rate), mFormatID: kAudioFormatLinearPCM,
      mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagsNativeEndian,
      mBytesPerPacket: bytes, mFramesPerPacket: 1, mBytesPerFrame: bytes, mChannelsPerFrame: UInt32(channels),
      mBitsPerChannel: 32, mReserved: 0)
    status = ExtAudioFileSetProperty(
      file, kExtAudioFileProperty_ClientDataFormat, UInt32(MemoryLayout.size(ofValue: client)), &client)
    guard status == noErr, fileRate > 0 else {
      ExtAudioFileDispose(file)
      AudioFileClose(audio)
      throw Failure.cannotRead(status)
    }
  }

  deinit {
    ExtAudioFileDispose(file)
    AudioFileClose(audio)
  }

  func seek(to time: TimeInterval) throws {
    let status = ExtAudioFileSeek(file, Int64(max(0, time) * fileRate))
    guard status == noErr else { throw Failure.cannotRead(status) }
  }

  /// The next `count` samples; fewer only at the end.
  func read(_ count: Int) throws -> [Float] {
    var result: [Float] = []
    result.reserveCapacity(count)
    let step = 16_384
    var buffer = [Float](repeating: 0, count: step * channels)
    while result.count < count {
      var frames = UInt32(min(step, count - result.count))
      let status = buffer.withUnsafeMutableBytes { bytes in
        var list = AudioBufferList(
          mNumberBuffers: 1,
          mBuffers: AudioBuffer(
            mNumberChannels: UInt32(channels), mDataByteSize: frames * UInt32(4 * channels), mData: bytes.baseAddress))
        return ExtAudioFileRead(file, &frames, &list)
      }
      guard status == noErr else { throw Failure.cannotRead(status) }
      if frames == 0 { break }
      if channels == 1 {
        result.append(contentsOf: buffer[..<Int(frames)])
      } else {
        for frame in 0..<Int(frames) { result.append((buffer[2 * frame] + buffer[2 * frame + 1]) / 2) }
      }
    }
    return result
  }
}
