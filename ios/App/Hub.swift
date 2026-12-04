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

  struct Keys: Decodable {
    let appKey: String
    let aiKey: String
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

  /// 状态和最近 24 小时的记录。
  static func fetchState(appKey: String) async throws -> (LockState, [LogEntry]) {
    let data = try await send(request("api/state", appKey: appKey), expect: 200)
    return (try LockState.decode(data), try LogEntry.decodeLog(fromStateResponse: data))
  }

  /// 登记推送地址、手机当前时区和白名单预设（id 和名字），中枢据此推送、按本地时间显示，AI 加锁时按名字挑预设。
  static func registerDevice(appKey: String, pushToken: String?, presets: Presets) async throws {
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
      "presets": presets.items.map { ["id": $0.id.uuidString, "name": $0.name] },
    ]
    body["pushToken"] = pushToken
    req.httpBody = try JSONSerialization.data(withJSONObject: body)
    _ = try await send(req, expect: 204)
  }

  static func resetAIKey(appKey: String) async throws -> String {
    struct Response: Decodable { let aiKey: String }
    let data = try await send(request("api/reset-ai-key", appKey: appKey, method: "POST"), expect: 200)
    return try JSONDecoder().decode(Response.self, from: data).aiKey
  }
}
