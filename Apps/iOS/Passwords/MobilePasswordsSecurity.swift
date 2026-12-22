import OrivVault
import SwiftUI

/// Codes, Security and Recently Deleted, at the top of the Passwords list.
struct MobilePasswordsCategoryRows: View {
    @Environment(\.browserTheme) private var theme
    let passwords: OrivPasswords
    let maskGeneration: Int
    let open: (URL) -> Void
    let edit: (PasswordDraft) -> Void
    let delete: (VaultEntry) -> Void

    var body: some View {
        let issues = passwords.securityIssues
        let deleted = passwords.vault.recentlyDeleted.count
        let codes = passwords.vault.entries.count(where: \.hasOneTimeCode)
        Section {
            NavigationLink {
                MobilePasswordsCodesView(passwords: passwords, maskGeneration: maskGeneration, open: open, edit: edit, delete: delete)
            } label: {
                row(PasswordsCodeText.listTitle, symbol: "lock.rotation", ink: theme.accent, count: codes,
                    countLabel: PasswordsCodeText.count(codes))
            }
            .accessibilityIdentifier("passwordsScope-codes")
            NavigationLink {
                MobilePasswordsSecurityView(passwords: passwords, maskGeneration: maskGeneration, open: open, edit: edit, delete: delete)
            } label: {
                row("Security", symbol: issues.isEmpty ? "checkmark.shield.fill" : "exclamationmark.shield.fill",
                    ink: issues.isEmpty ? theme.success : issues.hasLeaks ? theme.danger : theme.warning, count: issues.count,
                    countLabel: PasswordsSecurityText.count(issues))
            }
            .accessibilityIdentifier("passwordsScope-security")
            if deleted > 0 {
                NavigationLink {
                    MobilePasswordsDeletedView(passwords: passwords)
                } label: {
                    row("Recently Deleted", symbol: "trash.fill", ink: theme.textSecondary, count: deleted,
                        countLabel: PasswordImportText.count(deleted, "item", "items"))
                }
                .accessibilityIdentifier("passwordsScope-deleted")
            }
        }
        .listRowBackground(theme.surfaceRaised)
    }

    private func row(_ title: String, symbol: String, ink: Color, count: Int, countLabel: String) -> some View {
        HStack(spacing: OrivSpacing.medium) {
            Image(systemName: symbol)
                .font(OrivType.body)
                .foregroundStyle(ink)
                .frame(width: OrivSpacing.xxl, height: OrivSpacing.xxl)
                .background(theme.fill, in: RoundedRectangle(cornerRadius: OrivSpacing.xxl * 0.27))
                .accessibilityHidden(true)
            Text(title).font(OrivType.body).foregroundStyle(theme.text)
            Spacer(minLength: 0)
            if count > 0 {
                Text("\(count)").font(OrivType.body.monospacedDigit()).foregroundStyle(theme.textSecondary)
            }
        }
        .frame(minHeight: OrivTarget.touch.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(count > 0 ? "\(title), \(countLabel)" : title)
    }
}

/// Logins whose passwords are weak, reused or found in a leak, and the leak check setting.
struct MobilePasswordsSecurityView: View {
    @Environment(\.browserTheme) private var theme
    @Bindable var passwords: OrivPasswords
    let maskGeneration: Int
    let open: (URL) -> Void
    let edit: (PasswordDraft) -> Void
    let delete: (VaultEntry) -> Void

