import Foundation

/// 历史里一次改白名单网站相对同一组上一次的变化。中枢只下发改完的整份名单，差异在手机上按历史算。
public struct SitesDiff: Equatable, Sendable {
  public enum Change: Equatable, Sendable { case added, removed, kept }
  public struct Line: Equatable, Sendable {
    public var domain: String
    public var change: Change
  }
  /// 按域名排序，改前改后的都在里面。
  public var lines: [Line]
}

extension LogEntry {
  /// 改网站记录的内容：哪组预设（nil 是通用的那份）、改成了哪些域名。中枢写的是「组名: a.com,b.com」或「a.com,b.com」。
  /// 域名里不会有「: 」，所以按最后一个拆，组名里带「: 」也不会拆错。
  public var sites: (preset: String?, domains: [String])? {
    guard kind == .sites else { return nil }
    let split = text.range(of: ": ", options: .backwards)
    let list = split.map { String(text[$0.upperBound...]) } ?? text
    let domains = list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    return (split.map { String(text[..<$0.lowerBound]) }, domains)
  }

  /// 每条改网站记录相对同一组上一次的差异，按 `key` 查。某组第一次出现时没有可比的，不在结果里；
  /// 组改过名也接不上，当作新的一组。
  public static func sitesDiffs(_ entries: [LogEntry]) -> [Key: SitesDiff] {
    var last: [String?: [String]] = [:]
    var diffs: [Key: SitesDiff] = [:]
    for entry in entries {
      guard let (preset, domains) = entry.sites else { continue }
      if let before = last[preset] {
        let old = Set(before), new = Set(domains)
        diffs[entry.key] = SitesDiff(
          lines: old.union(new).sorted().map { .init(domain: $0, change: !old.contains($0) ? .added : !new.contains($0) ? .removed : .kept) })
      }
      last[preset] = domains
    }
    return diffs
  }
}
