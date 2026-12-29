import Foundation
import Network
import Synchronization

/// Asks a proxy by itself whether it lets anything through. `URLSession` cannot tell: a silent proxy looks like a silent host, and a
/// dead one like a host that hangs up.
struct ProxyProbe: Sendable {
  enum Answer: Equatable, Sendable {
    case works, wrongPassword, notAnswering
    /// The direct way brings nothing either: an outage, which says nothing about the proxy.
    case noNetwork
  }

  /// For the word of the proxy, and once more for the first byte through it.
  static let limit: Duration = .seconds(3)
  /// Any TLS server answers this broken first message with an alert (measured). Some proxies say "established" before they have tried.
  private static let greeting = Data([22, 3, 1, 0, 5, 1, 0, 0, 1, 0])

  /// Always this one, whatever is loaded: a podcast's host may itself be down. The app talks with it anyway, for the search.
  var host = "itunes.apple.com"
  var port: UInt16 = 443
  var clock: any Clock<Duration>

  func ask(_ server: ProxyServer) async -> Answer {
    // Beside it, so that a dead proxy is known in one limit and not in two.
    async let isOnline = isOnline()
    let connection = server.connection()
    defer { connection.cancel() }
    let status = await limited(connection) { () -> Int? in
      guard await connection.isReady(), await connection.sends(server.connect(to: "\(host):\(port)")) else { return nil }
      var head = Data()
      while head.range(of: Data("\r\n\r\n".utf8)) == nil, head.count < 16_384 {
        guard let more = await connection.reads() else { return nil }
        head += more
      }
      let words = String(decoding: head.prefix { $0 != 13 }, as: UTF8.self).split(separator: " ")
      return words.count > 1 && words[0].hasPrefix("HTTP/") ? Int(words[1]) : nil
    }
    if status == 407 { return .wrongPassword }
    if status == 200, await greets(connection) { return .works }
    return await isOnline ? .notAnswering : .noNetwork
  }

  private func isOnline() async -> Bool {
    let connection = NWConnection(
      host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: Self.parameters(isTLS: false))
    defer { connection.cancel() }
    return await limited(connection) { () -> Bool? in await connection.isReady() } ?? false
  }

  private func greets(_ connection: NWConnection) async -> Bool {
    await limited(connection) { () -> Data? in
      guard await connection.sends(Self.greeting) else { return nil }
      return await connection.reads()
    } != nil
  }

  /// `nil` also when the time is over; the connection is of no more use then.
  private func limited<Value: Sendable>(
    _ connection: NWConnection, _ work: @escaping @Sendable () async -> Value?
  ) async -> Value? {
    let timer = Task { [clock] in
      try await clock.sleep(for: Self.limit)
      connection.cancel()
    }
    defer { timer.cancel() }
    return await withTaskCancellationHandler { await work() } onCancel: { connection.cancel() }
  }

  static func parameters(isTLS: Bool) -> NWParameters {
    let parameters = isTLS ? NWParameters(tls: ProxyServer.tls) : NWParameters.tcp
    parameters.preferNoProxies = true
    return parameters
  }
}

extension NWConnection {
  /// Opens it. `false` also where the system would go on trying.
  fileprivate func isReady() async -> Bool {
    await withCheckedContinuation { continuation in
      let waiter = Mutex<CheckedContinuation<Bool, Never>?>(continuation)
      let answer: @Sendable (Bool) -> Void = { result in
        waiter.withLock { waiter in
          defer { waiter = nil }
          return waiter
        }?.resume(returning: result)
      }
      stateUpdateHandler = { state in
        switch state {
        case .ready: answer(true)
        case .failed, .waiting, .cancelled: answer(false)
        default: break
        }
      }
      start(queue: DispatchQueue(label: "ProxyProbe"))
      // One that was cancelled before its start may never say so.
      if Task.isCancelled { answer(false) }
    }
  }

  fileprivate func sends(_ data: Data) async -> Bool {
    await withCheckedContinuation { continuation in
      send(content: data, completion: .contentProcessed { continuation.resume(returning: $0 == nil) })
    }
  }

  fileprivate func reads() async -> Data? {
    await withCheckedContinuation { continuation in
      receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, _ in
        continuation.resume(returning: data?.isEmpty == false ? data : nil)
      }
    }
  }
}
