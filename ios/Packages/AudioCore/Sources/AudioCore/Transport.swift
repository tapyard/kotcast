import Foundation
import Network
import Synchronization

public struct RangeRequest: Sendable {
  public var url: URL
  public var range: Range<Int64>?
  public var ifRange: String?
  /// The host had its connection of the usual kind on this network, and no long request has passed since. If the network silences
  /// it, there will be many short connections (see `URLSessionTransport`).
  public var isHostSuspected: Bool
  /// A feed, a cover and the like, or a piece of one, not audio: a 200 may lack a length or be compressed. A 206 never.
  public var isWholeBody: Bool
  public var ifNoneMatch: String?
  public var ifModifiedSince: String?
  public var method = "GET"
  public var body: Data?
  /// Beside those that the transport sets. Another origin that a redirect leads to gets neither them nor the body.
  public var headers: [String: String] = [:]
  /// Set by `ProxyWay`.
  var proxy: ProxyServer?

  public init(
    url: URL, range: Range<Int64>? = nil, ifRange: String? = nil, isHostSuspected: Bool = false, isWholeBody: Bool = false,
    ifNoneMatch: String? = nil, ifModifiedSince: String? = nil
  ) {
    self.url = url
    self.range = range
    self.ifRange = ifRange
    self.isHostSuspected = isHostSuspected
    self.isWholeBody = isWholeBody
    self.ifNoneMatch = ifNoneMatch
    self.ifModifiedSince = ifModifiedSince
  }
}

/// Its headers and its body may hold a key or a password, and an address a token: it shows nothing of itself, wherever it is printed.
extension RangeRequest: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  public var description: String { "\(method) \(url.policyHost ?? "-")" }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: ["range": range as Any]) }
}

/// What a server answered, whatever the status.
public struct ResponseHead: Sendable {
  public var status: Int
  /// Describes the file for a 200 or a 206. For any other status only `total` of a 416 means something (else 0).
  /// `acceptsRanges` of a 200 is what the server claims in `Accept-Ranges`.
  public var info: RemoteInfo
  /// Offset in the file of the first body byte of a 206; 0 otherwise.
  public var rangeStart: Int64
  public var finalURL: URL
  /// Seconds, from `Retry-After`.
  public var retryAfter: TimeInterval?
  /// Both as the server sent them.
  public var validators: BodyValidator
  /// Bytes that the body of a 200 or a 206 will have. `nil` for a whole body that names no length (then `info.total` is 0) or came
  /// compressed. The end of such a body proves nothing: URLSession also takes a cut for it.
  public var length: Int64?
  /// The body is unpacked on its way, so more bytes come than were sent.
  var isCompressed = false

  public init(
    status: Int, info: RemoteInfo, rangeStart: Int64, finalURL: URL, retryAfter: TimeInterval? = nil,
    validators: BodyValidator = BodyValidator(), length: Int64? = nil
  ) {
    self.status = status
    self.info = info
    self.rangeStart = rangeStart
    self.finalURL = finalURL
    self.retryAfter = retryAfter
    self.validators = validators
    self.length = length
  }
}

public enum TransportEvent: Sendable {
  case head(ResponseHead), data(Data)
}

/// A 200 or 206 that cannot be taken at its word. Network failures come as `URLError`.
public enum TransportError: Error, Equatable {
  case notHTTP
  case invalidContentRange
  /// No `Content-Length` on a 200 (audio only), or `*` as the total of a 206: `RemoteInfo` cannot describe such a file.
  case unknownLength
  /// Compressed although `identity` was asked for: offsets in the body are not offsets in the file.
  case encodedBody
}

public protocol Transport: Sendable {
  /// One `head`, then the body as it arrives. A 206 stays inside the range asked for, and a body that ends
  /// normally has exactly the announced length, if there is one. A consumer that stops reading stops the download; one that drops
  /// the stream or is cancelled ends the request. One consumer at a time.
  /// URLSession shows the head only with the first body byte: silence after the headers gives no head.
  func send(_ request: RangeRequest) -> AsyncThrowingStream<TransportEvent, any Error>
}

