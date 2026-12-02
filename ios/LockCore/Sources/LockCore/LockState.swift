import Foundation

/// 中枢下发的锁机状态，字段和中枢 `hub/src/state.ts` 的 State 一一对应。
public struct LockState: Codable, Equatable, Sendable {
  public struct Lock: Codable, Equatable, Sendable {
    public var from: Date
    public var until: Date
    public var note: String?
    public init(from: Date, until: Date, note: String? = nil) {
      self.from = from
      self.until = until
      self.note = note
    }
  }

  public struct Pause: Codable, Equatable, Sendable {
    public var until: Date
    public var reason: String
    public init(until: Date, reason: String) {
      self.until = until
      self.reason = reason
    }
  }

  public var version: Int
  public var lock: Lock?
  public var pause: Pause?
  public var allowedSites: [String]

  enum CodingKeys: String, CodingKey {
    case version, lock, allowedSites
    case pause = "break"  // break 是 Swift 关键字
  }

  public init(version: Int, lock: Lock? = nil, pause: Pause? = nil, allowedSites: [String] = []) {
    self.version = version
    self.lock = lock
    self.pause = pause
    self.allowedSites = allowedSites
  }

  public static let empty = LockState(version: 0)

  /// 当前是否锁定：在 [from, until) 之内，且不在通融时间内。和中枢的 isLocked 是同一条规则。
  public func isLocked(at now: Date) -> Bool {
    guard let lock, lock.from <= now, now < lock.until else { return false }
    return !(pause.map { now < $0.until } ?? false)
  }

  /// 之后锁定状态可能变化的时刻（锁定开始、通融结束、锁定结束），去重、升序。
  public func upcomingChanges(after now: Date) -> [Date] {
    Set([lock?.from, pause?.until, lock?.until].compactMap { $0 }).filter { $0 > now }.sorted()
  }
}

// MARK: - 定时

extension LockState {
  /// 系统要求一个定时时间段至少 15 分钟。
  public static let minimumWindow: TimeInterval = 15 * 60

  /// 为时刻 `t` 登记的时间段：以 `t` 结束、长 15 分钟，到点靠「时间段结束」回调重算。
  /// 起点早于现在也可以，这样 5 分钟的通融也能准时结束；起点离现在太近不可靠，挪到现在之前 1 分钟。
  /// 结束点至少留到现在之后 1 分钟，免得还没登记完就已经过点。
  public static func monitoringWindow(endingAt t: Date, now: Date) -> DateInterval {
    let end = max(t, now.addingTimeInterval(60))
    var start = end.addingTimeInterval(-minimumWindow)
    if abs(start.timeIntervalSince(now)) < 60 { start = now.addingTimeInterval(-60) }
    return DateInterval(start: start, end: end)
  }

  /// 定时的名字带上时刻本身，这样只需对比名字就知道哪些定时要增删。
  public static func activityName(for t: Date) -> String {
    "at-\(Int(t.timeIntervalSince1970))"
  }
}

// MARK: - JSON

extension LockState {
  // 中枢用 JS 的 toISOString()，带毫秒，例如 2026-11-28T16:00:00.000Z。
  private static let withMillis = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
  private static let plain = Date.ISO8601FormatStyle()

  public static func decode(_ data: Data) throws -> LockState {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .custom { decoder in
      let text = try decoder.singleValueContainer().decode(String.self)
      if let date = (try? withMillis.parse(text)) ?? (try? plain.parse(text)) { return date }
      throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "时间格式不对：\(text)"))
    }
    return try decoder.decode(LockState.self, from: data)
  }

  public func encoded() throws -> Data {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .custom { date, encoder in
      var container = encoder.singleValueContainer()
      try container.encode(Self.withMillis.format(date))
    }
    return try encoder.encode(self)
  }
}

// MARK: - 网站与文案

extension LockState {
  /// 网站是否放行：命中白名单域名本身或它的子域名；localhost 一直放行。
  public func allows(host: String) -> Bool {
    let host = host.lowercased()
    return (allowedSites + ["localhost"]).contains { host == $0 || host.hasSuffix("." + $0) }
  }

  /// 遮罩和提示里那句话：Claude 加锁时写的备注优先，没写就用本机设的默认文案；都是空的返回 nil。
  public func message(fallback: String) -> String? {
    let text = (lock?.note ?? fallback).trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? nil : text
  }

  /// 给人看的当前状态，例如「锁到 21:00」「通融到 20:15，之后锁到 21:00」「自由」。
  public func summary(at now: Date) -> String {
    func time(_ date: Date) -> String {
      Calendar.current.isDate(date, inSameDayAs: now)
        ? date.formatted(date: .omitted, time: .shortened)
        : date.formatted(.dateTime.month().day().hour().minute())
    }
    guard let lock, now < lock.until else { return "自由" }
    if now < lock.from { return "\(time(lock.from)) 开始锁" }
    if let pause, now < pause.until { return "通融到 \(time(pause.until))，之后锁到 \(time(lock.until))" }
    return "锁到 \(time(lock.until))"
  }
}
