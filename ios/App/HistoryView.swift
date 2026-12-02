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
        ForEach(days, id: \.day) { group in
          Section {
            ForEach(group.entries, id: \.key) { EntryRow(entry: $0) }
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
      .toolbar {
        Button("Clear", role: .destructive) { confirmingClear = true }
          .disabled(model.history.isEmpty)
      }
      .confirmationDialog("Clear all history on this iPhone?", isPresented: $confirmingClear, titleVisibility: .visible) {
        Button("Clear History", role: .destructive) { model.clearHistory() }
      }
    }
  }
}

private struct EntryRow: View {
  let entry: LogEntry

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 12) {
      Image(systemName: icon).foregroundStyle(.secondary).frame(width: 20)
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: title)
        if let detail {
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
    case .sites: String(localized: "Allowed websites updated")
    }
  }

  private var detail: String? {
    let text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard entry.kind != .report, !text.isEmpty else { return nil }
    return entry.kind == .sites ? text.replacingOccurrences(of: ",", with: ", ") : text
  }
}
