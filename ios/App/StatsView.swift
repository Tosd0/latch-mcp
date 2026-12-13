import Charts
import LockCore
import SwiftUI

/// 按本地历史算的统计：某段时间里锁了多久、锁了几次、通融几次，外加每天（每周、每月）锁了多久的柱状图。
struct StatsView: View {
  private let model = Model.shared
  @State private var period = Period.week

  enum Period: CaseIterable {
    case today, week, month, quarter, year

    var title: LocalizedStringKey {
      switch self {
      case .today: "Today"
      case .week: "7 Days"
      case .month: "30 Days"
      case .quarter: "90 Days"
      case .year: "1 Year"
      }
    }

    /// 柱状图一根柱子多长、一共几根。统计范围从最早那根的开头算到现在。
    var bucket: (unit: Calendar.Component, count: Int) {
      switch self {
      case .today: (.day, 1)
      case .week: (.day, 7)
      case .month: (.day, 30)
      case .quarter: (.weekOfYear, 13)
      case .year: (.month, 12)
      }
    }

    /// 横轴日期的写法。系统默认写成「12月13日」，最右边的标签只有一根柱子宽，中文会被截成「12月1…」，所以按天、按周的写数字月日。
    var axisLabel: Date.FormatStyle {
      bucket.unit == .month ? .dateTime.month(.abbreviated) : .dateTime.month(.defaultDigits).day()
    }
  }

  var body: some View {
    NavigationStack {
      // 每分钟重算一次，正锁着时时长跟着涨。
      TimelineView(.periodic(from: .now, by: 60)) { context in
        content(now: context.date)
      }
      // 标题和工具栏按钮放在同一行，顶上不空出一整行；四个标签页一致。
      .navigationTitle("Stats")
      .toolbarTitleDisplayMode(.inlineLarge)
      .overlay {
        if model.history.isEmpty {
          ContentUnavailableView("No History", systemImage: "chart.bar")
        }
      }
    }
  }

  private func content(now: Date) -> some View {
    let timeline = LockTimeline(model.history, now: now)
    let buckets = buckets(now: now)
    let summary = timeline.summary(in: DateInterval(start: buckets[0].start, end: now))
    return List {
      Section {
        Picker("Period", selection: $period) {
          ForEach(Period.allCases, id: \.self) { Text($0.title) }
        }
        .pickerStyle(.segmented)
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets())
      }
      Section {
        LabeledContent("Locked Time", value: duration(summary.lockedTime))
        LabeledContent("Locks", value: summary.locks, format: .number)
        LabeledContent("Breaks", value: summary.breaks, format: .number)
        LabeledContent("Break Time", value: duration(summary.breakTime))
        LabeledContent("Early Unlocks", value: summary.earlyUnlocks, format: .number)
      }
      if buckets.count > 1 {
        Section("Hours Locked") {
          Chart(buckets, id: \.start) { bucket in
            BarMark(
              x: .value("Date", bucket.start, unit: period.bucket.unit),
              y: .value("Hours", timeline.lockedTime(in: bucket) / 3600))
          }
          .chartXAxis {
            AxisMarks { _ in
              AxisGridLine()
              AxisTick()
              AxisValueLabel(format: period.axisLabel)
            }
          }
          .frame(height: 200)
          .padding(.vertical, 8)
        }
      }
    }
    .listSectionSpacing(.compact)
    .tightTop()
  }

  /// 每根柱子的时间段，最后一根是包含现在的那段。
  private func buckets(now: Date) -> [DateInterval] {
    let calendar = Calendar.current
    let (unit, count) = period.bucket
    guard let current = calendar.dateInterval(of: unit, for: now) else { return [DateInterval(start: now, duration: 0)] }
    return (0..<count).reversed().compactMap { back in
      calendar.date(byAdding: unit, value: -back, to: current.start).flatMap { calendar.dateInterval(of: unit, for: $0) }
    }
  }

  private func duration(_ seconds: TimeInterval) -> String {
    Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
  }
}
