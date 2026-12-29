import AVFoundation
import Foundation
import Synchronization
import Testing

@testable import AudioCore

// AVFoundation gives no way to make a request, so these stand in for the real ones: the loader reaches them through Objective-C
// messages only. They are touched on the loader's queue alone.

private final class FakeInfo: NSObject {
  @objc var contentType: String?
  @objc var contentLength: Int64 = 0
  @objc var byteRangeAccessSupported = false
}

private final class FakeData: NSObject {
  @objc let requestedOffset: Int64
  @objc let requestedLength: Int
  @objc let requestsAllDataToEndOfResource: Bool
  @objc private(set) var currentOffset: Int64
  var received = Data()
  var blocks: [Int] = []
  var onBlock: () -> Void = {}

  init(_ range: Range<Int>, toEnd: Bool) {
    requestedOffset = Int64(range.lowerBound)
    requestedLength = toEnd ? Int.max : range.count
    requestsAllDataToEndOfResource = toEnd
    currentOffset = requestedOffset
  }

  @objc(respondWithData:) func respond(with data: Data) {
    received += data
    blocks.append(data.count)
    currentOffset += Int64(data.count)
    onBlock()
  }
}

// @unchecked: touched only on the serial queue of the loader under test.
private final class FakeRequest: NSObject, @unchecked Sendable {
  enum End { case open, finished, failed, cancelled }

  @objc let contentInformationRequest: FakeInfo?
  @objc let dataRequest: FakeData?
  @objc var cancelled: Bool { @objc(isCancelled) get { end == .cancelled } }
  @objc var finished: Bool { @objc(isFinished) get { end == .finished || end == .failed } }
  var end = End.open

  init(_ range: Range<Int>, toEnd: Bool = false, info: Bool = false) {
    dataRequest = FakeData(range, toEnd: toEnd)
    contentInformationRequest = info ? FakeInfo() : nil
  }

  @objc func finishLoading() { end = .finished }
  @objc(finishLoadingWithError:) func finishLoading(with error: Error?) { end = .failed }

  var real: AVAssetResourceLoadingRequest { unsafeBitCast(self, to: AVAssetResourceLoadingRequest.self) }
}

private final class Harness: Sendable {
  let episode: PartlyFilled
  let loader: ResourceLoader
  private let asset = AVURLAsset(url: URL(string: "kotcast-file://test")!)

  init(_ episode: PartlyFilled, onDemands: @escaping @Sendable ([Int64]) -> Void = { _ in }) {
    self.episode = episode
    let sink = Sink()
    loader = ResourceLoader(episode.file) {
      sink.add($0)
      onDemands($0)
    }
    self.sink = sink
  }

  final class Sink: Sendable {
    let list = Mutex<[(at: ContinuousClock.Instant, offsets: [Int64])]>([])
    func add(_ offsets: [Int64]) { list.withLock { $0.append((.now, offsets)) } }
  }
  private let sink: Sink

  var demands: [[Int64]] { sink.list.withLock { $0.map(\.offsets) } }
  var times: [ContinuousClock.Instant] { sink.list.withLock { $0.map(\.at) } }

  func ask(_ requests: FakeRequest...) {
    loader.queue.sync {
      for request in requests {
        #expect(loader.resourceLoader(asset.resourceLoader, shouldWaitForLoadingOfRequestedResource: request.real))
      }
    }
  }

  func cancel(_ request: FakeRequest) {
    loader.queue.sync {
      request.end = .cancelled
      loader.resourceLoader(asset.resourceLoader, didCancel: request.real)
    }
  }

  func look<T: Sendable>(_ body: @Sendable () -> T) -> T { loader.queue.sync(execute: body) }

  func received(_ request: FakeRequest) -> Int { look { request.dataRequest!.received.count } }
  func end(_ request: FakeRequest) -> FakeRequest.End { look { request.end } }
}

private let megabyte = 1_000_000

private let sample = Data((0..<4 * megabyte).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 9) })

