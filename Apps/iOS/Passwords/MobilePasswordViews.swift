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
                .clipShape(Capsule())
            }
            Button { assistant.openPicker() } label: {
                Group {
                    if assistant.items.count <= 1 && !typeSize.isAccessibilitySize {
                        Label("Passwords…", systemImage: "key").labelStyle(.titleAndIcon)
                            .padding(.horizontal, OrivSpacing.medium)
                    } else {
                        Label("Passwords…", systemImage: "key").labelStyle(.iconOnly)
                    }
                }
                .font(OrivType.detail.weight(.medium))
                .foregroundStyle(theme.textSecondary)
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
                Button { assistant.dismiss() } label: {
                    Image(systemName: "xmark").font(OrivType.body.weight(.medium)).foregroundStyle(theme.textSecondary)
                        .frame(width: OrivTarget.touchBar.width, height: OrivTarget.touchBar.height)
                        .contentShape(Rectangle())
                }
            }
            .accessibilityLabel("Dismiss password suggestions")
            .accessibilityIdentifier("passwordSuggestionDismiss")
        }
        .padding(.horizontal, OrivSpacing.medium)
        .padding(.top, OrivSpacing.small)
        .sensoryFeedback(.selection, trigger: taps)
        .sensoryFeedback(.success, trigger: assistant.fills)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Password suggestions")
        .accessibilityIdentifier("passwordSuggestionBar")
    }

    private func chip(_ item: PasswordSuggestion, index: Int) -> some View {
        let strong = if case .strongPassword = item { true } else { false }
        return Button { taps += 1; assistant.choose(item) } label: {
            HStack(spacing: OrivSpacing.small) {
                Image(systemName: strong ? "key.horizontal.fill" : "key.fill")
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
                }
            }
            .padding(.horizontal, OrivSpacing.medium)
            .padding(.vertical, OrivSpacing.xs)
            .frame(minHeight: OrivTarget.touchBar.height)
            // oriv:raw-metric Keeps a second login peeking on iPhone; a strong password fits on one line.
            .frame(maxWidth: strong ? 260 : 230, alignment: .leading)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .modifier(OrivMaterial.control())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(strong ? "Use strong password" : "Fill \(title(item)) for \(detail(item))")
        .accessibilityValue(strong ? detail(item) : "")
        .accessibilityHint(strong ? "Fills and saves a new strong password to Oriv Passwords" : "Confirms with \(presence), then fills the form")
        .accessibilityIdentifier(strong ? "passwordSuggestionStrong" : "passwordSuggestion-\(index)")
    }

    private func title(_ item: PasswordSuggestion) -> String {
        switch item {
        case .login(let entry): entry.username.isEmpty ? "No user name" : entry.username
        case .strongPassword: "Use Strong Password"
        }
    }

    private func detail(_ item: PasswordSuggestion) -> String {
        switch item {
        case .login(let entry): entry.displayHost ?? entry.displayTitle
        case .strongPassword(let password): password
        }
    }
}

