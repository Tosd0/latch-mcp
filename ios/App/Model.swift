import FamilyControls
import Foundation
import LockCore
import Observation
import UIKit
import UserNotifications

@MainActor @Observable
final class Model {
  static let shared = Model()

  private(set) var state = AppGroup.loadState()
  private(set) var lastSync = UserDefaults.standard.object(forKey: "lastSync") as? Date
  private(set) var syncError: String?
  var whitelist = AppGroup.loadWhitelist()
  var pickingApps = false
  var message = AppGroup.loadMessage() {
    didSet { AppGroup.saveMessage(message) }
  }

  /// 推送地址存起来，每次登记设备都带上，免得拿到新地址之前的那次登记把旧地址冲掉。
  var pushToken: String? = UserDefaults.standard.string(forKey: "pushToken") {
    didSet {
      UserDefaults.standard.set(pushToken, forKey: "pushToken")
      Task { await registerDevice() }
    }
  }

  /// 首次打开：Screen Time 授权 → 通知权限 → 选白名单 App。已经授权过的话这些调用都会直接返回。
  func setUp() async {
    do {
      try await AuthorizationCenter.shared.requestAuthorization(for: .individual)
    } catch {
      syncError = "Screen Time 授权失败：\(error.localizedDescription)"
      return
    }
    _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    UIApplication.shared.registerForRemoteNotifications()
    if whitelist.applicationTokens.isEmpty { pickingApps = true }
  }

  /// 从中枢拉最新状态并落实；拉不到就按本地已存的状态重算。
  func refresh() async {
    do {
      Sync.run(incoming: try await Hub.fetchState(), requireNewer: false)
      lastSync = .now
      UserDefaults.standard.set(lastSync, forKey: "lastSync")
      syncError = nil
    } catch {
      Sync.run()
      syncError = "同步失败：\(error.localizedDescription)"
    }
    state = AppGroup.loadState()
    await registerDevice()
  }

  /// 通知扩展改了本地状态后，App 在前台时用这个刷新界面。
  func reloadLocal() { state = AppGroup.loadState() }

  func saveWhitelist() {
    AppGroup.saveWhitelist(whitelist)
    Sync.run()
  }

  private func registerDevice() async {
    do { try await Hub.registerDevice(pushToken: pushToken) } catch { print("登记设备失败：\(error)") }
  }
}
