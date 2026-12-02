import DeviceActivity

/// App 没在运行时，到点由系统唤醒这里重算。
final class Monitor: DeviceActivityMonitor {
  override func intervalDidEnd(for activity: DeviceActivityName) {
    super.intervalDidEnd(for: activity)
    Sync.run()
  }
}
