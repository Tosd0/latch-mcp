import LockCore
import ManagedSettings
import ManagedSettingsUI
import UIKit

/// 被挡住的 App 上那块遮罩：标题「微信 先别开～」，副标题是「锁到 21:00」和那句文案。
/// 系统在显示遮罩时调这里，所以每次都现读 App Group 里的状态和默认文案。
final class Shield: ShieldConfigurationDataSource {
  override func configuration(shielding application: Application) -> ShieldConfiguration {
    make(application)
  }

  // 锁定用的是 `.all` 分类，系统走的是带分类的这个入口。
  override func configuration(shielding application: Application, in category: ActivityCategory) -> ShieldConfiguration {
    make(application)
  }

  private func make(_ application: Application) -> ShieldConfiguration {
    let state = AppGroup.loadState()
    let subtitle = [state.summary(at: Date()), state.message(fallback: AppGroup.loadMessage())]
      .compactMap { $0 }.joined(separator: "\n")
    return ShieldConfiguration(
      title: .init(text: "\(application.localizedDisplayName ?? "这个 App") 先别开～", color: .label),
      subtitle: .init(text: subtitle, color: .secondaryLabel))
  }
}