/// Every request has a session and so a connection of its own: a stalled HTTP/2 connection would swallow any
/// later request that shared it.
///
/// For a suspected host TLS 1.3 is required, unless it refuses that. Not for the sake of safety: networks that silence every long
/// connection to a host also know the first TLS message of current Apple systems. After a few of them in a short time (three passed,
/// a fourth to seventh did not) they shut the host out for five minutes, for the whole home. The message without the older versions
/// is another one and passed (one network, macOS 26.7 and iOS 27.3, December 2026; what exactly it knows is not known). Waiting for
/// the verdict and its small pieces is too late: by then four or five have gone out.
///
/// Never over HTTP/3: the same networks end a QUIC connection after one to three packets, so that not even a small piece passes
/// (`withoutHTTP3`).
public struct URLSessionTransport: Transport {
  /// Idle time, restarted by every byte. Well over the fetcher's 6 s stall rule, so that it is always the fetcher
  /// that decides; well under the default minute, so that a request nobody watches does not stay dead for long.
  /// It also runs while a consumer holds the task suspended (measured on macOS 26, against the documentation):
  /// one that takes nothing for this long gets what was queued and then `URLError(.timedOut)`.
  static let requestTimeout: TimeInterval = 20

  /// What the fetcher asks for, or another choice for a comparison in the lab.
  typealias Choice = @Sendable (RangeRequest) -> Bool

  /// What became of one connection attempt, for tests and the lab.
  struct Finished: Sendable {
    var request: RangeRequest
    var requiresTLS13: Bool
    var metrics: URLSessionTaskMetrics?
    var error: (any Error)?
  }

  /// Hosts that cannot do TLS 1.3, or send on to one that cannot. A later connection may prove the contrary.
  private final class OldHosts: Sendable {
    let names = Mutex<Set<String>>([])

    /// What a request to `host` has shown: the version of every server on its way.
    func learn(from metrics: URLSessionTaskMetrics?, host: String) {
      guard let steps = metrics?.transactionMetrics else { return }
      var seen = steps.compactMap { step -> (host: String, isOld: Bool)? in
        guard let name = step.request.url?.host(), let version = step.negotiatedTLSProtocolVersion else { return nil }
        return (name, version.rawValue < tls_protocol_version_t.TLSv13.rawValue)
      }
      // The way as a whole; one that broke off before its last server clears nobody.
      if seen.contains(where: { $0.isOld }) {
        seen.append((host, true))
      } else if steps.last?.negotiatedTLSProtocolVersion != nil {
        seen.append((host, false))
      }
      names.withLock { names in
        for server in seen { if server.isOld { names.insert(server.host) } else { names.remove(server.host) } }
      }
    }
  }

  private let timeout: TimeInterval
  private let requiresTLS13: Choice
  private let oldHosts = OldHosts()
  /// Lets a test see that what a request made goes away.
  var onSession: (@Sendable (URLSession, any AnyObject & Sendable) -> Void)?
  var onFinished: (@Sendable (Finished) -> Void)?

  public init() {
    self.init(requestTimeout: Self.requestTimeout)
  }

  init(requestTimeout: TimeInterval, requiresTLS13: @escaping Choice = { $0.isHostSuspected }) {
    timeout = requestTimeout
    self.requiresTLS13 = requiresTLS13
  }

