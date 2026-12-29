/// What is typed on «Настройка прокси» until «Сохранить».
public struct ProxyDraft: Equatable, Sendable {
  /// Stands in the field for the password in the Keychain, which is never shown.
  public static let keptPassword = "••••••••"

  public var isOn = false
  public var kind = ProxySettings.Kind.https
  public var host = ""
  public var port = ""
  public var hasLogin = false
  public var login = ""
  public var password = ""

  public init(_ saved: ProxySettings?, hasPassword: Bool) {
    guard let saved else { return }
    isOn = saved.isOn
    kind = saved.kind
    host = saved.host
    port = saved.port > 0 ? String(saved.port) : ""
    hasLogin = saved.login != nil
    login = saved.login ?? ""
    password = hasLogin && hasPassword ? Self.keptPassword : ""
  }

  /// `nil` while the fields make no sense. A proxy that is off may be saved half filled in.
  public var settings: ProxySettings? {
    var draft = self
    draft.splitHost()
    let number = Int(draft.port).flatMap { (1...65535).contains($0) ? $0 : nil }
    let isHost = !draft.host.isEmpty && !draft.host.contains { $0.isWhitespace || "/@?#".contains($0) }
    // An address that could not be split may hold a password: it must not get into the library.
    guard isHost && number != nil || !isOn && (isHost || draft.host.isEmpty) else { return nil }
    return ProxySettings(
      isOn: isOn, kind: draft.kind, host: draft.host, port: number ?? 0, login: draft.hasLogin ? draft.login : nil)
  }

  /// For the Keychain: `nil` keeps what is there, an empty one takes it away.
  public var newPassword: String? {
    var draft = self
    draft.splitHost()
    if !draft.hasLogin { return "" }
    return draft.password == Self.keptPassword ? nil : draft.password
  }

  /// More than one character at once is a paste. An address typed by hand is split when it is saved.
  public mutating func type(host new: String) {
    let isPasted = new.count > host.count + 1
    host = new
    if isPasted { splitHost() }
  }

  public mutating func type(password new: String) {
    // The first key in a secure field may leave some of the dots that stood for the old password.
    password = password == Self.keptPassword && new != password ? new.filter { $0 != "•" } : new
  }

  /// Of an address that `parse` has read.
  private static func namesPort(_ address: String) -> Bool {
    (address.split(separator: "@").last ?? "").contains(/:\d+\/?$/)
  }

  /// `https://user:pass@host:port`, also without the scheme. Everything that is not an address stays as it is.
  private mutating func splitHost() {
    // A pasted space cannot be seen, and would only keep «Сохранить» grey.
    host = host.trimmingCharacters(in: .whitespacesAndNewlines)
    let isShort = !host.contains("://") && host.contains { ":@".contains($0) }
    let address = isShort ? "\(kind.rawValue)://\(host)" : host
    guard let new = ProxySettings.parse(address) else { return }
    // Without a port in the address `parse` gives that of the scheme: the one typed into its own field is meant.
    if port.isEmpty || Self.namesPort(address) { port = String(new.settings.port) }
    (kind, host) = (new.settings.kind, new.settings.host)
    if let login = new.settings.login { (hasLogin, self.login, password) = (true, login, new.password ?? "") }
  }
}
