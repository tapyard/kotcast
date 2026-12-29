import AudioCore
import Foundation
import Synchronization

@testable import Library

/// An account with a network of its own and a Keychain in memory.
@MainActor final class ServerBench {
  let network: AppNetwork
  let account: ServerAccount
  private(set) var secret: String?
  /// What was there at the start.
  let first: String?
  private(set) var secrets: [String?] = []
  private(set) var settings: ServerSettings?
  /// How often the secret was read.
  private(set) var reads = 0
  var isKeychainOpen = true

  init(_ transport: any Transport, settings: ServerSettings? = nil, secret: String? = nil, clock: any Clock<Duration> = ContinuousClock()) {
    network = AppNetwork(transport: transport, status: Online(), policy: HostPolicyStore(), clock: clock)
    (self.settings, self.secret, first) = (settings, secret, secret)
    // Its closures are called in its `init` already.
    let box = Box()
    box.secret = secret
    account = ServerAccount(
      network: network, settings: settings, readKey: { box.bench.map { $0.read() } ?? box.secret }, writeKey: { box.bench?.write($0) })
    box.bench = self
    account.onSettings = { [weak self] in self?.settings = $0 }
  }

  private final class Box {
    weak var bench: ServerBench?
    var secret: String?
  }

  func put(_ text: String?) { secret = text }

  private func read() -> String? {
    reads += 1
    return isKeychainOpen ? secret : nil
  }

  private func write(_ text: String?) {
    secret = text
    secrets.append(text)
  }
}

private struct Online: NetworkStatus {
  func paths() -> AsyncStream<NetworkPath> {
    AsyncStream { $0.yield(NetworkPath(isSatisfied: true, interfaces: ["wifi"], gateways: ["192.168.1.1"])) }
  }
}

/// Answers by a script and keeps what it was asked.
final class ScriptedAudiobookshelf: Transport {
  struct Reply: Sendable {
    var status = 200
    var text = "{}"
    var finalURL: URL?
    var error: (any Error)?
    /// Answers only when this ends.
    var after: Task<Void, Never>?

    static func json(_ text: String) -> Reply { Reply(text: text) }
    static func status(_ status: Int, _ text: String = "") -> Reply { Reply(status: status, text: text) }
    static func fail(_ code: URLError.Code) -> Reply { Reply(error: URLError(code)) }
  }

  private let state = Mutex<[RangeRequest]>([])
  private let script: @Sendable (RangeRequest) -> Reply

  init(_ script: @escaping @Sendable (RangeRequest) -> Reply) { self.script = script }

  var requests: [RangeRequest] { state.withLock { $0 } }
  func requests(to path: String) -> [RangeRequest] { requests.filter { $0.url.path() == path } }

  func send(_ request: RangeRequest) -> AsyncThrowingStream<TransportEvent, any Error> {
    state.withLock { $0.append(request) }
    let reply = script(request)
    let (stream, events) = AsyncThrowingStream<TransportEvent, any Error>.makeStream()
    let work = Task {
      await reply.after?.value
      if let error = reply.error { return events.finish(throwing: error) }
      let data = Data(reply.text.utf8)
      let info = RemoteInfo(total: Int64(data.count), validator: nil, mimeType: "application/json", acceptsRanges: false)
      events.yield(.head(ResponseHead(status: reply.status, info: info, rangeStart: 0, finalURL: reply.finalURL ?? request.url)))
      events.yield(.data(data))
      events.finish()
    }
    events.onTermination = { _ in work.cancel() }
    return stream
  }
}

extension RangeRequest {
  var json: [String: Any]? { body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } }
  var token: String? { headers["Authorization"] }
}

/// A token as the server makes it, without a real signature.
func jwt(_ name: String, life: TimeInterval?, made: Date = .now) -> String {
  func part(_ values: [String: Any]) -> String {
    let data = try! JSONSerialization.data(withJSONObject: values)
    return data.base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
  }
  var claims: [String: Any] = ["name": name, "iat": Int(made.timeIntervalSince1970)]
  if let life { claims["exp"] = Int(made.timeIntervalSince1970 + life) }
  return "\(part(["alg": "HS256"])).\(part(claims)).x"
}
