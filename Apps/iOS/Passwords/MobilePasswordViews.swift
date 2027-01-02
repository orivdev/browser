import OrivVault
import SwiftUI
import UIKit

/// Saved logins or a strong password for the focused field. It takes the place of the address
/// bar above the keyboard, so the page keeps its room, and never shows a saved password.
struct MobilePasswordStrip: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    let assistant: MobilePasswordAssistant
    @State private var presence = PasswordDevice.presence
    @State private var taps = 0

    var body: some View {
        content
            .padding(.horizontal, OrivSpacing.medium)
            .padding(.top, OrivSpacing.small)
            .sensoryFeedback(.selection, trigger: taps)
            .sensoryFeedback(.success, trigger: assistant.fills)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Password suggestions")
            .accessibilityIdentifier("passwordSuggestionBar")
    }

    /// A strong password needs the room, so the Passwords button keeps its title only beside one login.
    private var titledPicker: Bool {
        guard assistant.items.count <= 1, !typeSize.isAccessibilitySize else { return false }
        if case .strongPassword = assistant.items.first { return false }
        return true
    }

    private var content: some View {
        HStack(spacing: OrivSpacing.small) {
            if assistant.items.count == 1, let item = assistant.items.first {
                chip(item, index: 0).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: OrivSpacing.small) {
                        ForEach(Array(assistant.items.enumerated()), id: \.element.id) { index, item in
                            chip(item, index: index)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollEdgeEffectStyle(.soft, for: .horizontal)
                // A straight edge: the next login peeks without its glass reaching under the buttons.
                .clipShape(Rectangle())
            }
            // Only the fixed buttons share a glass container; one spanning the scroll view
            // would draw the chips outside its clip.
            GlassEffectContainer(spacing: OrivSpacing.small) { trailingButtons }
        }
    }

    @ViewBuilder private var trailingButtons: some View {
        HStack(spacing: OrivSpacing.small) {
            Button { assistant.openPicker() } label: {
                Group {
                    if titledPicker {
                        Label("Passwords…", systemImage: "key").labelStyle(.titleAndIcon)
                            .padding(.horizontal, OrivSpacing.medium)
                    } else {
                        Label("Passwords…", systemImage: "key").labelStyle(.iconOnly)
                    }
                }
                .font(OrivType.detail.weight(.medium))
                .foregroundStyle(theme.text)
                .frame(minWidth: OrivTarget.touchBar.width, minHeight: OrivTarget.touchBar.height)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .modifier(OrivMaterial.control())
            .fixedSize()
            .accessibilityLabel("Passwords")
            .accessibilityHint("Shows all saved passwords")
            .accessibilityIdentifier("passwordSuggestionOpenPasswords")
            BarButton {
                Button { assistant.dismiss() } label: { BarButtonIcon(symbol: "xmark", secondary: true) }
            }
            .accessibilityLabel("Dismiss password suggestions")
            .accessibilityIdentifier("passwordSuggestionDismiss")
        }
    }

    private func chip(_ item: PasswordSuggestion, index: Int) -> some View {
        let strong = if case .strongPassword = item { true } else { false }
        let isCode = if case .code = item { true } else { false }
        let peeks = assistant.items.count > 1
        return Button { taps += 1; assistant.choose(item) } label: {
            HStack(spacing: OrivSpacing.small) {
                Image(systemName: strong ? "key.horizontal.fill" : isCode ? "lock.rotation" : "key.fill")
                    .font(OrivType.body).foregroundStyle(theme.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: .zero) {
                    Text(title(item)).font(OrivType.detail.weight(.semibold)).foregroundStyle(theme.text)
                        .lineLimit(1)
                    Text(detail(item))
                        .font(strong ? OrivType.caption.monospaced() : OrivType.caption)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1).truncationMode(.middle)
                        .minimumScaleFactor(strong ? 0.85 : 1)
                        .layoutPriority(1)
                }
            }
            .padding(.horizontal, OrivSpacing.medium)
            .padding(.vertical, OrivSpacing.xs)
            .frame(minHeight: OrivTarget.touchBar.height)
            // oriv:raw-metric Keeps a second login peeking on iPhone; a lone chip takes the room it has.
            .frame(maxWidth: peeks ? (strong ? 260 : 230) : .infinity, alignment: .leading)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .modifier(OrivMaterial.control())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(strong ? "Use strong password" : isCode ? "Fill verification code for \(detail(item))" : "Fill \(title(item)) for \(detail(item))")
        .accessibilityValue(strong ? detail(item) : "")
        .accessibilityHint(strong ? "Fills and saves a new strong password to Oriv Passwords" : "Confirms with \(presence), then fills the form")
        .accessibilityIdentifier(strong ? "passwordSuggestionStrong" : "passwordSuggestion-\(index)")
    }

    private func title(_ item: PasswordSuggestion) -> String {
        switch item {
        case .login(let entry): entry.username.isEmpty ? "No user name" : entry.username
        case .strongPassword: "Use Strong Password"
        case .code: OrivStrings.verificationCode
        }
    }

    private func detail(_ item: PasswordSuggestion) -> String {
        switch item {
        case .login(let entry): entry.otherHost ?? entry.displayTitle
        case .strongPassword(let password): password
        case .code(let entry): entry.username.isEmpty ? entry.displayTitle : "\(entry.displayTitle) · \(entry.username)"
        }
    }
}

/// Asks to save or update a login the person just sent. It floats above the address bar and
/// never takes the keyboard, so a verification code page right after sign-in still works.
struct MobilePasswordSavePrompt: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let prompt: OrivPasswords.SavePrompt
    let passwords: OrivPasswords
    @State private var drag: CGFloat = 0
    @State private var saved = 0
    @State private var declined = 0

    var body: some View {
        // No ×: Not Now is right there.
        PageOverlayCard(title: prompt.isUpdate ? "Update saved password?" : "Save this password?", subtitle: account, symbol: "key.fill") {
            if prompt.saveFailed { OrivErrorLabel("Oriv couldn’t save this password. Try again.") }
            Text(prompt.isUpdate ? "The old password moves to this login’s history."
                 : passwords.hasCloud ? "Encrypted and kept in your iCloud." : "Encrypted and kept on this iPhone.")
                .font(OrivType.detail).foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, OrivSpacing.xs)
            VStack(spacing: OrivSpacing.xs) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: OrivSpacing.small) { actions }
                    VStack(spacing: OrivSpacing.small) { actions }
                }
                if !prompt.isUpdate {
                    Button { declined += 1; passwords.neverSave(for: prompt) } label: {
                        Text("Never for This Website").font(OrivType.detail)
                            .frame(maxWidth: .infinity, minHeight: OrivTarget.touch.height)
                            .contentShape(Rectangle())
                    }
                    .orivButton(.quiet)
                    .foregroundStyle(theme.textSecondary)
                    .accessibilityIdentifier("passwordPromptNever")
                }
            }
        }
        // The bar's own margin is already as wide as the card's.
        .padding(.horizontal, -OrivSpacing.medium)
        .offset(y: max(0, drag))
        .gesture(DragGesture(minimumDistance: OrivSpacing.small)
            .onChanged { drag = $0.translation.height }
            .onEnded { value in
                // A swipe down is Not Now.
                if value.translation.height > 40 || value.predictedEndTranslation.height > 120 {
                    declined += 1
                    passwords.dismiss(prompt)
                } else {
                    withAnimation(reduceMotion ? OrivMotion.fade : OrivMotion.standard) { drag = 0 }
                }
            })
        .sensoryFeedback(.success, trigger: saved)
        .sensoryFeedback(.impact(weight: .light), trigger: declined)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(prompt.isUpdate ? "Update saved password" : "Save password")
        .accessibilityIdentifier("passwordSavePrompt")
        .accessibilityAction(named: "Not Now") { passwords.dismiss(prompt) }
        .onAppear {
            UIAccessibility.post(notification: .announcement,
                                 argument: prompt.isUpdate ? "Update saved password for \(prompt.site)?" : "Save password for \(prompt.site)?")
        }
    }

    @ViewBuilder private var actions: some View {
        Button { declined += 1; passwords.dismiss(prompt) } label: { Text("Not Now").frame(maxWidth: .infinity) }
            .orivButton(.secondary)
            .tint(theme.text)
            .controlSize(.large)
            .accessibilityIdentifier("passwordPromptNotNow")
        Button { if passwords.accept(prompt) { saved += 1 } } label: { Text(prompt.isUpdate ? "Update" : "Save").frame(maxWidth: .infinity) }
            .orivButton(.primary)
            .controlSize(.large)
            .accessibilityIdentifier("passwordPromptSave")
    }

    private var account: String {
        let username = prompt.submission.username
        return username.isEmpty ? "For \(prompt.site)" : "\(username) · \(prompt.site)"
    }
}