    var body: some View {
        let issues = passwords.securityIssues
        let flagged = passwords.vault.entries.filter { issues[$0.id] != nil }
            .sorted { (issues[$0.id]?.severity ?? 0) > (issues[$1.id]?.severity ?? 0) }
        List {
            Section {
                HStack(spacing: OrivSpacing.medium) {
                    Image(systemName: issues.isEmpty ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                        .font(OrivType.title)
                        .foregroundStyle(issues.isEmpty ? theme.success : issues.hasLeaks ? theme.danger : theme.warning)
                        .frame(width: OrivTarget.touch.width, height: OrivTarget.touch.height)
                        .background(theme.fill, in: RoundedRectangle(cornerRadius: OrivTarget.touch.width * 0.27))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                        Text("Security Recommendations").font(OrivType.bodyEmphasized).foregroundStyle(theme.text)
                            .accessibilityAddTraits(.isHeader)
                        Text(issues.isEmpty ? "No passwords need attention." : PasswordsSecurityText.count(issues))
                            .font(OrivType.detail).foregroundStyle(theme.textSecondary)
                    }
                }
                .padding(.vertical, OrivSpacing.xs)
                .accessibilityElement(children: .combine)
            }
            .listRowBackground(theme.surfaceRaised)
            Section {
                Toggle(PasswordsSecurityText.leakCheckTitle, isOn: $passwords.leakCheckEnabled)
                    .font(OrivType.body)
                    .tint(theme.accent)
                    .accessibilityIdentifier("passwordsLeakCheckToggle")
                if passwords.leakCheckEnabled, let status = PasswordsSecurityText.status(passwords.leakCheck) {
                    HStack(spacing: OrivSpacing.xs) {
                        if passwords.leakCheck == .checking { ProgressView() }
                        Text(status)
                    }
                    .font(OrivType.detail)
                    .foregroundStyle(passwords.leakCheck == .failed ? theme.warning : theme.textSecondary)
                }
            } footer: {
                Text(PasswordsSecurityText.leakCheckDetail)
            }
            .listRowBackground(theme.surfaceRaised)
            if !flagged.isEmpty {
                Section {
                    ForEach(flagged) { entry in
                        NavigationLink {
                            MobilePasswordDetail(id: entry.id, passwords: passwords, maskGeneration: maskGeneration,
                                                 open: open, edit: edit, delete: delete)
                        } label: {
                            MobilePasswordsSecurityRow(entry: entry, issue: issues[entry.id] ?? VaultSecurityIssue())
                        }
                    }
                } header: {
                    Text("Recommendations")
                } footer: {
                    Text("Hidden warnings and items in Recently Deleted aren’t listed.")
                }
                .listRowBackground(theme.surfaceRaised)
            }
        }
        .orivListStyle(theme)
        .listStyle(.insetGrouped)
        .navigationTitle("Security")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct MobilePasswordsSecurityRow: View {
    @Environment(\.browserTheme) private var theme
    let entry: VaultEntry
    let issue: VaultSecurityIssue

    var body: some View {
        HStack(spacing: OrivSpacing.medium) {
            PasswordsItemIcon(entry: entry, size: OrivSpacing.xxl)
            VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                Text(entry.displayTitle).font(OrivType.body).foregroundStyle(theme.text).lineLimit(1)
                Label {
                    Text(issue.summary)
                } icon: {
                    Image(systemName: issue.symbol).foregroundStyle(issue.isLeaked ? theme.danger : theme.warning)
                }
                .font(OrivType.detail).foregroundStyle(theme.textSecondary)
                .labelStyle(.titleAndIcon)
            }
        }
        .frame(minHeight: OrivTarget.touch.height)
        .accessibilityElement(children: .combine)
    }
}

/// A login's warning, at the top of its details.
struct MobilePasswordsSecuritySection: View {
    @Environment(\.browserTheme) private var theme
    let entry: VaultEntry
    let issue: VaultSecurityIssue
    let passwords: OrivPasswords
    let open: (URL) -> Void

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: OrivSpacing.xs) {
                Label {
                    Text(issue.title).font(OrivType.bodyEmphasized).foregroundStyle(theme.text)
                        .accessibilityAddTraits(.isHeader)
                } icon: {
                    Image(systemName: issue.symbol).foregroundStyle(issue.isLeaked ? theme.danger : theme.warning)
                }
                Text(issue.explanation).font(OrivType.detail).foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, OrivSpacing.xxs)
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            .accessibilityElement(children: .combine)
            if let url = entry.changePasswordURL {
                Button("Change Password on Website") { open(url) }
                    .font(OrivType.bodyEmphasized)
                    .foregroundStyle(theme.accent)
                    .accessibilityIdentifier("passwordsChangeOnWebsite")
            }
            Button("Hide Warning") { passwords.setHidesSecurityWarnings(true, for: entry) }
                .foregroundStyle(theme.textSecondary)
                .accessibilityIdentifier("passwordsHideWarning")
        }
        .listRowBackground(theme.surfaceRaised)
    }
}

