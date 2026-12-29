import Foundation
import Network
import Synchronization

/// An HTTP/1.1 server on loopback that serves one file, keeps connections alive and misbehaves on demand.
///
/// `Fixtures/tone.mp3`, the usual file to serve, was made with:
///
///     ffmpeg -f lavfi -i "aevalsrc=0.5*sin(2*PI*(200*t+1.5*t*t)):s=22050:d=600" -ac 1 -codec:a libmp3lame -b:a 32k \
///       -map_metadata -1 -write_xing 0 -id3v2_version 0 tone.mp3
final class LocalAudioServer: Sendable {
  struct Config: Sendable {
    var data: Data
    var contentType = "audio/mpeg"
    /// `false`: `Range` is ignored and everything is a 200.
    var ranges = true
    var etag: String? = "\"v1\""
    /// Sends the ETag as `W/…`; `If-Range` then never matches it.
    var weakETag = false
    var lastModified: String?
    /// A 206 carries neither `ETag` nor `Last-Modified`; `If-Range` is still honoured.
    var omitsValidatorIn206 = false
    /// Body bytes one connection sends in its whole life, then silence.
    var stallAfter: Int?
    /// `false`: a response that `stallAfter` would cut sends nothing at all, not even the head.
    /// (URLSession shows a head only with the first body byte, so with no bytes left the client cannot tell.)
    var headBeforeStall = true
    /// Per response.
    var bytesPerSecond: Int?
    /// Closes every connection and drops new ones without an answer.
    var offline = false
    /// This path answers 302 to `url`.
    var redirectFrom: String?
    /// Answered first, one per request.
    var replies: [Reply] = []
    /// Overrides headers of any response; an empty value removes the header.
    var headers: [String: String] = [:]
    /// `Transfer-Encoding: chunked` instead of a length, for a 200.
    var chunked = false
    /// Called with the number of each request (from 1) before it is answered.
    var onRequest: (@Sendable (Int, inout Config) -> Void)?
  }

  enum Reply: Sendable {
    case status(Int, retryAfter: Int? = nil)
    /// A 200 with a web page, as from a captive portal.
    case html
  }

  struct Request: Sendable {
    var method = "GET"
    var body = Data()
    var path: String
    var headers: [String: String]  // names in lower case
    var time: ContinuousClock.Instant
    var connection: Int  // 1 for the first connection accepted
    var range: String? { headers["range"] }
  }

  private struct State {
    var config: Config
    var requests: [Request] = []
    var connections = 0
    var open: [Int: NWConnection] = [:]
    var bytesServed = 0
    var tlsHellos = 0
    var stopped = false
    var port: UInt16 = 0
  }

  static let path = "/audio.mp3"

  private let state: Mutex<State>
  private let listener: NWListener
  private let queue = DispatchQueue(label: "LocalAudioServer")

