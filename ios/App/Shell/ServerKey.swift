/// What the Audiobookshelf server lets the listener in with, not the password: `ServerAccount` makes and reads it.
enum ServerKey {
  private static let item = KeychainText(service: "com.tapyard.kotcast.server", account: "key")

  static func read() -> String? { item.read() }
  /// `nil` takes it away.
  static func write(_ key: String?) { item.write(key ?? "") }
}
