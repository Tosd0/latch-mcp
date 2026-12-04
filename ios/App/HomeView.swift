import LockCore
import SwiftUI

struct HomeView: View {
  @Bindable private var model = Model.shared

  var body: some View {
    NavigationStack {
      List {
        Section {
          TimelineView(.everyMinute) { context in
            StatusView(state: model.state, now: context.date)
          }
          if let error = model.syncError {
            Text(verbatim: error).font(.footnote).foregroundStyle(.red)
          }
        }
        ChecklistSection()
        AISection()
        PresetsSection()
      }
      .navigationTitle("Latch")
      .refreshable { await model.refresh() }
    }
  }
}

private struct StatusView: View {
  let state: LockState
  let now: Date

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(verbatim: Format.phase(state, now: now)).font(.title2.bold())
      if let note = state.lock?.note, !note.isEmpty, state.phase(at: now) != .free {
        Text(verbatim: note).foregroundStyle(.secondary)
      }
    }
    .padding(.vertical, 4)
  }
}

/// 准备清单：没完成的项点一下去处理，全部完成后收成一行。
private struct ChecklistSection: View {
  private let model = Model.shared

  var body: some View {
    Section {
      if model.isReady {
        Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
      } else {
        item("Allow Screen Time", done: model.screenTimeApproved) { await model.requestScreenTime() }
        item("Allow Notifications", done: model.notificationsAllowed) { await model.requestNotifications() }
        item("Choose Allowed Apps", done: model.presets.items.contains { !$0.selection.applicationTokens.isEmpty }) {
          model.editPreset(model.presets.items[0].id)
        }
      }
    }
  }

  private func item(_ title: LocalizedStringKey, done: Bool, action: @escaping () async -> Void) -> some View {
    Button {
      Task { await action() }
    } label: {
      Label(title, systemImage: done ? "checkmark.circle.fill" : "circle")
    }
    .disabled(done)
  }
}

/// 白名单预设：点进去看这组的 App 和网站，左滑或长按编辑 App、改名、删除。
/// 用哪组由 AI 加锁时定下，锁定期间那组打勾，并且不能动。
private struct PresetsSection: View {
  private enum Naming: Equatable {
    case new
    case rename(UUID)
  }

  private let model = Model.shared
  @State private var naming: Naming?
  @State private var draft = ""

  var body: some View {
    Section {
      ForEach(model.presets.items) { preset in
        let inUse = preset.id == model.lockedPresetID
        NavigationLink {
          PresetDetail(id: preset.id)
        } label: {
          HStack {
            Text(verbatim: preset.name)
            Spacer()
            Text(preset.selection.applicationTokens.count, format: .number)
              .foregroundStyle(inUse ? .primary : .secondary)
            Image(systemName: "checkmark").foregroundStyle(.tint).opacity(inUse ? 1 : 0)
          }
        }
        .swipeActions { actions(for: preset) }
        .contextMenu { actions(for: preset) }
      }
      if model.presets.items.count < PresetRules.maxCount {
        Button("New Preset") {
          draft = ""
          naming = .new
        }
      }
    } header: {
      Text("Allowed Apps")
    } footer: {
      if let id = model.lockedPresetID, let preset = model.presets.items.first(where: { $0.id == id }) {
        Text("This lock uses “\(preset.name)”. It can't be changed until the lock ends.")
      }
    }
    .alert(
      naming == .new ? Text("New Preset") : Text("Rename Preset"),
      isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })
    ) {
      TextField("Name", text: $draft)
      Button("Save") {
        switch naming {
        case .new: model.addPreset(named: draft)
        case .rename(let id): model.renamePreset(id, to: draft)
        case nil: break
        }
      }
      Button("Cancel", role: .cancel) {}
    }
  }

  @ViewBuilder
  private func actions(for preset: Preset) -> some View {
    if preset.id != model.lockedPresetID {
      editActions(for: preset)
    }
  }

  @ViewBuilder
  private func editActions(for preset: Preset) -> some View {
    if model.presets.items.count > 1 {
      Button("Delete", systemImage: "trash", role: .destructive) { model.deletePreset(preset.id) }
    }
    Button("Rename", systemImage: "pencil") {
      draft = preset.name
      naming = .rename(preset.id)
    }
    Button("Edit Apps", systemImage: "checklist") { model.editPreset(preset.id) }
  }
}

