import Foundation
import Security

/// 两把钥匙存在系统钥匙串里，只有 App 本体用（扩展不联网）。
/// 用 ThisDeviceOnly：换手机不随备份迁移，新手机重新注册，和「一台手机一个身份」一致。
enum Keychain {
  private static let service = "cc.yukine.latch"

  /// 没有这一项返回 nil；其他错误（比如开机后还没解锁过）抛出，调用方不能把它当成没有钥匙。
  static func get(_ account: String) throws -> String? {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecReturnData as String: true,
    ]
    var result: AnyObject?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = result as? Data else {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }
    return String(data: data, encoding: .utf8)
  }

  static func set(_ value: String?, for account: String) {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
    SecItemDelete(query as CFDictionary)
    guard let value else { return }
    var item = query
    item[kSecValueData as String] = Data(value.utf8)
    item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    let status = SecItemAdd(item as CFDictionary, nil)
    if status != errSecSuccess { print("写钥匙串失败：\(status)") }
  }
}