/// Asks to save or update a login the person just sent. It floats above the address bar and
/// never takes the keyboard, so a verification code page right after sign-in still works.
struct MobilePasswordSavePrompt: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let prompt: OrivPasswords.SavePrompt
    let passwords: OrivPasswords
    @State private var drag: CGFloat = 0
    @State private var saved = 0
    @State private var declined = 0

    var body: some View {
        VStack(alignment: .leading, spacing: OrivSpacing.medium) {
            HStack(alignment: .top, spacing: OrivSpacing.medium) {
                Image(systemName: "key.fill")
                    .font(OrivType.body).foregroundStyle(theme.accent)
                    .frame(width: OrivSpacing.xxl, height: OrivSpacing.xxl)
                    .background(theme.fill, in: .circle)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                    Text(prompt.isUpdate ? "Update saved password?" : "Save this password?")
                        .font(OrivType.headline).foregroundStyle(theme.text)
                    Text(account).font(OrivType.detail).foregroundStyle(theme.text)
                        .lineLimit(2).truncationMode(.middle)
                    Text(prompt.isUpdate ? "The old password moves to this login’s history."
                         : passwords.hasCloud ? "Encrypted and kept in your iCloud." : "Encrypted and kept on this iPhone.")
                        .font(OrivType.caption).foregroundStyle(theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, OrivSpacing.xxs)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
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
        .padding(OrivSpacing.large)
        .modifier(OrivMaterial.overlay(radius: OrivRadius.card))
        .offset(y: max(0, drag))
        .gesture(DragGesture(minimumDistance: OrivSpacing.small)
            .onChanged { drag = $0.translation.height }
            .onEnded { value in
                // A swipe down is Not Now.
                if value.translation.height > 40 || value.predictedEndTranslation.height > 120 {
                    declined += 1
                    passwords.dismiss(prompt)
                } else {
                    withAnimation(reduceMotion ? OrivMotion.reduced : OrivMotion.standard) { drag = 0 }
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
            .controlSize(.large)
            .accessibilityIdentifier("passwordPromptNotNow")
        Button { saved += 1; passwords.accept(prompt) } label: { Text(prompt.isUpdate ? "Update" : "Save").frame(maxWidth: .infinity) }
            .orivButton(.primary)
            .controlSize(.large)
            .accessibilityIdentifier("passwordPromptSave")
    }

    private var account: String {
        let username = prompt.submission.username
        return username.isEmpty ? "For \(prompt.site)" : "\(username) · \(prompt.site)"
    }
}

/// Shows a new recovery key once, over everything, until the person says they've saved it.
struct MobileRecoveryKeyView: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorSchemeContrast) private var contrast
    let recoveryKey: String
    let done: () -> Void
    @State private var saved = false
    @State private var copied = 0
    @State private var finished = 0

    var body: some View {
        ScrollView {
            VStack(spacing: OrivSpacing.larger) {
                Image(systemName: "key.viewfinder").font(OrivType.windowTitle).foregroundStyle(theme.accent)
                    // oriv:raw-metric Prominent state emblem, as on the Passwords gate.
                    .frame(width: 48, height: 48)
                    .background(theme.fill, in: .circle)
                    .accessibilityHidden(true)
                VStack(spacing: OrivSpacing.small) {
                    Text("Save your recovery key").font(OrivType.windowTitle).foregroundStyle(theme.text)
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                    Text("Your Apple devices unlock Oriv Passwords on their own. If you ever lose all of them, or reset iCloud’s end-to-end encryption, this key is the only way to get your passwords back. Oriv can’t show it again.")
                        .font(OrivType.body).foregroundStyle(theme.textSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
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
                Button {
                    // Kept off Universal Clipboard, but not cleared, so there's time to store it.
                    SecretPasteboard.copy(recoveryKey, secret: true, expires: false)
                    copied += 1
                } label: {
                    Label(copied > 0 ? "Copied" : "Copy Recovery Key", systemImage: copied > 0 ? "checkmark" : "doc.on.doc")
                        .frame(maxWidth: .infinity)
                }
                .orivButton(.secondary)
                .controlSize(.large)
                .accessibilityIdentifier("recoveryKeyCopy")
                Text("Keep it somewhere safe and offline, such as written down with your important papers.")
                    .font(OrivType.caption).foregroundStyle(theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(OrivSpacing.xl)
            .frame(maxWidth: OrivLayout.contentMaxWidth)
            .frame(maxWidth: .infinity)
        }
        .background(theme.canvas.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: .zero) {
            VStack(spacing: OrivSpacing.medium) {
                Toggle("I’ve saved my recovery key", isOn: $saved)
                    .font(OrivType.body).foregroundStyle(theme.text)
                    .tint(theme.accent)
                    .accessibilityIdentifier("recoveryKeySaved")
                Button { finished += 1; done() } label: { Text("Done").frame(maxWidth: .infinity) }
                    .orivButton(.primary)
                    .controlSize(.large)
                    .disabled(!saved)
                    .accessibilityIdentifier("recoveryKeyDone")
            }
            .padding(OrivSpacing.large)
            .frame(maxWidth: .infinity)
            .background(theme.surface.ignoresSafeArea(edges: .bottom))
            .overlay(alignment: .top) { Divider() }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: copied)
        .sensoryFeedback(.success, trigger: finished)
        .interactiveDismissDisabled(true)
    }

    /// The key in lines of whole groups, so a group never breaks across lines.
    static func lines(_ key: String, groupsPerLine: Int) -> String {
        let groups = key.split(separator: "-").map(String.init)
        return stride(from: 0, to: groups.count, by: groupsPerLine)
            .map { groups[$0..<min($0 + groupsPerLine, groups.count)].joined(separator: "-") }
            .joined(separator: "\n")
    }
}
