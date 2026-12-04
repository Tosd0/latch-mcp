import Foundation
import LockCore

/// App 和遮罩扩展共用的状态文字，按系统语言从各自 bundle 的 Localizable.xcstrings 里取。
enum Format {
  /// 今天的时刻只写时间，别的日子带上日期。
  static func time(_ date: Date, now: Date) -> String {
    Calendar.current.isDate(date, inSameDayAs: now)
      ? date.formatted(date: .omitted, time: .shortened)
      : date.formatted(.dateTime.month().day().hour().minute())
  }

  /// 例如「锁到 21:00」「通融到 20:15，之后锁到 21:00」「自由」。不限时的锁定写开始时刻，不写结束。
  static func phase(_ state: LockState, now: Date) -> String {
    switch state.phase(at: now) {
    case .free:
      String(localized: "Free")
    case .scheduled(let from, let until?):
      String(localized: "Locks at \(time(from, now: now)), until \(time(until, now: now))")
    case .scheduled(let from, nil):
      String(localized: "Locks at \(time(from, now: now)), no end time")
    case .paused(let until, let lockUntil?):
      String(localized: "Break until \(time(until, now: now)), then locked until \(time(lockUntil, now: now))")
    case .paused(let until, nil):
      String(localized: "Break until \(time(until, now: now)), then locked again")
    case .locked(_, let until?):
      String(localized: "Locked until \(time(until, now: now))")
    case .locked(let since, nil):
      String(localized: "Locked since \(time(since, now: now)), no end time")
    }
  }
}
