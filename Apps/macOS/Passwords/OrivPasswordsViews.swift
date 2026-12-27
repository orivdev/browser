import AppKit
import AuthenticationServices
import OrivVault
import SwiftUI

/// Asks to save or update a login the person just sent. Shown over the top of the page, and
/// never steals the keyboard from it.
struct PasswordSavePromptView: View {
    @Environment(\.browserTheme) private var theme
    let prompt: OrivPasswords.SavePrompt
    let passwords: OrivPasswords

    var body: some View {
        VStack(alignment: .leading, spacing: OrivSpacing.medium) {
            HStack(alignment: .top, spacing: OrivSpacing.medium) {
                Image(systemName: "key.fill")
                    .font(OrivType.body).foregroundStyle(theme.accent)
                    .frame(width: OrivSpacing.xl, height: OrivSpacing.xl)
                    .background(theme.fill, in: .circle)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                    Text(prompt.isUpdate ? "Update saved password?" : "Save this password?")
                        .font(OrivType.bodyEmphasized).foregroundStyle(theme.text)
                    Text(account).font(OrivType.detail).foregroundStyle(theme.text)
                        .lineLimit(2).truncationMode(.middle)
                    if prompt.saveFailed {
                        OrivErrorLabel("Oriv couldn’t save this password. Try again.")
                    }
                    Text(prompt.isUpdate ? "The old password moves to this login’s history."
                         : passwords.hasCloud ? "Encrypted and kept in your iCloud." : "Encrypted and kept on this Mac.")
                        .font(OrivType.caption).foregroundStyle(theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, OrivSpacing.xxs)
                }
            }
            HStack(spacing: OrivSpacing.small) {
                if !prompt.isUpdate {
                    Button("Never for This Website") { passwords.neverSave(for: prompt) }
                        .orivButton(.quiet)
                        .foregroundStyle(theme.textSecondary)
                        .accessibilityIdentifier("passwordPromptNever")
                }
                Spacer(minLength: 0)
                Button("Not Now") { passwords.dismiss(prompt) }
                    .orivButton(.secondary)
                    .accessibilityIdentifier("passwordPromptNotNow")
                Button(prompt.isUpdate ? "Update" : "Save") { passwords.accept(prompt) }
                    .orivButton(.primary)
                    .accessibilityIdentifier("passwordPromptSave")
            }
        }
        .padding(OrivSpacing.large)
        // oriv:raw-metric Wide enough for the three actions on one line.
        .frame(width: 360, alignment: .leading)
        .modifier(OrivMaterial.overlay())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(prompt.isUpdate ? "Update saved password" : "Save password")
        .accessibilityIdentifier("passwordSavePrompt")
    }

    private var account: String {
        let username = prompt.submission.username
        return username.isEmpty ? "For \(prompt.site)" : "\(username) on \(prompt.site)"
    }
}

/// The Oriv Passwords groups at the top of Settings → Passwords.
struct OrivPasswordsSettings: View {
    @Environment(\.browserTheme) private var theme
    @Bindable var passwords: OrivPasswords
    @State private var recoveryText = ""
    @State private var recoveryError: String?
    @State private var recovering = false

    var body: some View {
        SettingsGroup("Oriv Passwords", scope: passwords.syncsWithICloud ? "All profiles · Synced with iCloud" : "All profiles on this Mac") {
            SettingRow(detail: "Offers your saved logins on websites, asks to save new ones, and suggests strong passwords on sign-up forms. Every fill needs Touch ID or your Mac password.") {
                Toggle("Save and fill passwords with Oriv", isOn: $passwords.isEnabled)
                    .accessibilityIdentifier("orivPasswordsToggle")
            }
            if passwords.isEnabled { status }
            if passwords.isReady {
                SettingRow(detail: "See, edit and add passwords, or import them from another password manager.") {
                    LabeledContent {
                        HStack(spacing: OrivSpacing.small) {
                            Button("Import…") { PasswordsWindowPresenter.shared.show(importing: true) }
                                .orivButton(.secondary)
                                .accessibilityLabel("Import passwords")
                                .accessibilityIdentifier("orivPasswordsImportButton")
                            Button(OrivStrings.openPasswords) { PasswordsWindowPresenter.shared.show() }
                                .orivButton(.secondary)
                                .accessibilityIdentifier("orivPasswordsOpenButton")
                        }
                    } label: {
                        let count = passwords.vault.entries.filter { $0.kind == .login }.count
                        Text(count == 0 ? "Saved passwords" : "Saved passwords (\(count))").font(OrivType.body)
                    }
                }
                SettingRow(detail: "Find a login and copy its user name, password or code from any app, while Oriv is running.") {
                    Toggle("Show in the menu bar", isOn: Bindable(PasswordsMenuBar.shared).isShown)
                        .accessibilityIdentifier("orivPasswordsMenuBarToggle")
                }
                if passwords.offersAutoFill { PasswordsAutoFillRow() }
            }
        }
        if passwords.isEnabled, !passwords.neverSave.isEmpty {
            SettingsGroup("Never saved", detail: "Oriv won’t offer to save passwords on these websites. This list stays on this Mac.") {
                ForEach(passwords.neverSave, id: \.self) { origin in
                    HStack {
                        Text(URL(string: origin)?.host(percentEncoded: false) ?? origin).font(OrivType.body).lineLimit(1)
                        Spacer(minLength: OrivSpacing.small)
                        Button("Allow") { passwords.allowSaving(origin) }
                            .orivButton(.secondary)
                            .accessibilityLabel("Allow saving passwords on \(URL(string: origin)?.host(percentEncoded: false) ?? origin)")
                    }
                }
            }
        }
    }

