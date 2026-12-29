import Foundation
import Testing

/// The files of `contracts/` in the root of the repository.
func contract<T: Decodable>(_ name: String, as type: T.Type) throws -> T {
  var root = URL(filePath: #filePath)
  // Directory, LibraryTests, Tests, Library, Packages, ios.
  for _ in 0..<7 { root.deleteLastPathComponent() }
  return try JSONDecoder().decode(type, from: Data(contentsOf: root.appending(path: "contracts/\(name)")))
}

struct SearchCase: Decodable, CustomTestStringConvertible {
  var query: String
  var expect: String
  var variants: [String]

  var testDescription: String { query }
}


