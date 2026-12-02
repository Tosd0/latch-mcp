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
      SettingsView()
        .tabItem { Label("Settings", systemImage: "gearshape") }
    }
    .familyActivityPicker(isPresented: $model.pickingApps, selection: $model.whitelist)
    .onChange(of: model.pickingApps) { _, picking in
      if !picking { model.saveWhitelist() }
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
