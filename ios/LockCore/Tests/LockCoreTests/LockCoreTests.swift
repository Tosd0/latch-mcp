import Foundation
import Testing
@testable import LockCore

private func at(_ iso: String) -> Date { try! Date.ISO8601FormatStyle().parse(iso) }

private let base = at("2026-11-28T11:00:00Z")

@Test func decodesHubJSON() throws {
  let json = """
    {"version":3,"lock":{"from":"2026-11-28T11:00:00.000Z","until":"2026-11-28T14:00:00.000Z"},
     "break":{"until":"2026-11-28T12:00:00.000Z","reason":"查资料"},"allowedSites":["docs.python.org"]}
    """
  let s = try LockState.decode(Data(json.utf8))
  #expect(s.version == 3)
  #expect(s.lock?.until == at("2026-11-28T14:00:00Z"))
  #expect(s.lock?.note == nil)
  #expect(s.pause?.reason == "查资料")
  #expect(try LockState.decode(s.encoded()) == s)

  let free = try LockState.decode(Data(#"{"version":0,"lock":null,"break":null,"allowedSites":[]}"#.utf8))
  #expect(free == .empty)
}

@Test func lockedIsHalfOpenAndPauseUnlocks() {
  let s = LockState(
    version: 1,
    lock: .init(from: base, until: base.addingTimeInterval(3600)),
    pause: .init(until: base.addingTimeInterval(600), reason: "x"))
  #expect(!s.isLocked(at: base.addingTimeInterval(-1)))
  #expect(!s.isLocked(at: base.addingTimeInterval(300)))  // 通融中
  #expect(s.isLocked(at: base.addingTimeInterval(600)))  // 通融刚结束
  #expect(!s.isLocked(at: base.addingTimeInterval(3600)))
}

@Test func upcomingChangesAreFutureUniqueSorted() {
  let end = base.addingTimeInterval(3600)
  // 通融被截到锁定结束时，两个时刻相同，只能登记一次。
  let s = LockState(version: 1, lock: .init(from: base, until: end), pause: .init(until: end, reason: "x"))
  #expect(s.upcomingChanges(after: base.addingTimeInterval(10)) == [end])
  #expect(s.upcomingChanges(after: base.addingTimeInterval(-10)) == [base, end])
  #expect(s.upcomingChanges(after: end) == [])
}

@Test func windowEndsAtPointAndIsAtLeast15Minutes() {
  let now = base
  let offsets: [TimeInterval] = [5, 59, 60, 61, 300, 840, 900, 930, 960, 10800]
  for offset in offsets {
    let t = now.addingTimeInterval(offset)
    let w = LockState.monitoringWindow(endingAt: t, now: now)
    #expect(w.duration >= LockState.minimumWindow, "offset \(offset)")
    #expect(abs(w.start.timeIntervalSince(now)) >= 60, "offset \(offset)")
    #expect(w.end == max(t, now.addingTimeInterval(60)), "offset \(offset)")
  }
}

@Test func allowsWhitelistedDomainsAndTheirSubdomainsOnly() {
  let s = LockState(version: 1, allowedSites: ["ucd.ie", "github.com"])
  #expect(s.allows(host: "ucd.ie"))
  #expect(s.allows(host: "Brightspace.UCD.ie"))
  #expect(s.allows(host: "localhost"))
  #expect(!s.allows(host: "notucd.ie"))  // 只是后缀相同，不算子域名
  #expect(!s.allows(host: "bilibili.com"))
}

@Test func phaseCoversEveryStage() {
  let end = base.addingTimeInterval(3600)
  let pauseEnd = base.addingTimeInterval(600)
  let s = LockState(version: 1, lock: .init(from: base, until: end), pause: .init(until: pauseEnd, reason: "x"))
  #expect(s.phase(at: base.addingTimeInterval(-60)) == .scheduled(from: base, until: end))
  #expect(s.phase(at: base.addingTimeInterval(60)) == .paused(until: pauseEnd, lockUntil: end))
  #expect(s.phase(at: pauseEnd) == .locked(since: base, until: end))
  #expect(s.phase(at: end) == .free)
  #expect(LockState.empty.phase(at: base) == .free)
}

@Test func indefiniteLockNeverEndsByItself() throws {
  // 中枢对不限时的锁定不下发 until。
  let json = #"{"version":1,"lock":{"from":"2026-11-28T11:00:00.000Z"},"break":null,"allowedSites":[]}"#
  let s = try LockState.decode(Data(json.utf8))
  #expect(s.lock?.until == nil)
  #expect(try LockState.decode(s.encoded()) == s)
  let farFuture = base.addingTimeInterval(400 * 86400)
  #expect(s.isLocked(at: farFuture))
  #expect(s.phase(at: farFuture) == .locked(since: base, until: nil))
  #expect(s.phase(at: base.addingTimeInterval(-60)) == .scheduled(from: base, until: nil))
  #expect(s.upcomingChanges(after: base) == [])  // 没有结束时刻要登记

  let pauseEnd = base.addingTimeInterval(600)
  let paused = LockState(version: 2, lock: s.lock, pause: .init(until: pauseEnd, reason: "x"))
  #expect(paused.phase(at: base.addingTimeInterval(60)) == .paused(until: pauseEnd, lockUntil: nil))
  #expect(paused.upcomingChanges(after: base) == [pauseEnd])
  #expect(paused.isLocked(at: pauseEnd))
}

@Test func messagePrefersNoteThenFallback() {
  let end = base.addingTimeInterval(3600)
  let noted = LockState(version: 1, lock: .init(from: base, until: end, note: "写完报告"))
  #expect(noted.message(fallback: "先别刷") == "写完报告")
  let plain = LockState(version: 1, lock: .init(from: base, until: end))
  #expect(plain.message(fallback: " 先别刷\n") == "先别刷")
  #expect(plain.message(fallback: "  ") == nil)
}

// MARK: - 记录

@Test func decodesLogFromStateResponseAndSkipsUnknownKinds() throws {
  let json = """
    {"version":3,"lock":null,"break":null,"allowedSites":[],
     "log":[{"at":"2026-11-28T11:00:00.000Z","kind":"lock","text":"","until":"2026-11-28T12:00:00.000Z"},
            {"at":"2026-11-28T11:05:00.000Z","kind":"break","text":"查资料","until":"2026-11-28T11:15:00.000Z"},
            {"at":"2026-11-28T11:06:00.000Z","kind":"someday","text":"新类型"},
            {"at":"2026-11-28T11:07:00Z","kind":"report","text":"写完第一节"},
            {"at":"2026-11-28T11:08:00.000Z","kind":"sites","text":"github.com,ucd.ie"},
            {"at":"2026-11-28T11:09:00.000Z","kind":"end","text":"写完了"}]}
    """
  let data = Data(json.utf8)
  #expect(try LockState.decode(data).version == 3)  // 多出的 log 字段不影响状态解析
  let log = try LogEntry.decodeLog(fromStateResponse: data)
  #expect(log.map(\.kind) == [.lock, .pause, .report, .sites, .end])
  #expect(log[0].until == at("2026-11-28T12:00:00Z"))
  #expect(log[1].text == "查资料")
  #expect(log[2].until == nil)

  #expect(try LogEntry.decodeLog(fromStateResponse: Data(#"{"version":0}"#.utf8)) == [])
  #expect(try LogEntry.decodeList(LogEntry.encodeList(log)) == log)
}

@Test func decodesSinglePushEntry() {
  let entry = LogEntry.decode(Data(#"{"at":"2026-11-28T11:00:00.000Z","kind":"end","text":"提前写完"}"#.utf8))
  #expect(entry == LogEntry(at: base, kind: .end, text: "提前写完"))
  #expect(LogEntry.decode(Data(#"{"at":"2026-11-28T11:00:00.000Z","kind":"nope","text":""}"#.utf8)) == nil)
}

@Test func mergeDedupesByTimeAndKindAndSorts() {
  let a = LogEntry(at: base, kind: .lock, text: "")
  let b = LogEntry(at: base.addingTimeInterval(60), kind: .report, text: "进度")
  let sameTimeOtherKind = LogEntry(at: base, kind: .report, text: "同一刻的汇报")
  let later = LogEntry(at: base.addingTimeInterval(120), kind: .end, text: "完成")
  let merged = LogEntry.merge([b, a], [later, a, sameTimeOtherKind])
  #expect(merged.count == 4)
  #expect(merged.map(\.at) == merged.map(\.at).sorted())
  #expect(merged.last == later)
  // 推送里的那条和拉状态拿到的是同一条，合并后只留一条，并以新的为准。
  let updated = LogEntry(at: base, kind: .lock, text: "补了备注")
  #expect(LogEntry.merge(merged, [updated]).filter { $0.kind == .lock } == [updated])
  #expect(LogEntry.merge([], []) == [])
}

@Test func mergeKeepsOneEntryAfterLocalRoundTrip() throws {
  // 这几个毫秒值用系统自带的毫秒格式写回时会少 1 毫秒。
  for millis in ["083", "999", "001"] {
    let json = #"{"at":"2026-12-02T07:47:49.\#(millis)Z","kind":"report","text":"进度"}"#
    let fromHub = try #require(LogEntry.decode(Data(json.utf8)))
    let stored = try LogEntry.decodeList(LogEntry.encodeList([fromHub]))
    #expect(LogEntry.merge(stored, [fromHub]).count == 1, "\(millis)")
    #expect(String(decoding: try LogEntry.encodeList([fromHub]), as: UTF8.self).contains(".\(millis)Z"), "\(millis)")
  }
}

// MARK: - 定时名

@Test func activityNameChangesWithTimeZone() throws {
  let shanghai = try #require(TimeZone(identifier: "Asia/Shanghai"))
  let dublin = try #require(TimeZone(identifier: "Europe/Dublin"))
  #expect(LockState.activityName(for: base, timeZone: shanghai) == LockState.activityName(for: base, timeZone: shanghai))
  // 换时区后名字要变，旧定时才会被当成不需要的停掉、按新时区重建。
  #expect(LockState.activityName(for: base, timeZone: shanghai) != LockState.activityName(for: base, timeZone: dublin))
  #expect(LockState.activityName(for: base) != LockState.activityName(for: base.addingTimeInterval(60)))
}

@Test func decodesLockPresetAndPresetSites() throws {
  let json = #"""
    {"version":1,"lock":{"from":"2026-11-28T11:00:00.000Z","until":"2026-11-28T14:00:00.000Z","preset":"P2"},
     "break":null,"allowedSites":["github.com"],"presetSites":{"P2":["ucd.ie"]}}
    """#
  let s = try LockState.decode(Data(json.utf8))
  #expect(s.lock?.preset == "P2")
  #expect(try LockState.decode(s.encoded()) == s)
  // 单独设过网站的预设用自己的，没设过的用通用的
  #expect(s.sites(forPreset: "P2") == ["ucd.ie"])
  #expect(s.sites(forPreset: "P1") == ["github.com"])
}

@Test func presetNameFollowsHubRules() {
  #expect(PresetRules.clean("  学习 \n", taken: []) == "学习")
  #expect(PresetRules.clean("   ", taken: []) == nil)
  #expect(PresetRules.clean("学习", taken: ["学习"]) == nil)
  // 上限按码位算：👨‍👩‍👧 是 1 个字符、5 个码位，6 个刚好 30，第 7 个放不下，也不会被截成半个
  let family = "👨‍👩‍👧"
  #expect(PresetRules.clean(String(repeating: family, count: 7), taken: []) == String(repeating: family, count: 6))
  // 截断处是空格时去掉
  #expect(PresetRules.clean(String(repeating: "a", count: 29) + " b", taken: []) == String(repeating: "a", count: 29))
}

// MARK: - 统计与网站差异

private func minute(_ m: Double) -> Date { base.addingTimeInterval(m * 60) }

@Test func timelineSubtractsBreaksAndHonorsOverrides() {
  let log: [LogEntry] = [
    .init(at: minute(0), kind: .lock, text: "", until: minute(60)),
    .init(at: minute(10), kind: .pause, text: "x", until: minute(20)),  // 通融 10 分钟
    .init(at: minute(30), kind: .lock, text: "", until: minute(90)),  // 覆盖旧锁定，延长到 90
    .init(at: minute(40), kind: .pause, text: "y", until: minute(70)),
    .init(at: minute(50), kind: .end, text: "z"),  // 提前解锁，打断第二次通融
    .init(at: minute(55), kind: .report, text: "r"),
  ]
  let t = LockTimeline(log, now: minute(200))
  let all = DateInterval(start: minute(-1), end: minute(300))
  let s = t.summary(in: all)
  // 锁着的：0–10、20–40；通融：10–20、40–50
  #expect(s == .init(lockedTime: 30 * 60, locks: 2, breaks: 2, breakTime: 20 * 60, earlyUnlocks: 1))
  #expect(t.lockedTime(in: DateInterval(start: minute(5), end: minute(25))) == 10 * 60)
}

@Test func timelineStartsScheduledLocksAtFromAndClipsToNow() throws {
  // 预约的锁从 from 算起；不限时的锁算到现在。旧记录没有 from，从下指令时算起。
  let json = #"[{"at":"2026-11-28T11:00:00.000Z","kind":"lock","text":"","from":"2026-11-28T12:00:00.000Z"}]"#
  let log = try LogEntry.decodeList(Data(json.utf8))
  #expect(log[0].from == minute(60))
  #expect(try LogEntry.decodeList(LogEntry.encodeList(log)) == log)
  let t = LockTimeline(log, now: minute(90))
  #expect(t.locked == [DateInterval(start: minute(60), end: minute(90))])
  // 次数按开始时刻落在哪段算
  #expect(t.summary(in: DateInterval(start: minute(0), end: minute(30))).locks == 0)
  #expect(t.summary(in: DateInterval(start: minute(30), end: minute(90))).locks == 1)
}

@Test func sitesDiffComparesWithPreviousListOfSamePreset() {
  let log: [LogEntry] = [
    .init(at: minute(0), kind: .sites, text: "a.com,b.com"),
    .init(at: minute(1), kind: .sites, text: "学习: ucd.ie"),
    .init(at: minute(2), kind: .sites, text: "b.com,c.com"),
    .init(at: minute(3), kind: .sites, text: "学习: "),
  ]
  #expect(log[1].sites?.preset == "学习")
  #expect(log[2].sites?.preset == nil)
  let diffs = LogEntry.sitesDiffs(log)
  // 每组第一次没有可比的
  #expect(diffs[log[0].key] == nil && diffs[log[1].key] == nil)
  #expect(diffs[log[2].key]?.lines == [.init(domain: "a.com", change: .removed), .init(domain: "b.com", change: .kept), .init(domain: "c.com", change: .added)])
  #expect(diffs[log[3].key]?.lines == [.init(domain: "ucd.ie", change: .removed)])
}