/// 一组预设的 App 和网站。网站由 AI 管，只读；没单独设过的组显示通用的那份。
private struct PresetDetail: View {
  let id: UUID
  private let model = Model.shared

  var body: some View {
    if let preset = model.presets.items.first(where: { $0.id == id }) {
      let locked = id == model.lockedPresetID
      let sites = model.state.sites(forPreset: id.uuidString)
      List {
        Section {
          Button {
            model.editPreset(id)
          } label: {
            LabeledContent("Edit Apps", value: "\(preset.selection.applicationTokens.count)")
          }
          .disabled(locked)
        }
        Section {
          if sites.isEmpty {
            Text("None").foregroundStyle(.secondary)
          }
          ForEach(sites, id: \.self) { Text(verbatim: $0) }
        } header: {
          Text("Allowed Websites")
        } footer: {
          Text("Managed by your AI.")
        }
      }
      .navigationTitle(Text(verbatim: preset.name))
    }
  }
}

/// 连接 AI：钥匙放请求头，或者放进地址里（给不支持自定义请求头的客户端）。
private struct AISection: View {
  enum Method { case header, url }

  private let model = Model.shared
  @State private var method = Method.header
  @State private var revealed = false

  var body: some View {
    Section {
      Picker("Method", selection: $method) {
        Text("Header").tag(Method.header)
        Text("URL").tag(Method.url)
      }
      .pickerStyle(.segmented)

      if let key = model.aiKey {
        switch method {
        case .header:
          VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: Hub.mcpURL.absoluteString).font(.callout.monospaced()).textSelection(.enabled)
            CopyButton(title: "Copy URL", value: Hub.mcpURL.absoluteString)
          }
          VStack(alignment: .leading, spacing: 8) {
            secret("Authorization: Bearer ", key: key)
            CopyButton(title: "Copy Header Value", value: "Bearer \(key)")
          }
        case .url:
          VStack(alignment: .leading, spacing: 8) {
            secret(Hub.mcpURL.absoluteString + "/", key: key)
            CopyButton(title: "Copy URL", value: Hub.mcpURL(aiKey: key).absoluteString)
          }
        }
      } else {
        Text("Connecting to the hub").foregroundStyle(.secondary)
      }
    } header: {
      Text("Set Up Your AI")
    } footer: {
      if method == .url {
        Text("This URL works like a password. Don't share it.")
      }
    }

    Section {
      ExampleRow()
    } footer: {
      Text("Once connected, tell your AI something like this.")
    }
  }

  /// 钥匙默认打码，点一下显示。
  private func secret(_ prefix: String, key: String) -> some View {
    Text(verbatim: prefix + (revealed ? key : String(repeating: "•", count: 12)))
      .font(.callout.monospaced())
      .onTapGesture { revealed.toggle() }
  }
}

/// 示例句子，点一下复制。
private struct ExampleRow: View {
  @State private var copied = false

  var body: some View {
    let example = String(localized: "Lock my phone for 45 minutes, I need to write a report.")
    Button {
      UIPasteboard.general.string = example
      copied = true
      Task {
        try? await Task.sleep(for: .seconds(1.5))
        copied = false
      }
    } label: {
      HStack {
        Text(verbatim: example).foregroundStyle(.primary)
        Spacer()
        Image(systemName: copied ? "checkmark" : "doc.on.doc").foregroundStyle(.secondary)
      }
    }
  }
}
