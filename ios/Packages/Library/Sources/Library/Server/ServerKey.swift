import Foundation

/// What the server lets the listener in with. A secret as a whole: only in memory and in the Keychain, and it shows nothing of itself.
struct ServerKey: Codable, Equatable, Sendable, CustomStringConvertible, CustomReflectable {
  var access: String
  /// For the next key; good for one time. `nil`: the server is older than 2.26, and its key does not run out.
  var refresh: String?
  var expiresAt: Date?
  /// Half of its life at most, five minutes else.
  var margin: TimeInterval = 0
  /// Made up at the login: this phone in the statistics of the server.
  var device = UUID()

  init?(_ user: ServerAnswer.Login.User, now: Date, device: UUID = UUID()) {
    self.device = device
    if let access = user.accessToken, let refresh = user.refreshToken {
      (self.access, self.refresh) = (access, refresh)
      // By the clock of the phone: that of the server may be another.
      if let life = Self.life(of: access) { (expiresAt, margin) = (now + life, min(life / 2, 5 * 60)) }
    } else if let token = user.token ?? user.accessToken, !token.isEmpty {
      access = token
    } else {
      return nil
    }
  }

  init?(stored text: String?) {
    guard let text, let key = try? JSONDecoder().decode(Self.self, from: Data(text.utf8)) else { return nil }
    self = key
  }

  var stored: String? { (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } }

  var description: String { "key" }
  var customMirror: Mirror { Mirror(self, children: []) }

  func isRunningOut(at now: Date) -> Bool { expiresAt.map { now > $0 - margin } ?? false }

  /// A JWT says when it was made and when it ends, in the middle one of its three parts.
  private static func life(of token: String) -> TimeInterval? {
    struct Claims: Decodable { var iat, exp: Double? }
    let parts = token.split(separator: ".")
    guard parts.count == 3 else { return nil }
    var text = parts[1].replacing("-", with: "+").replacing("_", with: "/")
    text += String(repeating: "=", count: (4 - text.count % 4) % 4)
    guard let data = Data(base64Encoded: String(text)), let claims = try? JSONDecoder().decode(Claims.self, from: data),
      let made = claims.iat, let end = claims.exp, end > made
    else { return nil }
    return end - made
  }
}
