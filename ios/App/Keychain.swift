import Foundation
import Security

/// 两把钥匙存在系统钥匙串里，只有 App 本体用（扩展不联网）。
/// 本机正在用的那份只留在本机（ThisDeviceOnly）；另外可以在 iCloud 钥匙串里放一份共用的（synced），
/// 同一个 Apple ID 的其他设备从那里拿到同一把钥匙，成为同一个用户，一起锁、一起解。
enum Keychain {
  private static let service = "cc.yukine.latch"

  /// 没有这一项返回 nil；其他错误（比如开机后还没解锁过）抛出，调用方不能把它当成没有钥匙。
  static func get(_ account: String, synced: Bool = false) throws -> String? {
    var query = baseQuery(account, synced: synced)
    query[kSecReturnData as String] = true
    var result: AnyObject?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = result as? Data else {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }
    return String(data: data, encoding: .utf8)
  }

  /// 写入或删除（value 为 nil）。删 iCloud 钥匙串里的项会连同其他设备上的副本一起删。
  static func set(_ value: String?, for account: String, synced: Bool = false) {
    let query = baseQuery(account, synced: synced)
    SecItemDelete(query as CFDictionary)
    guard let value else { return }
    var item = query
    item[kSecValueData as String] = Data(value.utf8)
    // 要同步的项不能用 ThisDeviceOnly 这一类。
    item[kSecAttrAccessible as String] =
      synced ? kSecAttrAccessibleAfterFirstUnlock : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    let status = SecItemAdd(item as CFDictionary, nil)
    if status != errSecSuccess { print("写钥匙串失败：\(status)") }
  }

  /// 本机的和 iCloud 的是两个不同的项：查询时不写 synced 的话系统只返回本机的。
  private static func baseQuery(_ account: String, synced: Bool) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecAttrSynchronizable as String: synced,
    ]
  }
}
