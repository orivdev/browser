import AppKit
import OrivVault
import SwiftUI
import UniformTypeIdentifiers

/// Imports another password manager's export: choose the file, review what it holds before
/// anything is saved, then offer to move the unencrypted export to the Trash.
struct PasswordsImportSheet: View {
    enum Step: Equatable {
        case choose
        case review(VaultImportPlan, source: PasswordImportSource)
        case done(VaultImportResult, source: PasswordImportSource, needsExport: Bool)
    }

    enum ConflictChoice: Hashable { case keepSaved, useImported }

    @Environment(\.browserTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let passwords: OrivPasswords
    /// Switches to adding codes from an authenticator app.
    let addCodes: () -> Void
    @State private var step: Step
    @State private var choosing = false
    @State private var reading: URL?
    @State private var error: String?
    @State private var conflictChoice = ConflictChoice.keepSaved
    @State private var isSaving = false
    @State private var trashed = false
    @State private var trashFailed = false

    init(passwords: OrivPasswords, step: Step = .choose, error: String? = nil, addCodes: @escaping () -> Void = {}) {
        self.passwords = passwords
        self.addCodes = addCodes
        _step = State(initialValue: step)
        _error = State(initialValue: error)
    }

    var body: some View {
        Group {
            switch step {
            case .choose: choose
            case .review(let plan, let source): review(plan, source: source)
            case .done(let result, let source, let needsExport): done(result, source: source, needsExport: needsExport)
            }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.commaSeparatedText, .json, .plainText]) { result in
            if case .success(let url) = result { reading = url }
        }
        .task(id: reading) {
            if let reading { await read(reading) }
        }
    }

    // MARK: Steps

    private var choose: some View {
        OrivSheet(title: "Import passwords", subtitle: "Choose a file exported from another password manager.", error: error) {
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
            Label("No file needed from Apple Passwords and apps that support it: choose File → Export Data to Another App there, then Oriv.", systemImage: "arrow.right.arrow.left")
                .font(OrivType.caption).foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Move codes from Google or Microsoft Authenticator…", action: addCodes)
                .orivButton(.link)
                .accessibilityIdentifier("passwordsImportCodes")
            Label("The file is read on this Mac. Passwords are encrypted before they’re saved.", systemImage: "lock.shield")
                .font(OrivType.caption).foregroundStyle(theme.textSecondary)
        } actions: {
            OrivSheetCancel { dismiss() }
            Button("Choose File…") { choosing = true }
                .orivButton(.primary, busy: reading != nil)
                .disabled(reading != nil)
                .keyboardShortcut(.defaultAction)
                .accessibilityLabel("Choose export file")
                .accessibilityIdentifier("passwordsImportChooseButton")
        }
    }

    private func review(_ plan: VaultImportPlan, source: PasswordImportSource) -> some View {
        let changes = plan.changes(replacingConflicts: conflictChoice == .useImported)
        let saving = changes.total
        return OrivSheet(title: "Review import", subtitle: source.subtitle(plan.file), error: error) {
            VStack(alignment: .leading, spacing: OrivSpacing.medium) {
                Text("Import summary").font(OrivType.headline).foregroundStyle(theme.text)
                SettingsRowDivider()
                VStack(spacing: OrivSpacing.small) {
                    ForEach(PasswordImportText.rows(changes), id: \.label) { row in
                        countRow(row.label, row.value, ink: theme.text)
                    }
                    if plan.alreadySaved > 0 {
                        countRow("Already saved", plan.alreadySaved, ink: theme.textSecondary)
                    }
                    if !plan.conflicts.isEmpty && changes.updated == 0 {
                        countRow("Keeping saved passwords", plan.conflicts.count, ink: theme.warning)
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
                    .disabled(isSaving)
                    .labelsHidden()
                    .accessibilityIdentifier("passwordsImportConflictChoice")
                    Text(one ? "The replaced password moves to the login’s history." : "Replaced passwords move to each login’s history.")
                        .font(OrivType.caption).foregroundStyle(theme.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .settingsGroupSurface()
            }
            let skipped = PasswordImportText.skippedLines(plan)
            if !skipped.isEmpty {
                VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                    Text("Not imported").font(OrivType.sectionLabel).foregroundStyle(theme.textSecondary)
                    ForEach(skipped, id: \.self) { line in
                        Text("• \(line)").font(OrivType.caption).foregroundStyle(theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if saving == 0 && plan.conflicts.isEmpty && plan.differentCodes == 0 {
                Text("Everything here is already in Oriv Passwords.")
                    .font(OrivType.caption).foregroundStyle(theme.textSecondary)
            }
        } actions: {
            OrivSheetCancel(isDefault: saving == 0) { dismiss() }
                .disabled(isSaving)
            if saving > 0 {
                Button(PasswordImportText.action(changes)) { apply(plan, source: source) }
                    .orivButton(.primary, busy: isSaving)
                    .disabled(isSaving)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("passwordsImportConfirmButton")
            }
        }
    }

    private func done(_ result: VaultImportResult, source: PasswordImportSource, needsExport: Bool) -> some View {
        OrivSheet(title: "Import complete", subtitle: PasswordImportText.summary(result)) {
            if let file = source.exportFile {
                if needsExport {
                    Label(PasswordImportText.keepExport(file), systemImage: "exclamationmark.triangle")
                        .font(OrivType.detail).foregroundStyle(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else { exportFileCard(file) }
            }
        } actions: {
            OrivSheetDone(role: .primary, identifier: "passwordsImportDone") { dismiss() }
        }
    }

    private func exportFileCard(_ file: URL) -> some View {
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
                    OrivErrorLabel("Oriv couldn’t move the file to the Trash. Delete it in Finder.")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsGroupSurface()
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

    private func read(_ url: URL) async {
        error = nil
        defer { reading = nil }
        do {
            let plan = try await passwords.importPlan(from: url)
            conflictChoice = .keepSaved
            step = .review(plan, source: .file(url))
        } catch {
            guard !Task.isCancelled else { return }
            self.error = PasswordImportText.message(for: error)
        }
    }

    private func apply(_ plan: VaultImportPlan, source: PasswordImportSource) {
        guard !isSaving else { return }
        isSaving = true
        error = nil
        let replacing = conflictChoice == .useImported
        Task {
            defer { isSaving = false }
            do {
                let result = try await passwords.apply(plan, replacingConflicts: replacing)
                step = .done(result, source: source,
                             needsExport: PasswordImportText.needsExport(result, of: plan, replacingConflicts: replacing))
            }
            catch {
                if let stopped = error as? VaultImportStopped { step = .review(stopped.rest, source: source) }
                self.error = PasswordImportText.stopped(error, replacingConflicts: replacing)
            }
        }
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


}