@MainActor @Suite struct ResourceLoaderTests {
  @Test func givesWhatIsThereAndTheRestWhenItComes() async throws {
    let harness = Harness(try PartlyFilled(sample, ranges: [0..<megabyte]))
    let request = FakeRequest(500_000..<500_000, toEnd: true)
    harness.ask(request)
    #expect(await eventually { harness.received(request) == 500_000 })
    #expect(harness.end(request) == .open)
    try harness.episode.fill(megabyte..<sample.count)
    #expect(await eventually { harness.end(request) == .finished })
    #expect(harness.look { request.dataRequest!.received } == sample[500_000...])
    #expect(harness.look { request.dataRequest!.blocks.max()! } == 262_144)
  }

  @Test func aBoundedRequestEndsAtItsEndOrAtTheEndOfTheFile() async throws {
    let harness = Harness(try PartlyFilled(sample, ranges: [0..<sample.count]))
    let middle = FakeRequest(100..<300_100)
    let tail = FakeRequest(sample.count - 10..<sample.count + 90)
    let past = FakeRequest(sample.count + 5..<sample.count + 90)
    harness.ask(middle, tail, past)
    #expect(await eventually { [middle, tail, past].allSatisfy { harness.end($0) == .finished } })
    #expect(harness.look { middle.dataRequest!.received } == sample[100..<300_100])
    #expect(harness.look { tail.dataRequest!.received } == sample.suffix(10))
    #expect(harness.received(past) == 0)
    #expect(await eventually { harness.demands == [[]] })
  }

  @Test func theContentInformationWaitsForTheLength() async throws {
    let harness = Harness(try PartlyFilled(sample, begun: false))
    let request = FakeRequest(0..<2, info: true)
    harness.ask(request)
    #expect(await eventually { harness.demands == [[0]] })
    #expect(harness.look { request.contentInformationRequest!.contentLength } == 0)
    try harness.episode.begin()
    try harness.episode.fill(0..<8)
    #expect(await eventually { harness.end(request) == .finished })
    let (length, type, ranges) = harness.look {
      let info = request.contentInformationRequest!
      return (info.contentLength, info.contentType, info.byteRangeAccessSupported)
    }
    #expect(length == Int64(sample.count))
    #expect(type == "public.mp3")
    #expect(ranges)
  }

  @Test(arguments: [
    ("audio/mpeg", false, "public.mp3"), ("audio/aac", false, "public.aac-audio"), (nil, false, "public.mp3"),
    ("application/octet-stream", false, "public.mp3"), ("audio/nonsense", false, "public.mp3"),
    ("audio/mpeg", true, "public.mpeg-4-audio"), (nil, true, "public.mpeg-4-audio"),
  ]) func contentType(mime: String?, mp4: Bool, expected: String) async throws {
    var data = Data(count: 100)
    if mp4 { data.replaceSubrange(4..<8, with: Data("ftyp".utf8)) }
    let harness = Harness(try PartlyFilled(data, mimeType: mime, ranges: [0..<100]))
    let request = FakeRequest(0..<2, info: true)
    harness.ask(request)
    #expect(await eventually { harness.end(request) == .finished })
    #expect(harness.look { request.contentInformationRequest!.contentType } == expected)
  }

  /// Races between the look at the file and the wait for its next change.
  @Test func missesNoChange() async throws {
    for _ in 0..<40 {
      let harness = Harness(try PartlyFilled(sample))
      let request = FakeRequest(0..<200_000)
      let episode = harness.episode
      let writer = Task.detached {
        for start in stride(from: 0, to: 200_000, by: 5_000) { try episode.fill(start..<start + 5_000) }
      }
      harness.ask(request)
      try await writer.value
      #expect(await eventually(within: 2) { harness.end(request) == .finished })
      #expect(harness.look { request.dataRequest!.received } == sample[..<200_000])
    }
  }

  @Test func requestsAdvanceSideBySideAndACancelGetsIn() async throws {
    let harness = Harness(try PartlyFilled(sample, ranges: [0..<sample.count]))
    let requests = [FakeRequest(0..<0, toEnd: true), FakeRequest(1000..<1000, toEnd: true)]
    let order = Mutex<[Int]>([])
    harness.look {
      for (index, request) in requests.enumerated() { request.dataRequest!.onBlock = { order.withLock { $0.append(index) } } }
    }
    harness.ask(requests[0], requests[1])
    #expect(await eventually { order.withLock { $0.count } >= 4 })
    harness.cancel(requests[1])
    let given = harness.received(requests[1])
    #expect(await eventually { harness.end(requests[0]) == .finished })
    #expect(harness.received(requests[1]) == given)
    let first = order.withLock { Array($0.prefix(4)) }
    #expect(first == [0, 1, 0, 1])
  }

