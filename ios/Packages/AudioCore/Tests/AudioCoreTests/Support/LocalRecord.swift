import Foundation
import Synchronization
import dnssd

/// A name in the DNS of this Mac alone, never sent out: 127.0.0.1, with an HTTPS record that offers HTTP/3 and HTTP/2 on `port`.
final class LocalRecord: Sendable {
  struct Failure: Error { var code: DNSServiceErrorType }

  /// Touched only on `queue`: calls beside the reading of the answers lose some of them.
  private nonisolated(unsafe) let connection: DNSServiceRef
  private let queue = DispatchQueue(label: "LocalRecord")

  init(name: String, port: UInt16) async throws {
    var made: DNSServiceRef?
    let error = DNSServiceCreateConnection(&made)
    guard error == kDNSServiceErr_NoError, let made else { throw Failure(code: error) }
    connection = made
    DNSServiceSetDispatchQueue(made, queue)
    // Priority 1, the name itself; alpn: h3, h2; port.
    let https: [UInt8] = [0, 1, 0, 0, 1, 0, 6, 2, 0x68, 0x33, 2, 0x68, 0x32, 0, 3, 0, 2, UInt8(port >> 8), UInt8(port & 255)]
    try await register(name, type: kDNSServiceType_A, [127, 0, 0, 1])
    try await register(name, type: kDNSServiceType_HTTPS, https)
  }

  deinit {
    let connection = connection
    queue.sync { DNSServiceRefDeallocate(connection) }
  }

  private final class Waiter: Sendable {
    let continuation: CheckedContinuation<Void, any Error>
    init(_ continuation: CheckedContinuation<Void, any Error>) { self.continuation = continuation }
  }

  private func register(_ name: String, type: Int, _ data: [UInt8]) async throws {
    try await withCheckedThrowingContinuation { continuation in
      let waiter = Unmanaged.passRetained(Waiter(continuation))
      var record: DNSRecordRef?
      let error = queue.sync {
        DNSServiceRegisterRecord(
          connection, &record, DNSServiceFlags(kDNSServiceFlagsKnownUnique), kDNSServiceInterfaceIndexLocalOnly,
          name, UInt16(type), UInt16(kDNSServiceClass_IN), UInt16(data.count), data, 60,
          { _, _, _, error, context in
            let waiter = Unmanaged<Waiter>.fromOpaque(context!).takeRetainedValue()
            waiter.continuation.resume(with: error == kDNSServiceErr_NoError ? .success(()) : .failure(Failure(code: error)))
          }, waiter.toOpaque())
      }
      if error != kDNSServiceErr_NoError { waiter.takeRetainedValue().continuation.resume(throwing: Failure(code: error)) }
    }
  }
}
