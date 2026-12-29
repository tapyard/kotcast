import Foundation
import Network

/// The proxy as a connection needs it. It holds the password, so it shows nothing of itself, wherever it is printed.
struct ProxyServer: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  private let host: String
  private let port: NWEndpoint.Port
  private let isTLS: Bool
  private let login: String?
  private let password: String

  /// `nil`: this cannot be a server.
  init?(_ settings: ProxySettings, password: String?) {
    var host = settings.host.trimmingCharacters(in: .whitespacesAndNewlines)
    if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
    guard !host.isEmpty, !host.contains(where: { $0.isWhitespace || $0.isNewline || "/@".contains($0) }),
      let number = UInt16(exactly: settings.port), number > 0, let port = NWEndpoint.Port(rawValue: number)
    else { return nil }
    self.host = host
    self.port = port
    isTLS = settings.kind == .https
    login = settings.login.flatMap { $0.isEmpty ? nil : $0 }
    self.password = password ?? ""
  }

  var description: String { "proxy" }
  var debugDescription: String { description }
  var customMirror: Mirror { Mirror(self, children: []) }

  private var endpoint: NWEndpoint { .hostPort(host: NWEndpoint.Host(host), port: port) }

  /// For a session. Without a failover of its own: `ProxyWay` goes over to the direct way, and so knows which way a byte came.
  var configuration: ProxyConfiguration {
    var configuration = ProxyConfiguration(httpCONNECTProxy: endpoint, tlsOptions: isTLS ? Self.tls : nil)
    if let login { configuration.applyCredential(username: login, password: password) }
    configuration.allowFailover = false
    return configuration
  }

  /// Every request greets the proxy anew, and networks that silence hosts know the usual greeting (see `URLSessionTransport`). So a
  /// proxy must speak TLS 1.3.
  static var tls: NWProtocolTLS.Options {
    let options = NWProtocolTLS.Options()
    sec_protocol_options_set_min_tls_protocol_version(options.securityProtocolOptions, .TLSv13)
    return options
  }

  /// A connection to the proxy itself.
  func connection() -> NWConnection { NWConnection(to: endpoint, using: ProxyProbe.parameters(isTLS: isTLS)) }

  func connect(to target: String) -> Data {
    var lines = ["CONNECT \(target) HTTP/1.1", "Host: \(target)"]
    if let login { lines.append("Proxy-Authorization: Basic \(Data("\(login):\(password)".utf8).base64EncodedString())") }
    return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
  }

  /// Hosts of the home and of this phone. No proxy can reach them.
  static func isLocal(_ host: String) -> Bool {
    let name = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]."))
    if let address = IPv4Address(name) { return isLocal(address) }
    if let address = IPv6Address(name) {
      if let mapped = address.asIPv4 { return isLocal(mapped) }
      return address.isLoopback || address.isLinkLocal || address.isUniqueLocal
    }
    return !name.contains(".") || name.hasSuffix(".local")
  }

  private static func isLocal(_ address: IPv4Address) -> Bool {
    let bytes = [UInt8](address.rawValue)
    return switch (bytes[0], bytes[1]) {
    case (127, _), (10, _), (192, 168), (169, 254), (172, 16...31): true
    default: false
    }
  }
}
