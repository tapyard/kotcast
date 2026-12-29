import AudioCore
import Foundation

/// Why an address did not become a podcast, with the words of the prototype.
public enum LinkError: Error, Equatable, Sendable, LocalizedError {
  case offline
  /// Not an address at all.
  case badAddress
  case youtube
  /// The page of an author whose episodes are paid for: the listener has an address of their own there.
  case boosty, patreon
  /// There is no podcast behind the address.
  case notFound
  /// The server did not answer, failed, or sent too much.
  case notLoaded

  public var errorDescription: String? {
    switch self {
    case .offline: InterfaceLanguage.text("Нет сети. Проверьте соединение и попробуйте снова.", "No connection. Check it and try again.")
    case .badAddress: InterfaceLanguage.text("Проверьте ссылку. Она должна начинаться с https:// или http://.", "Check the link. It must begin with https:// or http://.")
    case .youtube, .notFound: InterfaceLanguage.text("Не нашли подкаст. Попробуйте прямую ссылку на RSS.", "Podcast not found. Try a direct RSS link.")
    case .boosty: InterfaceLanguage.text("Нужна личная ссылка. Откройте страницу автора на Boosty в браузере и скопируйте «Аудио RSS-канал».", "A private link is needed. Open the author’s page on Boosty in a browser and copy “Audio RSS feed”.")
    case .patreon: InterfaceLanguage.text("Нужна личная ссылка RSS. Скопируйте её на странице автора в Patreon.", "A private RSS link is needed. Copy it from the author’s page on Patreon.")
    case .notLoaded: InterfaceLanguage.text("Не удалось загрузить подкаст", "Couldn’t load the podcast")
    }
  }
}

public struct ResolvedFeed: Equatable, Sendable {
  /// The address of the show: the one asked, not where redirects led.
  public var url: URL
  public var feed: ParsedFeed
  public var validator: BodyValidator?
}

/// Turns what a person pastes into a feed: a feed, an Apple Podcasts link, or a page that names its feed.
public struct LinkResolver: Sendable {
  private let bodies: any BodyLoading

  public init(bodies: any BodyLoading) {
    self.bodies = bodies
  }

  /// Throws only `LinkError` and `CancellationError`.
  public func resolve(_ text: String) async throws -> ResolvedFeed {
    let url = try Self.address(text)
    let host = url.host()!.lowercased()
    if Self.isDomain(host, "youtube.com") || Self.isDomain(host, "youtu.be") { throw LinkError.youtube }
    if host == "boosty.to" || host == "www.boosty.to" { throw LinkError.boosty }
    if Self.isDomain(host, "patreon.com"), !url.pathComponents.contains("rss") { throw LinkError.patreon }
    if host == "podcasts.apple.com" || host == "itunes.apple.com" { return try await apple(url) }
    let body = try await load(url)
    if let found = try? read(body, from: url) { return found }
    return try await fromPage(body)
  }

  static func address(_ text: String) throws(LinkError) -> URL {
    var text = text.trimmed
    // What podcast sites put before an address to open a player.
    for prefix in ["feed://", "feed:", "itpc://", "pcast://", "podcast://"] where text.lowercased().hasPrefix(prefix) {
      text = String(text.dropFirst(prefix.count))
      break
    }
    if !text.contains("://") {
      // `mailto:` and the like, not a host with a port.
      guard text.prefixMatch(of: /[A-Za-z][A-Za-z+\-]*:(?!\d)/) == nil else { throw .badAddress }
      text = "https://" + text
    }
    guard !text.contains(where: \.isWhitespace), let url = URL(string: text),
      url.scheme?.lowercased() == "http" || url.scheme?.lowercased() == "https", let host = url.host(),
      host.contains(".") || host.contains(":")
    else { throw .badAddress }
    return url
  }

  private static func isDomain(_ host: String, _ domain: String) -> Bool {
    host == domain || host.hasSuffix("." + domain)
  }

  private func load(_ url: URL) async throws -> Body {
    // A pasted address may be a feed of any size, so it gets the time of one.
    let isArchive = KnownFeeds.group(of: url)?.archive.map { FeedAddress.key($0) } == FeedAddress.key(url)
    do {
      return try await bodies.load(url, as: isArchive ? .archive : .feed)
    } catch let error as BodyError {
      switch error {
      case .offline: throw LinkError.offline
      case .timedOut, .tooLarge, .failed, .status(500...599): throw LinkError.notLoaded
      case .status, .badAddress: throw LinkError.notFound
      }
    }
  }

  /// A feed with something to play.
  private func read(_ body: Body, from url: URL) throws -> ResolvedFeed {
    let feed = try FeedParser.parse(body.data, from: body.finalURL)
    guard !feed.episodes.isEmpty else { throw LinkError.notFound }
    return ResolvedFeed(url: url, feed: feed, validator: body.validator)
  }

