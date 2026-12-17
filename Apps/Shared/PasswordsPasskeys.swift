import OrivDesign
import OrivVault
import SwiftUI

/// A login's passkey in its details: the account it signs in to and when it was made. The
/// private key never leaves the vault, so there's nothing to show or copy.
struct PasskeySummary: View {
    @Environment(\.browserTheme) private var theme
    let passkey: VaultPasskeyInfo

    var body: some View {
        VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
            Label(passkey.userName.isEmpty ? passkey.relyingParty : passkey.userName, systemImage: "person.badge.key")
                .font(OrivType.body).foregroundStyle(theme.text)
            Text(PasswordsPasskeyText.detail(passkey))
                .font(OrivType.caption).foregroundStyle(theme.textSecondary)
        }
        .accessibilityElement(children: .combine)
    }
}

enum PasswordsPasskeyText {
    static func detail(_ passkey: VaultPasskeyInfo) -> String {
        "For \(passkey.relyingParty) · Created \(passkey.createdAt.formatted(date: .abbreviated, time: .omitted))"
    }
    static let remove = "Remove Passkey"
    static let removeHelp = "You won’t be able to sign in with this passkey on any of your devices. Make sure the website has another way to sign in first."
    static let removing = "The passkey is removed when you save."
}
