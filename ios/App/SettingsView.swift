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
          TextField("e.g. Get the real work done first～", text: $model.message, axis: .vertical)
        } header: {
          Text("Shield Message")
        } footer: {
          Text("Shown on blocked apps. A note from your AI takes its place.")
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
        }
      }
      .navigationTitle("Settings")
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
