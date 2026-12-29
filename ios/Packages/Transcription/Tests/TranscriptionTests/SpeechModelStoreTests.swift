import AudioCore
import CryptoKit
import Foundation
import Synchronization
import Testing

@testable import Transcription

/// Answers from memory. The first answer for `spoiled` has other bytes; nothing comes for `silent`.
private final class Shelf: Transport {
  let files: [String: Data]
  let spoiled: Mutex<Set<String>>
  let silent: Mutex<Set<String>>
  let requests = Mutex(0)

  init(_ files: [String: Data], spoiled: Set<String> = [], silent: Set<String> = []) {
    self.files = files
    self.spoiled = Mutex(spoiled)
    self.silent = Mutex(silent)
  }

  func send(_ request: RangeRequest) -> AsyncThrowingStream<TransportEvent, any Error> {
    requests.withLock { $0 += 1 }
    return AsyncThrowingStream { stream in
      let name = request.url.lastPathComponent
      guard var data = files[name], !silent.withLock({ $0.contains(name) }) else { return }
      if spoiled.withLock({ $0.remove(name) }) != nil { data = Data(repeating: 7, count: data.count) }
      let range = (request.range ?? 0..<Int64(data.count)).clamped(to: 0..<Int64(data.count))
      let info = RemoteInfo(total: Int64(data.count), validator: "\"1\"", mimeType: name.hasSuffix("json") ? "text/plain" : "application/octet-stream", acceptsRanges: true)
      stream.yield(.head(ResponseHead(status: 206, info: info, rangeStart: range.lowerBound, finalURL: request.url)))
      stream.yield(.data(data[Int(range.lowerBound)..<Int(range.upperBound)]))
      stream.finish()
    }
  }
}

private struct Online: NetworkStatus {
  func paths() -> AsyncStream<NetworkPath> {
    AsyncStream { $0.yield(NetworkPath(isSatisfied: true, interfaces: ["wifi"])) }
  }
}

