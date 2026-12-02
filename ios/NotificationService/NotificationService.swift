import LockCore
import UserNotifications

/// 中枢每次改状态都发一条可见通知，`state` 字段里带着完整状态。
/// 直接用通知里的状态，不再联网：少一次请求就少一个失败点。
final class NotificationService: UNNotificationServiceExtension {
  override func didReceive(
    _ request: UNNotificationRequest,
    withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
  ) {
    if let raw = request.content.userInfo["state"],
      let data = try? JSONSerialization.data(withJSONObject: raw),
      let state = try? LockState.decode(data)
    {
      Sync.run(incoming: state)
    }
    contentHandler(request.content)
  }
}
