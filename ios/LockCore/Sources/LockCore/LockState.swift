import Foundation

/// 中枢下发的锁机状态，和 `/api/state` 返回、推送里 `state` 的字段一一对应。
public struct LockState: Codable, Equatable, Sendable {
  public struct Lock: Codable, Equatable, Sendable {
    public var from: Date
    /// nil 表示不限时：一直锁到 AI 结束锁定。
    public var until: Date?
    public var note: String?
    /// 这次锁定用的白名单预设的 id（加锁时定下）；nil 表示用用户在 App 里选中的那组。
    public var preset: String?
    public init(from: Date, until: Date?, note: String? = nil, preset: String? = nil) {
      self.from = from
      self.until = until
      self.note = note
      self.preset = preset
    }

    /// 是否已经过了结束时间；不限时的锁定永远不会自己结束。
    public func hasEnded(at now: Date) -> Bool {
      until.map { now >= $0 } ?? false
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
  /// 通用的网站白名单：没有单独设过网站的预设用它。
  public var allowedSites: [String]
  /// 按预设 id 单独设的网站白名单。旧中枢没有这个字段。
  public var presetSites: [String: [String]]?

  enum CodingKeys: String, CodingKey {
    case version, lock, allowedSites, presetSites
    case pause = "break"  // break 是 Swift 关键字
  }

  public init(
    version: Int, lock: Lock? = nil, pause: Pause? = nil, allowedSites: [String] = [],
    presetSites: [String: [String]]? = nil
  ) {
    self.version = version
    self.lock = lock
    self.pause = pause
    self.allowedSites = allowedSites
    self.presetSites = presetSites
  }

  /// 某组预设放行的网站：单独设过就用它自己的，没设过用通用的。
  public func sites(forPreset id: String) -> [String] {
    presetSites?[id] ?? allowedSites
  }

  public static let empty = LockState(version: 0)

  /// 当前是否锁定：在 [from, until) 之内，且不在通融时间内。和中枢的 isLocked 是同一条规则。
  public func isLocked(at now: Date) -> Bool {
    guard let lock, lock.from <= now, !lock.hasEnded(at: now) else { return false }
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
  /// 也带上时区偏移：登记用的日期分量不带时区，换时区后系统按新时区解读会错位，名字变了才会停掉旧的重建。
  public static func activityName(for t: Date, timeZone: TimeZone = .current) -> String {
    "at-\(Int(t.timeIntervalSince1970))-\(timeZone.secondsFromGMT(for: t))"
  }
}

// MARK: - JSON

/// 中枢的时间格式。中枢用 JS 的 toISOString()，带毫秒，例如 2026-11-28T16:00:00.000Z。
enum HubJSON {
  private static let withMillis = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
  private static let plain = Date.ISO8601FormatStyle()

  /// 四舍五入到整毫秒。
  static func millis(_ date: Date) -> Int {
    Int((date.timeIntervalSince1970 * 1000).rounded())
  }

  static var decoder: JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .custom { decoder in
      let text = try decoder.singleValueContainer().decode(String.self)
      if let date = (try? withMillis.parse(text)) ?? (try? plain.parse(text)) { return date }
      throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "时间格式不对：\(text)"))
    }
    return decoder
  }

  static var encoder: JSONEncoder {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .custom { date, encoder in
      // 自带的毫秒格式会截断，中枢给的 .083 读进来再写回成了 .082，所以秒用自带格式、毫秒自己按四舍五入拼。
      let total = millis(date)
      let seconds = (Double(total) / 1000).rounded(.down)
      let text = plain.format(Date(timeIntervalSince1970: seconds)).dropLast()  // 去掉结尾的 Z
      var container = encoder.singleValueContainer()
      try container.encode(text + String(format: ".%03dZ", total - Int(seconds) * 1000))
    }
    return encoder
  }
}

extension LockState {
  public static func decode(_ data: Data) throws -> LockState {
    try HubJSON.decoder.decode(LockState.self, from: data)
  }

  public func encoded() throws -> Data {
    try HubJSON.encoder.encode(self)
  }
}

// MARK: - 网站与文案

extension LockState {
  /// 网站是否放行：命中白名单域名本身或它的子域名；localhost 一直放行。
  public func allows(host: String) -> Bool {
    let host = host.lowercased()
    return (allowedSites + ["localhost"]).contains { host == $0 || host.hasSuffix("." + $0) }
  }

  /// 遮罩和提示里那句话：AI 加锁时写的备注优先，没写就用本机设的默认文案；都是空的返回 nil。
  public func message(fallback: String) -> String? {
    let text = (lock?.note ?? fallback).trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? nil : text
  }

  /// 当前处在哪个阶段。只给结构化结果，文字由 App 和遮罩扩展按系统语言拼。
  /// 结束时间为 nil 的是不限时的锁定。
  public enum Phase: Equatable, Sendable {
    case free
    case scheduled(from: Date, until: Date?)
    case paused(until: Date, lockUntil: Date?)
    case locked(since: Date, until: Date?)
  }

  public func phase(at now: Date) -> Phase {
    guard let lock, !lock.hasEnded(at: now) else { return .free }
    if now < lock.from { return .scheduled(from: lock.from, until: lock.until) }
    if let pause, now < pause.until { return .paused(until: pause.until, lockUntil: lock.until) }
    return .locked(since: lock.from, until: lock.until)
  }
}