  /// A session with a proxy never tries HTTP/3, also where the proxy is for no host that exists (measured by the negotiated protocol:
  /// macOS 26.7, iOS 26.5 and 18.6). There is no plain switch: without this a DNS record of the host is enough for HTTP/3, whatever
  /// `assumesHTTP3Capable`, `usesClassicLoadingMode` or the versions of TLS say.
  private static let withoutHTTP3 = {
    var proxy = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: .ipv4(.loopback), port: 9), tlsOptions: nil)
    proxy.matchDomains = ["nowhere.invalid"]
    return proxy
  }()

  static func configuration(requestTimeout: TimeInterval, requiresTLS13: Bool) -> URLSessionConfiguration {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.waitsForConnectivity = false  // the fetcher does the waiting
    configuration.proxyConfigurations = [withoutHTTP3]
    configuration.timeoutIntervalForRequest = requestTimeout
    if requiresTLS13 { configuration.tlsMinimumSupportedProtocolVersion = .TLSv13 }
    return configuration
  }

  public func send(_ request: RangeRequest) -> AsyncThrowingStream<TransportEvent, any Error> {
    let mailbox = Mailbox()
    let attempt = Attempt()
    mailbox.attach(
      Mailbox.Hooks(
        pause: { attempt.task?.suspend() }, resume: { attempt.task?.resume() }, end: { attempt.cancel() }))
    let host = request.url.host() ?? ""
    let isOld = oldHosts.names.withLock { $0.contains(host) }
    start(request, mailbox, attempt, requiresTLS13: requiresTLS13(request) && !isOld)
    return mailbox.stream()
  }

  private func start(_ request: RangeRequest, _ mailbox: Mailbox, _ attempt: Attempt, requiresTLS13: Bool) {
    var urlRequest = URLRequest(url: request.url)
    (urlRequest.httpMethod, urlRequest.httpBody) = (request.method, request.body)
    urlRequest.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    urlRequest.setValue(request.ifRange, forHTTPHeaderField: "If-Range")
    urlRequest.setValue(request.ifNoneMatch, forHTTPHeaderField: "If-None-Match")
    urlRequest.setValue(request.ifModifiedSince, forHTTPHeaderField: "If-Modified-Since")
    // It refuses a request that does not name a program; the usual name would be that of this app.
    if request.url.host() == "api.podcastindex.org" { urlRequest.setValue("Podcasts/1.0", forHTTPHeaderField: "User-Agent") }
    if let range = request.range {
      urlRequest.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
    }
    for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }

    let configuration = Self.configuration(requestTimeout: timeout, requiresTLS13: requiresTLS13)
    if let proxy = request.proxy { configuration.proxyConfigurations = [proxy.configuration] }  // no HTTP/3 through it either
    let session = URLSession(configuration: configuration)
    let task = session.dataTask(with: urlRequest)
    let delegate = ResponseDelegate(mailbox, request) { metrics, error in
      onFinished?(Finished(request: request, requiresTLS13: requiresTLS13, metrics: metrics, error: error))
      let host = request.url.host() ?? ""
      oldHosts.learn(from: metrics, host: host)
      guard requiresTLS13, let error, Self.isRefusalOfTLS13(error) else { return false }
      oldHosts.names.withLock { _ = $0.insert(host) }
      start(request, mailbox, attempt, requiresTLS13: false)
      return true
    }
    task.delegate = delegate
    attempt.run(task)
    // The task runs to its end; the session and its connection go with it.
    session.finishTasksAndInvalidate()
    onSession?(session, delegate)
  }

  /// The server broke the handshake off with an alert, of whatever kind (Podtrac says only "close"). A connection that was cut or
  /// silenced is something else: it must not bring the first message back that got it silenced.
  static func isRefusalOfTLS13(_ error: any Error) -> Bool {
    let error = error as NSError
    guard error.domain == NSURLErrorDomain, error.code == NSURLErrorSecureConnectionFailed else { return false }
    guard let code = error.userInfo["_kCFStreamErrorCodeKey"] as? Int else { return true }
    return ![errSSLClosedNoNotify, errSSLClosedAbort].map(Int.init).contains(code)
  }
}

/// The task that works for a request now; the second one after a server refused TLS 1.3.
private final class Attempt: Sendable {
  private let state = Mutex<(task: URLSessionTask?, isOver: Bool)>((nil, false))

  var task: URLSessionTask? { state.withLock { $0.task } }

  func run(_ task: URLSessionTask) {
    let isOver = state.withLock { state in
      state.task = task
      return state.isOver
    }
    if isOver { task.cancel() } else { task.resume() }
  }

  func cancel() {
    let task = state.withLock { state in
      state.isOver = true
      return state.task
    }
    task?.cancel()
  }
}

private final class ResponseDelegate: NSObject, URLSessionDataDelegate {
  private let mailbox: Mailbox
  private let request: RangeRequest
  /// Body bytes still to come; nil when the status promises none in particular.
  private let missing = Mutex<Int64?>(nil)
  private let metrics = Mutex<URLSessionTaskMetrics?>(nil)
  /// `true`: another attempt took over, and the mailbox stays open for it.
  private let onEnd: @Sendable (URLSessionTaskMetrics?, (any Error)?) -> Bool

  init(
    _ mailbox: Mailbox, _ request: RangeRequest,
    onEnd: @escaping @Sendable (URLSessionTaskMetrics?, (any Error)?) -> Bool
  ) {
    self.mailbox = mailbox
    self.request = request
    self.onEnd = onEnd
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
    self.metrics.withLock { $0 = metrics }
  }