  @Test func aFailedReadLeavesTheRequestOpenAndIsTriedAgain() async throws {
    let failures = Mutex(3)
    let base = FileOps()
    var ops = FileOps()
    ops.pread = { fd, bytes, offset in
      let fails = failures.withLock { left in
        left -= 1
        return left >= 0
      }
      guard fails else { return base.pread(fd, bytes, offset) }
      errno = EIO
      return -1
    }
    let harness = Harness(try PartlyFilled(sample, ranges: [0..<sample.count], ops: ops))
    let request = FakeRequest(0..<1000)
    harness.ask(request)
    #expect(await eventually { failures.withLock { $0 } < 3 })
    #expect(harness.end(request) == .open)
    #expect(await eventually { harness.end(request) == .finished })  // the file does not change any more
    #expect(harness.look { request.dataRequest!.received } == sample[..<1000])
  }

  @Test func aNewVersionStopsTheAnswersAndTheDemands() async throws {
    let harness = Harness(try PartlyFilled(sample, ranges: [0..<megabyte]))
    let old = FakeRequest(0..<0, toEnd: true)
    harness.ask(old)
    #expect(await eventually { harness.demands.last == [Int64(megabyte)] })
    let file = harness.episode.file
    // Shorter than what the old request already got: measured by the new length it would be finished.
    try file.begin(RemoteInfo(total: 500_000, validator: "2", mimeType: nil, acceptsRanges: true))
    try file.write(sample[..<500_000], at: 0, version: 1)
    let late = FakeRequest(0..<100)
    harness.ask(late)
    #expect(await !eventually(within: 0.4) { harness.end(old) != .open || harness.end(late) != .open })
    #expect(harness.received(old) == megabyte)
    #expect(harness.received(late) == 0)
    #expect(harness.demands.last == [Int64(megabyte)])
  }

  @Test func stopEndsTheRequestsAndTheReports() async throws {
    let harness = Harness(try PartlyFilled(sample, ranges: [0..<megabyte]))
    let request = FakeRequest(0..<0, toEnd: true)
    harness.ask(request)
    #expect(await eventually { harness.demands.last == [Int64(megabyte)] })
    harness.loader.stop()
    #expect(harness.end(request) == .failed)
    try harness.episode.fillAll()
    let count = harness.demands.count
    #expect(await !eventually(within: 0.4) { harness.demands.count != count })
    #expect(harness.received(request) == megabyte)
    #expect(harness.episode.file.subscriberCount == 0)
  }

  // MARK: demands

  @Test func theDemandIsTheNewestReadThatMissesBytes() async throws {
    let harness = Harness(try PartlyFilled(sample, ranges: [0..<megabyte, 2 * megabyte..<3 * megabyte]))
    let first = FakeRequest(0..<0, toEnd: true)
    let satisfied = FakeRequest(2 * megabyte..<2 * megabyte + 1000)
    let last = FakeRequest(3_500_000..<3_600_000)
    harness.ask(first, satisfied, last)
    #expect(await eventually { harness.demands.last == [3_500_000] })
    let count = harness.demands.count
    harness.ask(FakeRequest(10..<20))
    #expect(await !eventually(within: 0.4) { harness.demands.count != count })
    // The older one has its turn when the newer one has all it asked for.
    try harness.episode.fill(3_500_000..<3_600_000)
    #expect(await eventually { harness.demands.last == [Int64(megabyte)] })
    harness.cancel(first)
    #expect(await eventually { harness.demands.last == [] })
  }