@MainActor struct SpeechModelStoreTests {
  let folder = FileManager.default.temporaryDirectory.appending(path: "speech-\(UUID().uuidString)")
  let data = ["big.bin": Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 / 3) }), "a.json": Data("{}".utf8), "b.json": Data("[1]".utf8)]

  private var model: SpeechModel {
    SpeechModel(
      id: "test", title: "Test",
      files: data.map { name, data in
        SpeechModel.File(
          path: "Part.mlmodelc/\(name)", url: URL(string: "https://example.com/\(name)")!, bytes: Int64(data.count),
          sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
      })
  }

  private func store(_ shelf: Shelf, free: Int64 = .max) -> SpeechModelStore {
    SpeechModelStore(models: [model], folder: folder, makeFetcher: {
      Fetcher(file: $0, source: $1, transport: shelf, policy: HostPolicyStore(), network: Online(), clock: ContinuousClock(), isAudio: false)
    }, freeSpace: { _ in free })
  }

  private func until(_ condition: () -> Bool) async throws {
    for _ in 0..<1000 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
    try #require(condition())
  }

  private func content(_ name: String) -> Data? { try? Data(contentsOf: folder.appending(path: "test/Part.mlmodelc/\(name)")) }

  @Test func loadsChecksAndPutsInPlace() async throws {
    let store = store(Shelf(data, spoiled: ["b.json"]))
    #expect(store.state == .absent)
    store.load()
    try await until { store.state == .ready }
    #expect(data.allSatisfy { content($0.key) == $0.value })
    #expect(self.store(Shelf([:])).state == .ready)
    store.delete()
    try await until { store.state == .absent && content("big.bin") == nil }
    #expect(content("big.bin") == nil)
  }

  @Test func goesOnAfterARestart() async throws {
    let first = store(Shelf(data, silent: ["a.json"]))
    first.load()
    try await until { content("big.bin") != nil && content("b.json") != nil }
    first.pause()
    try await until { if case .paused = first.state { true } else { false } }
    let shelf = Shelf(data)
    let second = store(shelf)
    try await until { if case .paused(let share) = second.state { share > 0.9 } else { false } }
    second.load()
    try await until { second.state == .ready }
    #expect(shelf.requests.withLock { $0 } == 1)
  }

  @Test func takesTheSmallerOneWhenTheBigOneDoesNotStart() async throws {
    func store(_ shelf: Shelf) -> SpeechModelStore {
      var small = model
      small.id = "small"
      return SpeechModelStore(models: [model, small], folder: folder, makeFetcher: {
        Fetcher(file: $0, source: $1, transport: shelf, policy: HostPolicyStore(), network: Online(), clock: ContinuousClock(), isAudio: false)
      }, freeSpace: { _ in .max })
    }
    let first = store(Shelf(data))
    first.load()
    try await until { first.state == .ready }
    // Two starts that ended with the end of the app.
    #expect(first.startBegins() && store(Shelf([:])).startBegins())
    let second = store(Shelf(data))
    #expect(!second.startBegins())
    #expect(second.takeSmaller(isUnfit: true))
    try await until { second.state == .ready }
    #expect(second.model.id == "small" && content("big.bin") == nil)
    let third = store(Shelf([:]))
    #expect(third.state == .ready && third.model.id == "small" && third.startBegins())
  }

  @Test func theListenerChoosesAnotherModel() async throws {
    func store(_ shelf: Shelf) -> SpeechModelStore {
      var small = model
      small.id = "small"
      return SpeechModelStore(models: [model, small], folder: folder, makeFetcher: {
        Fetcher(file: $0, source: $1, transport: shelf, policy: HostPolicyStore(), network: Online(), clock: ContinuousClock(), isAudio: false)
      }, freeSpace: { _ in .max })
    }
    let first = store(Shelf(data))
    #expect(first.options.map(\.id) == ["test", "small"] && first.choice == nil)
    // Nothing is here: nothing is loaded for a choice alone.
    first.choose("small")
    #expect(first.state == .absent && first.model.id == "small")
    first.choose(nil)
    #expect(first.model.id == "test")
    first.load()
    try await until { first.state == .ready }
    first.choose("small")
    #expect(first.state != .ready && first.state != .absent)
    try await until { first.state == .ready && first.model.id == "small" }
    #expect(content("big.bin") == nil)
    // After a restart, and after the model was deleted.
    let second = store(Shelf(data))
    #expect(second.state == .ready && second.model.id == "small" && second.choice == "small")
    second.delete()
    try await until { !FileManager.default.fileExists(atPath: folder.appending(path: "small").path) }
    second.load()
    try await until { second.state == .ready }
    #expect(second.model.id == "small")
    // It does not start, and there is no smaller one.
    #expect(!second.takeSmaller(isUnfit: false))
    second.choose("test")
    try await until { second.state == .ready && second.model.id == "test" }
    #expect(second.takeSmaller(isUnfit: true) && second.choice == nil)
    try await until { second.state == .ready }
    #expect(second.model.id == "small" && second.options.map(\.id) == ["small"])
  }

  @Test func theBigOneIsTakenOnlyByChoice() async throws {
    func store() -> SpeechModelStore {
      let models = [SpeechModel.large, SpeechModel.small, SpeechModel.base].map { id in
        var model = model
        model.id = id
        return model
      }
      return SpeechModelStore(models: models, folder: folder, makeFetcher: { [data] in
        Fetcher(file: $0, source: $1, transport: Shelf(data), policy: HostPolicyStore(), network: Online(), clock: ContinuousClock(), isAudio: false)
      }, freeSpace: { _ in .max })
    }
    let first = store()
    #expect(first.model.id == SpeechModel.small && first.automatic.id == SpeechModel.small)
    first.choose(SpeechModel.large)
    first.load()
    try await until { first.state == .ready }
    #expect(first.model.id == SpeechModel.large)
    // One that an earlier version took by itself: without a mark of a choice.
    try FileManager.default.removeItem(at: folder.appending(path: "Choice"))
    let second = store()
    #expect(second.state == .ready && second.choice == SpeechModel.large)
    second.choose(nil)
    try await until { second.state == .ready && second.model.id == SpeechModel.small }
    // And «Автоматически» leaves the small ones alone.
    second.choose(SpeechModel.base)
    try await until { second.state == .ready && second.model.id == SpeechModel.base }
    second.choose(nil)
    #expect(second.state == .ready && second.model.id == SpeechModel.base && second.choice == nil)
  }

  @Test func theBarOfAStartGoesByTime() async throws {
    #expect(SpeechModelStore.share(after: 0, expected: 100) == 0 && SpeechModelStore.share(after: 45, expected: 100) == 0.45)
    let late = [95.0, 150, 1000].map { SpeechModelStore.share(after: $0, expected: 100) }
    #expect(late == late.sorted() && late[0] > 0.9 && late[2] < 1)

    let store = store(Shelf(data))
    store.load()
    try await until { store.state == .ready }
    #expect(store.isFirstStart && store.expectedStart == 31 && !store.isFitted)
    #expect(store.startBegins())
    store.startTook(80, wasFirst: true)
    store.startEnded()
    #expect(!store.isFirstStart && store.isFitted && store.expectedStart == 10)
    store.startTook(4, wasFirst: false)
    let again = self.store(Shelf([:]))
    #expect(again.expectedStart == 4)
    // It died while starting: everything anew, as long as the first time.
    #expect(again.startBegins() && again.isFirstStart && again.expectedStart == 80)
    #expect(again.startBegins() && !again.isFitted)
    again.startEnded()
    // What was fitted goes with the model.
    again.delete()
    try await until { !FileManager.default.fileExists(atPath: folder.appending(path: "test").path) && again.isFirstStart }
    #expect(again.expectedStart == 80)
  }

  @Test func refusesWithoutRoomAndWithWrongFiles() async throws {
    let full = store(Shelf(data), free: 1_000_000)
    full.load()
    try await until { full.state == .noSpace(0) }
    let wrong = store(Shelf(data.merging(["b.json": Data("[2]".utf8)]) { $1 }))
    wrong.load()
    try await until { if case .failed = wrong.state { true } else { false } }
  }
}
