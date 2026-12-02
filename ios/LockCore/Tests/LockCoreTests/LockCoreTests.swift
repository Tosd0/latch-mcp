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

@Test func summaryCoversEveryPhase() {
  let s = LockState(
    version: 1,
    lock: .init(from: base, until: base.addingTimeInterval(3600)),
    pause: .init(until: base.addingTimeInterval(600), reason: "x"))
  #expect(s.summary(at: base.addingTimeInterval(-60)).hasSuffix("开始锁"))
  #expect(s.summary(at: base.addingTimeInterval(60)).hasPrefix("通融到"))
  #expect(s.summary(at: base.addingTimeInterval(900)).hasPrefix("锁到"))
  #expect(s.summary(at: base.addingTimeInterval(3600)) == "自由")
}

@Test func messagePrefersNoteThenFallback() {
  let end = base.addingTimeInterval(3600)
  let noted = LockState(version: 1, lock: .init(from: base, until: end, note: "写完报告"))
  #expect(noted.message(fallback: "先别刷") == "写完报告")
  let plain = LockState(version: 1, lock: .init(from: base, until: end))
  #expect(plain.message(fallback: " 先别刷\n") == "先别刷")
  #expect(plain.message(fallback: "  ") == nil)
}