    @ViewBuilder private var status: some View {
        switch passwords.status {
        case .off, .starting:
            HStack(spacing: OrivSpacing.small) {
                ProgressView().controlSize(.small)
                Text("Opening your passwords…").font(OrivType.detail).foregroundStyle(theme.textSecondary)
            }
        case .needsRecoveryKey:
            SettingRow(detail: "Passwords from your other devices are in iCloud. Enter the recovery key you saved when you set up Oriv Passwords.") {
                HStack(spacing: OrivSpacing.small) {
                    TextField("Recovery key", text: $recoveryText, prompt: Text("XXXX-XXXX-XXXX-XXXX-XXXX-XXXX-XXXX"))
                        .textFieldStyle(.roundedBorder)
                        .font(OrivType.body.monospaced())
                        .onSubmit(recover)
                    Button("Unlock", action: recover)
                        .orivButton(.primary, busy: recovering)
                        .disabled(recovering || recoveryText.isEmpty)
                }
            }
            if let recoveryError { OrivErrorLabel(recoveryError) }
        case .failed(let message):
            SettingRow(detail: message) {
                LabeledContent("Oriv Passwords couldn’t open") {
                    Button(OrivStrings.tryAgain) { passwords.retry() }.orivButton(.secondary)
                }
            }
        case .ready:
            if passwords.vault.unreadableCount > 0 {
                Text("\(OrivStrings.count(passwords.vault.unreadableCount, "saved item", "saved items")) came from a newer Oriv or another key. Oriv keeps \(passwords.vault.unreadableCount == 1 ? "it" : "them") unchanged.")
                    .font(OrivType.caption).foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            SettingRow(detail: syncDetail) {
                LabeledContent("iCloud Sync") { Text(syncSummary).foregroundStyle(theme.textSecondary) }
            }
        }
    }

    private var syncSummary: String {
        switch passwords.syncStatus {
        case .thisDeviceOnly: "This Mac only"
        case .waiting: "Waiting"
        case .syncing: "Syncing…"
        case .synced(let date): "Synced \(date.recency)"
        case .partial: "Incomplete"
        case .paused: "Paused"
        }
    }

    private var syncDetail: String? {
        switch passwords.syncStatus {
        case .thisDeviceOnly: "This build of Oriv doesn’t use iCloud, so passwords stay on this Mac."
        case .partial(let message), .paused(let message): message
        default: nil
        }
    }

    private func recover() {
        guard !recovering else { return }
        recovering = true
        Task {
            recoveryError = await passwords.recover(with: recoveryText)
            if recoveryError == nil { recoveryText = "" }
            recovering = false
        }
    }
}

/// Whether Oriv fills passwords outside Oriv, in Safari and other apps, with a way to turn it on.
/// macOS keeps the switch in System Settings → General → AutoFill & Passwords; Oriv can only ask.
struct PasswordsAutoFillRow: View {
    @Environment(\.browserTheme) private var theme
    @State private var isOn: Bool?
    @State private var requesting = false

    var body: some View {
        SettingRow(detail: detail) {
            LabeledContent {
                switch isOn {
                case true?: Text("On").foregroundStyle(theme.textSecondary)
                case false?:
                    Button("Turn On…", action: turnOn)
                        .orivButton(.secondary, busy: requesting)
                        .disabled(requesting)
                        .accessibilityLabel("Turn on Oriv Passwords in Safari and other apps")
                        .accessibilityIdentifier("orivPasswordsAutoFillButton")
                case nil: EmptyView()
                }
            } label: {
                Text("Use in Safari and other apps").font(OrivType.body)
            }
        }
        .accessibilityIdentifier("orivPasswordsAutoFillRow")
        .task { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
    }

    private var detail: String? {
        switch isOn {
        case true?: "Your Oriv passwords appear in login fields in Safari and other apps. Turn this off in System Settings → General → AutoFill & Passwords."
        case false?: "Your Oriv passwords can appear in login fields in Safari and other apps."
        case nil: nil
        }
    }

    private func refresh() async { isOn = await PasswordsAutoFillIdentities.isProviderEnabled() }

    private func turnOn() {
        guard !requesting else { return }
        requesting = true
        Task {
            // Shows macOS's own prompt to allow Oriv; System Settings stays the place to turn it off.
            _ = await ASSettingsHelper.requestToTurnOnCredentialProviderExtension()
            await refresh()
            requesting = false
        }
    }
}

/// Shows a new recovery key once, in its own window so it appears wherever the person is.
@MainActor final class RecoveryKeyPresenter {
    static let shared = RecoveryKeyPresenter(passwords: .shared)
    private let passwords: OrivPasswords
    private var window: NSWindow?
    private var shown: RecoveryKey?
    /// The browser's appearance; set by the app.
    var appearance: () -> BrowserAppearance = { .system }