/// Covers secrets and private pages in the app switcher while Oriv isn't in front.
struct MobilePasswordsVeil: View {
    @Environment(\.browserTheme) private var theme
    var symbol = "lock.fill"

    var body: some View {
        ZStack {
            theme.surface.ignoresSafeArea()
            Image(systemName: symbol).font(OrivType.windowTitle).foregroundStyle(theme.textSecondary)
        }
        .accessibilityHidden(true)
    }
}

/// Shows a new recovery key once, over everything, until the person says they've saved it.
struct MobileRecoveryKeyView: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorSchemeContrast) private var contrast
    let recoveryKey: String
    var confirm: () async -> OrivPasswords.RecoveryKeyAnswer = { .saved }
    var close: () -> Void = {}
    @State private var answering = RecoveryKeyAnswering()
    @State private var saved = false
    @State private var veiled = UIApplication.shared.applicationState != .active

    var body: some View {
        ScrollView {
            VStack(spacing: OrivSpacing.larger) {
                Image(systemName: "key.viewfinder").font(OrivType.windowTitle).foregroundStyle(theme.accent)
                    // oriv:raw-metric Prominent state emblem, as on the Passwords gate.
                    .frame(width: 48, height: 48)
                    .background(theme.fill, in: .circle)
                    .accessibilityHidden(true)
                VStack(spacing: OrivSpacing.small) {
                    Text(isInUse ? "Save your recovery key" : OrivStrings.recoveryKeyNotInUse).font(OrivType.windowTitle).foregroundStyle(theme.text)
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                    Text(isInUse ? OrivStrings.recoveryKeyDetail : OrivStrings.recoveryKeyNotInUseDetail)
                        .font(OrivType.body).foregroundStyle(theme.textSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if isInUse { key }
            }
            .padding(OrivSpacing.xl)
            .frame(maxWidth: OrivLayout.contentMaxWidth)
            .frame(maxWidth: .infinity)
        }
        .background(theme.surface.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: .zero) {
            VStack(spacing: OrivSpacing.medium) {
                if isInUse {
                    Toggle("I’ve saved my recovery key", isOn: $saved)
                        .font(OrivType.body).foregroundStyle(theme.text)
                        .tint(theme.accent)
                        .accessibilityIdentifier("recoveryKeySaved")
                    if let problem = answering.problem { OrivErrorLabel(problem) }
                    Button { answering.send(confirm) } label: { Text("Done").frame(maxWidth: .infinity) }
                        .orivButton(.primary, busy: answering.isSending)
                        .controlSize(.large)
                        .disabled(!saved)
                        .accessibilityIdentifier("recoveryKeyDone")
                    if answering.offersNotNow {
                        Button(action: close) { Text("Not Now").frame(maxWidth: .infinity) }
                            .orivButton(.secondary)
                            .controlSize(.large)
                            .accessibilityIdentifier("recoveryKeyNotNow")
                    }
                } else {
                    Button(action: close) { Text("Done").frame(maxWidth: .infinity) }
                        .orivButton(.primary)
                        .controlSize(.large)
                        .accessibilityIdentifier("recoveryKeyClose")
                }
            }
            .padding(OrivSpacing.large)
            .frame(maxWidth: .infinity)
            .background(theme.surface.ignoresSafeArea(edges: .bottom))
            .overlay(alignment: .top) { Divider() }
        }
        .overlay { if veiled { MobilePasswordsVeil() } }
        // UIKit presents this screen, so it gets no scene phase.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in veiled = true }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in veiled = false }
        .sensoryFeedback(.success, trigger: answering.answer) { _, answer in answer == .saved }
        .interactiveDismissDisabled(true)
    }

    /// False once iCloud turned out to have another device's key.
    private var isInUse: Bool { answering.answer != .otherKeyInUse }

    @ViewBuilder private var key: some View {
        Text(Self.lines(recoveryKey, groupsPerLine: typeSize.isAccessibilitySize ? 2 : 4))
            .font(OrivType.title.monospaced())
            .foregroundStyle(theme.text)
            .multilineTextAlignment(.center)
            .minimumScaleFactor(0.75)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity)
            .padding(OrivSpacing.large)
            .background(theme.fill, in: RoundedRectangle(cornerRadius: OrivRadius.panel))
            .overlay {
                RoundedRectangle(cornerRadius: OrivRadius.panel)
                    .strokeBorder(contrast == .increased ? theme.separatorStrong : theme.separator,
                                  lineWidth: contrast == .increased ? OrivOutline.enhanced : OrivOutline.hairline)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Recovery key")
            .accessibilityValue(recoveryKey.map(String.init).joined(separator: " "))
            .accessibilityIdentifier("recoveryKeyText")
        OrivCopyButton(name: "Copy recovery key", title: "Copy Recovery Key", role: .secondary, announcement: "Recovery key copied") {
            // Kept off Universal Clipboard, but not cleared, so there's time to store it.
            SecretPasteboard.copy(recoveryKey, secret: true, expires: false)
            return true
        }
        .controlSize(.large)
        .accessibilityIdentifier("recoveryKeyCopy")
        Text("Keep it somewhere safe and offline, such as written down with your important papers.")
            .font(OrivType.caption).foregroundStyle(theme.textSecondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The key in lines of whole groups, so a group never breaks across lines.
    static func lines(_ key: String, groupsPerLine: Int) -> String {
        let groups = key.split(separator: "-").map(String.init)
        return stride(from: 0, to: groups.count, by: groupsPerLine)
            .map { groups[$0..<min($0 + groupsPerLine, groups.count)].joined(separator: "-") }
            .joined(separator: "\n")
    }
}
