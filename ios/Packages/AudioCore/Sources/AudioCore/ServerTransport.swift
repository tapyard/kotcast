import Foundation
import Synchronization

/// The server of the listener (Audiobookshelf). Everything above knows what it has by addresses that name no server:
///
/// - `audiobookshelf://file/<item>/<file>`: audio
/// - `audiobookshelf://cover/<item>`, with any query: the picture as it lies on the server
/// - `audiobookshelf://api/<path>?<query>`: the rest
///
/// Here, below everything else, they become real ones. The key goes to the origin of the server and to nobody else. An answer carries the
/// address that was asked for, unless the server has sent the request elsewhere: so neither the files on disk nor the verdicts about
/// hosts know where the server is, and they stay right when it moves.
final class ServerTransport: Transport {
  static let scheme = "audiobookshelf"

  private let base: any Transport
  private let server = Mutex<(address: URL?, token: String?)>((nil, nil))

  init(_ base: any Transport) { self.base = base }

  func set(_ address: URL?, token: String?) { server.withLock { $0 = (address, token) } }

  /// Where a request for `url` goes. `nil`: there is no server, or it has no such address.
  func place(of url: URL) -> URL? {
    guard url.isOfServer else { return url }
    return server.withLock { $0.address }.flatMap { Self.real(url, on: $0) }
  }

  func send(_ request: RangeRequest) -> AsyncThrowingStream<TransportEvent, any Error> {
    let (address, token) = server.withLock { $0 }
    let asked = request.url
    var request = request
    if asked.isOfServer {
      guard let address else { return Self.refuse(asked, 401) }
      guard let real = Self.real(asked, on: address) else { return Self.refuse(asked, 404) }
      request.url = real
    }
    if let address, request.url.hasSameOrigin(as: address) {
      if let token { request.headers["Authorization"] = "Bearer \(token)" }
      // Never the usual first message of TLS. A page of it takes ten requests, each on a connection of its own, and a network that counts
      // these messages shut the server of the owner out for five minutes, for the whole home, after the fourth (iPhone 13, December 2026).
      request.isHostSuspected = true
    }
    guard asked.isOfServer else { return base.send(request) }
    // Nothing is read ahead, so the back pressure of the consumer reaches the network.
    let (events, real) = (base.send(request), request.url)
    return AsyncThrowingStream {
      var iterator = events.makeAsyncIterator()
      let event = try await iterator.next()
      guard case .head(var head)? = event, head.finalURL == real else { return event }
      head.finalURL = asked
      return .head(head)
    }
  }

  private static func real(_ url: URL, on address: URL) -> URL? {
    guard var parts = URLComponents(url: address, resolvingAgainstBaseURL: true) else { return nil }
    let names = url.path(percentEncoded: true).split(separator: "/")
    var root = parts.percentEncodedPath[...]
    while root.hasSuffix("/") { root.removeLast() }
    (parts.percentEncodedQuery, parts.fragment) = (nil, nil)
    switch (url.host(), names.count) {
    case ("file", 2): parts.percentEncodedPath = "\(root)/api/items/\(names[0])/file/\(names[1])"
    case ("cover", 1):
      parts.percentEncodedPath = "\(root)/api/items/\(names[0])/cover"
      // Else it is made anew, and comes without a length and without ranges.
      parts.percentEncodedQuery = "raw=1"
    case ("api", 1...):
      parts.percentEncodedPath = "\(root)/api/\(names.joined(separator: "/"))"
      parts.percentEncodedQuery = url.query(percentEncoded: true)
    default: return nil
    }
    return parts.url
  }

  private static func refuse(_ url: URL, _ status: Int) -> AsyncThrowingStream<TransportEvent, any Error> {
    AsyncThrowingStream { continuation in
      let info = RemoteInfo(total: 0, validator: nil, mimeType: nil, acceptsRanges: false)
      continuation.yield(.head(ResponseHead(status: status, info: info, rangeStart: 0, finalURL: url)))
      continuation.finish()
    }
  }
}

extension URL {
  /// Of something on the server of the listener.
  var isOfServer: Bool { scheme == ServerTransport.scheme }

  /// What the verdicts and the logs call the host. The server of the listener has one name for all it has, and it does not tell where it is.
  public var policyHost: String? { isOfServer ? ServerTransport.scheme : host() }

  /// Of the home, where iOS asks the listener before it lets the app in.
  public var isInHomeNetwork: Bool { host().map(ProxyServer.isLocal) ?? false }

  func hasSameOrigin(as other: URL) -> Bool {
    func origin(_ url: URL) -> [String?] {
      let scheme = url.scheme?.lowercased()
      return [scheme, url.host()?.lowercased(), String(url.port ?? (scheme == "https" ? 443 : 80))]
    }
    return origin(self) == origin(other)
  }
}
