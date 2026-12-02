import Foundation
import LockCore
import UserNotifications

/// 中枢每次改状态都发一条可见通知，`state` 字段里带着完整状态，`log` 是这次变化对应的那条记录。
/// 直接用通知里的内容，不再联网：少一次请求就少一个失败点。
final class NotificationService: UNNotificationServiceExtension {
  override func didReceive(
    _ request: UNNotificationRequest,
    withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
  ) {
    let info = request.content.userInfo
    // 记录先写：状态可能因为版本不新被跳过，记录照样要进历史。
    if let raw = info["log"],
      let data = try? JSONSerialization.data(withJSONObject: raw),
      let entry = LogEntry.decode(data)
    {
      AppGroup.mergeHistory([entry])
    }
    if let raw = info["state"],
      let data = try? JSONSerialization.data(withJSONObject: raw),
      let state = try? LockState.decode(data)
    {
      Sync.run(incoming: state)
    }
    contentHandler(request.content)
  }
}
