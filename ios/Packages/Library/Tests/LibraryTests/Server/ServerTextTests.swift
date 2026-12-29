import Foundation
import Testing

@testable import Library

@Suite struct ServerTextTests {
  @Test(arguments: [
    ("Êàëîøè ñ÷àñòüÿ", "Калоши счастья"), ("×òî ñëó÷èëîñü ñ ñîâåòíèêîì", "Что случилось с советником"),
    ("Ãëàâà 12. (÷àñòü 2)", "Глава 12. (часть 2)"), ("¨ëêà è ïîäú¸ì", "Ёлка и подъём"), ("«Âîéíà è ìèð» #3", "«Война и мир» #3"),
    // Ukrainian; the dash as Latin-1 and as Windows-1252 has it.
    ("Êîáçàð ³ äðóç³", "Кобзар і друзі"), ("Ïåñíü \u{96} îá îãíå", "Песнь – об огне"), ("Ïåñíü – îá îãíå", "Песнь – об огне"),
    // UTF-8 that was taken for Latin-1.
    ("Ð\u{9A}Ð°Ð»Ð¾Ñ\u{88}Ð¸", "Калоши"),
    ("Êàëîøè CD", "Калоши CD"), ("wap-version ÌÄÑ", "wap-version МДС"),
  ]) func brokenOnesAreRepaired(broken: String, whole: String) { #expect(broken.repairedCyrillic == whole) }

  @Test(arguments: [
    "", "Калоши счастья", "The Raven", "Éric à Paris", "Müller, Größe", "Ångström", "É", "ß", "12. «—» ×", "Øøå 日本", "naïve", "Þórður",
    "№ 5", "ªº",
  ]) func othersAreLeftAlone(text: String) { #expect(text.repairedCyrillic == text) }

  @Test(arguments: [
    ("abs.example.com", ["https://abs.example.com", "http://abs.example.com"]),
    ("  ABS.Example.com/ \n", ["https://abs.example.com", "http://abs.example.com"]),
    ("192.168.1.5:13378", ["https://192.168.1.5:13378", "http://192.168.1.5:13378"]),
    ("nas.local:13378/audiobookshelf/", ["https://nas.local:13378/audiobookshelf", "http://nas.local:13378/audiobookshelf"]),
    ("nas", ["https://nas", "http://nas"]),
    ("[fd00::1]:13378", ["https://[fd00::1]:13378", "http://[fd00::1]:13378"]),
    ("http://192.168.1.5:13378", ["http://192.168.1.5:13378"]), ("HTTPS://abs.example.com:443", ["https://abs.example.com"]),
    ("http://abs.example.com:80//", ["http://abs.example.com"]), ("https://abs.example.com:80", ["https://abs.example.com:80"]),
    ("https://home.example/audiobookshelf/login", ["https://home.example/audiobookshelf"]),
    ("https://home.example/audiobookshelf/library/7e1/bookshelf?filter=a#b", ["https://home.example/audiobookshelf"]),
    ("https://abs.example.com/item/1", ["https://abs.example.com"]), ("https://user:secret@abs.example.com", ["https://abs.example.com"]),
    ("https://abs.example.com/?token=secret", ["https://abs.example.com"]), ("https://сервер.рф", ["https://xn--b1afb6bcb.xn--p1ai"]),
    ("", []), ("   ", []), ("ftp://abs.example.com", []), ("my server", []), ("https://", []), ("abs.example.com:port", []), ("/path", []),
  ]) func addressesAreTypedInManyWays(typed: String, choices: [String]) {
    #expect(ServerAddress.choices(typed).map(\.absoluteString) == choices)
  }

  @Test func aKeyKnowsWhenItRunsOut() throws {
    func user(_ access: String?, _ refresh: String?, token: String? = nil) -> ServerAnswer.Login.User {
      ServerAnswer.Login.User(token: token, accessToken: access, refreshToken: refresh)
    }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    // The clock of the server is a day behind.
    let key = try #require(ServerKey(user(jwt("a", life: 3600, made: now - 86_400), "r", token: "old"), now: now))
    #expect(key.refresh == "r" && key.expiresAt == now + 3600)
    #expect(!key.isRunningOut(at: now + 3299) && key.isRunningOut(at: now + 3301))
    #expect(ServerKey(stored: key.stored) == key && !"\(key) \([key]) \(String(reflecting: key))".contains(key.access))
    let short = try #require(ServerKey(user(jwt("a", life: 20), "r"), now: now))
    #expect(!short.isRunningOut(at: now + 9) && short.isRunningOut(at: now + 11))
    // Before 2.26, and where nobody gave a key for the next one: the one that does not run out.
    for old in [user(nil, nil, token: "old"), user(jwt("a", life: 3600), nil, token: "old")] {
      let key = try #require(ServerKey(old, now: now))
      #expect(key.access == "old" && key.refresh == nil && !key.isRunningOut(at: .distantFuture))
    }
    #expect(ServerKey(user("no jwt", "r"), now: now)?.expiresAt == nil)
    #expect(ServerKey(user(nil, nil), now: now) == nil && ServerKey(stored: "{}") == nil && ServerKey(stored: nil) == nil)
  }
}
