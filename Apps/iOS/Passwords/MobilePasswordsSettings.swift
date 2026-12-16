import SwiftUI

/// The Passwords section of Settings: the Oriv Passwords switch, its status, and the way in.
struct MobilePasswordsSettings: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Bindable var passwords: OrivPasswords
    let open: (URL) -> Void
    @State private var recoveryText = ""
    @State private var recoveryError: String?
    @State private var recovering = false
    @State private var recovered = 0
    @State private var wrongKey = 0
    @State private var presence = PasswordDevice.presence

    var body: some View {
        Section {
            SettingRow(detail: "Offers your saved logins on websites, asks to save new ones, and suggests strong passwords on sign-up forms. Every fill needs \(presence).") {
                Toggle("Save and fill passwords with Oriv", isOn: $passwords.isEnabled)
                .tint(theme.accent)
                .accessibilityIdentifier("orivPasswordsToggle")
            }
            if passwords.isEnabled { status }
            if passwords.isReady {
                NavigationLink { MobilePasswordsView(passwords: passwords, open: open) } label: {
                    let count = passwords.vault.entries.count
                    destination("Passwords", symbol: "key", detail: count > 0 ? "\(count)" : "")
                }
                .accessibilityIdentifier("orivPasswordsOpenRow")
                if passwords.offersAutoFill { MobileAutoFillRow() }
                if !passwords.neverSave.isEmpty {
                    NavigationLink { MobileNeverSavedView(passwords: passwords) } label: {
                        destination("Never saved", symbol: "hand.raised", detail: "\(passwords.neverSave.count)")
                    }
                    .accessibilityIdentifier("orivPasswordsNeverSavedRow")
                }
            }
        } header: {
            HStack(spacing: OrivSpacing.small) { Text("Passwords"); Badge(text: "Beta") }
        } footer: {
            Text(passwords.syncsWithICloud ? "Shared across all profiles · Synced with iCloud." : "Shared across all profiles on this iPhone.")
        }
        .listRowBackground(theme.surfaceRaised)
        .sensoryFeedback(.success, trigger: recovered)
        .sensoryFeedback(.error, trigger: wrongKey)
    }

    @ViewBuilder private var status: some View {
        switch passwords.status {
        case .off, .starting:
            HStack(spacing: OrivSpacing.small) {
                ProgressView()
                Text("Opening your passwords…").font(OrivType.detail).foregroundStyle(theme.textSecondary)
            }
        case .needsRecoveryKey:
            SettingRow(detail: "Passwords from your other devices are in iCloud. Enter the recovery key you saved when you set up Oriv Passwords.") {
                VStack(spacing: OrivSpacing.small) {
                    TextField("Recovery key", text: $recoveryText, prompt: Text("XXXX-XXXX-XXXX-XXXX-XXXX-XXXX-XXXX"))
                        .font(OrivType.body.monospaced())
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .onSubmit(recover)
                        .accessibilityIdentifier("passwordsRecoveryField")
                    if let recoveryError {
                        Text(recoveryError).font(OrivType.caption).foregroundStyle(theme.danger)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button(action: recover) { Text("Unlock").frame(maxWidth: .infinity) }
                        .orivButton(.primary, busy: recovering)
                        .controlSize(.large)
                        .disabled(recovering || recoveryText.isEmpty)
                }
            }
        case .failed(let message):
            SettingRow(detail: message) {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: OrivSpacing.small) {
                        Text("Oriv Passwords couldn’t open")
                        Button("Try Again") { passwords.retry() }.orivButton(.secondary)
                    }
                } else {
                    LabeledContent("Oriv Passwords couldn’t open") {
                        Button("Try Again") { passwords.retry() }.orivButton(.secondary)
                    }
                }
            }
        case .ready:
            if passwords.vault.unreadableCount > 0 {
                Text("\(passwords.vault.unreadableCount) saved items came from a newer Oriv or another key. They’re kept unchanged.")
                    .font(OrivType.caption).foregroundStyle(theme.textSecondary)
            }
            SettingRow(detail: syncDetail) {
                LabeledContent("iCloud Sync") { Text(syncSummary).foregroundStyle(theme.textSecondary) }
            }
        }
    }

    @ViewBuilder private func destination(_ title: String, symbol: String, detail: String) -> some View {
        if typeSize.isAccessibilitySize || detail.isEmpty {
            SettingRow(detail: detail.isEmpty ? nil : detail) { rowLabel(title, symbol, theme) }
        } else {
            LabeledContent { Text(detail).foregroundStyle(theme.textSecondary) } label: { rowLabel(title, symbol, theme) }
        }
    }

    private var syncSummary: String {
        switch passwords.syncStatus {
        case .thisDeviceOnly: "This iPhone only"
        case .waiting: "Waiting"
        case .syncing: "Syncing…"
        case .synced(let date): "Synced \(date.recency)"
        case .paused: "Paused"
        }
    }

    private var syncDetail: String? {
        switch passwords.syncStatus {
        case .thisDeviceOnly: "This build of Oriv doesn’t use iCloud, so passwords stay on this iPhone."
        case .paused(let message): message
        default: nil
        }
    }

    private func recover() {
        guard !recovering else { return }
        recovering = true
        Task {
            recoveryError = await passwords.recover(with: recoveryText)
            if recoveryError == nil { recoveryText = ""; recovered += 1 } else { wrongKey += 1 }
            recovering = false
        }
    }
}

/// Websites where Oriv won't offer to save passwords.
struct MobileNeverSavedView: View {
    @Environment(\.browserTheme) private var theme
    let passwords: OrivPasswords
    @State private var allowed = 0

    var body: some View {
        List {
            Section {
                ForEach(passwords.neverSave, id: \.self) { origin in
                    let host = URL(string: origin)?.host(percentEncoded: false) ?? origin
                    HStack {
                        Text(host).font(OrivType.body).foregroundStyle(theme.text).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: OrivSpacing.small)
                        Button("Allow") { allow(origin) }
                            .orivButton(.secondary)
                            .accessibilityLabel("Allow saving passwords on \(host)")
                    }
                    .frame(minHeight: OrivTarget.touch.height)
                    .swipeActions { Button("Allow") { allow(origin) }.tint(theme.accent) }
                }
            } footer: {
                Text("Oriv won’t offer to save passwords on these websites. This list stays on this iPhone.")
            }
            .listRowBackground(theme.surfaceRaised)
        }
        .orivListStyle(theme)
        .navigationTitle("Never Saved")
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.success, trigger: allowed)
    }

    private func allow(_ origin: String) {
        passwords.allowSaving(origin)
        allowed += 1
    }
}
