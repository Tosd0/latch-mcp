import FamilyControls
import Foundation
import LockCore

/// App 和各扩展共享的文件。用文件而不用 App Group 的 UserDefaults：有报告说 iOS 26 上扩展写入的 UserDefaults 会丢。
enum AppGroup {
  // 必须和 project.yml 里各 target 的 application-groups 一致。
  static let id = "group.cc.yukine.latch"

  private static var dir: URL {
    FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id)!
  }
  private static var stateFile: URL { dir.appending(path: "state.json") }
  private static var presetsFile: URL { dir.appending(path: "presets.json") }
  /// 只有一组白名单时的旧文件，还没有 presets.json 时读它当第一组。
  private static var whitelistFile: URL { dir.appending(path: "whitelist.json") }
  private static var messageFile: URL { dir.appending(path: "message.txt") }
  private static var historyFile: URL { dir.appending(path: "history.json") }
  private static var historyClearedFile: URL { dir.appending(path: "history-cleared-at.txt") }

  static func loadState() -> LockState {
    (try? LockState.decode(Data(contentsOf: stateFile))) ?? .empty
  }

  static func saveState(_ state: LockState) {
    do { try state.encoded().write(to: stateFile, options: .atomic) } catch { print("保存状态失败：\(error)") }
  }

  /// 白名单预设。还没存过时，用旧的单份白名单（没有就是空的）当第一组。
  static func loadPresets() -> Presets {
    if let presets = try? JSONDecoder().decode(Presets.self, from: Data(contentsOf: presetsFile)), !presets.items.isEmpty {
      return presets
    }
    let old = (try? JSONDecoder().decode(FamilyActivitySelection.self, from: Data(contentsOf: whitelistFile)))
      ?? FamilyActivitySelection()
    return Presets(items: [Preset(name: String(localized: "Default"), selection: old)])
  }

  static func savePresets(_ presets: Presets) {
    do { try JSONEncoder().encode(presets).write(to: presetsFile, options: .atomic) } catch { print("保存白名单预设失败：\(error)") }
  }

  /// 锁定时遮罩上的默认文案，在 App 里设置；AI 加锁时写了备注就显示备注。
  static func loadMessage() -> String {
    (try? String(contentsOf: messageFile, encoding: .utf8)) ?? ""
  }

  static func saveMessage(_ text: String) {
    do { try Data(text.utf8).write(to: messageFile, options: .atomic) } catch { print("保存默认文案失败：\(error)") }
  }

  /// 本地历史，按时间升序。
  static func loadHistory() -> [LogEntry] {
    (try? LogEntry.decodeList(Data(contentsOf: historyFile))) ?? []
  }

  /// 先读出已有的、合并去重再整体写回。App 和通知扩展同时写最多丢一条，下次拉状态会补回来。
  /// 清空时刻之前的记录不收：拉状态会带回最近 24 小时的，晚到的推送也可能是清空前的。
  static func mergeHistory(_ entries: [LogEntry]) {
    let clearedAt = loadHistoryClearedAt()
    let entries = entries.filter { $0.at > clearedAt }
    guard !entries.isEmpty else { return }
    saveHistory(LogEntry.merge(loadHistory(), entries))
  }

  /// 清空本地历史并记下清空的时刻。时刻放在 App Group 里，通知扩展合并时也能读到。
  static func clearHistory() {
    let now = String(Date.now.timeIntervalSince1970)
    do { try Data(now.utf8).write(to: historyClearedFile, options: .atomic) } catch { print("保存清空时刻失败：\(error)") }
    saveHistory([])
  }

  private static func loadHistoryClearedAt() -> Date {
    let text = try? String(contentsOf: historyClearedFile, encoding: .utf8)
    return text.flatMap(TimeInterval.init).map { Date(timeIntervalSince1970: $0) } ?? .distantPast
  }

  private static func saveHistory(_ entries: [LogEntry]) {
    do { try LogEntry.encodeList(entries).write(to: historyFile, options: .atomic) } catch {
      print("保存历史失败：\(error)")
    }
  }
}
