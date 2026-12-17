import OrivDesign
import OrivVault
import SwiftUI

/// A login's passkey in its details: the account it signs in to and when it was made. The
/// private key never leaves the vault, so there's nothing to show or copy.
struct PasskeySummary: View {
    @Environment(\.browserTheme) private var theme
    let passkey: VaultPasskeyInfo
    /// The login's own user name. When the passkey's matches it, the row doesn't repeat it.
    var username: String? = nil

    var body: some View {
        HStack(alignment: .center, spacing: OrivSpacing.small) {
            Image(systemName: "person.badge.key")
                .font(OrivType.title)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(theme.textSecondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                Text(PasswordsPasskeyText.title(passkey, username: username))
                    .font(OrivType.body).foregroundStyle(theme.text)
                Text(PasswordsPasskeyText.detail(passkey, username: username))
                    .font(OrivType.caption).foregroundStyle(theme.textSecondary)
            }
        }
        #if os(iOS)
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        #endif
        .padding(.vertical, OrivSpacing.xxs)
        .accessibilityElement(children: .combine)
    }
}

enum PasswordsPasskeyText {
    private static func repeatsUsername(_ passkey: VaultPasskeyInfo, _ username: String?) -> Bool {
        passkey.userName.isEmpty || passkey.userName == username
    }

    static func title(_ passkey: VaultPasskeyInfo, username: String? = nil) -> String {
        repeatsUsername(passkey, username) ? "Passkey for \(passkey.relyingParty)" : passkey.userName
    }

    static func detail(_ passkey: VaultPasskeyInfo, username: String? = nil) -> String {
        let created = "Created \(passkey.createdAt.formatted(date: .abbreviated, time: .omitted))"
        return repeatsUsername(passkey, username) ? created : "For \(passkey.relyingParty) · \(created)"
    }

    /// A login with a passkey and no password reads as a passkey everywhere.
    static func isPasskeyOnly(_ entry: VaultEntry) -> Bool {
        entry.kind == .login && entry.passkey != nil && !entry.hasPassword
    }

    static func deleteLabel(_ entry: VaultEntry) -> String {
        entry.kind == .note ? "Delete Note…" : isPasskeyOnly(entry) ? "Delete Passkey…" : "Delete Password…"
    }

    /// The line under a login's title: its website, unless that's the title already.
    static func subtitle(_ entry: VaultEntry) -> String? {
        if entry.kind == .note { return "Secure note" }
        guard let host = entry.displayHost else { return "No website" }
        guard host.caseInsensitiveCompare(entry.displayTitle) == .orderedSame else { return host }
        return isPasskeyOnly(entry) ? "Passkey" : nil
    }

    static let remove = "Remove Passkey"
    static let removeHelp = "You won’t be able to sign in with this passkey anymore. Make sure you have another way to sign in first."
    static let removing = "The passkey is removed when you save."
}
