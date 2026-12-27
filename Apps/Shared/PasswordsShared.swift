import OrivVault
import SwiftUI

/// A site's cached icon or monogram; never fetched from the network here.
struct PasswordsItemIcon: View {
    @Environment(\.browserTheme) private var theme
    let entry: VaultEntry
    let size: CGFloat
    var selected = false

    var body: some View {
        Group {
            if entry.kind == .login, let url = entry.sites.first.flatMap(URL.init(string:)) {
                SiteIdentity(url: url, size: size, isSelected: selected, cachedOnly: true)
            } else {
                Image(systemName: entry.kind == .note ? "note.text" : "key.fill")
                    .font(size > 32 ? OrivType.title : OrivType.detail)
                    .foregroundStyle(selected ? theme.text : theme.textSecondary)
                    .frame(width: size, height: size)
                    .background(theme.fill, in: RoundedRectangle(cornerRadius: size * 0.27))
            }
        }
        .accessibilityHidden(true)
    }
}

/// An icon, a heading, a line of text and actions, centered in the window. On iPhone it scrolls when large
/// text makes it taller than the screen, so its actions can always be reached.
struct PasswordsCenteredState<Actions: View>: View {
    @Environment(\.browserTheme) private var theme
    let symbol: String?
    var ink: Color? = nil
    let title: String
    var message: String? = nil
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        #if os(iOS)
        ScrollView { column.frame(maxWidth: .infinity) }
            .defaultScrollAnchor(.center, for: .alignment)
            .scrollBounceBehavior(.basedOnSize)
        #else
        column.frame(maxWidth: .infinity, maxHeight: .infinity)
        #endif
    }

    private var column: some View {
        VStack(spacing: OrivSpacing.large) {
            if let symbol {
                Image(systemName: symbol).font(OrivType.windowTitle).foregroundStyle(ink ?? theme.textSecondary)
                    // oriv:raw-metric Prominent state emblem.
                    .frame(width: 48, height: 48)
                    .background(theme.fill, in: .circle)
                    .accessibilityHidden(true)
            } else {
                ProgressView()
            }
            VStack(spacing: OrivSpacing.xs) {
                Text(title).font(OrivType.title).foregroundStyle(theme.text).accessibilityAddTraits(.isHeader)
                if let message {
                    Text(message).font(OrivType.body).foregroundStyle(theme.textSecondary)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
            }
            actions()
        }
        // oriv:raw-metric Centered column width for gate and empty states.
        .frame(maxWidth: 380)
        .padding(OrivSpacing.xl)
    }
}

/// What the Passwords window or screen shows until Oriv Passwords is on, open, and unlocked
/// with Touch ID or Face ID.
struct PasswordsGate: View {
    @Environment(\.browserTheme) private var theme
    @Bindable var passwords: OrivPasswords
    /// The iPhone asks for Face ID as soon as the screen appears; the Mac waits for a click.
    var unlocksOnAppear = false
    @State private var unlocking = false
    @State private var presence = PasswordDevice.presence
    @State private var cancelled = false
    @State private var recoveryText = ""
    @State private var recoveryError: String?
    @State private var recovering = false

    /// Touch-sized on iPhone; the Mac keeps its regular controls.
    private static var buttonSize: ControlSize {
        #if os(iOS)
        .large
        #else
        .regular
        #endif
    }

    var body: some View {
        if !passwords.isEnabled {
            PasswordsCenteredState(symbol: "key.fill", title: "Oriv Passwords is off",
                                   message: "Turn it on to save, fill and manage passwords in Oriv.") {
                Button("Turn On Oriv Passwords") { passwords.isEnabled = true }
                    .orivButton(.primary)
                    .controlSize(Self.buttonSize)
                    .accessibilityIdentifier("passwordsTurnOnButton")
            }
        } else {
            switch passwords.status {
            case .off, .starting:
                PasswordsCenteredState(symbol: nil, title: "Opening your passwords…") { EmptyView() }
            case .needsRecoveryKey:
                PasswordsCenteredState(symbol: "key.viewfinder", ink: theme.accent, title: "Enter your recovery key",
                                       message: "Passwords from your other devices are in iCloud. Enter the recovery key you saved when you set up Oriv Passwords.") {
                    VStack(spacing: OrivSpacing.small) {
                        TextField("Recovery key", text: $recoveryText, prompt: Text("XXXX-XXXX-XXXX-XXXX-XXXX-XXXX-XXXX"))
                            .textFieldStyle(.roundedBorder)
                            .font(OrivType.body.monospaced())
                            .controlSize(Self.buttonSize)
                            #if os(iOS)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            #endif
                            .onSubmit(recover)
                            .accessibilityIdentifier("passwordsRecoveryField")
                        if let recoveryError {
                            OrivErrorLabel(recoveryError)
                        }
                        Button("Unlock", action: recover)
                            .orivButton(.primary, busy: recovering)
                            .controlSize(Self.buttonSize)
                            .disabled(recovering || recoveryText.isEmpty)
                    }
                }
            case .failed(let message):
                PasswordsCenteredState(symbol: "exclamationmark.triangle.fill", ink: theme.warning,
                                       title: "Oriv Passwords couldn’t open", message: message) {
                    Button(OrivStrings.tryAgain) { passwords.retry() }.orivButton(.primary).controlSize(Self.buttonSize)
                }
            case .ready:
                PasswordsCenteredState(symbol: "lock.fill", ink: theme.accent, title: "Oriv Passwords is locked",
                                       message: cancelled ? "\(presence.prefix(1).uppercased() + presence.dropFirst()) is needed to see your passwords."
                                       : "Use \(presence) to see your saved passwords.") {
                    Button("Unlock") { unlock() }
                        .orivButton(.primary, busy: unlocking)
                        .controlSize(Self.buttonSize)
                        .keyboardShortcut(.defaultAction)
                        .disabled(unlocking)
                        .accessibilityLabel("Unlock Oriv Passwords")
                        .accessibilityIdentifier("passwordsUnlockButton")
                }
                .task {
                    guard unlocksOnAppear, !cancelled, !unlocking else { return }
                    unlock()
                }
            }
        }
    }

    private func unlock() {
        unlocking = true
        Task {
            cancelled = !(await passwords.unlockWindow())
            unlocking = false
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

/// What came of Done on the recovery key screen.
@MainActor @Observable final class RecoveryKeyAnswering {
    private(set) var answer: OrivPasswords.RecoveryKeyAnswer?
    private(set) var isSending = false
    /// iCloud can take minutes to give up, and nobody has to wait for it.
    private(set) var offersNotNow = false
    @ObservationIgnored private let patience: Duration

    init(patience: Duration = .seconds(5)) { self.patience = patience }

    var problem: String? { if case .failed(let text) = answer, !isSending { text } else { nil } }

    func send(_ confirm: @escaping () async -> OrivPasswords.RecoveryKeyAnswer) {
        guard !isSending else { return }
        isSending = true
        let waiting = Task {
            try await Task.sleep(for: patience)
            offersNotNow = true
        }
        Task {
            answer = await confirm()
            waiting.cancel()
            isSending = false
            if problem != nil { offersNotNow = true }
        }
    }
}
