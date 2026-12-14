import Foundation
import LockCore

/// 中枢的手机接口。地址来自构建设置（见 project.yml 和 Local.xcconfig.example）。
enum Hub {
  static let officialURL = URL(string: "https://api.latchmcp.cn")!

  static let baseURL: URL = {
    let text = (Bundle.main.object(forInfoDictionaryKey: "LatchHubURL") as? String) ?? ""
    return URL(string: text).flatMap { $0.host() == nil ? nil : $0 } ?? officialURL
  }()

  /// 填进 AI 的两种地址：钥匙放请求头时用 `/mcp`，客户端不支持自定义请求头时把钥匙放进路径。
  static var mcpURL: URL { baseURL.appending(path: "mcp") }
  static func mcpURL(aiKey: String) -> URL { mcpURL.appending(path: aiKey) }

  struct Keys: Codable, Equatable {
    let appKey: String
    let aiKey: String
  }

  /// 中枢上的一组白名单预设：只有 id 和名字，App 令牌不出设备。
  struct PresetName: Codable, Equatable {
    let id: UUID
    let name: String
  }

  /// 拉一次状态拿到的东西。
  struct Pulled {
    let state: LockState
    /// 最近 24 小时的记录。
    let log: [LogEntry]
    /// 所有设备共用的预设名单；旧中枢不给，是空的。
    let presets: [PresetName]
    /// AI 用钥匙连过中枢没有；旧中枢不给，当作没有。
    let aiConnected: Bool
  }

  /// 中枢不认识这把钥匙（比如 90 天不活跃被清掉）。中枢只在这种 404 上加 `latch-error: unknown-key`，
  /// 反代配错之类的 404 不带，免得一次服务端故障就把还能用的钥匙扔掉。
  struct UnknownKey: Error {}

  private static func request(_ path: String, appKey: String? = nil, method: String = "GET") -> URLRequest {
    var req = URLRequest(url: baseURL.appending(path: path))
    req.httpMethod = method
    if let appKey { req.setValue("Bearer \(appKey)", forHTTPHeaderField: "Authorization") }
    req.timeoutInterval = 15
    return req
  }

  private static func send(_ req: URLRequest, expect status: Int) async throws -> Data {
    let (data, response) = try await URLSession.shared.data(for: req)
    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
    if code == 404, (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "latch-error") == "unknown-key" {
      throw UnknownKey()
    }
    guard code == status else {
      throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "HTTP \(code)"])
    }
    return data
  }

  static func register() async throws -> Keys {
    let data = try await send(request("api/register", method: "POST"), expect: 200)
    return try JSONDecoder().decode(Keys.self, from: data)
  }

  static func fetchState(appKey: String) async throws -> Pulled {
    struct Extra: Decodable {
      var presets: [PresetName]?
      var aiConnected: Bool?
    }
    let data = try await send(request("api/state", appKey: appKey), expect: 200)
    let extra = try JSONDecoder().decode(Extra.self, from: data)
    return Pulled(
      state: try LockState.decode(data), log: try LogEntry.decodeLog(fromStateResponse: data),
      presets: extra.presets ?? [], aiConnected: extra.aiConnected ?? false)
  }

  /// 登记这台设备（id、型号、推送地址、当前时区），中枢据此给每台设备推送、按本地时间显示。
  /// presets 是本机改过、还没报上去的预设名单，AI 加锁时按名字挑；为 nil 时不动中枢上的名单。
  static func registerDevice(
    appKey: String, deviceID: String, model: String, pushToken: String?, presets: [PresetName]?
  ) async throws {
    #if DEBUG
      let env = "sandbox"  // Xcode 直接装的开发版走 APNs 沙盒
    #else
      let env = "production"
    #endif
    var req = request("api/device", appKey: appKey, method: "POST")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    var body: [String: Any] = [
      "env": env,
      "tz": TimeZone.current.identifier,
      "id": deviceID,
      "model": model,
    ]
    body["pushToken"] = pushToken
    body["presets"] = presets?.map { ["id": $0.id.uuidString, "name": $0.name] }
    req.httpBody = try JSONSerialization.data(withJSONObject: body)
    _ = try await send(req, expect: 204)
  }

  static func resetAIKey(appKey: String) async throws -> String {
    struct Response: Decodable { let aiKey: String }
    let data = try await send(request("api/reset-ai-key", appKey: appKey, method: "POST"), expect: 200)
    return try JSONDecoder().decode(Response.self, from: data).aiKey
  }
}
