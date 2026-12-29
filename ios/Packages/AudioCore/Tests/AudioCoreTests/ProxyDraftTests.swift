import Testing

@testable import AudioCore

@Suite struct ProxyDraftTests {
  private func draft(_ change: (inout ProxyDraft) -> Void) -> ProxyDraft {
    var draft = ProxyDraft(nil, hasPassword: false)
    draft.isOn = true
    change(&draft)
    return draft
  }

  @Test(arguments: [
    ("127.0.0.1", "8080", true), ("proxy.example.com", "1", true), ("proxy.example.com", "65535", true), ("", "8080", false),
    ("proxy.example.com", "", false), ("proxy.example.com", "0", false), ("proxy.example.com", "65536", false),
    ("proxy.example.com", "80a", false), ("proxy example", "80", false), ("proxy.example.com/way", "80", false),
    ("user@", "80", false),
  ])
  func savedOnlyWhenItMakesSense(host: String, port: String, isSaved: Bool) {
    let draft = draft { ($0.host, $0.port) = (host, port) }
    #expect((draft.settings != nil) == isSaved)
  }

  /// One that is off may be half filled in, but never with something that may hold a password.
  @Test func offItMayBeIncomplete() {
    #expect(draft { $0.isOn = false }.settings == ProxySettings(isOn: false))
    #expect(draft { ($0.isOn, $0.host) = (false, "127.0.0.1") }.settings?.port == 0)
    #expect(draft { ($0.isOn, $0.host) = (false, "ftp://user:secret@127.0.0.1") }.settings == nil)
  }

  @Test func aPastedAddressFillsTheFields() {
    let pasted = draft { $0.type(host: "http://user:secret@127.0.0.1:8080") }
    #expect((pasted.kind, pasted.host, pasted.port) == (.http, "127.0.0.1", "8080"))
    #expect(pasted.hasLogin && pasted.login == "user" && pasted.password == "secret")
    #expect(pasted.settings == ProxySettings(isOn: true, kind: .http, host: "127.0.0.1", port: 8080, login: "user"))
    #expect(pasted.newPassword == "secret")
    // Without a scheme: the chosen one stays.
    let short = draft { $0.type(host: "127.0.0.1:8080") }
    #expect((short.kind, short.host, short.port, short.hasLogin) == (.https, "127.0.0.1", "8080", false))
  }

  @Test(arguments: [
    ("http://proxy.example", "3128", 3128), ("http://user:secret@proxy.example", "3128", 3128), ("http://proxy.example", "", 80),
    ("https://proxy.example/", "", 443), ("http://proxy.example:8080", "3128", 8080), ("http://proxy.example:8080/", "3128", 8080),
    ("proxy.example:8080", "3128", 8080), ("http://user:1234@proxy.example", "3128", 3128), ("http://[::1]", "3128", 3128),
    ("http://[::1]:8080", "3128", 8080),
  ])
  func aTypedPortGivesWayOnlyToOneInTheAddress(host: String, port: String, saved: Int) {
    #expect(draft { ($0.kind, $0.host, $0.port) = (.http, host, port) }.settings?.port == saved)
  }

  @Test func spacesAroundTheHostDoNotCount() {
    let pasted = draft {
      $0.port = "8080"
      $0.type(host: " proxy.example.com \n")
    }
    #expect(pasted.host == "proxy.example.com" && pasted.settings?.host == "proxy.example.com")
    #expect(draft { ($0.host, $0.port) = ("proxy.example.com ", "80") }.settings?.host == "proxy.example.com")
  }

  @Test func anAddressTypedByHandIsSplitWhenItIsSaved() {
    var typed = draft { _ in }
    let address = "user:secret@127.0.0.1:8080"
    for count in 1...address.count { typed.type(host: String(address.prefix(count))) }
    #expect(typed.host == address)
    #expect(typed.settings == ProxySettings(isOn: true, kind: .https, host: "127.0.0.1", port: 8080, login: "user"))
    #expect(typed.newPassword == "secret")
  }

  @Test func theSavedPasswordIsNeverShownAndStaysUnlessItIsChanged() {
    let saved = ProxySettings(isOn: true, kind: .http, host: "127.0.0.1", port: 8080, login: "user")
    var draft = ProxyDraft(saved, hasPassword: true)
    #expect(draft.password == ProxyDraft.keptPassword && draft.newPassword == nil && draft.settings == saved)
    // The first key leaves some of the dots.
    draft.type(password: "•••••••s")
    draft.type(password: "se")
    #expect(draft.newPassword == "se")
    draft.type(password: "")
    #expect(draft.newPassword == "")
    draft = ProxyDraft(saved, hasPassword: true)
    draft.hasLogin = false
    #expect(draft.newPassword == "" && draft.settings?.login == nil)
  }
}
