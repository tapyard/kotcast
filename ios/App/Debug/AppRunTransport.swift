#if DEBUG
  import AudioCore
  import Foundation
  import Synchronization

  /// What the app asked the network for: one record for each request, and a word when it is over.
  final class CountingTransport: Transport {
    struct Record: Sendable {
      var url: URL
      /// Else a feed, a cover, a chapter file or a piece of one.
      var isAudio: Bool
      var start = ContinuousClock.now
      var bytes = 0
    }

    private let base: any Transport
    private let onEnd: @Sendable (String) -> Void
    private let state = Mutex<[Record]>([])

    init(_ base: any Transport, onEnd: @escaping @Sendable (String) -> Void) {
      self.base = base
      self.onEnd = onEnd
    }

    func records(since start: ContinuousClock.Instant? = nil) -> [Record] {
      state.withLock { all in all.filter { record in start.map { record.start >= $0 } ?? true } }
    }

    func send(_ request: RangeRequest) -> AsyncThrowingStream<TransportEvent, any Error> {
      let record = Record(url: request.url, isAudio: !request.isWholeBody)
      let number = state.withLock { state in
        state.append(record)
        return state.count - 1
      }
      let reader = Reader(base.send(request)) { [self] status, head, error in
        let record = state.withLock { $0[number] }
        func milliseconds(_ instant: ContinuousClock.Instant?) -> String {
          instant.map { String(Int(($0 - record.start) / .milliseconds(1))) } ?? "-"
        }
        let range = request.range.map { "\($0.lowerBound)+\($0.count)" } ?? "all"
        onEnd(
          "ASKED \(record.isAudio ? "audio" : "body") \(request.url.host() ?? "-") \(range): status \(status.map(String.init) ?? "-"),"
            + " head after \(milliseconds(head)) ms, over after \(milliseconds(.now)) ms, bytes \(record.bytes), \(error)")
      } onData: { [self] count in
        state.withLock { $0[number].bytes += count }
      }
      // Pulled, not pushed: a consumer that stops reading must still stop the download.
      return AsyncThrowingStream { try await reader.next() }
    }

    /// One consumer at a time, as `Transport` says; it goes away with the stream, and with it the request.
    private actor Reader {
      private var events: AsyncThrowingStream<TransportEvent, any Error>.Iterator?
      private let onEnd: @Sendable (Int?, ContinuousClock.Instant?, String) -> Void
      private let onData: @Sendable (Int) -> Void
      private var status: Int?
      private var head: ContinuousClock.Instant?
      private var isOver = false

      init(
        _ stream: AsyncThrowingStream<TransportEvent, any Error>,
        onEnd: @escaping @Sendable (Int?, ContinuousClock.Instant?, String) -> Void, onData: @escaping @Sendable (Int) -> Void
      ) {
        events = stream.makeAsyncIterator()
        self.onEnd = onEnd
        self.onData = onData
      }

      deinit { if !isOver { onEnd(status, head, "dropped") } }

      func next() async throws -> TransportEvent? {
        guard var events else { return nil }
        self.events = nil
        do {
          let event = try await events.next(isolation: self)
          switch event {
          case .head(let new): (status, head) = (new.status, .now)
          case .data(let data): onData(data.count)
          case nil: finish(Task.isCancelled ? "given up" : "ok")
          }
          if event != nil { self.events = events }
          return event
        } catch {
          // Only the code: the text of an error may name addresses.
          finish("error \((error as? URLError)?.errorCode.description ?? "\(type(of: error))")")
          throw error
        }
      }

      private func finish(_ end: String) {
        isOver = true
        onEnd(status, head, end)
      }
    }
  }

  /// The real network, or the same at a given speed. The choice counts for new requests.
  final class PacedTransport: Transport {
    let limit = SpeedLimitedTransport.Limit(bytesPerSecond: 24_000)
    private let base: any Transport
    private let isLimited = Mutex(false)

    init(_ base: any Transport) { self.base = base }

    func setLimited(_ new: Bool) { isLimited.withLock { $0 = new } }

    func send(_ request: RangeRequest) -> AsyncThrowingStream<TransportEvent, any Error> {
      guard isLimited.withLock({ $0 }), !request.isWholeBody else { return base.send(request) }
      return SpeedLimitedTransport(base: base, limit: limit).send(request)
    }
  }
#endif
