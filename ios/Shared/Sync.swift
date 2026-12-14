import DeviceActivity
import FamilyControls
import Foundation
import LockCore
import ManagedSettings

/// 通知扩展收到推送、App 回到前台、监控扩展到点回调，三个入口都调这一个函数。
/// 只按存好的状态和当前时间重算，不关心是谁触发的，所以重复调用、同时调用结果都一样。
enum Sync {
  /// - Parameter incoming: 新拿到的状态；为 nil 时只按本地已存的状态重算。
  ///   只接受版本号更新的：推送可能晚到，App 拉状态也可能和通知扩展交错，旧状态不能盖掉新的。
  static func run(incoming: LockState? = nil) {
    var state = AppGroup.loadState()
    if let incoming, incoming.version > state.version {
      state = incoming
      AppGroup.saveState(state)
    }
    // shortcut: 定时回调如果比约定时刻早一点点触发，会算成「还没到点」而漏掉这次切换；往后挪 2 秒兜住。真机上没出现过提前触发就可以去掉。
    let now = Date().addingTimeInterval(2)
    applyShield(state, now: now)
    reschedule(state, now: now)
  }

  private static func applyShield(_ state: LockState, now: Date) {
    let store = ManagedSettingsStore()
    guard state.isLocked(at: now) else {
      store.clearAllSettings()
      return
    }
    // `.all` 不作用于本 App 自己，所以不会把自己锁在外面。
    // 这台设备上没有这组（别的设备新建、还没同步过来）时一个 App 都不放行，首页会提醒去选。
    let presetID = state.lock?.preset
    let preset = AppGroup.loadPresets().preset(id: presetID)
    store.shield.applicationCategories = .all(except: preset?.selection.applicationTokens ?? [])
    // 网站白名单存在中枢上，所有设备共用，按加锁时定下的 id 取，不需要本机有这组。
    // 放行 localhost：有些 App 内部加载本地网页，不放行就会打开了却用不了。
    let siteKey = presetID ?? preset?.id.uuidString ?? ""
    let sites = Set((state.sites(forPreset: siteKey) + ["localhost"]).map { WebDomain(domain: $0) })
    store.webContent.blockedByFilter = .all(except: sites)
  }

  /// 为每个未来时刻登记一个以它结束的时间段，到点由监控扩展回调 run()。
  private static func reschedule(_ state: LockState, now: Date) {
    let center = DeviceActivityCenter()
    var wanted: [DeviceActivityName: Date] = [:]
    for t in state.upcomingChanges(after: now) {
      wanted[DeviceActivityName(LockState.activityName(for: t))] = t
    }
    // 只增删有变化的：停掉定时会立刻触发「时间段结束」回调，回调又会走到这里，全停全建会无限循环。
    let existing = Set(center.activities)
    let stale = existing.filter { wanted[$0] == nil }
    if !stale.isEmpty { center.stopMonitoring(Array(stale)) }

    let calendar = Calendar.current
    let parts: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second]
    for (name, t) in wanted where !existing.contains(name) {
      let window = LockState.monitoringWindow(endingAt: t, now: now)
      let schedule = DeviceActivitySchedule(
        intervalStart: calendar.dateComponents(parts, from: window.start),
        intervalEnd: calendar.dateComponents(parts, from: window.end),
        repeats: false)
      do { try center.startMonitoring(name, during: schedule) } catch { print("登记定时失败：\(error)") }
    }
  }
}
