import AppKit
import OrivVault
import SwiftUI

/// What the Passwords window's list shows.
enum PasswordsScope: Hashable {
    case all, codes, security, deleted

    var title: String {
        switch self {
        case .all: "Passwords"
        case .codes: PasswordsCodeText.listTitle
        case .security: "Security"
        case .deleted: "Recently Deleted"
        }
    }

    var symbol: String {
        switch self {
        case .all: "key.fill"
        case .codes: "lock.rotation"
        case .security: "exclamationmark.shield.fill"
        case .deleted: "trash.fill"
        }
    }
}

/// A category above the list, such as Security or Recently Deleted.
struct PasswordsScopeRow: View {
    @Environment(\.browserTheme) private var theme
    let scope: PasswordsScope
    let count: Int
    let ink: Color
    var symbol: String? = nil
    /// What the count means, for VoiceOver: “3 passwords need attention”.
    var countLabel: String? = nil
    var hovered = false

    // oriv:raw-metric Matches the list's 28-point site icons.
    private static let icon: CGFloat = 28

    var body: some View {
        HStack(spacing: OrivSpacing.medium) {
            Image(systemName: symbol ?? scope.symbol)
                .font(OrivType.detail)
                .foregroundStyle(ink)
                .frame(width: Self.icon, height: Self.icon)
                .background(theme.fill, in: RoundedRectangle(cornerRadius: Self.icon * 0.27))
            Text(scope.title).font(OrivType.body).foregroundStyle(theme.text).lineLimit(1)
            Spacer(minLength: 0)
            if count > 0 {
                Text("\(count)").font(OrivType.detail.monospacedDigit()).foregroundStyle(theme.textSecondary)
            }
            Image(systemName: "chevron.forward").font(OrivType.caption).foregroundStyle(theme.textTertiary)
        }
        .padding(.vertical, OrivSpacing.xs)
        .padding(.horizontal, OrivSpacing.small)
        .background(hovered ? theme.fillHover : .clear, in: RoundedRectangle(cornerRadius: OrivRadius.control))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(count > 0 ? "\(scope.title), \(countLabel ?? "\(count)")" : scope.title)
        .accessibilityAddTraits(.isButton)
    }
}

/// The list pane's header inside a category, with the way back to every password.
struct PasswordsScopeHeader<Trailing: View>: View {
    @Environment(\.browserTheme) private var theme
    let scope: PasswordsScope
    let back: () -> Void
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: OrivSpacing.xs) {
            Button(action: back) {
                Label("Passwords", systemImage: "chevron.backward").labelStyle(.iconOnly)
                    .frame(width: OrivTarget.macCompact.width, height: OrivTarget.macCompact.height)
            }
            .orivButton(.quiet)
            .keyboardShortcut("[", modifiers: .command)
            .help("Back to all passwords")
            .accessibilityLabel("Back to all passwords")
            .accessibilityIdentifier("passwordsScopeBack")
            Text(scope.title).font(OrivType.bodyEmphasized).foregroundStyle(theme.text)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            trailing()
        }
        .padding(.horizontal, OrivSpacing.small)
        .frame(minHeight: OrivLayout.sidebarFooterHeight)
    }
}

/// A login's security warning, at the top of its details.
struct PasswordsSecurityCard: View {
    @Environment(\.browserTheme) private var theme
    let entry: VaultEntry
    let issue: VaultSecurityIssue
    let passwords: OrivPasswords

    private var ink: Color { issue.isLeaked ? theme.danger : theme.warning }

