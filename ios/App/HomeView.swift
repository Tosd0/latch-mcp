import LockCore
import SwiftUI

struct HomeView: View {
  @Bindable private var model = Model.shared

  var body: some View {
    NavigationStack {
      List {
        Section {
          TimelineView(.everyMinute) { context in
            StatusView(state: model.state, now: context.date, noApps: !screenshotMode && model.lockPresetHasNoApps(at: context.date))
          }
          if let error = model.syncError {
            Text(verbatim: error).font(.footnote).foregroundStyle(.red)
          }
        }
        ChecklistSection()
        AISection()
        PresetsSection()
      }
      .tightTop()
      .navigationTitle("Latch")
      .toolbarTitleDisplayMode(.inlineLarge)
      .refreshable { await model.refresh() }
    }
  }
}

/// 截 App Store 图时模拟器拿不到屏幕时间授权（要输设备密码），也没法选 App。
/// 开发版加启动参数 -LatchScreenshots：准备清单直接显示「已就绪」，也不提示这次锁定的预设没选 App。
#if DEBUG
private let screenshotMode = ProcessInfo.processInfo.arguments.contains("-LatchScreenshots")
#else
private let screenshotMode = false
#endif

private struct StatusView: View {
  let state: LockState
  let now: Date
  /// 这次锁定用的那组在这台设备上没选 App。
  let noApps: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(verbatim: Format.phase(state, now: now)).font(.title2.bold())
      if let note = state.lock?.note, !note.isEmpty, state.phase(at: now) != .free {
        Text(verbatim: note).foregroundStyle(.secondary)
      }
      if noApps {
        Label("This device has no allowed apps for this lock, so all apps are blocked.", systemImage: "exclamationmark.triangle.fill")
          .font(.footnote)
          .foregroundStyle(.orange)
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
      if model.isReady || screenshotMode {
        Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
      } else {
        item("Screen Time Access", done: model.screenTimeApproved) { await model.requestScreenTime() }
        item("Notifications", done: model.notificationsAllowed) { await model.requestNotifications() }
        item("Choose Allowed Apps", done: model.presets.items.contains { !$0.selection.applicationTokens.isEmpty }) {
          model.editPreset(model.presets.items[0].id)
        }
      }
    } footer: {
      if !(model.isReady || screenshotMode) {
        Text("Latch uses Screen Time to block apps while your iPhone is locked, and notifications to receive lock commands from your AI.")
      }
    }
  }

  private func item(_ title: LocalizedStringKey, done: Bool, action: @escaping () async -> Void) -> some View {
    Button {
      Task { await action() }
    } label: {
      // 这一行点下去会弹系统权限框；审核规定（5.1.1(iv)）按钮上只能写「继续」这类词，不能写「允许」。
      LabeledContent {
        if !done { Text("Continue") }
      } label: {
        Label(title, systemImage: done ? "checkmark.circle.fill" : "circle")
      }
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
            // 只复制钥匙本身：claude.ai 的「API 密钥」登录方式会自己加上 Bearer 前缀。
            CopyButton(title: "Copy Key", value: key)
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
      NavigationLink("How to Connect claude.ai") { ClaudeGuide() }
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

    if let key = model.aiKey {
      Section {
        VStack(alignment: .leading, spacing: 8) {
          Text(verbatim: Self.testCommand(key: String(repeating: "•", count: 12)))
            .font(.caption.monospaced())
          CopyButton(title: "Copy Command", value: Self.testCommand(key: key))
        }
      } header: {
        Text("Manual Test")
      } footer: {
        Text("Run this command in a terminal on your computer to lock your phone for 1 minute.")
      }
    }
  }

  /// 不经过 AI、直接调 MCP 的加锁工具。中枢是无状态的，不用先握手。
  private static func testCommand(key: String) -> String {
    let body = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"lock","arguments":{"minutes":1}}}"#
    return "curl \(Hub.mcpURL.absoluteString) -H 'Authorization: Bearer \(key)' -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' -d '\(body)'"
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

/// 在 claude.ai 里添加 Latch 连接器的步骤。截图按 App 当前语言取 guide-<zh|en>-<步骤>，缺图就只显示文字。
private struct ClaudeGuide: View {
  private let lang = Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true ? "zh" : "en"

  var body: some View {
    List {
      Section {
        Text("1. Open claude.ai/plugins, tap Add in the top-right corner, then Add custom connector.")
        Link("Open claude.ai", destination: URL(string: "https://claude.ai/plugins")!)
        screenshot(1)
      }
      Section {
        Text("2. On the Home tab, choose Header, then copy the URL and paste it as the server URL. If it says the MCP server wasn't found, ignore it and continue.")
        screenshot(2)
      }
      Section {
        Text("3. For sign-in, choose API key. Keep Send as on Authorization: Bearer, then copy the key and paste it.")
        screenshot(3)
      }
      Section {
        Text("4. Tap Add. Then tell your AI something like the example on the Home tab.")
      }
    }
    .navigationTitle("Connect claude.ai")
    .navigationBarTitleDisplayMode(.inline)
  }

  @ViewBuilder private func screenshot(_ step: Int) -> some View {
    if let image = UIImage(named: "guide-\(lang)-\(step)") {
      Image(uiImage: image)
        .resizable()
        .scaledToFit()
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .accessibilityHidden(true)  // 内容和上面的文字一致
    }
  }
}
