import FamilyControls
import LockCore
import SwiftUI

struct ContentView: View {
  @Bindable private var model = Model.shared
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.openURL) private var openURL

  var body: some View {
    NavigationStack {
      List {
        Section {
          TimelineView(.everyMinute) { context in
            StatusView(state: model.state, now: context.date)
          }
        }

        Section("白名单 App") {
          Button("编辑白名单 App") { model.pickingApps = true }
          Text("已选 \(model.whitelist.applicationTokens.count) 个。记得勾上 Claude，电话一直放行。选择器里勾的网站不生效，网站请找 Claude 加。")
            .font(.footnote).foregroundStyle(.secondary)
        }

        Section {
          TextField("比如：先去把正事做完～", text: $model.message, axis: .vertical)
        } header: {
          Text("遮罩文案")
        } footer: {
          Text("被挡住的 App 上显示这句。Claude 加锁时写了备注，就显示备注。")
        }

        Section("白名单网站 · 由 Claude 管理") {
          if model.state.allowedSites.isEmpty {
            Text("还没有").foregroundStyle(.secondary)
          }
          ForEach(model.state.allowedSites, id: \.self) { Text($0) }
        }

        Section {
          Button("去找 Claude") { openURL(URL(string: "https://claude.ai/new")!) }
        }

        Section {
          if let lastSync = model.lastSync {
            Text("上次同步 \(lastSync.formatted(date: .abbreviated, time: .shortened))")
          } else {
            Text("还没同步过")
          }
          if let error = model.syncError {
            Text(error).foregroundStyle(.red)
          }
        }
        .font(.footnote).foregroundStyle(.secondary)
      }
      .navigationTitle("Connect")
      .refreshable { await model.refresh() }
    }
    .familyActivityPicker(isPresented: $model.pickingApps, selection: $model.whitelist)
    .onChange(of: model.pickingApps) { _, picking in
      if !picking { model.saveWhitelist() }
    }
    .onChange(of: scenePhase, initial: true) { _, phase in
      if phase == .active { Task { await model.refresh() } }
    }
    .task { await model.setUp() }
  }
}

private struct StatusView: View {
  let state: LockState
  let now: Date

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(state.summary(at: now)).font(.title2.bold())
      if let note = state.lock?.note, state.lock.map({ now < $0.until }) == true {
        Text(note).foregroundStyle(.secondary)
      }
    }
    .padding(.vertical, 4)
  }
}
