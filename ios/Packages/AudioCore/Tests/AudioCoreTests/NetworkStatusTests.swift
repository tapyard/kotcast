import Testing

@testable import AudioCore

@Suite struct NetworkStatusTests {
  /// A task that listens is cancelled while a value is sent. When both sides want the two locks in a different order, the
  /// process hangs here for ever.
  @Test func cancellingAListenerDuringASendDoesNotLock() async {
    for round in 0..<20_000 {
      let broadcast = Broadcast(0)
      let listener = Task { for await _ in broadcast.stream() {} }
      if round.isMultiple(of: 2) { await Task.yield() }
      let sender = Task.detached { for value in 0..<5 { broadcast.send(value) } }
      let canceller = Task.detached { listener.cancel() }
      await sender.value
      await canceller.value
      await listener.value
    }
  }
}
