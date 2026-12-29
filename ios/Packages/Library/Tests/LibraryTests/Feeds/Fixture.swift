import Foundation

func fixture(_ name: String) -> Data {
  let url = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures")!
  return try! Data(contentsOf: url)
}

func link(_ text: String) -> URL { URL(string: text)! }