    init(passwords: OrivPasswords) { self.passwords = passwords }

    func start() { observe() }

    private func observe() {
        withObservationTracking { _ = passwords.newRecoveryKey } onChange: { [weak self] in
            Task { @MainActor in self?.update(); self?.observe() }
        }
        update()
    }

    private func update() {
        guard let key = passwords.newRecoveryKey else { window?.close(); window = nil; shown = nil; return }
        guard window == nil || shown != key else { return }
        window?.close()
        shown = key
        let view = RecoveryKeyView(recoveryKey: key.displayString, confirm: { [passwords] in await passwords.confirm(key) }, close: { [passwords] in passwords.closeRecoveryKey(key) })
            .browserAppearance(appearance())
        let window = BackgroundUIMode.Window(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentViewController = NSHostingController(rootView: view)
        window.title = "Oriv Passwords Recovery Key"
        window.isReleasedWhenClosed = false
        window.center()
        BackgroundUIMode.show(window, key: true, activate: true)
        self.window = window
    }
}

struct RecoveryKeyView: View {
    @Environment(\.browserTheme) private var theme
    let recoveryKey: String
    var confirm: () async -> OrivPasswords.RecoveryKeyAnswer = { .saved }
    var close: () -> Void = {}
    @State private var saved = false
    @State private var answering = RecoveryKeyAnswering()

    var body: some View {
        VStack(alignment: .leading, spacing: OrivSpacing.large) {
            if answering.answer == .otherKeyInUse { notInUse } else { question }
        }
        .padding(OrivSpacing.xl)
        // oriv:raw-metric Fits the 34-character key at title size on one line.
        .frame(width: 520)
        .tint(theme.accent)
    }

    @ViewBuilder private var notInUse: some View {
        VStack(alignment: .leading, spacing: OrivSpacing.small) {
            Text(OrivStrings.recoveryKeyNotInUse).font(OrivType.title).foregroundStyle(theme.text)
            Text(OrivStrings.recoveryKeyNotInUseDetail).font(OrivType.body).foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Spacer()
            OrivSheetDone(role: .primary, identifier: "recoveryKeyClose", action: close)
        }
    }

    @ViewBuilder private var question: some View {
        VStack(alignment: .leading, spacing: OrivSpacing.small) {
            HStack(spacing: OrivSpacing.medium) {
                Image(systemName: "key.viewfinder").font(OrivType.title).foregroundStyle(theme.accent)
                    .accessibilityHidden(true)
                Text("Save your recovery key").font(OrivType.title).foregroundStyle(theme.text)
            }
            Text(OrivStrings.recoveryKeyDetail)
                .font(OrivType.body).foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        Text(recoveryKey)
            .font(OrivType.title.monospaced())
            .foregroundStyle(theme.text)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity)
            .padding(OrivSpacing.large)
            .background(theme.fill, in: RoundedRectangle(cornerRadius: OrivRadius.panel))
            .orivOutline()
            .accessibilityLabel("Recovery key")
            .accessibilityValue(recoveryKey.map(String.init).joined(separator: " "))
            .accessibilityIdentifier("recoveryKeyText")
        HStack(spacing: OrivSpacing.medium) {
            OrivCopyButton(name: "Copy recovery key", role: .secondary, announcement: "Recovery key copied", copy: copy)
            Text("Keep it somewhere safe and offline, such as written down with your important papers.")
                .font(OrivType.caption).foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        Divider()
        Toggle("I’ve saved my recovery key", isOn: $saved)
            .accessibilityIdentifier("recoveryKeySaved")
        if let problem = answering.problem { OrivErrorLabel(problem) }
        HStack(spacing: OrivSpacing.small) {
            Spacer()
            if answering.isSending { ProgressView().controlSize(.small) }
            if answering.offersNotNow {
                Button("Not Now", action: close).orivButton(.secondary).accessibilityIdentifier("recoveryKeyNotNow")
            }
            OrivSheetDone(role: .primary, identifier: "recoveryKeyDone", action: { answering.send(confirm) })
                .disabled(!saved || answering.isSending)
        }
    }

    private func copy() -> Bool {
        let pasteboard = NSPasteboard.general
        // The key stays on this Mac, out of Universal Clipboard.
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        let took = pasteboard.setString(recoveryKey, forType: .string)
        // Clipboard managers that honor this skip the key.
        pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        return took
    }
}
