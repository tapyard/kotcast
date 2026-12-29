import Foundation

extension URL {
  /// The address of a feed that was made for one listener who pays: Patreon, Boosty and others put a secret into it. It must not be
  /// shown to others, and it is a show of its own even if it calls itself the open one: that knows nothing of the paid episodes.
  public var isPersonalFeed: Bool {
    if user() != nil || withoutSecret != nil { return true }
    let host = host()?.lowercased() ?? ""
    if ["supportingcast.fm", "supercast.tech", "supercast.com"].contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return true }
    if pathComponents.contains("private") { return true }
    let secrets: Set = ["auth", "token", "auth_token", "access_token", "user_token", "api_key", "secret"]
    let items = URLComponents(url: self, resolvingAgainstBaseURL: true)?.queryItems ?? []
    return items.contains { secrets.contains($0.name.lowercased()) && $0.value?.isEmpty == false }
  }

  /// Where the place of the secret is known: the rest of the address, which stays the same when the listener gets a new one.
  /// `https://www.patreon.com/rss/name?auth=…&show=1`, `https://api.boosty.to/v1/blog/name/rss/feed/…`
  var withoutSecret: URL? {
    guard var parts = URLComponents(url: self, resolvingAgainstBaseURL: true) else { return nil }
    let path = pathComponents
    switch parts.host?.lowercased() {
    case "www.patreon.com", "patreon.com":
      guard path.count > 2, path[1] == "rss", let items = parts.queryItems, items.contains(where: { $0.name == "auth" }) else { return nil }
      let rest = items.filter { $0.name != "auth" }
      parts.queryItems = rest.isEmpty ? nil : rest
    case "api.boosty.to":
      guard let feed = path.firstIndex(of: "feed"), feed > 0, path[feed - 1] == "rss", path.count > feed + 1 else { return nil }
      parts.path = path[...feed].joined(separator: "/").replacing("//", with: "/")
      parts.queryItems = nil
    default: return nil
    }
    return parts.url
  }
}
