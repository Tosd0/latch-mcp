import Foundation

/// 按本地历史重放出的锁定时间线，统计页用它算某段时间里锁了多久、锁了几次、通融几次。
/// 规则和中枢一致：新的锁定覆盖旧的并清掉通融，新的通融覆盖旧的，提前解锁清掉锁定和通融。
public struct LockTimeline: Sendable {
  /// 真正锁着的时间段（不含通融），截到 now。
  public private(set) var locked: [DateInterval] = []
  /// 实际用掉的通融时间段：被新锁定或提前解锁打断的只算到打断那一刻。
  public private(set) var breaks: [DateInterval] = []
  private let entries: [LogEntry]

  public struct Summary: Equatable, Sendable {
    public var lockedTime: TimeInterval = 0
    public var locks = 0
    public var breaks = 0
    public var breakTime: TimeInterval = 0
    public var earlyUnlocks = 0
  }

  /// - Parameter entries: 按时间升序的历史。
  public init(_ entries: [LogEntry], now: Date) {
    self.entries = entries
    var lock: (from: Date, until: Date?)?
    var pauseUntil: Date?
    // 相邻两条记录之间状态不变，逐段算出锁着和通融的部分。
    let events = entries.filter { $0.at < now && [.lock, .pause, .end].contains($0.kind) }
    for (i, entry) in events.enumerated() {
      let next = i + 1 < events.count ? events[i + 1].at : now
      switch entry.kind {
      case .lock: (lock, pauseUntil) = ((entry.from ?? entry.at, entry.until), nil)
      case .pause: pauseUntil = entry.until
      case .end: (lock, pauseUntil) = (nil, nil)
      default: break
      }
      guard let lock else { continue }
      let start = max(entry.at, lock.from)
      let end = min(next, lock.until ?? next)
      let lockedFrom = max(start, pauseUntil ?? start)
      if lockedFrom < end { locked.append(DateInterval(start: lockedFrom, end: end)) }
      if let pauseUntil, start < min(end, pauseUntil) { breaks.append(DateInterval(start: start, end: min(end, pauseUntil))) }
    }
  }

  public func lockedTime(in range: DateInterval) -> TimeInterval {
    Self.overlap(locked, range)
  }

  /// 次数按发生时刻落在哪段算；预约的锁定按开始时刻算。
  public func summary(in range: DateInterval) -> Summary {
    var s = Summary(lockedTime: lockedTime(in: range), breakTime: Self.overlap(breaks, range))
    for entry in entries {
      let t = entry.kind == .lock ? entry.from ?? entry.at : entry.at
      guard t >= range.start, t < range.end else { continue }
      switch entry.kind {
      case .lock: s.locks += 1
      case .pause: s.breaks += 1
      case .end: s.earlyUnlocks += 1
      default: break
      }
    }
    return s
  }

  private static func overlap(_ intervals: [DateInterval], _ range: DateInterval) -> TimeInterval {
    intervals.reduce(0) { $0 + ($1.intersection(with: range)?.duration ?? 0) }
  }
}