  init(data: Data, _ configure: (inout Config) -> Void = { _ in }) async throws {
    var config = Config(data: data)
    configure(&config)
    state = Mutex(State(config: config))
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
    listener = try NWListener(using: parameters)
    listener.newConnectionHandler = { [weak self] in self?.accept($0) }
    try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, any Error>) in
      listener.stateUpdateHandler = { [listener] in
        switch $0 {
        case .ready: ready.resume()
        case .failed(let error): ready.resume(throwing: error)
        default: return
        }
        listener.stateUpdateHandler = nil
      }
      listener.start(queue: queue)
    }
    let port = listener.port?.rawValue ?? 0
    state.withLock { $0.port = port }
  }

  deinit { stop() }

  var url: URL { url(path: Self.path) }
  func url(path: String) -> URL { URL(string: "http://127.0.0.1:\(state.withLock { $0.port })\(path)")! }

  /// Changes apply to requests read from now on; a response already running keeps the old file.
  func update(_ change: @Sendable (inout Config) -> Void) {
    let cut = state.withLock { state -> [NWConnection] in
      change(&state.config)
      return state.config.offline ? Array(state.open.values) : []
    }
    cut.forEach { $0.cancel() }
  }

  /// Accepted since the start.
  var connections: Int { state.withLock { $0.connections } }
  /// Connections that began with TLS, which it does not speak.
  var tlsHellos: Int { state.withLock { $0.tlsHellos } }
  var openConnections: Int { state.withLock { $0.open.count } }
  var requests: [Request] { state.withLock { $0.requests } }
  /// Body bytes handed to the network stack. After a cut this is far more than the client read: hundreds of KB
  /// too many at full speed, tens of KB at 1 MB/s, over 2 MB for a client that reads nothing. Compare the
  /// requested ranges instead, or limit the speed.
  var bytesServed: Int { state.withLock { $0.bytesServed } }

  func stop() {
    let cut = state.withLock { state -> [NWConnection] in
      state.stopped = true
      return Array(state.open.values)
    }
    listener.newConnectionHandler = nil
    listener.cancel()
    cut.forEach { $0.cancel() }
  }

  private func accept(_ connection: NWConnection) {
    let number = state.withLock { state -> Int? in
      guard !state.stopped else { return nil }
      state.connections += 1
      guard !state.config.offline else { return nil }
      state.open[state.connections] = connection
      return state.connections
    }
    guard let number else { return connection.cancel() }
    connection.start(queue: queue)
    Task { await serve(connection, number: number) }
  }

  private func serve(_ connection: NWConnection, number: Int) async {
    defer {
      connection.cancel()
      state.withLock { $0.open[number] = nil }
    }
    var buffer = Data()
    var sent = 0
    while true {
      var end = buffer.firstRange(of: Data("\r\n\r\n".utf8))
      while end == nil {
        guard let more = await receive(connection) else { return }
        buffer.append(more)
        if buffer.first == 0x16 {
          // The first message of TLS. Web servers answer it in plain HTTP.
          state.withLock { $0.tlsHellos += 1 }
          _ = await send(Data("HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n".utf8), on: connection)
          return
        }
        end = buffer.firstRange(of: Data("\r\n\r\n".utf8))
      }
      let lines = String(decoding: buffer[..<end!.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
      buffer = Data(buffer[end!.upperBound...])
      var headers: [String: String] = [:]
      for line in lines.dropFirst() {
        guard let colon = line.firstIndex(of: ":") else { continue }
        headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
      }
      let parts = lines[0].split(separator: " ")
      guard parts.count == 3 else { return }
      let length = headers["content-length"].flatMap { Int($0) } ?? 0
      while buffer.count < length {
        guard let more = await receive(connection) else { return }
        buffer.append(more)
      }
      let body = Data(buffer.prefix(length))
      buffer = Data(buffer.dropFirst(length))
      let request = Request(
        method: String(parts[0]), body: body, path: String(parts[1]), headers: headers, time: .now, connection: number)
      guard await respond(to: request, on: connection, sent: &sent) else { return }
    }
  }

  /// `false` when the connection must be closed.
  private func respond(to request: Request, on connection: NWConnection, sent: inout Int) async -> Bool {
    let (config, reply) = state.withLock { state -> (Config, Reply?) in
      state.requests.append(request)
      state.config.onRequest?(state.requests.count, &state.config)
      // A redirect, a 404 and an offline server leave the queue alone.
      let takes = request.path == Self.path && !state.config.offline && !state.config.replies.isEmpty
      return (state.config, takes ? state.config.replies.removeFirst() : nil)
    }
    if config.offline { return false }

    var status = 200
    var headers: [String: String] = [:]
    var body = Data()
    if request.path == config.redirectFrom {
      status = 302
      headers["Location"] = url.absoluteString
    } else if request.path != Self.path {
      status = 404
    } else if case .status(let code, let retryAfter) = reply {
      status = code
      headers["Retry-After"] = retryAfter.map(String.init)
    } else if case .html = reply {
      headers["Content-Type"] = "text/html; charset=utf-8"
      body = Data("<html><body>Sign in to the network</body></html>".utf8)
    } else {
      let count = config.data.count
      let etag = config.etag.map { config.weakETag ? "W/\($0)" : $0 }
      let ifRange = request.headers["if-range"]
      let isKnown =
        request.headers["if-none-match"].map { $0 == etag }
        ?? request.headers["if-modified-since"].map { $0 == config.lastModified } ?? false
      let matches = ifRange == nil || (ifRange == config.etag && !config.weakETag) || ifRange == config.lastModified
      headers["Content-Type"] = config.contentType
      headers["Accept-Ranges"] = config.ranges ? "bytes" : nil
      body = config.data
      if isKnown {
        status = 304
        body = Data()
      } else if config.ranges, matches, let range = request.range, range.hasPrefix("bytes=") {
        let bounds = range.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
        let first = Int(bounds[0]) ?? 0
        let last = min(bounds.count > 1 ? Int(bounds[1]) ?? count - 1 : count - 1, count - 1)
        if first > last {
          status = 416
          headers["Content-Range"] = "bytes */\(count)"
          body = Data()
        } else {
          status = 206
          headers["Content-Range"] = "bytes \(first)-\(last)/\(count)"
          body = Data(config.data.dropFirst(first).prefix(last - first + 1))
        }
      }
      if !(status == 206 && config.omitsValidatorIn206) {
        headers["ETag"] = etag
        headers["Last-Modified"] = config.lastModified
      }
    }
    let isChunked = config.chunked && status == 200
    if isChunked { headers["Transfer-Encoding"] = "chunked" } else { headers["Content-Length"] = String(body.count) }
    for (name, value) in config.headers { headers[name] = value.isEmpty ? nil : value }

    let allowed = min(body.count, config.stallAfter.map { max(0, $0 - sent) } ?? body.count)
    if allowed < body.count, !config.headBeforeStall { return await silence(connection) }

    let head = "HTTP/1.1 \(status) Status\r\n" + headers.map { "\($0): \($1)\r\n" }.joined() + "\r\n"
    guard await send(Data(head.utf8), on: connection) else { return false }

    let chunk = config.bytesPerSecond.map { max(1, min(65_536, $0 / 50)) } ?? 65_536
    let start = ContinuousClock.now
    var offset = 0
    while offset < allowed {
      let size = min(chunk, allowed - offset)
      if let rate = config.bytesPerSecond {
        // Against the start, not the last chunk, so that the rate does not drift.
        try? await Task.sleep(until: start + .seconds(Double(offset + size) / Double(rate)))
      }
      var part = Data(body.dropFirst(offset).prefix(size))
      if isChunked { part = Data("\(String(size, radix: 16))\r\n".utf8) + part + Data("\r\n".utf8) }
      guard await send(part, on: connection) else { return false }
      offset += size
      state.withLock { $0.bytesServed += size }
    }
    sent += offset
    if offset < body.count { return await silence(connection) }
    if isChunked { guard await send(Data("0\r\n\r\n".utf8), on: connection) else { return false } }
    // Without a length only the close ends the body.
    return (headers["Content-Length"] != nil || isChunked) && request.headers["connection"]?.lowercased() != "close"
  }

  /// Says nothing until the client gives up.
  private func silence(_ connection: NWConnection) async -> Bool {
    while await receive(connection) != nil {}
    return false
  }

  /// `nil` once the other side has closed or the connection failed.
  private func receive(_ connection: NWConnection) async -> Data? {
    await withCheckedContinuation { continuation in
      connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
        continuation.resume(returning: data?.isEmpty == false ? data : nil)
      }
    }
  }

  private func send(_ data: Data, on connection: NWConnection) async -> Bool {
    await withCheckedContinuation { continuation in
      connection.send(content: data, completion: .contentProcessed { continuation.resume(returning: $0 == nil) })
    }
  }
}