  /// As AVPlayer on iOS does it: a jump into a hole is two reads, 64 KB and the rest behind them, and after the jump back the
  /// first of them stays open.
  @Test func aJumpInTwoReadsBeginsWithTheFirstAndALeftoverIsNoDemand() async throws {
    let harness = Harness(try PartlyFilled(sample, ranges: [0..<megabyte]))
    let (loader, jump) = (harness.loader, 3 * megabyte)
    let (head, rest) = (FakeRequest(jump..<jump + 65_536), FakeRequest(jump + 65_536..<jump + 65_536, toEnd: true))
    harness.ask(head, rest)
    #expect(await eventually { harness.demands.last == [Int64(jump)] })
    #expect(loader.needFrom == Int64(jump))
    #expect(loader.newestRead?.offset == Int64(jump))
    try harness.episode.fill(jump..<jump + 1000)
    #expect(await eventually { harness.demands.last == [Int64(jump) + 1000] })

    harness.cancel(rest)
    let back = FakeRequest(500_000..<500_000, toEnd: true)
    harness.ask(back)
    #expect(await eventually { harness.demands.last == [Int64(megabyte)] })
    #expect(await eventually { loader.newestRead?.offset == Int64(megabyte) && loader.hold() })
    // What comes meanwhile is kept back, and the demand moves on with it: the hole must be filled without a gap.
    try harness.episode.fill(megabyte..<megabyte + 100_000)
    #expect(await eventually { harness.demands.last == [Int64(megabyte) + 100_000] })
    #expect(harness.received(back) == 500_000)
    #expect(harness.end(head) == .open)
  }

  /// The fetcher used to swing between the sound and a leftover, two connections a second, and while the loader held back what
  /// came it stayed with the leftover for good.
  @Test func aLeftoverReadTakesNothingFromTheSound() async throws {
    let server = try await LocalAudioServer(data: sample) { @Sendable in $0.bytesPerSecond = 100_000 }
    let episode = try PartlyFilled(sample, begun: false)
    let fetcher = Fetcher(
      file: episode.file, source: FeedAudioSource(id: episode.id, url: server.url), transport: URLSessionTransport(),
      policy: HostPolicyStore(), network: TestNetwork(), clock: ContinuousClock())
    let reports = Mutex(0)
    let harness = Harness(episode) { offsets in
      let number = reports.withLock { number in
        number += 1
        return number
      }
      Task { await fetcher.setDemands(Demands(id: episode.id, load: 1, seq: number, offsets: offsets)) }
    }
    let first = FakeRequest(0..<0, toEnd: true)
    harness.ask(first)
    await fetcher.start()
    #expect(await eventually { harness.received(first) > 100_000 })

    let jump = 3 * megabyte
    let (head, rest) = (FakeRequest(jump..<jump + 65_536), FakeRequest(jump + 65_536..<jump + 65_536, toEnd: true))
    harness.cancel(first)
    harness.ask(head, rest)
    #expect(await eventually { harness.received(head) > 0 })

    let place = harness.received(first)
    let back = FakeRequest(place..<place, toEnd: true)
    harness.cancel(rest)
    harness.ask(back)
    await fetcher.setPlayhead(Int64(place))
    let before = server.requests.count
    #expect(await eventually { harness.received(back) > 300_000 })
    #expect(harness.end(head) == .open)
    #expect(server.requests.count - before <= 1)

    #expect(await eventually { harness.loader.hold() })
    let held = harness.received(back)
    #expect(await eventually { episode.file.ranges.contiguous(from: Int64(place)) > held + 200_000 })
    #expect(harness.received(back) == held)
    #expect(server.requests.count - before <= 1)
    await fetcher.stop()
  }

