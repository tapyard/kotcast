import AVFoundation
import AudioToolbox

/// The voice higher or lower at the same speed: the time and pitch unit of the system at a rate of 1, behind `SoundFilter`.
///
/// Made and dropped outside the thread of the sound; `apply` runs on it, like the filter: no lock, no memory, no `Log`. While the pitch is 0
/// the samples go by untouched and the unit does no work.
final class PitchShifter {
  private let unit: AudioUnit
  private let channels: Int
  /// The most the unit renders at once.
  private let slice: Int
  /// What came in and the unit has not taken yet: a ring for each channel, one after the other.
  private let ring: UnsafeMutablePointer<Float>
  private let capacity: Int
  private var first = 0
  private var stored = 0
  /// Where the unit writes: `slice` samples for each channel.
  private let output: UnsafeMutablePointer<Float>
  private let list: UnsafeMutableAudioBufferListPointer
  private var time = AudioTimeStamp()
  private var cents: Float = 0
  private var isOn = false

  init?(rate: Double, channels: Int, frames: Int) {
    var description = AudioComponentDescription(
      componentType: kAudioUnitType_FormatConverter, componentSubType: kAudioUnitSubType_NewTimePitch,
      componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
    var made: AudioUnit?
    guard channels > 0, let component = AudioComponentFindNext(nil, &description), AudioComponentInstanceNew(component, &made) == noErr,
      let unit = made
    else { return nil }
    self.unit = unit
    self.channels = channels
    slice = max(frames, 4096)
    capacity = slice * 4
    ring = .allocate(capacity: channels * capacity)
    ring.initialize(repeating: 0, count: channels * capacity)
    output = .allocate(capacity: channels * slice)
    output.initialize(repeating: 0, count: channels * slice)
    list = AudioBufferList.allocate(maximumBuffers: channels)

    var format = AudioStreamBasicDescription(
      mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
      mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved, mBytesPerPacket: 4,
      mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
    var most = UInt32(slice)
    var pull = AURenderCallbackStruct(
      inputProc: { info, _, _, _, frames, data in
        guard let data else { return noErr }
        Unmanaged<PitchShifter>.fromOpaque(info).takeUnretainedValue().pull(Int(frames), into: UnsafeMutableAudioBufferListPointer(data))
        return noErr
      }, inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
    let size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    let isReady =
      AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &format, size) == noErr
      && AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &format, size) == noErr
      && AudioUnitSetProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &most, 4) == noErr
      && AudioUnitSetProperty(
        unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &pull, UInt32(MemoryLayout<AURenderCallbackStruct>.size))
        == noErr
      && AudioUnitSetParameter(unit, kNewTimePitchParam_Rate, kAudioUnitScope_Global, 0, 1, 0) == noErr
      && AudioUnitInitialize(unit) == noErr
    time.mFlags = .sampleTimeValid
    // `deinit` gives everything back.
    guard isReady else { return nil }
  }

  deinit { clear() }

  private func clear() {
    AudioUnitUninitialize(unit)
    AudioComponentInstanceDispose(unit)
    ring.deallocate()
    output.deallocate()
    free(list.unsafeMutablePointer)
  }

  /// After a seek: nothing of the old place may sound at the new one.
  func forget() {
    guard isOn else { return }
    AudioUnitReset(unit, kAudioUnitScope_Global, 0)
    (first, stored) = (0, 0)
  }

  /// - Parameter semitones: up, or down below 0.
  func apply(_ semitones: Float, to samples: UnsafePointer<UnsafeMutablePointer<Float>>, stride: Int, count total: Int) {
    guard semitones != 0 else {
      isOn = false
      return
    }
    if !isOn {
      isOn = true
      AudioUnitReset(unit, kAudioUnitScope_Global, 0)
      (first, stored) = (0, 0)
    }
    if semitones * 100 != cents {
      cents = semitones * 100
      AudioUnitSetParameter(unit, kNewTimePitchParam_Pitch, kAudioUnitScope_Global, 0, cents, 0)
    }
    var start = 0
    while start < total {
      let part = min(total - start, slice)
      push(samples, stride, start, part)
      for channel in 0..<channels {
        list[channel] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(part * 4), mData: output + channel * slice)
      }
      var flags = AudioUnitRenderActionFlags()
      // Should it fail, what came in goes on as it is.
      if AudioUnitRender(unit, &flags, &time, 0, UInt32(part), list.unsafeMutablePointer) == noErr {
        for channel in 0..<channels {
          let (from, to) = (output + channel * slice, samples[channel] + start * stride)
          for index in 0..<part { to[index * stride] = from[index] }
        }
      }
      time.mSampleTime += Double(part)
      start += part
    }
  }

  private func push(_ samples: UnsafePointer<UnsafeMutablePointer<Float>>, _ stride: Int, _ start: Int, _ count: Int) {
    // Should the unit fall behind, the oldest go.
    let dropped = max(stored + count - capacity, 0)
    (first, stored) = ((first + dropped) % capacity, stored - dropped)
    for channel in 0..<channels {
      let (from, to) = (samples[channel] + start * stride, ring + channel * capacity)
      var place = (first + stored) % capacity
      for index in 0..<count {
        to[place] = from[index * stride]
        place = place + 1 == capacity ? 0 : place + 1
      }
    }
    stored += count
  }

  /// The unit asks for what came in. Before it has come, at the start, it gets silence first.
  private func pull(_ count: Int, into buffers: UnsafeMutableAudioBufferListPointer) {
    let given = min(count, stored)
    for (channel, buffer) in buffers.enumerated() where channel < channels {
      guard let to = buffer.mData?.assumingMemoryBound(to: Float.self), Int(buffer.mDataByteSize) >= count * 4 else { continue }
      let from = ring + channel * capacity
      let silence = count - given
      for index in 0..<silence { to[index] = 0 }
      var place = first
      for index in silence..<count {
        to[index] = from[place]
        place = place + 1 == capacity ? 0 : place + 1
      }
    }
    (first, stored) = ((first + given) % capacity, stored - given)
  }
}
