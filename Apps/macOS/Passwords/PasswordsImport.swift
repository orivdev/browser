import AppKit
import OrivVault
import SwiftUI
import UniformTypeIdentifiers

/// Imports another password manager's export: choose the file, review what it holds before
/// anything is saved, then offer to move the unencrypted export to the Trash.
struct PasswordsImportSheet: View {
    enum Step: Equatable {
        case choose
        case review(VaultImportPlan, file: URL)
        case done(VaultImportResult, file: URL)
    }

    enum ConflictChoice: Hashable { case keepSaved, useImported }

    @Environment(\.browserTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let passwords: OrivPasswords
    @State private var step: Step
    @State private var choosing = false
    @State private var error: String?
    @State private var conflictChoice = ConflictChoice.keepSaved
    @State private var trashed = false
    @State private var trashFailed = false

    init(passwords: OrivPasswords, step: Step = .choose) {
        self.passwords = passwords
        _step = State(initialValue: step)
    }

    var body: some View {
        Group {
            switch step {
            case .choose: choose
            case .review(let plan, let file): review(plan, file: file)
            case .done(let result, let file): done(result, file: file)
            }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.commaSeparatedText, .json, .plainText]) { result in
            if case .success(let url) = result { read(url) }
        }
    }

    // MARK: Steps