  func urlSession(
    _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
  ) {
    do {
      let head = try ResponseHead.parse(response, for: request)
      missing.withLock { $0 = head.length }
      mailbox.push(.head(head))
      completionHandler(.allow)
    } catch {
      mailbox.finish(throwing: error)
      completionHandler(.cancel)
    }
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    let fits = missing.withLock { missing in
      guard let left = missing else { return true }
      missing = left - Int64(data.count)
      return Int64(data.count) <= left
    }
    if fits {
      mailbox.push(.data(data))
    } else {
      mailbox.finish(throwing: TransportError.invalidContentRange)
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
    if onEnd(metrics.withLock { $0 }, error) { return }
    // Without a `Content-Length` URLSession takes any close for the end of the body.
    let short = missing.withLock { ($0 ?? 0) > 0 }
    mailbox.finish(throwing: error ?? (short ? URLError(.networkConnectionLost) : nil))
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    var next = request  // URLSession keeps these today, but does not promise to
    for name in ["Range", "If-Range", "If-None-Match", "If-Modified-Since", "Accept-Encoding"] {
      next.setValue(task.originalRequest?.value(forHTTPHeaderField: name), forHTTPHeaderField: name)
    }
    let isAtHome = next.url?.hasSameOrigin(as: self.request.url) ?? false
    for (name, value) in self.request.headers { next.setValue(isAtHome ? value : nil, forHTTPHeaderField: name) }
    // A 307 sends the body on. The redirect itself is the answer then.
    completionHandler(isAtHome || self.request.body == nil || next.httpMethod == "GET" ? next : nil)
  }
}

extension ResponseHead {
  static func parse(_ response: URLResponse, for request: RangeRequest) throws -> ResponseHead {
    guard let http = response as? HTTPURLResponse, let url = http.url else { throw TransportError.notHTTP }
    func header(_ name: String) -> String? { http.value(forHTTPHeaderField: name) }
    let status = http.statusCode
    let contentRange = header("Content-Range").flatMap(Self.contentRange)
    var rangeStart: Int64 = 0
    var total = contentRange?.total ?? 0
    var length: Int64?
    var isEncoded = false

    if status == 200 || status == 206 {
      isEncoded = header("Content-Encoding").map { $0.lowercased() != "identity" } ?? false
      if isEncoded, !request.isWholeBody || status == 206 { throw TransportError.encodedBody }
      if status == 206 {
        guard let contentRange, let start = contentRange.start, let last = contentRange.last else {
          throw TransportError.invalidContentRange
        }
        guard let whole = contentRange.total else { throw TransportError.unknownLength }
        // Only what was asked for, or less of it from the same start.
        guard let asked = request.range, start == asked.lowerBound, last < asked.upperBound,
          http.expectedContentLength < 0 || http.expectedContentLength == last - start + 1
        else { throw TransportError.invalidContentRange }
        rangeStart = start
        total = whole
        length = last - start + 1
      } else if isEncoded {
        // URLSession unpacks it, and the length that was sent is that of the packed body.
      } else if http.expectedContentLength >= 0 {
        total = http.expectedContentLength
        length = total
      } else if !request.isWholeBody {
        throw TransportError.unknownLength
      }
    }

    let etag = header("ETag")
    let strongETag = etag?.hasPrefix("W/") == false ? etag : nil
    let mimeType = header("Content-Type")?.prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces).lowercased()
    var head = ResponseHead(
      status: status,
      info: RemoteInfo(
        total: total, validator: strongETag ?? header("Last-Modified"), mimeType: mimeType,
        acceptsRanges: status == 206 || header("Accept-Ranges")?.lowercased() == "bytes"),
      rangeStart: rangeStart, finalURL: url,
      retryAfter: Self.retryAfter(header("Retry-After"), now: Date()),
      validators: BodyValidator(etag: etag, lastModified: header("Last-Modified")), length: length)
    head.isCompressed = isEncoded
    return head
  }

  /// `bytes a-b/total`, `bytes a-b/*` or `bytes */total`; nil for anything else.
  private static func contentRange(_ value: String) -> (start: Int64?, last: Int64?, total: Int64?)? {
    let parts = value.split(separator: " ")
    guard parts.count == 2, parts[0].lowercased() == "bytes" else { return nil }
    let halves = parts[1].split(separator: "/", omittingEmptySubsequences: false)
    guard halves.count == 2 else { return nil }
    let total = Int64(halves[1])
    guard total != nil || halves[1] == "*" else { return nil }
    if halves[0] == "*" { return (nil, nil, total) }
    let bounds = halves[0].split(separator: "-", omittingEmptySubsequences: false)
    guard bounds.count == 2, let first = Int64(bounds[0]), let last = Int64(bounds[1]),
      first >= 0, first <= last, last < total ?? .max
    else { return nil }
    return (first, last, total)
  }

