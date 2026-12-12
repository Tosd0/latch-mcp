import SwiftUI

struct SettingsView: View {
  @Bindable private var model = Model.shared
  @State private var confirmingReset = false
  @State private var resetError: String?

  private let version: String = {
    let info = Bundle.main.infoDictionary ?? [:]
    return "\(info["CFBundleShortVersionString"] as? String ?? "") (\(info["CFBundleVersion"] as? String ?? ""))"
  }()
  private let runID = (Bundle.main.object(forInfoDictionaryKey: "LatchRunID") as? String) ?? ""

  var body: some View {
    NavigationStack {
      List {
        Section {
          TextField("e.g. Finish the report first", text: $model.message, axis: .vertical)
        } header: {
          Text("Shield Message")
        } footer: {
          Text("Shown on blocked apps. A note from your AI takes its place.")
        }

        // 中枢或 AI 联系不上时的兜底：系统设置里收回权限，系统会立刻撤掉本 App 设的全部限制。
        // 步骤里的「屏幕时间」「可访问“屏幕时间”的App」照抄 iOS 26 设置里的原文，系统改名时要跟着改。
        Section {
          VStack(alignment: .leading, spacing: 8) {
            Text("If your AI can't end a lock, turn off Latch's Screen Time access to unlock everything right away:")
            Text("1. Open Settings and tap Screen Time.")
            Text("2. Tap Apps With Screen Time Access.")
            Text("3. Turn off Latch.")
          }
        } header: {
          Text("Emergency Unlock")
        } footer: {
          Text("If you set a Screen Time passcode, you'll need it here. The lock stays on the hub, so it applies again once you grant access in Latch; ask your AI to end it first.")
        }

        Section {
          Button("Reset AI Key", role: .destructive) { confirmingReset = true }
        }

        Section {
          LabeledContent("Version", value: version)
          if runID.isEmpty {
            LabeledContent("GitHub Run Id") { Text("Local build") }
          } else if let url = URL(string: "https://github.com/Tosd0/latch-mcp/actions/runs/\(runID)") {
            Link(destination: url) { LabeledContent("GitHub Run Id", value: runID) }
          }
        }

        Section {
          Link("Source Code", destination: URL(string: "https://github.com/Tosd0/latch-mcp")!)
          Link("Privacy Policy", destination: URL(string: "https://api.latchmcp.cn/privacy")!)
          // 国区上架要求在 App 里显眼处标出 App 备案号。
          Link(destination: URL(string: "https://beian.miit.gov.cn/")!) {
            LabeledContent("ICP Filing", value: "京ICP备2026087440号-1A")
          }
        }
      }
      .navigationTitle("Settings")
      .toolbarTitleDisplayMode(.inlineLarge)
      .confirmationDialog("Reset AI Key?", isPresented: $confirmingReset, titleVisibility: .visible) {
        Button("Reset", role: .destructive) {
          Task {
            do { try await model.resetAIKey() } catch { resetError = error.localizedDescription }
          }
        }
      } message: {
        Text("The old key stops working right away. Update the address or header in your AI afterwards.")
      }
      .alert("Couldn't Reset", isPresented: Binding(get: { resetError != nil }, set: { if !$0 { resetError = nil } })) {
        Button("OK") { resetError = nil }
      } message: {
        Text(verbatim: resetError ?? "")
      }
    }
  }
}
