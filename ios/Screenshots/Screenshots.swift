import XCTest

/// App Store 截图：通过 MCP 造一段锁机记录，再截首页、历史和 claude.ai 教程。
/// 截图写到环境变量 SHOT_DIR 指定的目录（模拟器和 Mac 共用文件系统），SHOT_LANG 为 en 或 zh-Hans。
/// 会在正式中枢上注册一个新用户（90 天不活跃后自动清掉）。
final class Screenshots: XCTestCase {
  private let zh = ProcessInfo.processInfo.environment["SHOT_LANG"] == "zh-Hans"
  private var dir: String { ProcessInfo.processInfo.environment["SHOT_DIR"] ?? NSTemporaryDirectory() }
  private let app = XCUIApplication()

  private func t(_ en: String, _ zh: String) -> String { self.zh ? zh : en }

  private func shot(_ name: String) throws {
    try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
  }

  /// 不经过 AI，直接调中枢的 MCP 工具。
  private func call(_ key: String, _ tool: String, _ arguments: [String: Any]) throws {
    var req = URLRequest(url: URL(string: "https://api.latchmcp.cn/mcp")!)
    req.httpMethod = "POST"
    req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
    req.httpBody = try JSONSerialization.data(withJSONObject: [
      "jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": tool, "arguments": arguments],
    ])
    let done = expectation(description: tool)
    URLSession.shared.dataTask(with: req) { _, response, _ in
      XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, tool)
      done.fulfill()
    }.resume()
    wait(for: [done], timeout: 20)
  }

  func testCapture() throws {
    app.launchArguments += ["-LatchScreenshots"]
    app.launchArguments += zh ? ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"] : ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    app.launch()

    // 点一下打码的密钥让它显示出来，读出 AI 密钥
    let masked = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Authorization: Bearer '")).firstMatch
    XCTAssertTrue(masked.waitForExistence(timeout: 15))
    masked.tap()
    let key = String(masked.label.dropFirst("Authorization: Bearer ".count))
    masked.tap()

    try call(key, "lock", ["minutes": 30, "note": t("Read chapter 3 of the textbook", "读完教材第三章")])
    try call(key, "add_report", ["text": t("Chapter 3 done, notes are in my notebook", "第三章读完了，笔记也整理好了")])
    try call(key, "end_lock", ["reason": t("Finished the chapter early", "提前读完了")])
    try call(key, "lock", ["minutes": 50, "note": t("Write the weekly report", "写周报")])

    // 锁从下一整分钟开始生效，等它真正锁上，再重新打开 App 拉最新状态
    sleep(65)
    app.terminate()
    app.launch()
    sleep(4)
    try shot("1-home")

    // iPad 的标签栏在顶部，app.tabBars 找不到它，所以直接按按钮名找
    app.buttons[t("History", "历史")].firstMatch.tap()
    sleep(2)
    try shot("2-history")

    app.buttons[t("Home", "首页")].firstMatch.tap()
    app.buttons[t("How to Connect claude.ai", "如何连接 claude.ai")].tap()
    sleep(2)
    try shot("3-guide")
  }
}
