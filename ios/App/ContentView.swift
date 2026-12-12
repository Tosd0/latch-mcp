import FamilyControls
import SwiftUI

struct ContentView: View {
  @Bindable private var model = Model.shared
  @Environment(\.scenePhase) private var scenePhase

  var body: some View {
    TabView {
      HomeView()
        .tabItem { Label("Home", systemImage: "lock") }
      HistoryView()
        .tabItem { Label("History", systemImage: "clock") }
      StatsView()
        .tabItem { Label("Stats", systemImage: "chart.bar") }
      SettingsView()
        .tabItem { Label("Settings", systemImage: "gearshape") }
    }
    .familyActivityPicker(
      isPresented: Binding(get: { model.editingPresetID != nil }, set: { if !$0 { model.editingPresetID = nil } }),
      selection: $model.editingSelection
    )
    .onChange(of: model.editingPresetID) { old, new in
      if old != nil, new == nil { model.savePresets() }
    }
    .onChange(of: scenePhase, initial: true) { _, phase in
      if phase == .active { Task { await model.refresh() } }
    }
  }
}

/// 整行宽的复制按钮，复制后短暂显示「已复制」。
struct CopyButton: View {
  let title: LocalizedStringKey
  let value: String
  @State private var copied = false

  var body: some View {
    Button {
      UIPasteboard.general.string = value
      copied = true
      Task {
        try? await Task.sleep(for: .seconds(1.5))
        copied = false
      }
    } label: {
      Text(copied ? "Copied" : title).frame(maxWidth: .infinity)
    }
    .buttonStyle(.bordered)
    .controlSize(.large)
  }
}

extension View {
  /// 列表第一组没有组标题时，系统仍按有标题留出一截空白，标题下面就空着。去掉这截，让内容紧贴标题。
  func tightTop() -> some View {
    contentMargins(.top, 0, for: .scrollContent)
      .environment(\.defaultMinListHeaderHeight, 0)
  }
}
