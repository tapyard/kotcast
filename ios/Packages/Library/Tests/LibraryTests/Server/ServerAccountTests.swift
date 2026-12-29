import AudioCore
import Foundation
import Synchronization
import Testing

@testable import Library

/// Logging in, and the life of the key.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ServerAccountTests {
  typealias Reply = ScriptedAudiobookshelf.Reply
  nonisolated private static let status = Reply.json(#"{"app":"audiobookshelf","serverVersion":"2.39.0","isInit":true}"#)
  nonisolated private static let settings = ServerSettings(address: link("https://abs.example.com"), userName: "listener")

  nonisolated private static func pair(_ number: Int, life: TimeInterval = 3600) -> Reply {
    .json(#"{"user":{"username":"Listener","token":"old","accessToken":"\#(jwt("a\(number)", life: life))","refreshToken":"r\#(number)"}}"#)
  }

  /// A server whose key number `valid` is the only one that it takes. Every renewal makes the next one.
  private final class Keys: Sendable {
    let valid = Mutex(1)
    func script(_ request: RangeRequest) -> ScriptedAudiobookshelf.Reply {
      let number = valid.withLock { $0 }
      if request.url.path() == "/auth/refresh" {
        guard request.headers["x-refresh-token"] == "r\(number)" else { return .status(401, #"{"error":"Invalid refresh token"}"#) }
        valid.withLock { $0 += 1 }
        return ServerAccountTests.pair(number + 1)
      }
      let claims = request.token?.split(separator: ".").dropFirst().first.map(String.init) ?? ""
      return Self.names(claims, number) ? .json(#"{"libraries":[]}"#) : .status(401, "Unauthorized")
    }
    static func names(_ claims: String, _ number: Int) -> Bool {
      var text = claims.replacing("-", with: "+").replacing("_", with: "/")
      text += String(repeating: "=", count: (4 - text.count % 4) % 4)
      let values = Data(base64Encoded: text).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
      return values?["name"] as? String == "a\(number)"
    }
  }

  private func key(_ number: Int, life: TimeInterval = 3600, age: TimeInterval = 0) throws -> String? {
    let user = ServerAnswer.Login.User(accessToken: jwt("a\(number)", life: life), refreshToken: "r\(number)")
    return try #require(ServerKey(user, now: .now - age)).stored
  }

  // MARK: - Logging in

  @Test func connects() async throws {
    let server = ScriptedAudiobookshelf { $0.url.path() == "/status" ? Self.status : Self.pair(1) }
    let bench = ServerBench(server)
    #expect(bench.account.state == .none && bench.account.address == nil && bench.reads == 0)
    await #expect(throws: ServerError.needsLogin) { try await bench.account.client.libraries() }
    #expect(server.requests.isEmpty)

    try await bench.account.connect(address: "abs.example.com", user: "listener", password: "pass\"word")
    #expect(server.requests.map(\.url.absoluteString) == ["https://abs.example.com/status", "https://abs.example.com/login"])
    let login = server.requests[1]
    #expect(login.method == "POST" && login.headers["x-return-tokens"] == "true" && login.token == nil)
    #expect(login.json as? [String: String] == ["username": "listener", "password": "pass\"word"])
    #expect(bench.account.state == .ready && bench.account.userName == "Listener")
    #expect(bench.settings == ServerSettings(address: link("https://abs.example.com"), userName: "Listener"))
    #expect(ServerKey(stored: bench.secret)?.refresh == "r1" && bench.secret?.contains("pass") == false)
    _ = try? await bench.account.client.libraries()
    #expect(server.requests.last?.token == "Bearer \(ServerKey(stored: bench.secret)!.access)")
  }

  /// Before 2.26: one key that does not run out. When it is refused there is no other.
  @Test func connectsToAnOldServer() async throws {
    let isOver = Mutex(false)
    let server = ScriptedAudiobookshelf {
      switch $0.url.path() {
      case "/status": .json(#"{"isInit":true,"language":"en-us"}"#)
      case "/login": .json(#"{"user":{"username":"a","token":"forever"}}"#)
      default: isOver.withLock { $0 } ? .status(401, "Unauthorized") : .json(#"{"libraries":[]}"#)
      }
    }
    let bench = ServerBench(server)
    try await bench.account.connect(address: "https://abs.example.com", user: "a", password: "b")
    _ = try await bench.account.client.libraries()
    #expect(server.requests.last?.token == "Bearer forever")
    isOver.withLock { $0 = true }
    await #expect(throws: ServerError.needsLogin) { try await bench.account.client.libraries() }
    #expect(bench.account.state == .needsLogin && server.requests(to: "/auth/refresh").isEmpty)
  }

  @Test(arguments: [
    // What answers on https, on http, and what comes of it: the address, or why not.
    (Reply.fail(.cannotConnectToHost), status, "http://nas:13378", nil),
    (.fail(.secureConnectionFailed), status, "http://nas:13378", nil),
    (.status(404), status, "http://nas:13378", nil),
    (status, .status(404), "https://nas:13378", nil),
    (.fail(.timedOut), .fail(.cannotConnectToHost), nil, .notReached),
    (.fail(.cannotFindHost), .fail(.cannotFindHost), nil, .notReached),
    (.json("<html>"), .fail(.cannotConnectToHost), nil, .notAServer),
    (.json(#"{"app":"other"}"#), .json("{}"), nil, .notAServer),
  ] as [(Reply, Reply, String?, ServerError?)])
  func looksForTheServer(secure: Reply, plain: Reply, address: String?, error: ServerError?) async throws {
    let server = ScriptedAudiobookshelf { request in
      if request.url.path() == "/login" { return Self.pair(1) }
      return request.url.scheme == "https" ? secure : plain
    }
    let bench = ServerBench(server)
    if let error {
      await #expect(throws: error) { try await bench.account.connect(address: "nas:13378", user: "a", password: "b") }
      #expect(bench.account.state == .none && bench.secrets.isEmpty && server.requests(to: "/login").isEmpty)
    } else {
      try await bench.account.connect(address: "nas:13378", user: "a", password: "b")
      #expect(bench.account.address?.absoluteString == address)
    }
  }

  /// Where the redirects end is the address from then on: a key does not go along with a redirect.
  @Test func aRedirectLeadsToTheAddress() async throws {
    let server = ScriptedAudiobookshelf {
      guard $0.url.path() == "/status" else { return Self.pair(1) }
      return Reply(text: Self.status.text, finalURL: link("https://abs.example.com/audiobookshelf/status"))
    }
    let bench = ServerBench(server)
    try await bench.account.connect(address: "http://example.com", user: "a", password: "b")
    #expect(bench.account.address == link("https://abs.example.com/audiobookshelf"))
    #expect(server.requests.last?.url == link("https://abs.example.com/audiobookshelf/login"))
  }

  @Test(arguments: [
    (Reply.status(401, "Unauthorized"), ServerError.wrongLogin), (.status(400), .wrongLogin), (.status(429), .failed), (.status(500), .failed),
    (.json("{}"), .failed), (.json(#"{"user":{"username":"a"}}"#), .failed), (.fail(.networkConnectionLost), .notReached),
  ]) func aFailedLoginChangesNothing(reply: Reply, error: ServerError) async throws {
    let server = ScriptedAudiobookshelf { $0.url.path() == "/status" ? Self.status : $0.url.path() == "/login" ? reply : .json(#"{"libraries":[]}"#) }
    let bench = ServerBench(server, settings: Self.settings, secret: try key(1))
    let before = bench.secret
    await #expect(throws: error) { try await bench.account.connect(address: "https://other.example", user: "a", password: "b") }
    #expect(bench.account.state == .ready && bench.account.address == Self.settings.address && bench.secret == before)
    _ = try await bench.account.client.libraries()
    #expect(server.requests.last?.url.host() == "abs.example.com")
  }

  @Test func withoutANetworkNothingIsSaidOfTheServer() async throws {
    let server = ScriptedAudiobookshelf { _ in .fail(.notConnectedToInternet) }
    let bench = ServerBench(server)
    await #expect(throws: ServerError.offline) { try await bench.account.connect(address: "abs.example.com", user: "a", password: "b") }
    bench.network.setOff(true)
    await #expect(throws: ServerError.offline) { try await bench.account.connect(address: "192.168.1.5:13378", user: "a", password: "b") }
    #expect(server.requests.count == 2)
  }

  /// iOS asks the listener whether the app may use the home network, and says until then that there is none.
  @Test func waitsForThePermissionOfTheListener() async throws {
    let asked = Mutex(0)
    let server = ScriptedAudiobookshelf {
      if $0.url.path() == "/login" { return Self.pair(1) }
      return asked.withLock { $0 += 1; return $0 } < 3 ? .fail(.notConnectedToInternet) : Self.status
    }
    let bench = ServerBench(server)
    try await bench.account.connect(address: "http://192.168.1.5:13378", user: "a", password: "b")
    #expect(bench.account.state == .ready)
  }

  // MARK: - After a start

  @Test func isThereAgainAfterAStartWithoutARequest() async throws {
    let keys = Keys()
    let server = ScriptedAudiobookshelf { keys.script($0) }
    let bench = ServerBench(server, settings: Self.settings, secret: try key(1))
    #expect(bench.account.state == .ready && bench.account.userName == "listener" && bench.account.address == Self.settings.address)
    try await Task.sleep(for: .milliseconds(50))
    #expect(server.requests.isEmpty && bench.secrets.isEmpty)
    _ = try await bench.account.client.libraries()
    #expect(server.requests.count == 1)
  }

  @Test func aLostKeyIsALoginAndNotKeptAsOne() async throws {
    let bench = ServerBench(ScriptedAudiobookshelf { _ in .json("{}") }, settings: Self.settings)
    #expect(bench.account.state == .needsLogin && bench.settings?.needsLogin == false)
    var refused = Self.settings
    refused.needsLogin = true
    let other = ServerBench(ScriptedAudiobookshelf { _ in .json("{}") }, settings: refused, secret: try key(1))
    #expect(other.account.state == .needsLogin)
    await #expect(throws: ServerError.needsLogin) { try await other.account.client.renewKey() }
  }

  /// iOS started the app before the phone was unlocked for the first time.
  @Test func theKeychainOpensLater() async throws {
    let keys = Keys()
    let bench = ServerBench(ScriptedAudiobookshelf { keys.script($0) }, settings: Self.settings)
    #expect(bench.account.state == .needsLogin)
    bench.isKeychainOpen = false
    await #expect(throws: ServerError.needsLogin) { try await bench.account.client.libraries() }
    bench.isKeychainOpen = true
    bench.put(try key(1))
    _ = try await bench.account.client.libraries()
    #expect(bench.account.state == .ready)
  }

  // MARK: - The key

  @Test func aRefusedKeyIsRenewedOnceForAll() async throws {
    let keys = Keys()
    let server = ScriptedAudiobookshelf { keys.script($0) }
    // The server has forgotten the first one: it was ended by the clock of the server.
    let old = ServerAnswer.Login.User(accessToken: jwt("a0", life: 3600), refreshToken: "r1")
    let bench = ServerBench(server, settings: Self.settings, secret: ServerKey(old, now: .now)?.stored)
    let client = bench.account.client
    await withThrowingTaskGroup(of: Void.self) { group in
      for number in 0..<8 { group.addTask { if number % 2 == 0 { _ = try await client.libraries() } else { try await client.renewKey() } } }
      while let result = await group.nextResult() { #expect(throws: Never.self) { try result.get() } }
    }
    #expect(server.requests(to: "/auth/refresh").count == 1)
    let request = try #require(server.requests(to: "/auth/refresh").first)
    #expect(request.method == "POST" && request.headers["x-refresh-token"] == "r1" && request.url.host() == "abs.example.com")
    #expect(ServerKey(stored: bench.secret)?.refresh == "r2" && bench.secrets.count == 1 && bench.account.state == .ready)
    #expect(ServerKey(stored: bench.secret)?.device == ServerKey(stored: bench.first)?.device, "the same phone")
    // Who was refused with the one before it needs no other.
    try await client.renewKey()
    #expect(server.requests(to: "/auth/refresh").count == 1)
  }

  @Test func aKeyThatIsAboutToRunOutIsRenewedBefore() async throws {
    let keys = Keys()
    let server = ScriptedAudiobookshelf { keys.script($0) }
    let bench = ServerBench(server, settings: Self.settings, secret: try key(1, age: 3400))
    _ = try await bench.account.client.libraries()
    #expect(server.requests.map { $0.url.path() } == ["/auth/refresh", "/api/libraries"])
    // The fetchers have the new one at once.
    _ = try await bench.network.ask(RangeRequest(url: ServerURL.file("item", "1")))
    #expect(server.requests.last?.token == "Bearer \(ServerKey(stored: bench.secret)!.access)")
  }

  @Test func aRefusedRefreshAsksForALogin() async throws {
    let keys = Keys()
    keys.valid.withLock { $0 = 5 }
    let server = ScriptedAudiobookshelf { keys.script($0) }
    let bench = ServerBench(server, settings: Self.settings, secret: try key(1))
    await #expect(throws: ServerError.needsLogin) { try await bench.account.client.libraries() }
    #expect(bench.account.state == .needsLogin && bench.settings?.needsLogin == true && bench.secret == nil)
    #expect(bench.account.address == Self.settings.address && bench.account.userName == "listener")
    // Nobody asks the server any more, and nothing is sent with the old key.
    let count = server.requests.count
    await #expect(throws: ServerError.needsLogin) { try await bench.account.client.renewKey() }
    await #expect(throws: ServerError.needsLogin) { try await bench.account.client.places() }
    #expect(server.requests.count == count)
    _ = try await bench.network.ask(RangeRequest(url: ServerURL.cover("item", at: nil)))
    #expect(server.requests.last?.token == nil)
  }

  /// Neither an outage nor a page in between is a refusal by the server.
  @Test(arguments: [
    (Reply.fail(.notConnectedToInternet), ServerError.offline), (.fail(.timedOut), .notReached), (.status(502), .failed),
    (.status(401, "<html>Log in to the hotel</html>"), .failed), (.json("<html>"), .failed), (.json(#"{"user":{"token":"old"}}"#), .failed),
  ]) func whatIsNoRefusalKeepsTheKey(reply: Reply, error: ServerError) async throws {
    let isBad = Mutex(true)
    let keys = Keys()
    let server = ScriptedAudiobookshelf { request in
      if request.url.path() == "/auth/refresh", isBad.withLock({ $0 }) { return reply }
      return keys.script(request)
    }
    let old = ServerAnswer.Login.User(accessToken: jwt("a0", life: 3600), refreshToken: "r1")
    let bench = ServerBench(server, settings: Self.settings, secret: ServerKey(old, now: .now)?.stored)
    await #expect(throws: error) { try await bench.account.client.libraries() }
    #expect(bench.account.state == .ready && bench.settings?.needsLogin == false && bench.secrets.isEmpty)
    isBad.withLock { $0 = false }
    _ = try await bench.account.client.libraries()
    #expect(ServerKey(stored: bench.secret)?.refresh == "r2")
  }

  /// The answer to a renewal comes after the listener has left the server.
  @Test func aLateKeyIsNotTaken() async throws {
    let (gate, open) = AsyncStream<Void>.makeStream()
    let wait = Task { for await _ in gate {} }
    let server = ScriptedAudiobookshelf {
      guard $0.url.path() == "/auth/refresh" else { return .status(401, "Unauthorized") }
      var reply = Self.pair(2)
      reply.after = wait
      return reply
    }
    let bench = ServerBench(server, settings: Self.settings, secret: try key(1))
    let load = Task { try await bench.account.client.libraries() }
    while server.requests(to: "/auth/refresh").isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    await bench.account.disconnect()
    open.finish()
    await #expect(throws: ServerError.self) { try await load.value }
    #expect(bench.account.state == .none && bench.secret == nil && bench.settings == nil)
  }

  @Test func leavesTheServer() async throws {
    let server = ScriptedAudiobookshelf { _ in .json("{}") }
    let bench = ServerBench(server, settings: Self.settings, secret: try key(1))
    await bench.account.disconnect()
    #expect(bench.account.state == .none && bench.account.address == nil && bench.secret == nil && bench.settings == nil)
    #expect(server.requests.map { $0.url.path() } == ["/logout"] && server.requests[0].headers["x-refresh-token"] == "r1")
    #expect(try await bench.network.ask(RangeRequest(url: ServerURL.file("item", "1"))).status == 401)
    #expect(server.requests.count == 1)
  }
}
