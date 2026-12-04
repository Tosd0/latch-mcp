import Foundation

/// 白名单预设的名字规则，和中枢 `/api/device` 的校验一致：名字不合规的话整次登记设备会被拒，推送也跟着失效。
public enum PresetRules {
  public static let maxCount = 20
  /// 按 Unicode 码位算（中枢那边用 JS 的 `[...s].length`），不按字符算：一个组合 emoji 是一个字符、好几个码位。
  public static let maxNameLength = 30

  /// 整理用户输入的名字：去掉首尾空白、截到上限。空的或和 `taken` 重名时返回 nil。
  public static func clean(_ raw: String, taken: [String]) -> String? {
    var name = ""
    for character in raw.trimmingCharacters(in: .whitespacesAndNewlines) {
      guard name.unicodeScalars.count + character.unicodeScalars.count <= maxNameLength else { break }
      name.append(character)
    }
    // 截断处可能正好是空格
    name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty || taken.contains(name) ? nil : name
  }
}
