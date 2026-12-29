import Foundation
import Synchronization
import Testing

@testable import AudioCore

private func link(_ text: String) -> URL { URL(string: text)! }
private let audio = link("audiobookshelf://file/item-1/42")
private let cover = link("audiobookshelf://cover/item-1?at=1700")
private let bytes = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })

/// The server of the listener under everything else, with a transport by script.
@Suite(.timeLimit(.minutes(1))) struct ServerTransportTests {
  private let clock = ManualClock()

  private func make(_ script: @escaping @Sendable (RangeRequest, Int) -> [ScriptedServer.Step]) -> (AppNetwork, ScriptedServer) {
    let server = ScriptedServer(clock, script)
    return (AppNetwork(transport: server, status: TestNetwork(), policy: HostPolicyStore(), clock: clock), server)
  }

  private func head(_ url: URL, _ transport: any Transport) async throws -> ResponseHead? {
    for try await event in transport.send(RangeRequest(url: url, range: 0..<10)) { if case .head(let head) = event { return head } }
    return nil
  }

  @Test(arguments: [
    ("https://abs.example.com", "https://abs.example.com"),
    ("http://192.168.1.5:13378", "http://192.168.1.5:13378"),
    ("https://home.example/audiobookshelf", "https://home.example/audiobookshelf"),
    ("https://home.example:8443/a/b/", "https://home.example:8443/a/b"),
    ("http://[fd00::1]:13378", "http://[fd00::1]:13378"),
  ]) func theAddressesBecomeReal(address: String, root: String) async throws {
    let (network, server) = make { request, _ in ScriptedServer.answer(request, bytes) }
    network.setServer(address: link(address), token: "key")
    let api = link("audiobookshelf://api/libraries/7/items?limit=0&minified=1")
    for (asked, real) in [
      (audio, "/api/items/item-1/file/42"), (cover, "/api/items/item-1/cover?raw=1"), (api, "/api/libraries/7/items?limit=0&minified=1"),
    ] {
      let head = try await head(asked, network.episodes)
      #expect(server.requests.last?.url.absoluteString == root + real)
      #expect(server.requests.last?.headers == ["Authorization": "Bearer key"])
      #expect(head?.finalURL == asked, "nobody above learns where the server is")
    }
  }

  /// Four usual first messages of TLS in a second, and the network at home shuts the server out.
  @Test func theServerNeverSeesTheUsualGreeting() async throws {
    let (network, server) = make { request, _ in ScriptedServer.answer(request, bytes, type: "audio/mpeg") }
    network.setServer(address: link("https://abs.example.com"), token: "key")
    _ = try await head(audio, network.episodes)
    _ = try await head(link("https://abs.example.com/api/items/1/file/2"), network.episodes)
    _ = try await network.ask(RangeRequest(url: link("https://other.example/status")))
    _ = try await network.bodies.load(cover, as: .cover)
    #expect(server.requests.count == 4 && server.requests.allSatisfy(\.isHostSuspected))
    _ = try await head(link("https://podcast.example/1.mp3"), network.episodes)
    #expect(server.requests.last?.isHostSuspected == false)
  }

  @Test func withoutAServerItIsARefusal() async throws {
    let (network, server) = make { request, _ in ScriptedServer.answer(request, bytes) }
    #expect(try await head(audio, network.episodes)?.status == 401)
    #expect(try await network.ask(RangeRequest(url: audio)).status == 401)
    await #expect(throws: BodyError.status(401)) { try await network.bodies.load(cover, as: .cover) }
    network.setServer(address: link("https://abs.example.com"), token: "key")
    for text in ["audiobookshelf://file/item-1", "audiobookshelf://book/item-1", "audiobookshelf:", "audiobookshelf://file", "audiobookshelf:///a/b"] {
      #expect(try await head(link(text), network.episodes)?.status == 404)
    }
    #expect(server.requests.isEmpty)
    network.setServer(address: nil, token: nil)
    #expect(try await head(audio, network.episodes)?.status == 401)
  }

  /// The server may let some things out without a key.
  @Test func withoutAKeyItIsAskedAllTheSame() async throws {
    let (network, server) = make { request, _ in ScriptedServer.answer(request, bytes) }
    network.setServer(address: link("https://abs.example.com"), token: nil)
    #expect(try await head(cover, network.episodes)?.status == 206)
    #expect(server.requests.map(\.headers) == [[:]])
  }

  @Test(arguments: [
    ("https://abs.example.com/api/items/1/file/2", true), ("https://ABS.example.com:443/feed/x", true),
    ("https://abs.example.com:8443/a.mp3", false), ("http://abs.example.com/a.mp3", false), ("https://example.com/a.mp3", false),
    ("https://abs.example.com.evil.example/a.mp3", false), ("https://evil.example/?https://abs.example.com/", false),
    ("https://abs.example.com@evil.example/a.mp3", false),
  ]) func theKeyGoesToTheServerOnly(url: String, isServer: Bool) async throws {
    let (network, server) = make { request, _ in ScriptedServer.answer(request, bytes, type: "audio/mpeg") }
    network.setServer(address: link("https://abs.example.com"), token: "key")
    _ = try await head(link(url), network.episodes)
    _ = try await network.bodies.load(link(url), as: .cover)
    _ = try await network.ask(RangeRequest(url: link(url)))
    // `http` is asked for as `https` first, and there it is the server.
    let asked = server.requests.filter { $0.url.scheme == link(url).scheme }
    #expect(!server.requests.isEmpty && asked.allSatisfy { ($0.headers["Authorization"] == "Bearer key") == isServer })
  }

  /// The server sends the audio elsewhere: that address goes up, and the fetcher goes on there, without the key.
  @Test func whereTheServerSendsItIsTold() async throws {
    let store = link("https://store.example/42.mp3")
    let (network, server) = make { request, _ in ScriptedServer.answer(request, bytes, finalURL: store) }
    network.setServer(address: link("https://abs.example.com"), token: "key")
    #expect(try await head(audio, network.episodes)?.finalURL == store)
    _ = try await head(store, network.episodes)
    #expect(server.requests.last?.headers == [:])
  }

  /// The verdict about a network that silences the server holds for all it has, and small pieces work for covers.
  @Test func aSilencedServerIsOneHost() async throws {
    let policy = HostPolicyStore()
    let server = ScriptedServer(clock) { request, _ in
      ScriptedServer.answer(request, bytes, limit: request.range.map { $0.count <= 8_192 } == true ? .max : 16_384, type: "image/jpeg")
    }
    let network = AppNetwork(transport: server, status: TestNetwork(), policy: policy, clock: clock)
    network.setServer(address: link("https://abs.example.com"), token: "key")
    for url in [cover, link("audiobookshelf://cover/item-2")] {
      let load = Task { try await network.bodies.load(url, as: .cover) }
      await clock.advance(by: .seconds(20))
      let body = try await load.value
      #expect(body.data == bytes && body.finalURL == url)
    }
    #expect(policy.currentMode(for: audio.policyHost ?? "") == .smallPieces, "the audio knows it too")
    #expect(policy.currentMode(for: "abs.example.com") == .normal)
    #expect(server.requests.allSatisfy { $0.url.host() == "abs.example.com" && $0.headers["Authorization"] == "Bearer key" })
  }

  /// A server on the internet is reached through the proxy, one at home never.
  @Test(arguments: [("https://abs.example.com", true), ("http://192.168.1.5:13378", false), ("http://nas.local:13378", false)])
  func theProxyKnowsWhereTheServerIs(address: String, isProxied: Bool) async throws {
    let server = ScriptedServer(clock) { request, _ in ScriptedServer.answer(request, bytes) }
    let transport = ServerTransport(server)
    transport.set(link(address), token: "key")
    let way = ProxyWay(transport, TestNetwork(), clock: clock, host: { transport.place(of: $0)?.host() }, probe: { _ in .works })
    way.setProxy(nil, password: nil)
    way.setProxy(ProxySettings(isOn: true, host: "192.0.2.1", port: 8080), password: nil)
    await clock.settle()
    _ = try await head(audio, way)
    #expect(server.requests.map { $0.proxy != nil } == [isProxied])
  }

  // MARK: - Small requests

  @Test func aSmallRequestIsSentAsItIs() async throws {
    let (network, server) = make { request, _ in ScriptedServer.answer(request, Data("{}".utf8)) }
    network.setServer(address: link("https://abs.example.com"), token: "key")
    var request = RangeRequest(url: link("audiobookshelf://api/session/local-all"))
    (request.method, request.body, request.headers) = ("POST", Data("[]".utf8), ["Content-Type": "application/json"])
    let answer = try await network.ask(request)
    #expect(answer.status == 200 && answer.data == Data("{}".utf8) && answer.finalURL == request.url)
    let sent = try #require(server.requests.first)
    #expect(sent.method == "POST" && sent.body == Data("[]".utf8) && sent.isWholeBody && sent.range == nil)
    #expect(sent.headers == ["Content-Type": "application/json", "Authorization": "Bearer key"])
    // Not as `https` first: who asks knows the address.
    _ = try await network.ask(RangeRequest(url: link("http://192.168.1.5:13378/status")))
    #expect(server.requests.count == 2 && server.requests[1].url.scheme == "http")
  }

  @Test func aRequestShowsNoSecret() {
    var request = RangeRequest(url: link("https://abs.example.com/path?token=secret"), range: 0..<7)
    (request.headers, request.body) = (["Authorization": "Bearer secret"], Data("secret".utf8))
    var dumped = ""
    dump(request, to: &dumped)
    for text in ["\(request)", String(reflecting: request), dumped, "\([request])"] {
      #expect(!text.contains("secret") && !text.contains("path") && !text.contains("Bearer"), "\(text)")
    }
  }

  @Test func aSmallRequestHasLimits() async throws {
    let (network, _) = make { request, number in
      let info = RemoteInfo(total: 60 << 20, validator: nil, mimeType: nil, acceptsRanges: false)
      let head = ResponseHead(status: 200, info: info, rangeStart: 0, finalURL: request.url, length: number == 1 ? 60 << 20 : nil)
      return number == 3 ? [] : [.head(head)] + (0..<6).map { _ in .data(Data(count: 10 << 20)) }
    }
    let url = link("https://abs.example.com/api/me")
    await #expect(throws: BodyError.tooLarge) { try await network.ask(RangeRequest(url: url)) }
    await #expect(throws: BodyError.tooLarge) { try await network.ask(RangeRequest(url: url)) }
    let silent = Task { try await network.ask(RangeRequest(url: url)) }
    await clock.advance(by: .seconds(29))
    let start = clock.time
    await clock.advance(by: .seconds(2))
    await #expect(throws: BodyError.timedOut) { try await silent.value }
    #expect(clock.time - start == .seconds(2))
  }

  @Test(arguments: [
    (URLError.Code.notConnectedToInternet, BodyError.offline), (.timedOut, .timedOut), (.cannotConnectToHost, .failed),
    (.secureConnectionFailed, .failed),
  ]) func whatWentWrong(code: URLError.Code, error: BodyError) async {
    let (network, _) = make { _, _ in [.fail(URLError(code))] }
    await #expect(throws: error) { try await network.ask(RangeRequest(url: link("https://abs.example.com/"))) }
  }

  @Test func switchedOffASmallRequestEndsAtOnce() async throws {
    let (network, server) = make { _, _ in [] }
    let url = link("https://abs.example.com/api/me")
    let running = Task { try await network.ask(RangeRequest(url: url)) }
    let cancelled = Task { try await network.ask(RangeRequest(url: url)) }
    await clock.settle()
    #expect(server.running.count == 2)
    cancelled.cancel()
    await #expect(throws: CancellationError.self) { try await cancelled.value }
    network.setOff(true)
    await #expect(throws: BodyError.offline) { try await running.value }
    await #expect(throws: BodyError.offline) { try await network.ask(RangeRequest(url: url)) }
    #expect(server.running.isEmpty && server.requests.count == 2)
  }
}