    private var choose: some View {
        OrivSheet(title: "Import Passwords", subtitle: "Choose a file exported from another password manager.", error: error) {
            VStack(alignment: .leading, spacing: OrivSpacing.small) {
                Text("Supported exports").font(OrivType.headline).foregroundStyle(theme.text)
                VStack(alignment: .leading, spacing: OrivSpacing.xs) {
                ForEach(["Apple Passwords (.csv)", "Chrome, Edge or Brave (.csv)", "Firefox (.csv)",
                         "Bitwarden (.csv, or .json without encryption)"], id: \.self) { format in
                    Label(format, systemImage: "doc.text").font(OrivType.detail).foregroundStyle(theme.textSecondary)
                }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .settingsGroupSurface()
            Label("The file is read on this Mac. Passwords are encrypted before they’re saved.", systemImage: "lock.shield")
                .font(OrivType.caption).foregroundStyle(theme.textSecondary)
        } actions: {
            OrivSheetCancel { dismiss() }
            Button("Choose File…") { choosing = true }
                .orivButton(.primary)
                .keyboardShortcut(.defaultAction)
                .accessibilityLabel("Choose export file")
                .accessibilityIdentifier("passwordsImportChooseButton")
        }
    }

    private func review(_ plan: VaultImportPlan, file: URL) -> some View {
        let total = plan.new.count + plan.alreadySaved + plan.conflicts.count
        let saving = plan.new.count + (conflictChoice == .useImported ? plan.conflicts.count : 0)
        return OrivSheet(title: "Review Import", subtitle: "From \(file.lastPathComponent) (\(plan.file.format.displayName))", error: error) {
            VStack(alignment: .leading, spacing: OrivSpacing.medium) {
                Text("Found \(Self.count(total, "item", "items"))").font(OrivType.headline).foregroundStyle(theme.text)
                SettingsRowDivider()
                VStack(spacing: OrivSpacing.small) {
                    countRow("New", plan.new.count, ink: theme.text)
                    countRow("Already saved", plan.alreadySaved, ink: theme.textSecondary)
                    if !plan.conflicts.isEmpty {
                        countRow("Different from your saved password", plan.conflicts.count, ink: theme.warning)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .settingsGroupSurface()
            if !plan.conflicts.isEmpty {
                VStack(alignment: .leading, spacing: OrivSpacing.small) {
                    let one = plan.conflicts.count == 1
                    Text(one ? "1 login has a different password" : "\(plan.conflicts.count) logins have a different password")
                        .font(OrivType.headline).foregroundStyle(theme.text)
                    Picker("For logins with a different password", selection: $conflictChoice) {
                        Text(one ? "Keep saved password" : "Keep saved passwords").tag(ConflictChoice.keepSaved)
                        Text(one ? "Use imported password" : "Use imported passwords").tag(ConflictChoice.useImported)
                    }
                    .pickerStyle(.radioGroup)
                    .labelsHidden()
                    .accessibilityIdentifier("passwordsImportConflictChoice")
                    Text(one ? "The replaced password moves to the login’s history." : "Replaced passwords move to each login’s history.")
                        .font(OrivType.caption).foregroundStyle(theme.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .settingsGroupSurface()
            }
            let skipped = Self.skippedLines(plan.file)
            if !skipped.isEmpty {
                VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                    Text("Not imported").font(OrivType.sectionLabel).foregroundStyle(theme.textSecondary)
                    ForEach(skipped, id: \.self) { line in
                        Text("• \(line)").font(OrivType.caption).foregroundStyle(theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if saving == 0 {
                Text("Everything in this file is already in Oriv Passwords.")
                    .font(OrivType.caption).foregroundStyle(theme.textSecondary)
            }
        } actions: {
            OrivSheetCancel(isDefault: saving == 0) { dismiss() }
            if saving > 0 {
                Button("Import \(Self.count(saving, "Item", "Items"))") { apply(plan, file: file) }
                    .orivButton(.primary)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("passwordsImportConfirmButton")
            }
        }
    }

    private func done(_ result: VaultImportResult, file: URL) -> some View {
        OrivSheet(title: "Import Complete", subtitle: Self.summary(result)) {
            HStack(alignment: .top, spacing: OrivSpacing.medium) {
                Image(systemName: trashed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(OrivType.title).foregroundStyle(trashed ? theme.success : theme.warning)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: OrivSpacing.small) {
                    Text(trashed ? "Export file moved to the Trash" : "Delete your export file")
                        .font(OrivType.headline).foregroundStyle(theme.text)
                    Text(trashed ? "Empty the Trash when you’re ready to remove it for good."
                         : "\(file.lastPathComponent) isn’t encrypted. Move it to the Trash so your passwords don’t stay readable on this Mac.")
                        .font(OrivType.detail).foregroundStyle(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !trashed {
                        Button("Move Export File to Trash", systemImage: "trash") { trash(file) }
                            .orivButton(.secondary)
                            .accessibilityIdentifier("passwordsImportTrashButton")
                    }
                    if trashFailed {
                        Text("Oriv couldn’t move the file to the Trash. Delete it in Finder.")
                            .font(OrivType.caption).foregroundStyle(theme.danger)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .settingsGroupSurface()
        } actions: {
            Button("Done") { dismiss() }
                .orivButton(.primary)
                .keyboardShortcut(.defaultAction)
        }
    }

    private func countRow(_ label: String, _ value: Int, ink: Color) -> some View {
        HStack {
            Text(label).font(OrivType.body).foregroundStyle(theme.text)
            Spacer(minLength: OrivSpacing.small)
            Text("\(value)").font(OrivType.bodyEmphasized.monospacedDigit()).foregroundStyle(ink)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Actions

    private func read(_ url: URL) {
        error = nil
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url, options: .uncached)
            let plan = try passwords.importPlan(for: data)
            conflictChoice = .keepSaved
            step = .review(plan, file: url)
        } catch {
            self.error = Self.message(for: error)
        }
    }

    private func apply(_ plan: VaultImportPlan, file: URL) {
        guard let result = passwords.apply(plan, replacingConflicts: conflictChoice == .useImported) else {
            error = "Oriv couldn’t save the imported passwords. Nothing was changed."
            return
        }
        error = nil
        step = .done(result, file: file)
    }

    private func trash(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            trashed = true
            trashFailed = false
        } catch {
            trashFailed = true
        }
    }

    // MARK: Text

    static func count(_ value: Int, _ one: String, _ many: String) -> String { "\(value) \(value == 1 ? one : many)" }

    static func summary(_ result: VaultImportResult) -> String {
        switch (result.added, result.updated) {
        case (0, 0): "Nothing needed to change."
        case (let added, 0): "Added \(count(added, "item", "items")) to Oriv Passwords."
        case (0, let updated): "Updated \(count(updated, "password", "passwords")). The previous ones moved to history."
        case (let added, let updated): "Added \(count(added, "item", "items")) and updated \(count(updated, "password", "passwords"))."
        }
    }

    static func skippedLines(_ file: VaultImportFile) -> [String] {
        var lines: [String] = []
        if file.withoutPassword > 0 { lines.append("\(Self.count(file.withoutPassword, "login", "logins")) without a password") }
        if file.unsupported > 0 {
            lines.append("\(Self.count(file.unsupported, "item", "items")) Oriv Passwords can’t hold yet, such as cards or app-only logins")
        }
        if file.verificationCodes > 0 {
            lines.append(file.verificationCodes == 1
                ? "The verification code for 1 login. The login comes in; keep using your current app for its code."
                : "Verification codes for \(file.verificationCodes) logins. The logins come in; keep using your current app for their codes.")
        }
        return lines
    }

    static func message(for error: any Error) -> String {
        switch error {
        case VaultImportError.encrypted:
            "This Bitwarden export is encrypted. Export again as unencrypted JSON or CSV, then import that file."
        case VaultImportError.empty:
            "This file doesn’t have any logins or notes to import."
        case VaultImportError.tooLarge:
            "This file is too large to be a password export."
        case VaultError.locked:
            "Unlock Oriv Passwords, then try again."
        default:
            "Oriv couldn’t read this file. Export your passwords as CSV from Apple Passwords, Chrome, Edge, Brave, Firefox or Bitwarden, or as unencrypted Bitwarden JSON."
        }
    }
}
