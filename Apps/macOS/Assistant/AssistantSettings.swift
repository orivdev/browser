import BrowserEngine
import SwiftUI

struct AssistantSettings: View {
    @Bindable var preferences: AssistantPreferences

    var body: some View {
        Group {
            SettingsGroup("Assistant", scope: "All profiles on this Mac") {
                SettingRow(detail: "Open the assistant with ⌃⌘A. A conversation stays in its tab until you clear it, close the tab or quit Oriv.") {
                    Toggle("Ask about this page", isOn: $preferences.enabled)
                        .accessibilityIdentifier("assistantEnabled")
                }
                SettingRow(detail: preferences.services.onDeviceAvailable
                           ? "On this Mac is available. It needs no key and nothing leaves your Mac."
                           : "On this Mac is unavailable. It needs no key.") {
                    BrowsingPreferencePicker(title: "Default model", selection: $preferences.model,
                                             options: preferences.services.models, label: \.name)
                }
                if preferences.services.disconnected {
                    Text("The assistant isn’t connected in this build. Keys can’t be saved yet.").font(OrivType.detail)
                }
            }
            ServiceKey(service: .anthropic, address: "https://platform.claude.com/settings/keys", preferences: preferences)
            ServiceKey(service: .openAI, address: "https://platform.openai.com/api-keys", preferences: preferences)
        }
    }
}

private struct ServiceKey: View {
    @Environment(\.browserTheme) private var theme
    let service: AssistantService
    let address: String
    let preferences: AssistantPreferences
    @State private var input = ""
    @State private var problem: String?

    var body: some View {
        SettingsGroup(service.title) {
            SettingRow(detail: "When you send, \(service.title) receives the conversation and attached page text. \(service.title) bills you for use.") {
                HStack(spacing: OrivSpacing.small) {
                    if preferences.saved.contains(service) {
                        Label("Key saved", systemImage: "checkmark").foregroundStyle(theme.text)
                        Spacer()
                        Button("Remove") {
                            do { try preferences.remove(service); problem = nil }
                            catch { problem = "Oriv couldn’t remove the key." }
                        }
                        .orivButton(.secondary)
                        .accessibilityLabel("Remove \(service.title) key")
                    } else {
                        SecureField("\(service.title) API key", text: $input)
                            .autocorrectionDisabled()
                            .onSubmit(save)
                        Button("Save", action: save).orivButton(.secondary)
                            .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || preferences.services.disconnected)
                            .accessibilityLabel("Save \(service.title) key")
                    }
                }
            }
            if let problem { Text(problem).foregroundStyle(theme.danger).font(OrivType.detail) }
            if let url = URL(string: address) { Link("Get a key from \(service.title)", destination: url).font(OrivType.detail) }
        }
        .onDisappear { input = "" }
    }

    private func save() {
        guard !preferences.services.disconnected else { return }
        defer { input = "" }
        do { try preferences.save(input, for: service); problem = nil }
        catch { problem = "Oriv couldn’t save the key." }
    }
}
