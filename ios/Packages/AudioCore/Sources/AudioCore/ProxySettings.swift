import Foundation
import Network

/// The proxy the listener entered. The password is not here: it lives in the Keychain.
public struct ProxySettings: Codable, Equatable, Sendable {
  public enum Kind: String, Codable, CaseIterable, Sendable { case http, https }

  public var isOn: Bool
  public var kind: Kind
  public var host: String
  public var port: Int
  /// `nil`: no authentication.
  public var login: String?

  public init(isOn: Bool = false, kind: Kind = .https, host: String = "", port: Int = 0, login: String? = nil) {
    self.isOn = isOn
    self.kind = kind
    self.host = host
    self.port = port
    self.login = login
  }
}

extension ProxySettings {
  /// Reads `http(s)://login:password@host:port` as it is pasted. Login and password may be percent-encoded or not; without a port it
  /// is that of the scheme. `nil` when this is not the address of a proxy.
  public static func parse(_ text: String) -> (settings: ProxySettings, password: String?)? {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let scheme = text.range(of: "://"), let kind = Kind(rawValue: text[..<scheme.lowerBound].lowercased()) else { return nil }
    var place = text[scheme.upperBound...]
    var settings = ProxySettings(isOn: true, kind: kind)
    var password: String?
    // The last one: a password that was not encoded may hold any sign.
    if let at = place.lastIndex(of: "@") {
      func plain(_ part: Substring) -> String { part.removingPercentEncoding ?? String(part) }
      let parts = place[..<at].split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
      guard !parts[0].isEmpty else { return nil }
      settings.login = plain(parts[0])
      password = parts.count > 1 && !parts[1].isEmpty ? plain(parts[1]) : nil
      place = place[place.index(after: at)...]
    }
    if place.hasSuffix("/") { place.removeLast() }

    var port = Substring(kind == .http ? "80" : "443")
    if place.hasPrefix("[") {
      guard let end = place.firstIndex(of: "]") else { return nil }
      settings.host = String(place[place.index(after: place.startIndex)..<end])
      guard IPv6Address(settings.host) != nil else { return nil }
      place = place[place.index(after: end)...]
      if !place.isEmpty {
        guard place.first == ":" else { return nil }
        port = place.dropFirst()
      }
    } else {
      let parts = place.split(separator: ":", omittingEmptySubsequences: false)
      guard parts.count <= 2, !parts[0].contains(where: { "/?#[]".contains($0) }) else { return nil }
      settings.host = String(parts[0])
      if parts.count == 2 { port = parts[1] }
    }
    guard let number = UInt16(port) else { return nil }
    settings.port = Int(number)
    return ProxyServer(settings, password: password) == nil ? nil : (settings, password)
  }
}
