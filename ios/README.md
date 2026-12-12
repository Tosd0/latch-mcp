# iPhone App

Latch 的 iPhone 端：首次打开自动向中枢注册，给出填进 AI 的 MCP 地址；之后把中枢的锁机状态落实成 Screen Time 设置，锁定时除了白名单里的 App 和网站，其余都被遮罩挡住。

| 目录 | 是什么 |
|---|---|
| `App/` | App 本体：首页（状态、准备清单、连接 AI、白名单）、历史、设置 |
| `Monitor/` | 监控扩展：App 没在运行时到点重算 |
| `NotificationService/` | 通知扩展：收到中枢推送后加锁或解锁，把记录写进历史 |
| `Shield/` | 遮罩扩展：被挡住的 App 上显示几点解锁和文案 |
| `Shared/` | App 和各扩展共用：App Group 文件读写、加锁解锁、登记定时、状态文字、`Localizable.xcstrings` |
| `LockCore/` | 纯计算（状态和记录的解析、是否锁定、定时时间段、记录合并、统计和网站名单增删），能在 Mac 上直接测 |

## 第一次跑起来

```bash
brew install xcodegen
cp Local.xcconfig.example Local.xcconfig   # 填 DEVELOPMENT_TEAM；连本机中枢再填 LATCH_HUB_URL
xcodegen                                    # 生成 Latch.xcodeproj
open Latch.xcodeproj                        # 选真机，Run
```

- Xcode 需要装好 iOS 平台（Settings → Components）。Screen Time 遮罩在模拟器上看不出效果，只能用真机。
- 开发版（Debug）连 `LATCH_HUB_URL` 填的地址，留空则连官方中枢；正式版（Release）固定连 `https://api.latchmcp.cn`。
- 开发版放开了局域网明文请求，手机第一次连电脑上的中枢时会弹本地网络权限，点允许。正式版不放开。
- 界面文字在 `Shared/Localizable.xcstrings`，开发语言英文，另有简体中文。中枢推送用的 `loc-key` 也在这里。

## 命令

| 命令 | 作用 |
|---|---|
| `cd LockCore && swift test` | 跑纯计算的单测 |
| `xcodegen` | 改了 `project.yml` 或增删文件后重新生成工程 |
| `xcodebuild -project Latch.xcodeproj -scheme Latch -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build` | 不签名编译全部 target |
| `scripts/app-store-screenshots.sh <目录>` | 在新建的模拟器上截 App Store 图，中英文各一套 |
| `swift scripts/icon.swift <目录>` | 重画图标，输出 `ios.png`（满幅方形）放进 `App/Assets.xcassets`；另有几张对比稿和 `mac.png`，不用管 |
