import Foundation
import Synchronization

/// Asks `https` first when an address is written with `http`, and `http` only if that brings nothing: many feeds still name `http` for
/// what has long been on `https`, and some hosts have nothing else. An `https` address goes through untouched and never falls back.
public final class SecureFirstTransport: Transport {
  fileprivate typealias Events = AsyncThrowingStream<TransportEvent, any Error>

  /// So long `https` may take for its head: less than the stall limit of those who ask.
  static let patience: Duration = .seconds(4)

  private let base: any Transport
  private let clock: any Clock<Duration>
  /// Hosts with their ports that refused `https` and answered on `http`. Silence is no refusal: an outage looks the same.
  private let plainHosts = Mutex<Set<String>>([])

  public init(_ base: any Transport, clock: any Clock<Duration>) {
    self.base = base
    self.clock = clock
  }

  public func send(_ request: RangeRequest) -> AsyncThrowingStream<TransportEvent, any Error> {
    guard let url = Self.secured(request.url) else { return base.send(request) }
    if plainHosts.withLock({ $0.contains(Self.place(request.url)) }) { return base.send(Self.plain(request)) }
    var secured = request
    secured.url = url
    // Nothing is read ahead, so the back pressure of the consumer reaches the network.
    let way = Way(base.send(secured))
    return AsyncThrowingStream { try await self.next(of: request, way) }
  }

  /// The stream that is read now. Held by the stream of the consumer alone, so that a request ends with that.
  private final class Way: Sendable {
    let state: Mutex<(events: Events, isDecided: Bool)>
    init(_ events: Events) { state = Mutex((events, false)) }
  }

  private func next(of request: RangeRequest, _ way: Way) async throws -> TransportEvent? {
    let (events, isDecided) = way.state.withLock { $0 }
    if isDecided { return try await Self.next(events) }
    let answer = await head(events)
    if case .success(.head(let head)?) = answer, Self.isUsable(head, request) {
      way.state.withLock { $0.isDecided = true }
      return .head(head)
    }
    guard !Task.isCancelled else { return nil }
    let plain = base.send(Self.plain(request))
    way.state.withLock { $0 = (plain, true) }
    let event = try await Self.next(plain)
    if Self.isRefusal(answer), case .head(let head) = event, Self.isUsable(head, request), head.finalURL.scheme == "http" {
      plainHosts.withLock { _ = $0.insert(Self.place(request.url)) }
    }
    return event
  }

  private static func next(_ events: Events) async throws -> TransportEvent? {
    var iterator = events.makeAsyncIterator()
    return try await iterator.next()
  }

  /// The first event, or none after `patience`.
  private func head(_ events: Events) async -> Result<TransportEvent?, any Error> {
    let isLate = Atomic(false)
    let ask = Task { try await Self.next(events) }
    let timer = Task { [clock] in
      try await clock.sleep(for: Self.patience)
      isLate.store(true, ordering: .sequentiallyConsistent)
      ask.cancel()
    }
    defer { timer.cancel() }
    let answer = await withTaskCancellationHandler { await ask.result } onCancel: { ask.cancel() }
    // A head that came just then is of no use: the cancel has ended its stream.
    return isLate.load(ordering: .sequentiallyConsistent) ? .success(nil) : answer
  }

  /// `nil`: not an `http` address.
  private static func secured(_ url: URL) -> URL? {
    guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true), parts.scheme?.lowercased() == "http" else { return nil }
    parts.scheme = "https"
    if parts.port == 80 { parts.port = nil }
    return parts.url
  }

  /// The usual connection was the one over `https`, and `http` may lead back there.
  private static func plain(_ request: RangeRequest) -> RangeRequest {
    var request = request
    request.isHostSuspected = true
    return request
  }

  private static func place(_ url: URL) -> String { "\(url.host()?.lowercased() ?? ""):\(url.port ?? 80)" }

  /// A host without a site on `https` often shows a page of its own there: no answer for audio.
  private static func isUsable(_ head: ResponseHead, _ request: RangeRequest) -> Bool {
    [200, 206, 304, 416].contains(head.status) && (request.isWholeBody || head.info.mimeType != "text/html")
  }

  /// The host said no, and not the network in between.
  private static func isRefusal(_ answer: Result<TransportEvent?, any Error>) -> Bool {
    switch answer {
    case .success(.head(let head)): return head.status < 500 && ![408, 429].contains(head.status)
    case .success: return false
    case .failure(let error):
      switch (error as? URLError)?.code {
      case .cannotConnectToHost, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
        .serverCertificateHasUnknownRoot:
        return true
      default: return URLSessionTransport.isRefusalOfTLS13(error)
      }
    }
  }
}
