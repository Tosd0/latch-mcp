import Combine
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
  private(set) var history = AppGroup.loadHistory()
  private(set) var syncError: String?
  // 读出错先当没有，真正要用时 ensureKeys 会再读一次，出错就报同步失败。
  private(set) var aiKey = try? Keychain.get("aiKey")
  private var appKey = try? Keychain.get("appKey")
  var presets = AppGroup.loadPresets()
  /// 正在系统选择器里编辑哪一组白名单；nil 表示选择器没开。
  var editingPresetID: UUID?
  var message = AppGroup.loadMessage() {
    didSet { AppGroup.saveMessage(message) }
  }

  private(set) var screenTimeApproved = AuthorizationCenter.shared.authorizationStatus == .approved
  private(set) var notificationStatus = UNAuthorizationStatus.notDetermined
  var notificationsAllowed: Bool { [.authorized, .provisional, .ephemeral].contains(notificationStatus) }
  var isReady: Bool { screenTimeApproved && notificationsAllowed && presets.items.contains { !$0.selection.applicationTokens.isEmpty } }

  /// 推送地址存起来，每次登记设备都带上，免得拿到新地址之前的那次登记把旧地址冲掉。
  var pushToken: String? = UserDefaults.standard.string(forKey: "pushToken") {
    didSet {
      UserDefaults.standard.set(pushToken, forKey: "pushToken")
      Task { await registerDevice() }
    }
  }

  @ObservationIgnored private var refreshing: Task<Void, Never>?
  @ObservationIgnored private var authObserver: AnyCancellable?

  private init() {
    // 刚启动时授权状态可能还没读出来，跟着系统的发布者更新。
    authObserver = AuthorizationCenter.shared.$authorizationStatus
      .receive(on: DispatchQueue.main)
      .sink { [weak self] status in self?.screenTimeApproved = status == .approved }
  }

  // MARK: - 同步

  /// 从中枢拉最新状态和记录并落实；拉不到就按本地已存的状态重算。回到前台和下拉刷新都走这里，同一时间只跑一次。
  func refresh() async {
    if let refreshing { return await refreshing.value }
    let task = Task { await performRefresh() }
    refreshing = task
    await task.value
    refreshing = nil
  }

  private func performRefresh() async {
    await checkNotifications()
    do {
      do {
        try await pull()
      } catch is Hub.UnknownKey {
        // 中枢会删掉 90 天没联系的用户，旧钥匙从此 404：当作新用户重新注册。
        setKeys(nil)
        try await pull()
      }
      syncError = nil
    } catch {
      Sync.run()
      syncError = error.localizedDescription
    }
    reloadLocal()
  }

  private func pull() async throws {
    let appKey = try await ensureKeys()
    let (incoming, log) = try await Hub.fetchState(appKey: appKey)
    Sync.run(incoming: incoming)
    AppGroup.mergeHistory(log)
    await registerDevice()
  }

  /// 首次打开时自动注册，不需要用户做什么。
  private func ensureKeys() async throws -> String {
    if let appKey { return appKey }
    // 只有钥匙串里确实没有才注册新用户；读出错就抛出去，不然 AI 里填的地址会悄悄失效。
    if let stored = try Keychain.get("appKey") {
      appKey = stored
      aiKey = try Keychain.get("aiKey")
      return stored
    }
    let keys = try await Hub.register()
    // 新用户的版本号从 0 开始，本地存的旧状态（被清掉的旧用户、或者覆盖安装前的版本）版本号可能更高，
    // 不清回 0 的话，新用户的状态和推送都会因为「版本号不新」被跳过，手机永远锁不上。
    AppGroup.saveState(.empty)
    setKeys(keys)
    return keys.appKey
  }

  private func setKeys(_ keys: Hub.Keys?) {
    appKey = keys?.appKey
    aiKey = keys?.aiKey
    Keychain.set(appKey, for: "appKey")
    Keychain.set(aiKey, for: "aiKey")
  }

  private func registerDevice() async {
    guard let appKey else { return }
    do { try await Hub.registerDevice(appKey: appKey, pushToken: pushToken, presets: presets) } catch { print("登记设备失败：\(error)") }
  }

  /// 通知扩展改了本地文件后，App 在前台时用这个刷新界面。
  func reloadLocal() {
    state = AppGroup.loadState()
    history = AppGroup.loadHistory()
  }

  // MARK: - 准备清单

  func requestScreenTime() async {
    do {
      try await AuthorizationCenter.shared.requestAuthorization(for: .individual)
      Sync.run()
    } catch {
      syncError = error.localizedDescription
    }
  }

  /// 第一次问系统要权限；被拒过就只能去系统设置里开。
  func requestNotifications() async {
    if notificationStatus == .notDetermined {
      _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
      UIApplication.shared.registerForRemoteNotifications()
    } else if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
      await UIApplication.shared.open(url)
    }
    await checkNotifications()
  }

  private func checkNotifications() async {
    notificationStatus = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
  }

  // MARK: - 白名单预设

  /// 选择器绑定的是正在编辑的那组。
  var editingSelection: FamilyActivitySelection {
    get { (presets.items.first { $0.id == editingPresetID }?.selection ?? .allowList()).expandingCategories() }
    set {
      guard let i = presets.items.firstIndex(where: { $0.id == editingPresetID }) else { return }
      presets.items[i].selection = newValue
    }
  }

  /// 存盘、按新白名单重算遮罩，再把名字报给中枢，AI 加锁时才能按名字挑。
  /// 选择器开着时每勾一下都会改 presets，所以不放在 didSet 里，等选择器关了再存。
  func savePresets() {
    AppGroup.savePresets(presets)
    Sync.run()
    Task { await registerDevice() }
  }

  /// 这次锁定（包括还没开始的）用的那组。加锁时就定下了，锁定结束前不能编辑、改名、删除，
  /// 不然往这组里加 App 就等于把锁绕开了。
  var lockedPresetID: UUID? {
    guard let id = state.lock?.preset, state.phase(at: .now) != .free else { return nil }
    return presets.items.first { $0.id.uuidString == id }?.id
  }

  func editPreset(_ id: UUID) {
    guard id != lockedPresetID else { return }
    editingPresetID = id
  }

  /// 新建一组并直接打开选择器。名字不合规（空的、重名）时什么都不做，返回 false。
  @discardableResult
  func addPreset(named raw: String) -> Bool {
    guard presets.items.count < PresetRules.maxCount,
      let name = PresetRules.clean(raw, taken: presets.items.map(\.name))
    else { return false }
    let preset = Preset(name: name)
    presets.items.append(preset)
    savePresets()
    editingPresetID = preset.id
    return true
  }

  @discardableResult
  func renamePreset(_ id: UUID, to raw: String) -> Bool {
    guard id != lockedPresetID, let i = presets.items.firstIndex(where: { $0.id == id }),
      let name = PresetRules.clean(raw, taken: presets.items.filter { $0.id != id }.map(\.name))
    else { return false }
    presets.items[i].name = name
    savePresets()
    return true
  }

  /// 最后一组不能删。
  func deletePreset(_ id: UUID) {
    guard presets.items.count > 1, id != lockedPresetID else { return }
    presets.items.removeAll { $0.id == id }
    savePresets()
  }

  // MARK: - 设置

  /// 换一把 AI 钥匙，旧的立即失效。
  func resetAIKey() async throws {
    let newKey = try await Hub.resetAIKey(appKey: ensureKeys())
    aiKey = newKey
    Keychain.set(newKey, for: "aiKey")
  }

  /// 清空本地历史。清空前的记录之后不会再被拉状态或推送补回来。
  func clearHistory() {
    AppGroup.clearHistory()
    history = []
  }
}
