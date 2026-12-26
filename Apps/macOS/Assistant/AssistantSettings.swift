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
                SettingRow(detail: preferences.deviceDetail) {
                    BrowsingPreferencePicker(title: "Default model", selection: $preferences.model,
                                             options: preferences.services.models, label: \.name)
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
    @State private var confirmsRemoval = false

    var body: some View {
        SettingsGroup(service.title) {
            SettingRow(detail: "When you send, \(service.title) receives the conversation and attached page text. \(service.title) bills you for use.") {
                HStack(spacing: OrivSpacing.small) {
                    if preferences.saved.contains(service) {
                        Label("Key saved", systemImage: "checkmark").foregroundStyle(theme.text)
                        Spacer()
                        Button("Remove…") { confirmsRemoval = true }
                            .orivButton(.secondary)
                            .accessibilityLabel("Remove \(service.title) key…")
                    } else {
                        SecureField("\(service.title) API key", text: $input)
                            .autocorrectionDisabled()
                            .onSubmit(save)
                        Button("Save", action: save).orivButton(.secondary)
                            .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .accessibilityLabel("Save \(service.title) key")
                    }
                }
            }
            if let problem { OrivErrorLabel(problem) }
            if let url = URL(string: address) { Link("Get a key from \(service.title)", destination: url).font(OrivType.detail).foregroundStyle(theme.accent) }
        }
        .onDisappear { input = "" }
        .confirmationDialog("Remove the \(service.title) key?", isPresented: $confirmsRemoval) {
            Button("Remove Key", role: .destructive, action: remove)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Oriv deletes it from this Mac’s keychain. To use \(service.title) again, you’ll need to enter a key.")
        }
    }

    private func remove() {
        do { try preferences.remove(service); problem = nil }
        catch { problem = "Oriv couldn’t remove the key. Check that your keychain is unlocked." }
    }

    private func save() {
        defer { input = "" }
        do { try preferences.save(input, for: service); problem = nil }
        catch AssistantProblem.keyRefused { problem = "Check the key for spaces or missing characters." }
        catch { problem = "Oriv couldn’t save the key. Check that your keychain is unlocked." }
    }
}