    var body: some View {
        VStack(alignment: .leading, spacing: OrivSpacing.small) {
            Label {
                Text(issue.title).font(OrivType.bodyEmphasized).foregroundStyle(theme.text)
                    .accessibilityAddTraits(.isHeader)
            } icon: {
                Image(systemName: issue.symbol).foregroundStyle(ink)
            }
            Text(issue.explanation).font(OrivType.detail).foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: OrivSpacing.small) {
                if let url = entry.changePasswordURL {
                    Button("Change Password on Website") { PasswordsWebsite.open(url) }
                        .orivButton(.primary)
                        .help("Open the website’s page for changing your password")
                        .accessibilityIdentifier("passwordsChangeOnWebsite")
                }
                Button("Hide Warning") { passwords.setHidesSecurityWarnings(true, for: entry) }
                    .orivButton(.secondary)
                    .help("Stop showing warnings for this password")
                    .accessibilityIdentifier("passwordsHideWarning")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsGroupSurface()
        // A tinted edge sets the warning apart from the login's fields below.
        .overlay { RoundedRectangle(cornerRadius: OrivRadius.panel).strokeBorder(ink, lineWidth: 1).opacity(0.6) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("passwordsSecurityCard")
    }
}

/// A quiet line on logins whose warnings the person hid.
struct PasswordsHiddenWarningRow: View {
    @Environment(\.browserTheme) private var theme
    let entry: VaultEntry
    let passwords: OrivPasswords

    var body: some View {
        HStack(spacing: OrivSpacing.xs) {
            Image(systemName: "eye.slash").accessibilityHidden(true)
            Text("Security warnings are hidden for this password.")
            Button("Show Warnings") { passwords.setHidesSecurityWarnings(false, for: entry) }
                .orivButton(.link)
        }
        .font(OrivType.caption).foregroundStyle(theme.textSecondary)
    }
}

/// The Security category's overview, shown until a login is picked.
struct PasswordsSecurityOverview: View {
    @Environment(\.browserTheme) private var theme
    @Bindable var passwords: OrivPasswords
    let issues: [UUID: VaultSecurityIssue]

    // oriv:raw-metric Matches the 40-point item icon in details.
    private static let icon: CGFloat = 40

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: OrivSpacing.large) {
                HStack(spacing: OrivSpacing.medium) {
                    Image(systemName: issues.isEmpty ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                        .font(OrivType.title)
                        .foregroundStyle(issues.isEmpty ? theme.success : issues.hasLeaks ? theme.danger : theme.warning)
                        .frame(width: Self.icon, height: Self.icon)
                        .background(theme.fill, in: RoundedRectangle(cornerRadius: Self.icon * 0.27))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                        Text(OrivStrings.securityRecommendations).font(OrivType.windowTitle).foregroundStyle(theme.text)
                            .accessibilityAddTraits(.isHeader)
                        Text(issues.isEmpty ? "No passwords need attention." : PasswordsSecurityText.count(issues))
                            .font(OrivType.detail).foregroundStyle(theme.textSecondary)
                    }
                }
                if !issues.isEmpty { counts }
                leakCheck
                Text("Weak and reused passwords are found on this Mac. Hidden warnings and items in Recently Deleted aren’t listed.")
                    .font(OrivType.caption).foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(OrivSpacing.xl)
            .frame(maxWidth: OrivLayout.contentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var counts: some View {
        let values = Array(issues.values)
        let rows: [(String, String, Int, Color)] = [
            ("Compromised", "exclamationmark.shield.fill", values.filter(\.isLeaked).count, theme.danger),
            ("Reused", "arrow.triangle.2.circlepath", values.filter(\.isReused).count, theme.warning),
            ("Weak", "exclamationmark.triangle.fill", values.filter(\.isWeak).count, theme.warning),
        ]
        return VStack(alignment: .leading, spacing: OrivSpacing.small) {
            ForEach(Array(rows.filter { $0.2 > 0 }.enumerated()), id: \.offset) { index, row in
                if index > 0 { SettingsRowDivider() }
                HStack(spacing: OrivSpacing.small) {
                    Image(systemName: row.1).foregroundStyle(row.3).frame(width: OrivSpacing.large).accessibilityHidden(true)
                    Text(row.0).font(OrivType.body).foregroundStyle(theme.text)
                    Spacer(minLength: 0)
                    Text("\(row.2)").font(OrivType.body.monospacedDigit()).foregroundStyle(theme.textSecondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsGroupSurface()
    }

    private var leakCheck: some View {
        VStack(alignment: .leading, spacing: OrivSpacing.small) {
            HStack(spacing: OrivSpacing.small) {
                Text(PasswordsSecurityText.leakCheckTitle).font(OrivType.body).foregroundStyle(theme.text)
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
                Toggle(PasswordsSecurityText.leakCheckTitle, isOn: $passwords.leakCheckEnabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .accessibilityIdentifier("passwordsLeakCheckToggle")
            }
            Text(PasswordsSecurityText.leakCheckDetail).font(OrivType.detail).foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if passwords.leakCheckEnabled, let status = PasswordsSecurityText.status(passwords.leakCheck) {
                HStack(spacing: OrivSpacing.xs) {
                    if passwords.leakCheck == .checking { ProgressView().controlSize(.mini) }
                    Text(status)
                }
                .font(OrivType.caption).foregroundStyle(passwords.leakCheck == .failed ? theme.warning : theme.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsGroupSurface()
    }
}

/// An item in Recently Deleted: what it was, when it goes, and the way back.
struct PasswordsDeletedDetail: View {
    @Environment(\.browserTheme) private var theme
    let entry: VaultEntry
    /// “all your devices”, or “this Mac” without iCloud.
    let everywhere: String
    let recover: () -> Void
    let deleteNow: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: OrivSpacing.large) {
                HStack(spacing: OrivSpacing.medium) {
                    PasswordsItemIcon(entry: entry, size: 40)
                    VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                        Text(entry.displayTitle).font(OrivType.windowTitle).foregroundStyle(theme.text)
                            .accessibilityAddTraits(.isHeader)
                        Text(entry.subtitle).font(OrivType.detail).foregroundStyle(theme.textSecondary)
                    }
                }
                VStack(alignment: .leading, spacing: OrivSpacing.small) {
                    if let deletedAt = entry.deletedAt, let removal = entry.removalDate {
                        Text("Deleted \(deletedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(OrivType.body).foregroundStyle(theme.text)
                        Text("Oriv removes it from \(everywhere) on \(removal.formatted(date: .abbreviated, time: .omitted)). Recover it before then to keep it.")
                            .font(OrivType.detail).foregroundStyle(theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if entry.kind == .login, !entry.sites.isEmpty {
                        Text(entry.sites.map(PasswordDraft.display).joined(separator: ", "))
                            .font(OrivType.detail).foregroundStyle(theme.textSecondary)
                            .lineLimit(2).truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .settingsGroupSurface()
                HStack(spacing: OrivSpacing.small) {
                    Button("Recover", action: recover)
                        .orivButton(.primary)
                        .accessibilityIdentifier("passwordsRecoverButton")
                    Button("Delete Now…", role: .destructive, action: deleteNow)
                        .orivButton(.destructive)
                        .accessibilityIdentifier("passwordsDeleteNowButton")
                }
            }
            .padding(OrivSpacing.xl)
            .frame(maxWidth: OrivLayout.contentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

enum PasswordsWebsite {
    /// Opens a page in Oriv itself, in a new tab.
    static func open(_ url: URL) {
        NSWorkspace.shared.open([url], withApplicationAt: Bundle.main.bundleURL, configuration: NSWorkspace.OpenConfiguration())
    }
}
