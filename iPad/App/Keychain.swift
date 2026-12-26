import Foundation
import LocalAuthentication
import PlainThingsCore
import Security

enum Keychain {
  private static func query(_ account: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: Bundle.main.bundleIdentifier! + ".credentials",
      kSecAttrAccount as String: account,
      kSecAttrSynchronizable as String: false,
    ]
  }

  static func contains(_ credential: Credential) throws -> Bool {
    var item = query(credential.rawValue)
    item[kSecReturnAttributes as String] = true
    let context = LAContext()
    context.interactionNotAllowed = true
    item[kSecUseAuthenticationContext as String] = context
    let code = SecItemCopyMatching(item as CFDictionary, nil)
    if code == errSecItemNotFound { return false }
    guard code == errSecSuccess else { throw PlainError("Cannot check the saved credential.") }
    return true
  }

  static func read(account: String, allowUserInteraction: Bool = false) throws -> String {
    var item = query(account)
    item[kSecReturnData as String] = true
    let context = LAContext()
    context.interactionNotAllowed = !allowUserInteraction
    item[kSecUseAuthenticationContext as String] = context
    var result: CFTypeRef?
    let code = SecItemCopyMatching(item as CFDictionary, &result)
    if code == errSecItemNotFound { return "" }
    guard code == errSecSuccess, let data = result as? Data,
      let value = String(data: data, encoding: .utf8)
    else {
      throw PlainError("Keychain read failed (\(code)).")
    }
    return value
  }

  static func write(_ value: String, account: String) throws {
    guard !value.isEmpty else { throw PlainError("Enter a credential first.") }
    let item = query(account)
    let attributes: [String: Any] = [
      kSecValueData as String: Data(value.utf8),
      kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
    ]
    var code = SecItemUpdate(item as CFDictionary, attributes as CFDictionary)
    if code == errSecItemNotFound {
      code = SecItemAdd(item.merging(attributes) { _, new in new } as CFDictionary, nil)
    }
    guard code == errSecSuccess, try read(account: account) == value else {
      throw PlainError("Could not verify the saved credential (\(code)).")
    }
  }

  static func remove(account: String) throws {
    let code = SecItemDelete(query(account) as CFDictionary)
    guard code == errSecSuccess || code == errSecItemNotFound else {
      throw PlainError("Keychain removal failed (\(code)).")
    }
  }
}
