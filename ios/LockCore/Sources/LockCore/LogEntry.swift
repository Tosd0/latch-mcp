import Foundation

/// 一条记录：汇报、加锁、通融、解锁、改白名单网站。中枢只留 24 小时，完整历史存在手机上。
/// `text` 是原始内容（备注、理由、汇报原文、逗号分隔的域名），显示时由 App 按 `kind` 配上本地化文字。
public struct LogEntry: Codable, Hashable, Sendable {
  public enum Kind: String, Codable, Sendable {
    case report, lock, end, sites
    case pause = "break"  // break 是 Swift 关键字
  }

  public var at: Date
  public var kind: Kind
  public var text: String
  public var until: Date?
  /// 预约锁定的开始时刻，只有开始晚于 `at` 的锁定才有；旧中枢和旧记录没有。
  public var from: Date?

  public init(at: Date, kind: Kind, text: String, until: Date? = nil, from: Date? = nil) {
    self.at = at
    self.kind = kind
    self.text = text
    self.until = until
    self.from = from
  }

  /// 同一毫秒、同一类型算同一条。中枢的时间只精确到毫秒，按毫秒比才不会被浮点误差拆成两条。
  public struct Key: Hashable, Sendable {
    let millis: Int
    let kind: Kind
  }

  public var key: Key { Key(millis: HubJSON.millis(at), kind: kind) }

  /// 把新拿到的记录并进已有的：`key` 相同算同一条（以新的为准），按时间升序。
  public static func merge(_ existing: [LogEntry], _ incoming: [LogEntry]) -> [LogEntry] {
    var byKey: [Key: LogEntry] = [:]
    for entry in existing + incoming { byKey[entry.key] = entry }
    return byKey.values.sorted { $0.at < $1.at }
  }
}

// MARK: - JSON

extension LogEntry {
  /// 解析一条记录，比如推送里的 `log` 字段。不认识的类型返回 nil。
  public static func decode(_ data: Data) -> LogEntry? {
    try? HubJSON.decoder.decode(LogEntry.self, from: data)
  }

  /// 解析记录数组，用来读本地的 history.json。
  public static func decodeList(_ data: Data) throws -> [LogEntry] {
    try HubJSON.decoder.decode([LossyEntry].self, from: data).compactMap(\.entry)
  }

  /// 从 `/api/state` 的返回里取出 `log`；没有这个字段时当作空。
  public static func decodeLog(fromStateResponse data: Data) throws -> [LogEntry] {
    struct Response: Decodable { let log: [LossyEntry]? }
    return try HubJSON.decoder.decode(Response.self, from: data).log?.compactMap(\.entry) ?? []
  }

  public static func encodeList(_ entries: [LogEntry]) throws -> Data {
    try HubJSON.encoder.encode(entries)
  }
}

/// 逐条解析、跳过认不出的：中枢以后可能加新的记录类型，不能因为一条就丢掉整份。
private struct LossyEntry: Decodable {
  let entry: LogEntry?
  init(from decoder: Decoder) throws { entry = try? LogEntry(from: decoder) }
}
