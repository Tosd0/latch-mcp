import LockCore
import SwiftUI

struct HistoryView: View {
  private let model = Model.shared
  @State private var confirmingClear = false

  /// 按天分组，新的在上面。
  private var days: [(day: Date, entries: [LogEntry])] {
    let groups = Dictionary(grouping: model.history.reversed()) { Calendar.current.startOfDay(for: $0.at) }
    return groups.keys.sorted(by: >).map { ($0, groups[$0]!) }
  }

  var body: some View {
    NavigationStack {
      List {
        // 改网站的记录只带改完的名单，和同一组上一次的比出增删。
        let diffs = LogEntry.sitesDiffs(model.history)
        ForEach(days, id: \.day) { group in
          Section {
            ForEach(group.entries, id: \.key) { EntryRow(entry: $0, diff: diffs[$0.key]) }
          } header: {
            Text(group.day, format: .dateTime.year().month().day().weekday())
          }
        }
      }
      .overlay {
        if model.history.isEmpty {
          ContentUnavailableView("No History", systemImage: "clock")
        }
      }
      .navigationTitle("History")
      .toolbarTitleDisplayMode(.inlineLarge)
      .toolbar {
        Button("Clear", role: .destructive) { confirmingClear = true }
          .disabled(model.history.isEmpty)
      }
      .confirmationDialog("Clear all history on this iPhone?", isPresented: $confirmingClear, titleVisibility: .visible) {
        Button("Clear History", role: .destructive) { model.clearHistory() }
      } message: {
        Text("Stats are calculated from history and will be cleared too.")
      }
    }
  }
}

private struct EntryRow: View {
  let entry: LogEntry
  let diff: SitesDiff?

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 12) {
      Image(systemName: icon).foregroundStyle(.secondary).frame(width: 20)
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: title)
        if let diff {
          DiffLines(diff: diff)
        } else if let detail {
          Text(verbatim: detail).font(.subheadline).foregroundStyle(.secondary)
        }
      }
      Spacer()
      Text(entry.at, format: .dateTime.hour().minute()).font(.subheadline).foregroundStyle(.secondary)
    }
  }

  private var icon: String {
    switch entry.kind {
    case .report: "text.bubble"
    case .lock: "lock"
    case .pause: "cup.and.saucer"
    case .end: "lock.open"
    case .sites: "globe"
    }
  }

  /// 记录里的 text 是原始内容，这里按类型配上本地化的说明。
  private var title: String {
    let until = entry.until.map { Format.time($0, now: entry.at) } ?? ""
    return switch entry.kind {
    case .report: entry.text
    case .lock: entry.until == nil ? String(localized: "Locked") : String(localized: "Locked until \(until)")
    case .pause: entry.until == nil ? String(localized: "Break") : String(localized: "Break until \(until)")
    case .end: String(localized: "Unlocked")
    case .sites:
      if let preset = entry.sites?.preset { String(localized: "Websites for “\(preset)” updated") } else {
        String(localized: "Allowed websites updated")
      }
    }
  }

  private var detail: String? {
    if let sites = entry.sites { return sites.domains.isEmpty ? nil : sites.domains.joined(separator: ", ") }
    let text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
    return entry.kind == .report || text.isEmpty ? nil : text
  }
}

/// 网站名单的增删：加的绿色带 +，删的红色带 − 并划掉，没变的不列。
private struct DiffLines: View {
  let diff: SitesDiff

  var body: some View {
    let changed = diff.lines.filter { $0.change != .kept }
    VStack(alignment: .leading, spacing: 2) {
      if changed.isEmpty {
        Text("No changes").foregroundStyle(.secondary)
      }
      ForEach(changed, id: \.domain) { line in
        if line.change == .added {
          Text(verbatim: "+ \(line.domain)").foregroundStyle(.green)
        } else {
          Text(verbatim: "− \(line.domain)").strikethrough().foregroundStyle(.red)
        }
      }
    }
    .font(.subheadline)
  }
}
