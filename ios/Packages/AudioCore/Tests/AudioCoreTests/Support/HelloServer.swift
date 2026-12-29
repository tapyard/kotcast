import Foundation
import Network
import Security
import Synchronization

/// Reads the first TLS message of every connection on loopback and answers as a test says. It never completes a handshake.
final class HelloServer: Sendable {
  struct Hello: Sendable {
    var offersTLS12 = false
    var offersTLS13 = false
  }

  enum Answer: Sendable {
    /// A fatal alert of this kind: 40 is `handshake_failure`, 70 `protocol_version`. 0 is `close_notify`, only a warning.
    case alert(UInt8)
    case close, silence
  }

  private struct State {
    var hellos: [Hello] = []
    var open: [ObjectIdentifier: NWConnection] = [:]
    var port: UInt16 = 0
  }

  private let state = Mutex(State())
  private let listener: NWListener
  private let queue = DispatchQueue(label: "HelloServer")

  init(_ answer: @escaping @Sendable (Hello) -> Answer) async throws {
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
    listener = try NWListener(using: parameters)
    listener.newConnectionHandler = { [weak self] in self?.accept($0, answer) }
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

  var url: URL { url(host: "127.0.0.1") }
  func url(host: String) -> URL { URL(string: "https://\(host):\(state.withLock { $0.port })/a.mp3")! }
  var hellos: [Hello] { state.withLock { $0.hellos } }
  var openConnections: Int { state.withLock { $0.open.count } }

  func stop() {
    listener.cancel()
    for connection in state.withLock({ Array($0.open.values) }) { connection.cancel() }
  }

  private func accept(_ connection: NWConnection, _ answer: @escaping @Sendable (Hello) -> Answer) {
    let key = ObjectIdentifier(connection)
    state.withLock { $0.open[key] = connection }
    connection.start(queue: queue)
    read(connection, Data()) { [weak self] message in
      guard let self else { return connection.cancel() }
      let hello = Self.parse(message)
      state.withLock { $0.hellos.append(hello) }
      switch answer(hello) {
      case .silence:
        // Until the other side gives up.
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self] _, _, _, _ in self?.close(connection) }
      case .close: close(connection)
      case .alert(let kind):
        connection.send(
          content: Data([21, 3, 3, 0, 2, kind == 0 ? 1 : 2, kind]), completion: .contentProcessed { [weak self] _ in self?.close(connection) })
      }
    }
  }

  private func close(_ connection: NWConnection) {
    connection.cancel()
    state.withLock { $0.open[ObjectIdentifier(connection)] = nil }
  }

  /// One whole TLS record: 5 bytes of head with the length at the end.
  private func read(_ connection: NWConnection, _ got: Data, _ done: @escaping @Sendable (Data) -> Void) {
    if got.count >= 5, got.count >= 5 + Int(got[3]) << 8 + Int(got[4]) { return done(got) }
    connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isOver, error in
      guard let self, let data, !isOver, error == nil else { return connection.cancel() }
      read(connection, got + data, done)
    }
  }

  /// The versions of the extension `supported_versions` (43); without it the version of the message counts.
  private static func parse(_ message: Data) -> Hello {
    let bytes = [UInt8](message)
    func number(_ at: Int) -> Int { at + 1 < bytes.count ? Int(bytes[at]) << 8 | Int(bytes[at + 1]) : 0 }
    var at = 5 + 4 + 2 + 32
    guard at < bytes.count else { return Hello() }
    at += 1 + Int(bytes[at])
    at += 2 + number(at)
    at += 1 + Int(bytes[at])
    let end = at + 2 + number(at)
    at += 2
    while at + 4 <= min(end, bytes.count) {
      let length = number(at + 2)
      if number(at) == 43 {
        let versions = stride(from: at + 5, to: at + 4 + length, by: 2).map(number)
        return Hello(offersTLS12: versions.contains(0x0303), offersTLS13: versions.contains(0x0304))
      }
      at += 4 + length
    }
    return Hello(offersTLS12: true)
  }
}

/// Completes real handshakes, up to this version of TLS, with a certificate that nobody trusts. A client gives up after it, and has
/// seen the version by then.
final class TLSServer: Sendable {
  private let listener: NWListener
  let url: URL

  init(maximum: tls_protocol_version_t, host: String = "127.0.0.1") async throws {
    let options = NWProtocolTLS.Options()
    sec_protocol_options_set_local_identity(options.securityProtocolOptions, sec_identity_create(Self.identity)!)
    sec_protocol_options_set_max_tls_protocol_version(options.securityProtocolOptions, maximum)
    let parameters = NWParameters(tls: options)
    parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
    let listener = try NWListener(using: parameters)
    self.listener = listener
    let queue = DispatchQueue(label: "TLSServer")
    listener.newConnectionHandler = { $0.start(queue: queue) }
    let port = try await withCheckedThrowingContinuation { (ready: CheckedContinuation<UInt16, any Error>) in
      listener.stateUpdateHandler = {
        switch $0 {
        case .ready: ready.resume(returning: listener.port?.rawValue ?? 0)
        case .failed(let error): ready.resume(throwing: error)
        default: return
        }
        listener.stateUpdateHandler = nil
      }
      listener.start(queue: queue)
    }
    url = URL(string: "https://\(host):\(port)/a.mp3")!
  }

  deinit { listener.cancel() }

  /// Made only for this and trusted by nobody:
  ///
  ///     openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 36500 -subj "/CN=kotcast tests only" \
  ///       -keyout k.pem -out c.pem && openssl pkcs12 -export -legacy -inkey k.pem -in c.pem -passout pass:test -out test-server.p12
  static var identity: SecIdentity {
    let data = try! Data(contentsOf: Bundle.module.url(forResource: "Fixtures/test-server.p12", withExtension: nil)!)
    var items: CFArray?
    // Never in the keychain.
    let options = [kSecImportExportPassphrase: "test", kSecImportToMemoryOnly: true] as CFDictionary
    let status = SecPKCS12Import(data as CFData, options, &items)
    precondition(status == errSecSuccess, "cannot read the test certificate: \(status)")
    return (items as! [[String: Any]])[0][kSecImportItemIdentity as String] as! SecIdentity
  }
}
