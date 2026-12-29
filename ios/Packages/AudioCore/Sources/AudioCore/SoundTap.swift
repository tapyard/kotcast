import AVFoundation
import MediaToolbox
import Synchronization

/// What the listener wants of the sound, for the thread that makes it: read without a lock, so that it never waits for the screen.
final class SoundControl: Sendable {
  private let packed = Atomic<UInt64>(SoundShape.flat.packed)

  var shape: UInt64 { packed.load(ordering: .relaxed) }
  func set(_ shape: SoundShape) { packed.store(shape.packed, ordering: .relaxed) }

  /// The deepest the de-esser went since it was last taken, in decibels down, as the bits of a `Float`: those of numbers of 0 and more sort
  /// as the numbers do.
  private let softened = Atomic<UInt32>(0)

  /// From the thread of the sound, after each piece.
  func softened(by decibels: Float) {
    guard decibels > 0 else { return }  // also not a broken number
    softened.max(min(decibels, 100).bitPattern, ordering: .relaxed)
  }

  /// The deepest since the last call, and from now on it is measured anew.
  func takeSoftening() -> Float { Float(bitPattern: softened.exchange(0, ordering: .relaxed)) }
}

/// Takes the samples of one player item between the decoder and the speaker and lets `SoundFilter` work on them.
///
/// It only sees what the player has decoded already, so nothing it does can hold up the loading or empty the buffer. An item without one is
/// played as if there were no such thing.
final class SoundTap: Sendable {
  /// A piece of the episode, and the loudest sample in it before and after. For `SoundProbe`.
  typealias Listener = @Sendable (_ piece: CMTimeRange, _ came: Float, _ left: Float) -> Void

  /// All that belongs to one format. Protected by the lock `work`: it is reached only through it.
  private struct Work: @unchecked Sendable {
    var filter: SoundFilter
    /// `nil` where the system has no such unit.
    var shifter: PitchShifter?
    var channels: Int
    /// Of each channel, its first sample.
    var starts: UnsafeMutablePointer<UnsafeMutablePointer<Float>>
    /// Where the last piece ended.
    var end: TimeInterval?
  }

  private let control: SoundControl
  private let listener: Listener?
  /// Only the thread of the sound comes here, one call after the other: the lock is always free. It is there for the compiler, and for the
  /// thread sanitizer, which does not see how the player hands this on.
  private let work = Mutex<Work?>(nil)

  private init(_ control: SoundControl, _ listener: Listener?) {
    self.control = control
    self.listener = listener
  }

  deinit { clear() }

  /// Where it stands.
  enum Place {
    /// Before the speed is changed. The player then works farther ahead and begins 0.3 to 0.7 s later, also after a seek (measured on a Mac).
    case decoder
    /// After it: 0.1 s later.
    case speaker
  }

  /// It must name its track: one for all tracks comes after the volume and hears nothing at volume 0 (measured). A mix that names a track
  /// that is not there does nothing.
  static func mix(trackID: CMPersistentTrackID, at place: Place, _ control: SoundControl, _ listener: Listener?) -> AVAudioMix? {
    guard let tap = make(SoundTap(control, listener), place) else { return nil }
    let parameters = AVMutableAudioMixInputParameters()
    parameters.trackID = trackID
    parameters.audioTapProcessor = tap
    let mix = AVMutableAudioMix()
    mix.inputParameters = [parameters]
    return mix
  }

  private static func own(_ tap: MTAudioProcessingTap) -> SoundTap {
    Unmanaged<SoundTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
  }

  private static func make(_ own: SoundTap, _ place: Place) -> MTAudioProcessingTap? {
    let info = Unmanaged.passRetained(own)
    var callbacks = MTAudioProcessingTapCallbacks(
      version: kMTAudioProcessingTapCallbacksVersion_0, clientInfo: info.toOpaque(),
      init: { _, info, storage in storage.pointee = info },
      finalize: { Unmanaged<SoundTap>.fromOpaque(MTAudioProcessingTapGetStorage($0)).release() },
      prepare: { tap, frames, format in SoundTap.own(tap).prepare(format.pointee, frames: Int(frames)) },
      unprepare: { SoundTap.own($0).clear() },
      process: { tap, frames, _, buffers, framesOut, flagsOut in
        var range = CMTimeRange.invalid
        guard MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, &range, framesOut) == noErr else { return }
        SoundTap.own(tap).process(UnsafeMutableAudioBufferListPointer(buffers), range, count: framesOut.pointee)
      })
    var tap: MTAudioProcessingTap?
    // Both stand before the volume, and in both the times are those of the episode.
    let flags = place == .speaker ? kMTAudioProcessingTapCreationFlag_PostEffects : kMTAudioProcessingTapCreationFlag_PreEffects
    guard MTAudioProcessingTapCreate(nil, &callbacks, flags, &tap) == noErr else {
      info.release()
      return nil
    }
    return tap
  }

  // MARK: - On the thread of the sound

  private func prepare(_ format: AudioStreamBasicDescription, frames: Int) {
    clear()
    let isFloat = format.mFormatID == kAudioFormatLinearPCM && format.mFormatFlags & kAudioFormatFlagIsFloat != 0 && format.mBitsPerChannel == 32
    let channels = Int(format.mChannelsPerFrame)
    // Anything else goes by as it is.
    guard isFloat, channels > 0, format.mSampleRate >= 8000 else { return }
    work.withLock {
      $0 = Work(
        filter: SoundFilter(rate: format.mSampleRate, channels: channels, frames: frames),
        shifter: PitchShifter(rate: format.mSampleRate, channels: channels, frames: frames), channels: channels,
        starts: .allocate(capacity: channels))
    }
  }

  private func clear() {
    work.withLock {
      $0?.starts.deallocate()
      $0 = nil
    }
  }

  private func process(_ buffers: UnsafeMutableAudioBufferListPointer, _ range: CMTimeRange, count: Int) {
    let came = listener == nil ? 0 : Self.peak(buffers)
    let shape = control.shape
    work.withLock { work in
      guard var now = work else { return }
      var filled = 0
      var stride = 1
      for buffer in buffers {
        guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { return }
        stride = Int(buffer.mNumberChannels)
        guard Int(buffer.mDataByteSize) >= count * stride * MemoryLayout<Float>.size else { return }
        for channel in 0..<stride where filled < now.channels {
          now.starts[filled] = data + channel
          filled += 1
        }
      }
      guard filled == now.channels, count > 0 else { return }
      // After a seek. The times are a little uneven after a change of the speed.
      if range.isValid, range.start.isNumeric, range.end.isNumeric {
        if let end = now.end, abs(range.start.seconds - end) > 0.5 {
          now.filter.forget()
          now.shifter?.forget()
        }
        now.end = range.end.seconds
      }
      now.filter.apply(shape, to: now.starts, stride: stride, count: count)
      control.softened(by: -now.filter.deepest)
      now.shifter?.apply(SoundShape.pitch(in: shape), to: now.starts, stride: stride, count: count)
      work = now
    }
    listener?(range, came, Self.peak(buffers))
  }

  private static func peak(_ buffers: UnsafeMutableAudioBufferListPointer) -> Float {
    var peak: Float = 0
    for buffer in buffers {
      let samples = UnsafeBufferPointer<Float>(
        start: buffer.mData?.assumingMemoryBound(to: Float.self), count: Int(buffer.mDataByteSize) / MemoryLayout<Float>.size)
      for sample in samples { peak = max(peak, abs(sample)) }
    }
    return peak
  }
}
