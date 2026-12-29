/// The password of the proxy.
enum ProxyPassword {
  private static let item = KeychainText(service: "com.tapyard.kotcast.proxy", account: "password")

  static func read() -> String? { item.read() }
  /// An empty one is deleted.
  static func write(_ password: String) { item.write(password) }
}
