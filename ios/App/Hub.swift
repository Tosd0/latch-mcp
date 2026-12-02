import Foundation
import LockCore

/// 中枢的手机接口。地址和密钥在不进 git 的 Secrets.swift 里。
enum Hub {
  private static func request(_ path: String) -> URLRequest {
    var req = URLRequest(url: Secrets.hubURL.appending(path: path))
    req.setValue("Bearer \(Secrets.appToken)", forHTTPHeaderField: "Authorization")
    req.timeoutInterval = 15
    return req
  }

  private static func check(_ response: URLResponse, expect status: Int) throws {
    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard code == status else { throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "中枢返回 \(code)"]) }
  }

  static func fetchState() async throws -> LockState {
    let (data, response) = try await URLSession.shared.data(for: request("api/state"))
    try check(response, expect: 200)
    return try LockState.decode(data)
  }

  /// 登记推送地址和手机当前时区，中枢据此推送、按本地时间显示。
  static func registerDevice(pushToken: String?) async throws {
    #if DEBUG
      let env = "sandbox"  // Xcode 直接装的开发版走 APNs 沙盒
    #else
      let env = "production"
    #endif
    var req = request("api/device")
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    var body: [String: String] = ["env": env, "tz": TimeZone.current.identifier]
    body["pushToken"] = pushToken
    req.httpBody = try JSONSerialization.data(withJSONObject: body)
    let (_, response) = try await URLSession.shared.data(for: req)
    try check(response, expect: 204)
  }
}