/// What URLSession does with it, against real servers.
@Suite(.serialized, .timeLimit(.minutes(1))) struct RequestHeadersTests {
  private func send(_ url: URL, body: Data? = nil) async throws -> SmallAnswer {
    var request = RangeRequest(url: url, isWholeBody: true)
    if let body { (request.method, request.body) = ("POST", body) }
    request.headers = ["Authorization": "Bearer key", "x-refresh-token": "secret", "Content-Type": "application/json"]
    return try await SmallRequest(transport: URLSessionTransport(), clock: ContinuousClock()).send(request, within: .seconds(20))
  }

  @Test func theMethodTheBodyAndTheHeadersArrive() async throws {
    let server = try await LocalAudioServer(data: bytes)
    defer { server.stop() }
    #expect(try await send(server.url, body: Data("{\"a\":1}".utf8)).data == bytes)
    let request = try #require(server.requests.first)
    #expect(request.method == "POST" && request.body == Data("{\"a\":1}".utf8))
    #expect(request.headers["authorization"] == "Bearer key" && request.headers["x-refresh-token"] == "secret")
    #expect(request.headers["content-type"] == "application/json" && request.headers["accept-encoding"] == "identity")
    _ = try await send(server.url)
    #expect(server.requests.last?.method == "GET" && server.requests.last?.body == Data())
  }

  @Test func aRedirectAtHomeKeepsTheKey() async throws {
    let server = try await LocalAudioServer(data: bytes) { $0.redirectFrom = "/start" }
    defer { server.stop() }
    let answer = try await send(server.url(path: "/start"))
    #expect(answer.data == bytes && answer.finalURL == server.url)
    #expect(server.requests.map { $0.headers["authorization"] } == ["Bearer key", "Bearer key"])
  }

  /// Another port is another origin.
  @Test func aRedirectElsewhereTakesNothingAlong() async throws {
    let other = try await LocalAudioServer(data: bytes)
    let place = other.url.absoluteString
    let server = try await LocalAudioServer(data: bytes) { ($0.redirectFrom, $0.headers) = ("/start", ["Location": place]) }
    defer {
      server.stop()
      other.stop()
    }
    #expect(try await send(server.url(path: "/start")).finalURL == other.url)
    let request = try #require(other.requests.first)
    #expect(request.headers["authorization"] == nil && request.headers["x-refresh-token"] == nil && request.headers["content-type"] == nil)

    // A 302 makes a GET of it, a 307 would send the password on.
    _ = try await send(server.url(path: "/start"), body: Data("password".utf8))
    #expect(other.requests.count == 2 && other.requests[1].method == "GET" && other.requests[1].body.isEmpty)
    server.update { $0.replies = [.status(307)] }
    #expect(try await send(server.url, body: Data("password".utf8)).status == 307)
    #expect(other.requests.count == 2)
  }
}
