import Foundation
import Security

/// One secret text in the Keychain of this phone only.
struct KeychainText {
  var service: String
  var account: String

  private var item: [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account] }

  func read() -> String? {
    var result: CFTypeRef?
    let query = item.merging([kSecReturnData: true]) { $1 }
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
    return String(decoding: data, as: UTF8.self)
  }

  /// An empty one is deleted.
  func write(_ text: String) {
    guard !text.isEmpty else {
      SecItemDelete(item as CFDictionary)
      return
    }
    // Readable in the background with the phone locked.
    let new: [CFString: Any] = [
      kSecValueData: Data(text.utf8), kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    // Never deleted first: the app may end between the two.
    if SecItemUpdate(item as CFDictionary, new as CFDictionary) == errSecItemNotFound {
      SecItemAdd(item.merging(new) { $1 } as CFDictionary, nil)
    }
  }
}
