# iPhone App 与 Mac 菜单栏 App

iPhone App 把中枢的锁机状态落实成 Screen Time 设置；Mac 菜单栏 App 用同一份状态，锁定期间藏起非白名单 App、挡住 Chrome 里非白名单的网页。设计考量见 [设计文档](../docs/superpowers/specs/2026-11-28-claude-lock-design.md#iphone-app)。

| 目录 | 是什么 |
|---|---|
| `App/` | App 本体：授权、选白名单 App、显示状态、回到前台时同步 |
| `Monitor/` | 监控扩展：App 没在运行时到点重算 |
| `NotificationService/` | 通知扩展：收到中枢推送后加锁或解锁 |
| `Shield/` | 遮罩扩展：被挡住的 App 上显示几点解锁和文案 |
| `Shared/` | App 和各扩展共用：App Group 文件读写、加锁解锁、登记定时 |
| `LockCore/` | 纯计算（状态解析、是否锁定、定时时间段），能在 Mac 上直接测 |

## 第一次跑起来

```bash
brew install xcodegen
cp Local.xcconfig.example Local.xcconfig        # 填 DEVELOPMENT_TEAM
cp Secrets.swift.example App/Secrets.swift      # 填中枢地址和 APP_TOKEN（见 hub/hub-secrets.local）
xcodegen                                         # 生成 Connect.xcodeproj
open Connect.xcodeproj                           # 选真机，Run
```

Xcode 需要装好 iOS 平台（Settings → Components）。Screen Time 遮罩在模拟器上看不出效果，只能用真机。

Mac 端：Xcode 里选 `ConnectMac` scheme 运行，或命令行构建后把 `Connect.app` 拷到 `/Applications`。首次运行会登记成登录项；锁定时第一次检查 Chrome 会请求「控制 Google Chrome」的权限。

## 命令

| 命令 | 作用 |
|---|---|
| `cd LockCore && swift test` | 跑纯计算的单测 |
| `xcodegen` | 改了 `project.yml` 或增删文件后重新生成工程 |
| `swift scripts/icon.swift <目录>` | 重画图标，输出 `ios.png`（满幅方形）和 `mac.png`（带圆角和投影），再分别放进 `App/` 和 `Mac/` 的 `Assets.xcassets` |