  private func apple(_ url: URL) async throws -> ResolvedFeed {
    guard let match = url.path().firstMatch(of: /\/id(\d+)/), let id = Int(match.1) else { throw LinkError.notFound }
    // `/us/podcast/…`: a show may be missing from the Russian store.
    let first = url.pathComponents.dropFirst().first ?? ""
    let country = first.count == 2 ? first.lowercased() : "ru"
    let show: DirectoryShow?
    do {
      show = try await AppleDirectory(bodies: bodies).lookup(id: id, country: country)
    } catch let error as DirectoryError {
      throw error == .offline ? LinkError.offline : .notLoaded
    }
    guard let show else { throw LinkError.notFound }
    let body = try await load(show.feedURL)
    do { return try read(body, from: show.feedURL) } catch { throw LinkError.notFound }
  }

  /// The feed of a page: one it names for machines, else one it links to, else its Apple Podcasts link.
  private func fromPage(_ page: Body) async throws -> ResolvedFeed {
    let tokens = HTMLScanner.tokens(String(decoding: page.data, as: UTF8.self))
    var failure = LinkError.notFound
    for candidates in [Self.feeds(of: tokens, at: page.finalURL), Self.linkedFeeds(of: tokens, at: page.finalURL)] {
      switch try await largest(of: candidates) {
      case .success(let found): return found
      case .failure(let error): failure = Self.worse(failure, error)
      }
    }
    guard let link = Self.appleLink(of: tokens, at: page.finalURL) else { throw failure }
    do { return try await apple(link) } catch let error as LinkError { throw Self.worse(failure, error) }
  }

  /// Of several feeds, the one with the most episodes.
  private func largest(of candidates: [URL]) async throws -> Result<ResolvedFeed, LinkError> {
    var found: [Int: ResolvedFeed] = [:]
    var failure = LinkError.notFound
    try await withThrowingTaskGroup(of: (Int, Result<ResolvedFeed, LinkError>).self) { group in
      for (index, url) in candidates.enumerated() {
        group.addTask {
          do {
            return (index, .success(try read(try await load(url), from: url)))
          } catch is CancellationError {
            throw CancellationError()
          } catch {
            return (index, .failure(error as? LinkError ?? .notFound))
          }
        }
      }
      for try await (index, result) in group {
        switch result {
        case .success(let feed): found[index] = feed
        case .failure(let error): failure = Self.worse(failure, error)
        }
      }
    }
    let largest = found.sorted { $0.key < $1.key }.map(\.value)
      .max { $0.feed.episodes.count < $1.feed.episodes.count }
    return largest.map { .success($0) } ?? .failure(failure)
  }

  /// What to say when several addresses failed.
  private static func worse(_ one: LinkError, _ other: LinkError) -> LinkError {
    let order: [LinkError] = [.offline, .notLoaded]
    return order.first { $0 == one || $0 == other } ?? one
  }

  /// `<link rel="alternate">` of RSS, in the order of the page.
  static func feeds(of tokens: [HTMLScanner.Token], at page: URL) -> [URL] {
    addresses(of: tokens, at: page, tag: "link") { attributes, _ in
      attributes["rel"]?.lowercased().split(separator: " ").contains("alternate") == true
        && attributes["type"]?.lowercased().trimmed == "application/rss+xml"
    }
  }

  /// Links a reader can tap that look like a feed.
  private static func linkedFeeds(of tokens: [HTMLScanner.Token], at page: URL) -> [URL] {
    addresses(of: tokens, at: page, tag: "a") { _, url in
      let path = url.path().lowercased()
      let last = path.hasSuffix("/") ? String(path.dropLast()) : path
      return last.hasSuffix("/rss") || last.hasSuffix(".rss") || last.hasSuffix("/feed")
    }
  }

  private static func appleLink(of tokens: [HTMLScanner.Token], at page: URL) -> URL? {
    addresses(of: tokens, at: page, tag: "a") { _, url in
      ["podcasts.apple.com", "itunes.apple.com"].contains(url.host()?.lowercased())
        && url.path().contains("/podcast/") && url.path().contains(/\/id\d+/)
    }.first
  }

  /// The first five web addresses of the `href`s of one tag that fit, resolved against the page.
  private static func addresses(
    of tokens: [HTMLScanner.Token], at page: URL, tag: String, where fits: ([String: String], URL) -> Bool
  ) -> [URL] {
    var base = page
    var found: [URL] = []
    for case .start(let name, let attributes) in tokens {
      guard let href = attributes["href"]?.trimmed, !href.isEmpty else { continue }
      if name == "base" {
        base = URL(string: href, relativeTo: page)?.absoluteURL ?? page
      } else if name == tag, let url = URL(string: href, relativeTo: base)?.absoluteURL,
        url.scheme == "http" || url.scheme == "https", fits(attributes, url), !found.contains(url)
      {
        found.append(url)
        if found.count == 5 { break }
      }
    }
    return found
  }
}
