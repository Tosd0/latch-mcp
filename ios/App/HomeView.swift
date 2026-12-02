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
        Section {
          Button {
            model.pickingApps = true
          } label: {
            LabeledContent("Edit Allowed Apps", value: "\(model.whitelist.applicationTokens.count)")
          }
        }
        Section {
          if model.state.allowedSites.isEmpty {
            Text("None").foregroundStyle(.secondary)
          }
          ForEach(model.state.allowedSites, id: \.self) { Text(verbatim: $0) }
        } header: {
          Text("Allowed Websites")
        } footer: {
          Text("Managed by your AI.")
        }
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
        item("Choose Allowed Apps", done: !model.whitelist.applicationTokens.isEmpty) { model.pickingApps = true }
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
