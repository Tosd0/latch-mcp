import FamilyControls
import Foundation
import LockCore

/// App 和两个扩展共享的文件。用文件而不用 App Group 的 UserDefaults：有报告说 iOS 26 上扩展写入的 UserDefaults 会丢。
enum AppGroup {
  // 必须和 project.yml 里三个 target 的 application-groups 一致。
  static let id = "group.cc.yukine.latch"

  private static var dir: URL {
    FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id)!
  }
  private static var stateFile: URL { dir.appending(path: "state.json") }
  private static var whitelistFile: URL { dir.appending(path: "whitelist.json") }
  private static var messageFile: URL { dir.appending(path: "message.txt") }

  static func loadState() -> LockState {
    (try? LockState.decode(Data(contentsOf: stateFile))) ?? .empty
  }

  static func saveState(_ state: LockState) {
    do { try state.encoded().write(to: stateFile, options: .atomic) } catch { print("保存状态失败：\(error)") }
  }

  /// 用户在系统选择器里勾的白名单 App。令牌是不透明的，只有本机能用，所以不经过中枢。
  static func loadWhitelist() -> FamilyActivitySelection {
    (try? JSONDecoder().decode(FamilyActivitySelection.self, from: Data(contentsOf: whitelistFile)))
      ?? FamilyActivitySelection()
  }

  /// 锁定时遮罩上的默认文案，在 App 里设置；Claude 加锁时写了备注就显示备注。
  static func loadMessage() -> String {
    (try? String(contentsOf: messageFile, encoding: .utf8)) ?? ""
  }

  static func saveMessage(_ text: String) {
    do { try Data(text.utf8).write(to: messageFile, options: .atomic) } catch { print("保存默认文案失败：\(error)") }
  }

  static func saveWhitelist(_ selection: FamilyActivitySelection) {
    do { try JSONEncoder().encode(selection).write(to: whitelistFile, options: .atomic) } catch {
      print("保存白名单失败：\(error)")
    }
  }
}
