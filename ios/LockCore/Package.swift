// swift-tools-version: 6.0
// 锁机状态的纯计算，不依赖 Screen Time，所以能在 Mac 上直接 `swift test`。
import PackageDescription

let package = Package(
  name: "LockCore",
  platforms: [.iOS(.v17), .macOS(.v14)],
  products: [.library(name: "LockCore", targets: ["LockCore"])],
  targets: [
    .target(name: "LockCore"),
    .testTarget(name: "LockCoreTests", dependencies: ["LockCore"]),
  ]
)