/// Items deleted in the last 30 days, with Recover and Delete Now.
struct MobilePasswordsDeletedView: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let passwords: OrivPasswords
    @State private var chosen: VaultEntry?
    @State private var pendingRemoval: VaultEntry?
    @State private var confirmsEmpty = false
    @State private var feedback = 0

    private var deleted: [VaultEntry] {
        passwords.vault.recentlyDeleted.sorted { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
    }

    var body: some View {
        List {
            if deleted.isEmpty {
                BrowserEmptyState("Nothing here. Deleted items stay for 30 days.")
                    .listRowBackground(theme.surfaceRaised).listRowSeparator(.hidden)
            } else {
                Section {
                    ForEach(deleted) { entry in
                        Button { chosen = entry } label: { row(entry) }
                            .tint(.primary)
                            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                Button("Recover", systemImage: "arrow.uturn.backward") { recover(entry) }.tint(theme.accent)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button("Delete Now", systemImage: "trash", role: .destructive) { pendingRemoval = entry }
                            }
                            .contextMenu {
                                Button("Recover", systemImage: "arrow.uturn.backward") { recover(entry) }
                                Button("Delete Now…", systemImage: "trash", role: .destructive) { pendingRemoval = entry }
                            }
                    }
                } footer: {
                    Text("Items are removed from \(PasswordsSecurityText.everywhere(passwords)) 30 days after you delete them.")
                }
                .listRowBackground(theme.surfaceRaised)
            }
        }
        .orivListStyle(theme)
        .listStyle(.insetGrouped)
        .navigationTitle("Recently Deleted")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !deleted.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Delete All", role: .destructive) { confirmsEmpty = true }
                        .accessibilityIdentifier("passwordsEmptyDeleted")
                }
            }
        }
        .confirmationDialog(chosen?.displayTitle ?? "", isPresented: Binding { chosen != nil } set: { if !$0 { chosen = nil } },
                            titleVisibility: .visible, presenting: chosen) { entry in
            Button("Recover") { recover(entry) }
            Button("Delete Now", role: .destructive) { pendingRemoval = entry }
        } message: { entry in Text(entry.removalText()) }
        .confirmationDialog(pendingRemoval.map { "Delete “\($0.displayTitle)” now?" } ?? "",
                            isPresented: Binding { pendingRemoval != nil } set: { if !$0 { pendingRemoval = nil } },
                            titleVisibility: .visible, presenting: pendingRemoval) { entry in
            Button("Delete Now", role: .destructive) { if passwords.deletePermanently(entry) { feedback += 1 } }
                .accessibilityIdentifier("passwordsConfirmDeleteNow")
        } message: { _ in Text("It’s removed from \(PasswordsSecurityText.everywhere(passwords)). This can’t be undone.") }
        .confirmationDialog("Delete everything in Recently Deleted now?", isPresented: $confirmsEmpty, titleVisibility: .visible) {
            Button("Delete All", role: .destructive) { if passwords.emptyRecentlyDeleted() { feedback += 1; dismiss() } }
        } message: {
            Text("\(PasswordImportText.count(deleted.count, "item is", "items are")) removed from \(PasswordsSecurityText.everywhere(passwords)). This can’t be undone.")
        }
        .sensoryFeedback(.success, trigger: feedback)
    }

    private func row(_ entry: VaultEntry) -> some View {
        HStack(spacing: OrivSpacing.medium) {
            PasswordsItemIcon(entry: entry, size: OrivSpacing.xxl)
            VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                Text(entry.displayTitle).font(OrivType.body).foregroundStyle(theme.text).lineLimit(1)
                Text("\(entry.subtitle) · \(entry.removalText())").font(OrivType.detail).foregroundStyle(theme.textSecondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: OrivTarget.touch.height)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows Recover and Delete Now")
    }

    private func recover(_ entry: VaultEntry) {
        if passwords.restore(entry) { feedback += 1 }
    }
}
