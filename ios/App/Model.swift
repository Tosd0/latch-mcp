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
        forgetKeys()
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
    try adoptSharedKeys()
    let appKey = try await ensureKeys()
    let pulled = try await Hub.fetchState(appKey: appKey)
    Sync.run(incoming: pulled.state)
    AppGroup.mergeHistory(pulled.log)
    adoptPresets(pulled.presets)
    shareKeysIfNeeded(aiConnected: pulled.aiConnected)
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

  // MARK: - 多台设备共用钥匙

  // 同一个 Apple ID 的设备通过 iCloud 钥匙串共用一对钥匙，也就是同一个用户：中枢给每台设备推送，一起锁、一起解。
  // 两把钥匙打成一项存，免得同步时一把先到、一把后到。

  private static let sharedKeysAccount = "sharedKeys"

  private static func loadSharedKeys() throws -> Hub.Keys? {
    try Keychain.get(sharedKeysAccount, synced: true).flatMap { try? JSONDecoder().decode(Hub.Keys.self, from: Data($0.utf8)) }
  }

  private static func saveSharedKeys(_ keys: Hub.Keys?) {
    let text = keys.flatMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) }
    Keychain.set(text, for: sharedKeysAccount, synced: true)
  }

  /// iCloud 钥匙串里的钥匙和本机正在用的不一样时，换成它（另一台设备共用出来的，或者在那边重置过 AI 钥匙）。
  private func adoptSharedKeys() throws {
    guard let shared = try Self.loadSharedKeys() else { return }
    // 和钥匙串里本机那份比，不和内存里的比：内存里的可能是启动时没读出来的 nil。
    let current = try Keychain.get("appKey")
    let currentAI = try Keychain.get("aiKey")
    guard shared.appKey != current || shared.aiKey != currentAI else { return }
    if shared.appKey != current {
      // 换了用户：本地状态的版本号是原来那个用户的，不清回 0 会挡住新用户的状态（同注册新用户）。
      AppGroup.saveState(.empty)
      // 没报上去的预设修改是给原来那个用户的，不能拿去盖掉新用户的名单。
      UserDefaults.standard.set(false, forKey: Self.presetsUnsyncedKey)
    }
    setKeys(shared)
  }

  /// AI 用这把钥匙连过中枢之后，才把它放进 iCloud 钥匙串给别的设备用，而且只在那里还没有钥匙时放。
  /// 两台设备可能在 iCloud 同步到之前各自注册了一个用户，两份钥匙互相覆盖时被换掉的一方就丢了它的用户。
  /// AI 还没连过的用户丢了不要紧；已经填进 AI 的要是被换掉，AI 那边会悄悄失效。
  private func shareKeysIfNeeded(aiConnected: Bool) {
    guard aiConnected, let appKey, let aiKey else { return }
    do {
      guard try Self.loadSharedKeys() == nil else { return }
    } catch {
      return  // 读不出来不等于没有，别盖掉
    }
    Self.saveSharedKeys(Hub.Keys(appKey: appKey, aiKey: aiKey))
  }

  /// 中枢不认识这把钥匙了。iCloud 里那份如果也是它，一起删掉，别的设备不会再换过来。
  private func forgetKeys() {
    if let shared = try? Self.loadSharedKeys(), shared.appKey == appKey { Self.saveSharedKeys(nil) }
    setKeys(nil)
  }

  /// 这台设备在中枢上的 id：第一次用时随机生成，删掉 App 重装会换一个。中枢靠它区分同一个用户的几台设备。
  private static let deviceID: String = {
    if let id = UserDefaults.standard.string(forKey: "deviceID") { return id }
    let id = UUID().uuidString
    UserDefaults.standard.set(id, forKey: "deviceID")
    return id
  }()

  private func registerDevice() async {
    guard let appKey else { return }
    // 预设名单只在本机改过时才报，免得一台刚装好、还是默认名单的设备把别的设备上的名单盖掉。
    let unsynced = UserDefaults.standard.bool(forKey: Self.presetsUnsyncedKey) ? presetNames : nil
    do {
      try await Hub.registerDevice(
        appKey: appKey, deviceID: Self.deviceID, model: UIDevice.current.model,
        pushToken: pushToken, presets: unsynced)
      // 发请求期间又改过的，留到下一次报。
      if let unsynced, unsynced == presetNames { UserDefaults.standard.set(false, forKey: Self.presetsUnsyncedKey) }
    } catch {
      print("登记设备失败：\(error)")
    }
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
    UserDefaults.standard.set(true, forKey: Self.presetsUnsyncedKey)
    Sync.run()
    Task { await registerDevice() }
  }

  /// 本机改过预设名单、还没报给中枢。
  private static let presetsUnsyncedKey = "presetsUnsynced"

  private var presetNames: [Hub.PresetName] { presets.items.map { Hub.PresetName(id: $0.id, name: $0.name) } }

  /// 预设名单（id 和名字）所有设备共用，以中枢上的为准：别的设备新建、改名、删掉的组同步过来。
  /// 每组选了哪些 App 只存在本机，按 id 留着；按 id 对不上时认同名的那组（两台设备各自的「默认」）。
  /// 新同步来的组在这台设备上是空的，要在这里再选一次。
  private func adoptPresets(_ remote: [Hub.PresetName]) {
    if remote.isEmpty {
      // 中枢上还没有名单（新用户、旧中枢）：报本机的。
      UserDefaults.standard.set(true, forKey: Self.presetsUnsyncedKey)
      return
    }
    // 本机有还没报上去的修改时先不收，这次登记设备会把本机的报上去。
    guard !UserDefaults.standard.bool(forKey: Self.presetsUnsyncedKey), remote != presetNames else { return }
    presets.items = remote.map { item in
      var preset = presets.items.first { $0.id == item.id } ?? presets.items.first { $0.name == item.name }
        ?? Preset(name: item.name)
      preset.id = item.id
      preset.name = item.name
      return preset
    }
    AppGroup.savePresets(presets)
    Sync.run()
  }

  /// 这次锁定（包括还没开始的）用的那组在这台设备上一个 App 都没选，或者这台设备上还没有那组。
  /// 这时遮罩一个 App 都不放行（见 Sync），首页要提醒。
  func lockPresetHasNoApps(at now: Date) -> Bool {
    guard state.phase(at: now) != .free else { return false }
    return presets.preset(id: state.lock?.preset)?.selection.applicationTokens.isEmpty ?? true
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
    let appKey = try await ensureKeys()
    let newKey = try await Hub.resetAIKey(appKey: appKey)
    aiKey = newKey
    Keychain.set(newKey, for: "aiKey")
    // 钥匙已经和别的设备共用的话，iCloud 里那份也换掉，别的设备下次刷新时跟着换。
    if let shared = try? Self.loadSharedKeys(), shared.appKey == appKey {
      Self.saveSharedKeys(Hub.Keys(appKey: appKey, aiKey: newKey))
    }
  }

  /// 清空本地历史。清空前的记录之后不会再被拉状态或推送补回来。
  func clearHistory() {
    AppGroup.clearHistory()
    history = []
  }
}