  @Test func aDownloadInSmallPiecesGivesFewReports() async throws {
    let harness = Harness(try PartlyFilled(sample))
    let request = FakeRequest(0..<0, toEnd: true)
    harness.ask(request)
    let start = ContinuousClock.now
    var offset = 0
    #expect(try await !eventually(within: 1.5) {
      try harness.episode.fill(offset..<offset + 8000)
      offset += 8000
      return false
    })
    #expect(offset > 200_000)
    let seconds = (ContinuousClock.now - start) / .seconds(1)
    #expect(harness.demands.count >= 3)
    #expect(Double(harness.demands.count) <= seconds * 4 + 2)
    // The last place is reported, too.
    #expect(await eventually { harness.demands.last == [Int64(offset)] })

    // A seek does not wait for its turn.
    let asked = ContinuousClock.now
    try harness.episode.fill(offset..<offset + 8000)
    harness.cancel(request)
    harness.ask(FakeRequest(3 * megabyte..<3 * megabyte, toEnd: true))
    #expect(await eventually { harness.demands.last == [Int64(3 * megabyte)] })
    #expect(try #require(harness.times.last) - asked < .milliseconds(200))
  }

  // MARK: the byte that is waited for

  @Test func holdKeepsBackWhatComesEvenFromAReadThatBeginsBehindTheHole() async throws {
    let harness = Harness(try PartlyFilled(sample, ranges: [0..<megabyte]))
    let (loader, first, behind) = (harness.loader, FakeRequest(0..<0, toEnd: true), FakeRequest(1_500_000..<1_500_000, toEnd: true))
    #expect(!loader.hold(), "no read")
    harness.ask(first)
    #expect(await eventually { harness.received(first) == megabyte && loader.newestRead?.inHole == true })
    #expect(loader.hold())

    try harness.episode.fill(megabyte..<2 * megabyte)
    harness.ask(behind)
    #expect(await eventually { loader.newestRead?.offset == 1_500_000 && loader.newestRead?.inHole == true })
    #expect(harness.received(first) == megabyte)
    #expect(harness.received(behind) == 0)

    loader.release()
    #expect(await eventually { harness.received(first) == 2 * megabyte && harness.received(behind) == 2 * megabyte - 1_500_000 })
  }

  @Test func aSecondHoldGivesNothingAway() async throws {
    let harness = Harness(try PartlyFilled(sample, ranges: [0..<megabyte]))
    let (loader, first, behind) = (harness.loader, FakeRequest(0..<0, toEnd: true), FakeRequest(1_500_000..<1_500_000, toEnd: true))
    harness.ask(first)
    #expect(await eventually { harness.received(first) == megabyte && loader.newestRead?.inHole == true })
    #expect(loader.hold())
    try harness.episode.fill(megabyte..<2 * megabyte)
    harness.ask(behind)
    #expect(await eventually { loader.newestRead?.offset == 1_500_000 && loader.newestRead?.inHole == true })
    #expect(loader.hold())
    try harness.episode.fill(3 * megabyte..<3_500_000)
    // Waited for is the first byte that is kept back, and what is missing after it, not the read behind it.
    #expect(loader.needFrom == Int64(megabyte))
    #expect(await eventually { harness.demands.last == [Int64(2 * megabyte)] })
    try harness.episode.fill(2 * megabyte..<2_500_000)
    #expect(await eventually { harness.demands.last == [2_500_000] })
    try harness.episode.fill(2_500_000..<3 * megabyte)
    #expect(await eventually { harness.demands.last == [3_500_000] })
    #expect(harness.received(first) == megabyte)
    loader.release()
    #expect(await eventually { harness.received(first) == 3_500_000 && harness.demands.last == [3_500_000] })
  }

  @Test func needFromStaysWhereTheTimeStopped() async throws {
    let harness = Harness(try PartlyFilled(sample, ranges: [0..<megabyte]))
    let (loader, end) = (harness.loader, Int64(megabyte))
    #expect(loader.needFrom == nil)
    loader.setTimeMoves(true)
    let first = FakeRequest(0..<0, toEnd: true)
    harness.ask(first)
    #expect(await eventually { loader.needFrom == end })
    try harness.episode.fill(megabyte..<megabyte + 1000)
    #expect(await eventually { loader.needFrom == end + 1000 })

    loader.setTimeMoves(false)
    try harness.episode.fill(megabyte + 1000..<megabyte + 5000)
    #expect(await eventually { harness.received(first) == megabyte + 5000 })
    loader.setTimeMoves(false)
    #expect(loader.needFrom == end + 1000)

    // Opened later: not where it began but the first hole it came to.
    let second = FakeRequest(500_000..<500_000, toEnd: true)
    harness.ask(second)
    #expect(await eventually { loader.needFrom == end + 5000 })
    try harness.episode.fill(megabyte + 5000..<megabyte + 9000)
    #expect(await eventually { harness.received(second) == 509_000 })
    #expect(loader.needFrom == end + 5000)

    harness.cancel(second)
    #expect(loader.needFrom == end + 1000)
    loader.setTimeMoves(true)
    #expect(loader.needFrom == end + 9000)
    harness.cancel(first)
    #expect(loader.needFrom == nil)
  }
}
