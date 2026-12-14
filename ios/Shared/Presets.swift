import FamilyControls
import Foundation

/// 一组起了名字的白名单 App。令牌是不透明的，只有本机能用，所以不经过中枢，换一台设备要重新选；
/// 中枢只知道 id 和名字，这份名单所有设备共用（见 Model.adoptPresets）。
/// 网站白名单由 AI 在中枢上按 id 管理，见 LockState.presetSites。
struct Preset: Codable, Identifiable {
  var id = UUID()
  var name: String
  var selection = FamilyActivitySelection.allowList()
}

extension FamilyActivitySelection {
  /// 选择器用的空白名单。遮罩只按单个 App 放行（见 Sync），所以勾一整个类别时要把里面的 App 逐个展开进
  /// applicationTokens，否则只存下类别，等于什么都没放行。
  static func allowList() -> Self { .init(includeEntireCategory: true) }

  /// 旧版存下的选择没开这个选项；打开选择器前换成开了的，已选的保留。
  func expandingCategories() -> Self {
    guard !includeEntireCategory else { return self }
    var copy = Self.allowList()
    copy.applicationTokens = applicationTokens
    copy.categoryTokens = categoryTokens
    copy.webDomainTokens = webDomainTokens
    return copy
  }
}

/// 预设只是分组，用哪组由 AI 加锁时决定（不指定就接着用上次那组），手机上没有「选中」的概念。
struct Presets: Codable {
  /// 至少有一组。
  var items: [Preset]

  /// 锁定时用哪组：加锁时定下的那组；旧中枢没定时用第一组。
  /// 定了但这台设备上没有那组（别的设备上新建的，这台还没同步到）时返回 nil，按一个 App 都不放行处理。
  func preset(id: String?) -> Preset? {
    guard let id else { return items[0] }
    return items.first { $0.id.uuidString == id }
  }
}
