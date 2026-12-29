import Foundation

/// The address of a server as people type it, or copy it from a browser.
enum ServerAddress {
  /// Where the site of the server has its pages: what follows is not a part of its address.
  private static let pages: Set = [
    "login", "library", "item", "config", "audiobook", "author", "collection", "playlist", "share", "account", "upload", "status", "api",
  ]

  /// Those to be tried, one after another: with a scheme only that one, else `https` first. Empty: it cannot be an address.
  static func choices(_ typed: String) -> [URL] {
    let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return [] }
    let schemes = text.contains("://") ? [""] : ["https://", "http://"]
    return schemes.compactMap { clean($0 + text) }
  }

  /// Without its last name `/status`: where the redirects of that ended is the server.
  static func root(ofStatus url: URL) -> URL? {
    guard url.lastPathComponent == "status" else { return nil }
    return clean(url.absoluteString)
  }

  private static func clean(_ text: String) -> URL? {
    guard var parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
      let host = parts.host?.lowercased(), !host.isEmpty
    else { return nil }
    (parts.scheme, parts.host) = (scheme, host)
    (parts.user, parts.password, parts.query, parts.fragment) = (nil, nil, nil, nil)
    if parts.port == (scheme == "https" ? 443 : 80) { parts.port = nil }
    let path = parts.path.split(separator: "/").prefix { !pages.contains(String($0)) }
    parts.path = path.map { "/" + $0 }.joined()
    return parts.url
  }
}
