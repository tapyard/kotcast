import Foundation
import Network
import Security
import Synchronization

@testable import AudioCore

/// A CONNECT proxy on loopback that wants `user` and `secret` and misbehaves on demand. Every name leads to this Mac.
///
/// To send something through it, a test uses a name like `show.localhost`: URLSession takes `127.0.0.1` and `localhost` past any proxy.
final class LocalProxy: Sendable {
  enum Mode: Sendable {
    case works
    /// Takes the connection and says nothing. What runs already gets no byte any more.
    case silent
    /// Hangs up on everybody.
    case dead
    case answers(Int)
    /// Says "established" and hangs up, as when it has no way out itself.
    case breaks
  }

  private struct State {
    var mode: Mode
    var open: [ObjectIdentifier: NWConnection] = [:]
    var connects: [String] = []
    var tunnels = 0
  }

  private let state: Mutex<State>
  private let listener: NWListener
  private let queue = DispatchQueue(label: "LocalProxy")
  private let login: String?
  private let host: String
  private let isTLS: Bool

  /// `login`: `user:secret`, or `nil` for a proxy without authentication.
  init(_ mode: Mode = .works, login: String? = "user:secret", isIPv6: Bool = false, isTLS: Bool = false) async throws {
    self.login = login
    self.isTLS = isTLS
    host = isIPv6 ? "::1" : "127.0.0.1"
    state = Mutex(State(mode: mode))
    let tls = NWProtocolTLS.Options()
    if isTLS { sec_protocol_options_set_local_identity(tls.securityProtocolOptions, sec_identity_create(TLSServer.identity)!) }
    let parameters = isTLS ? NWParameters(tls: tls) : NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: isIPv6 ? .ipv6(.loopback) : .ipv4(.loopback), port: .any)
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
  }

  deinit { stop() }

  func settings(host: String? = nil, login: String? = "user") -> ProxySettings {
    ProxySettings(
      isOn: true, kind: isTLS ? .https : .http, host: host ?? self.host, port: Int(listener.port?.rawValue ?? 0), login: login)
  }

  /// Every CONNECT that was read, with its target.
  var connects: [String] { state.withLock { $0.connects } }
  /// Those that were let through.
  var tunnels: Int { state.withLock { $0.tunnels } }
  private var mode: Mode { state.withLock { $0.mode } }

  func set(_ mode: Mode) {
    let cut = state.withLock { state -> [NWConnection] in
      state.mode = mode
      if case .dead = mode { return Array(state.open.values) }
      return []
    }
    for connection in cut { connection.cancel() }
  }

  /// Nobody listens there any more.
  func stop() {
    listener.newConnectionHandler = nil
    listener.cancel()
    set(.dead)
  }

  private func accept(_ connection: NWConnection) {
    if case .dead = mode { return connection.cancel() }
    keep(connection)
    connection.start(queue: queue)
    Task {
      await serve(connection)
      drop(connection)
    }
  }

  private func keep(_ connection: NWConnection) { state.withLock { $0.open[ObjectIdentifier(connection)] = connection } }

  private func drop(_ connection: NWConnection) {
    connection.cancel()
    state.withLock { $0.open[ObjectIdentifier(connection)] = nil }
  }

  private func serve(_ client: NWConnection) async {
    while true {
      var head = Data()
      while head.range(of: Data("\r\n\r\n".utf8)) == nil {
        guard let more = await read(client) else { return }
        head += more
      }
      let lines = String(decoding: head, as: UTF8.self).components(separatedBy: "\r\n")
      let words = lines[0].split(separator: " ")
      guard words.count == 3, words[0] == "CONNECT", let port = words[1].split(separator: ":").last.flatMap({ UInt16($0) }) else { return }
      state.withLock { $0.connects.append(String(words[1])) }
      switch mode {
      case .dead: return
      case .silent:
        while await read(client) != nil {}
        return
      case .answers(let status):
        guard await write(Data("HTTP/1.1 \(status) No\r\nContent-Length: 0\r\n\r\n".utf8), client) else { return }
        continue
      case .breaks:
        _ = await write(Data("HTTP/1.1 200 Connection established\r\n\r\n".utf8), client)
        return
      case .works: break
      }
      if let login, !lines.contains("Proxy-Authorization: Basic \(Data(login.utf8).base64EncodedString())") {
        let refusal = "HTTP/1.1 407 No\r\nProxy-Authenticate: Basic realm=\"proxy\"\r\nContent-Length: 0\r\n\r\n"
        guard await write(Data(refusal.utf8), client) else { return }
        continue
      }
      let server = NWConnection(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
      keep(server)
      server.start(queue: queue)
      defer { drop(server) }
      guard await write(Data("HTTP/1.1 200 Connection established\r\n\r\n".utf8), client) else { return }
      state.withLock { $0.tunnels += 1 }
      await withTaskGroup { group in
        group.addTask { await self.copy(client, server) }
        group.addTask { await self.copy(server, client) }
        await group.next()
        client.cancel()
        server.cancel()
      }
      return
    }
  }

  private func copy(_ from: NWConnection, _ to: NWConnection) async {
    while let data = await read(from) {
      if case .silent = mode { continue }
      guard await write(data, to) else { return }
    }
  }

  private func read(_ connection: NWConnection) async -> Data? {
    await withCheckedContinuation { continuation in
      connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
        continuation.resume(returning: data?.isEmpty == false ? data : nil)
      }
    }
  }

  private func write(_ data: Data, _ connection: NWConnection) async -> Bool {
    await withCheckedContinuation { continuation in
      connection.send(content: data, completion: .contentProcessed { continuation.resume(returning: $0 == nil) })
    }
  }
}