  /// Delay in seconds, or an HTTP date.
  static func retryAfter(_ value: String?, now: Date) -> TimeInterval? {
    guard let value else { return nil }
    if let seconds = Int(value) { return seconds >= 0 ? TimeInterval(seconds) : nil }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
    return formatter.date(from: value).map { max(0, $0.timeIntervalSince(now)) }
  }
}

/// The queue between whoever produces the events of one request and the consumer who pulls them.
/// All state is under `state`.
final class Mailbox: Sendable {
  struct Hooks: Sendable {
    /// The consumer waits and there is nothing to give it.
    var pull: @Sendable () -> Void = {}
    var pause: @Sendable () -> Void = {}
    var resume: @Sendable () -> Void = {}
    /// Called once, however the mailbox ended.
    var end: @Sendable () -> Void = {}
  }

  /// Unread bytes at which the producer is paused, and at which it goes on.
  private static let highWater = 1 << 20
  private static let lowWater = 1 << 18

  private struct State {
    var events: [TransportEvent] = []
    var unread = 0
    var waiter: CheckedContinuation<TransportEvent?, any Error>?
    var ended = false
    var failure: (any Error)?
    var paused = false
    var hooks = Hooks()
  }

  private let state = Mutex(State())

  func attach(_ hooks: Hooks) {
    let ended = state.withLock { state in
      if !state.ended { state.hooks = hooks }
      return state.ended
    }
    if ended { hooks.end() }
  }

  func push(_ event: TransportEvent) {
    let waiter = state.withLock { state -> CheckedContinuation<TransportEvent?, any Error>? in
      guard !state.ended else { return nil }
      if let waiter = state.waiter {
        state.waiter = nil
        return waiter
      }
      state.events.append(event)
      if case .data(let data) = event { state.unread += data.count }
      if state.unread >= Self.highWater, !state.paused {
        state.paused = true
        state.hooks.pause()  // under the lock, so that it cannot overtake a resume
      }
      return nil
    }
    waiter?.resume(returning: event)
  }

  /// The end of the stream, after what is queued; with `discarding`, at once.
  func finish(throwing error: (any Error)? = nil, discarding: Bool = false) {
    let (waiter, end) = state.withLock {
      state -> (CheckedContinuation<TransportEvent?, any Error>?, (@Sendable () -> Void)?) in
      if discarding {
        state.events = []
        state.unread = 0
      }
      guard !state.ended else {
        if discarding { state.failure = error }
        return (nil, nil)
      }
      state.ended = true
      let waiter = state.waiter
      state.waiter = nil
      if waiter == nil { state.failure = error }
      let end = state.hooks.end
      state.hooks = Hooks()
      return (waiter, end)
    }
    end?()
    if let error { waiter?.resume(throwing: error) } else { waiter?.resume(returning: nil) }
  }

  func stream() -> AsyncThrowingStream<TransportEvent, any Error> {
    let ticket = Ticket(self)
    return AsyncThrowingStream(unfolding: { try await ticket.mailbox.next() })
  }

  private func next() async throws -> TransportEvent? {
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let result = state.withLock { state -> Result<TransportEvent?, any Error>? in
          if !state.events.isEmpty {
            let event = state.events.removeFirst()
            if case .data(let data) = event { state.unread -= data.count }
            if state.paused, state.unread <= Self.lowWater {
              state.paused = false
              state.hooks.resume()
            }
            return .success(event)
          }
          if state.ended {
            defer { state.failure = nil }
            return state.failure.map { .failure($0) } ?? .success(nil)
          }
          precondition(state.waiter == nil, "a transport stream has one consumer")
          state.waiter = continuation
          state.hooks.pull()
          return nil
        }
        if let result { continuation.resume(with: result) }
      }
    } onCancel: {
      finish(discarding: true)
    }
  }

  /// Held by the stream alone: when the consumer lets the stream go, the request ends.
  private final class Ticket: Sendable {
    let mailbox: Mailbox

    init(_ mailbox: Mailbox) {
      self.mailbox = mailbox
    }

    deinit { mailbox.finish(discarding: true) }
  }
}
