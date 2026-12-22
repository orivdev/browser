import OrivVault
import SwiftUI

/// A strong password Oriv put into the website's change-password form, kept next to the saved
/// one until the person says whether the website took it.
struct PendingPasswordView: View {
    @Environment(\.browserTheme) private var theme
    let entry: VaultEntry
    let date: Date
    let passwords: OrivPasswords
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: OrivSpacing.small) {
            Label {
                Text("Did this password change?").font(OrivType.bodyEmphasized).foregroundStyle(theme.text)
                    .accessibilityAddTraits(.isHeader)
            } icon: {
                Image(systemName: "key.horizontal.fill").foregroundStyle(theme.accent)
            }
            Text(Self.explanation(entry, date))
                .font(OrivType.detail).foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: OrivSpacing.small) { buttons }
                VStack(alignment: .leading, spacing: OrivSpacing.small) { buttons }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("passwordsPendingCard")
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = false }
        }
    }

    @ViewBuilder private var buttons: some View {
        Button("Use New") { passwords.resolvePending(entry, worked: true) }
            .orivButton(.primary)
            .accessibilityLabel("Use new password")
            .accessibilityIdentifier("passwordsPendingUse")
        Button("Keep Old") { passwords.resolvePending(entry, worked: false) }
            .orivButton(.secondary)
            .accessibilityLabel("Keep old password")
            .accessibilityIdentifier("passwordsPendingDiscard")
        Button(copied ? "Copied" : "Copy New") {
            Task {
                guard let password = await passwords.revealPending(entry) else { return }
                SecretPasteboard.copy(password, secret: true)
                copied = true
            }
        }
        .orivButton(.secondary)
        .accessibilityLabel(copied ? "Copied" : "Copy new password")
        .accessibilityIdentifier("passwordsPendingCopy")
    }

    static func explanation(_ entry: VaultEntry, _ date: Date) -> String {
        "Oriv put a new strong password into a form on \(entry.displayHost ?? "the website") \(date.recency), but doesn’t know if the website took it. Your saved password is unchanged. Whichever you don’t choose stays in Password History."
    }
}
