import OrivVault
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit

/// One login or note. Passwords stay hidden until the person asks, and hide again after a
/// minute or when Oriv leaves the screen.
struct MobilePasswordDetail: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.siteIcons) private var siteIcons
    let id: UUID
    let passwords: OrivPasswords
    let maskGeneration: Int
    let open: (URL) -> Void
    let edit: (PasswordDraft) -> Void
    /// Called once the person has confirmed it here: the list below is off screen and can’t ask.
    let delete: (VaultEntry) -> Void
    @State private var confirmsDelete = false
    @State private var revealed: String?
    @State private var history: [Int: String] = [:]
    @State private var historyExpanded = false
    @State private var notice: OrivNotice?
    @State private var revealCount = 0
    @State private var clearsHistory = false
    @State private var sharing = false
    @State private var presence = PasswordDevice.presence

    private var entry: VaultEntry? { passwords.vault.entries.first { $0.id == id } }

    var body: some View {
        Group {
            if let entry { content(entry) } else { theme.surface.onAppear { dismiss() } }
        }
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: maskGeneration) { _, _ in mask() }
        .onDisappear { mask() }
        .task(id: revealCount) {
            // Shown passwords hide again when the Face ID check that showed them runs out.
            guard revealCount > 0 else { return }
            try? await Task.sleep(for: .seconds(Vault.presenceLifetime - 5))
            if !Task.isCancelled { mask() }
        }
    }

    private func content(_ entry: VaultEntry) -> some View {
        let details = passwords.details(entry.id)
        return List {
            Section {
                HStack(spacing: OrivSpacing.medium) {
                    PasswordsItemIcon(entry: entry, size: OrivTarget.touch.width)
                    VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                        Text(entry.displayTitle).font(OrivType.title).foregroundStyle(theme.text)
                            .textSelection(.enabled)
                        if let subtitle = PasswordsPasskeyText.subtitle(entry) {
                            Text(subtitle).font(OrivType.detail).foregroundStyle(theme.textSecondary)
                        }
                    }
                }
                .padding(.vertical, OrivSpacing.xs)
            }
            .listRowBackground(theme.surfaceRaised)
            if let date = entry.pendingPasswordDate {
                Section {
                    PendingPasswordView(entry: entry, date: date, passwords: passwords).padding(.vertical, OrivSpacing.xs)
                }
                .listRowBackground(theme.surfaceRaised)
            }
            if entry.kind == .login, let issue = passwords.securityIssues[entry.id] {
                MobilePasswordsSecuritySection(entry: entry, issue: issue, passwords: passwords, open: open)
            }
            if entry.kind == .login {
                Section {
                    username(entry)
                    // A login that signs in with a passkey alone has no password to show.
                    if entry.hasPassword || entry.passkey == nil { password(entry) }
                    if entry.hasOneTimeCode { code(entry) }
                    if let passkey = entry.passkey {
                        field("Passkey") { PasskeySummary(passkey: passkey, username: entry.username) } actions: { EmptyView() }
                    }
                }
                    .listRowBackground(theme.surfaceRaised)
                if !entry.sites.isEmpty {
                    Section(entry.sites.count == 1 ? "Website" : "Websites") {
                        ForEach(entry.sites, id: \.self) { site in website(site) }
                    }
                    .listRowBackground(theme.surfaceRaised)
                }
            }
            if let notes = details?.notes, entry.kind == .note || !notes.isEmpty {
                Section("Notes") {
                    Text(notes.isEmpty ? "No notes" : notes)
                        .font(OrivType.body).foregroundStyle(notes.isEmpty ? theme.textTertiary : theme.text)
                        .textSelection(.enabled)
                        .contextMenu {
                            if !notes.isEmpty {
                                Button("Copy Notes", systemImage: "doc.on.doc") { SecretPasteboard.copy(notes, secret: true); show("Notes copied") }
                            }
                        }
                }
                .listRowBackground(theme.surfaceRaised)
            }
            if entry.kind == .login, let changes = details?.passwordChanges, !changes.isEmpty {
                Section { historyGroup(entry, changes) }
                    .listRowBackground(theme.surfaceRaised)
            }
            if entry.kind == .login {
                Section {
                    Button { sharing = true } label: { Label(PasswordsSharingText.menu, systemImage: "qrcode") }
                        .foregroundStyle(theme.accent)
                        .accessibilityIdentifier("passwordsShareButton")
                }
                .listRowBackground(theme.surfaceRaised)
            }
            Section {
                DestructiveRow(title: PasswordsPasskeyText.deleteLabel(entry), symbol: "trash") { confirmsDelete = true }
                    .accessibilityIdentifier("passwordsDeleteButton")
            } footer: {
                if let details {
                    Text("Created \(details.createdAt.formatted(date: .abbreviated, time: .omitted)) · Changed \(entry.modifiedAt.recency)")
                }
            }
            .listRowBackground(theme.surfaceRaised)
            if entry.kind == .login, entry.hidesSecurityWarnings {
                Section {
                    Button("Show Security Warnings") { passwords.setHidesSecurityWarnings(false, for: entry) }
                        .foregroundStyle(theme.accent)
                } footer: {
                    Text("Warnings about this password are hidden.")
                }
                .listRowBackground(theme.surfaceRaised)
            }
        }
        .orivListStyle(theme)
        .listStyle(.insetGrouped)
        .orivNotice($notice)
        .sheet(isPresented: $sharing) {
            NavigationStack { MobileShareLoginView(entry: entry, passwords: passwords) }
                .passwordsSheetEnvironment(theme: theme, scheme: colorScheme, siteIcons: siteIcons)
        }
        .passwordsDeleteQuestion(entry, isPresented: $confirmsDelete, delete: delete)
        .confirmationDialog("Clear the password history for “\(entry.displayTitle)”?", isPresented: $clearsHistory, titleVisibility: .visible) {
            Button(PasswordsSharingText.clearHistory, role: .destructive) { if passwords.clearHistory(entry) { mask() } }
                .accessibilityIdentifier("passwordsConfirmClearHistory")
        } message: { Text(PasswordsSharingText.clearHistoryDetail) }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Edit") {
                    Task {
                        mask()
                        if let draft = await MobilePasswordsView.draft(for: entry, passwords: passwords) { edit(draft) }
                    }
                }
                .accessibilityIdentifier("passwordsEditButton")
            }
        }
        .modifier(MobileSheetDone())
    }

    // MARK: Rows

    private func username(_ entry: VaultEntry) -> some View {
        field(OrivStrings.userName) {
            Text(entry.username.isEmpty ? "Not set" : entry.username)
                .font(OrivType.body).foregroundStyle(entry.username.isEmpty ? theme.textTertiary : theme.text)
                .textSelection(.enabled)
        } actions: {
            if !entry.username.isEmpty {
                OrivCopyButton(name: "Copy user name", title: nil, announcement: "User name copied") {
                    SecretPasteboard.copy(entry.username, secret: false)
                    return true
                }
                .accessibilityIdentifier("passwordsCopyUsername")
            }
        }
        .contextMenu {
            if !entry.username.isEmpty {
                Button("Copy User Name", systemImage: "person") { SecretPasteboard.copy(entry.username, secret: false); show("User name copied") }
            }
        }
    }

    private func password(_ entry: VaultEntry) -> some View {
        field("Password") {
            if !entry.hasPassword {
                Text("Not set").font(OrivType.body).foregroundStyle(theme.textTertiary)
            } else if let revealed {
                Text(revealed).font(OrivType.body.monospaced()).foregroundStyle(theme.text)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("passwordsPasswordValue")
            } else {
                // A fixed mask, so the length isn't shown before Face ID.
                Button { Task { await reveal(entry) } } label: {
                    Text("••••••••••••").font(OrivType.body.monospaced()).foregroundStyle(theme.text)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Password, hidden")
                .accessibilityHint("Shows the password after \(presence)")
                .accessibilityIdentifier("passwordsPasswordValue")
            }
        } actions: {
            if entry.hasPassword {
                RevealButton(shown: revealed != nil, name: "password") {
                    if revealed == nil { Task { await reveal(entry) } } else { revealed = nil }
                }
                .accessibilityIdentifier("passwordsRevealButton")
                OrivCopyButton(name: "Copy password", title: nil, announcement: "Password copied") { await copyPassword(entry) }
                    .accessibilityIdentifier("passwordsCopyPassword")
            }
        }
        .contextMenu {
            if entry.hasPassword {
                Button(revealed == nil ? "Show Password" : "Hide Password", systemImage: revealed == nil ? "eye" : "eye.slash") {
                    if revealed == nil { Task { await reveal(entry) } } else { revealed = nil }
                }
                Button("Copy Password", systemImage: "doc.on.doc") { Task { if await copyPassword(entry) { show("Password copied") } } }
            }
        }
    }

    private func code(_ entry: VaultEntry) -> some View {
        field(OrivStrings.verificationCode) {
            OneTimeCodeView(entry: entry, passwords: passwords)
        } actions: {
            OrivCopyButton(name: "Copy verification code", title: nil, announcement: "Verification code copied") { copyCode(entry) }
                .accessibilityIdentifier("passwordsCopyCode")
        }
        .contextMenu {
            Button("Copy Verification Code", systemImage: "doc.on.doc") { if copyCode(entry) { show("Verification code copied") } }
        }
    }

    private func copyCode(_ entry: VaultEntry) -> Bool {
        guard let code = passwords.oneTimeCode(entry) else { return false }
        SecretPasteboard.copy(code.code, secret: true)
        return true
    }

    private func website(_ site: String) -> some View {
        Button { if let url = URL(string: site) { open(url) } } label: {
            HStack(spacing: OrivSpacing.small) {
                Text(PasswordDraft.display(site)).font(OrivType.body).foregroundStyle(theme.text)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                // As wide as the copy buttons above it, so the symbols line up.
                Image(systemName: "arrow.up.forward.square").foregroundStyle(theme.textSecondary)
                    .frame(width: OrivTarget.touch.width).accessibilityHidden(true)
            }
            .frame(minHeight: OrivTarget.touch.height)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Open \(PasswordDraft.display(site)) in Oriv")
        .contextMenu {
            Button("Open in Oriv", systemImage: "safari") { if let url = URL(string: site) { open(url) } }
            Button("Copy Website", systemImage: "doc.on.doc") { SecretPasteboard.copy(site, secret: false); show("Website copied") }
        }
    }

    private func historyGroup(_ entry: VaultEntry, _ changes: [Date]) -> some View {
        DisclosureGroup(isExpanded: Binding(get: { historyExpanded }, set: { open in
            if open { Task { await revealHistory(entry, count: changes.count) } } else { historyExpanded = false; history = [:] }
        })) {
            ForEach(Array(changes.enumerated()), id: \.offset) { index, date in
                HStack(spacing: OrivSpacing.small) {
                    VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                        Text(history[index] ?? "••••••••••••").font(OrivType.body.monospaced()).foregroundStyle(theme.text)
                            .textSelection(.enabled)
                        Text("Replaced \(date.formatted(date: .abbreviated, time: .shortened))")
                            .font(OrivType.caption).foregroundStyle(theme.textSecondary)
                    }
                    Spacer(minLength: 0)
                    if let password = history[index] {
                        OrivCopyButton(name: "Copy the password replaced \(date.formatted(date: .abbreviated, time: .omitted))", title: nil,
                                       announcement: "Password copied") {
                            SecretPasteboard.copy(password, secret: true)
                            return true
                        }
                    }
                }
            }
            DestructiveRow(title: OrivStrings.clearPasswordHistory) { clearsHistory = true }
                .accessibilityIdentifier("passwordsClearHistory")
        } label: {
            HStack(spacing: OrivSpacing.small) {
                Text(OrivStrings.passwordHistory).font(OrivType.body).foregroundStyle(theme.text)
                Spacer(minLength: OrivSpacing.small)
                Text("\(changes.count)").font(OrivType.body.monospacedDigit()).foregroundStyle(theme.textSecondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Password history, \(changes.count) previous \(changes.count == 1 ? "password" : "passwords")")
        }
        .tint(theme.textTertiary)
        .accessibilityIdentifier("passwordsHistoryDisclosure")
    }

    private func field<Value: View, Actions: View>(_ label: String, @ViewBuilder value: () -> Value,
                                                   @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: OrivSpacing.small) {
            VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                Text(label).font(OrivType.caption).foregroundStyle(theme.textSecondary)
                value()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: .zero) { actions() }
        }
    }

    // MARK: Actions

    private func mask() {
        revealed = nil
        history = [:]
        historyExpanded = false
    }

    private func reveal(_ entry: VaultEntry) async {
        guard let password = await passwords.reveal(entry) else { return }
        revealed = password
        revealCount += 1
    }

    private func copyPassword(_ entry: VaultEntry) async -> Bool {
        guard let password = await passwords.reveal(entry) else { return false }
        SecretPasteboard.copy(password, secret: true)
        return true
    }

    private func revealHistory(_ entry: VaultEntry, count: Int) async {
        var shown: [Int: String] = [:]
        for index in 0..<count {
            guard let password = await passwords.revealHistory(entry, at: index) else { return }
            shown[index] = password
        }
        history = shown
        historyExpanded = true
        revealCount += 1
    }

    /// For a copy from a menu, which has no button to say it worked.
    private func show(_ message: String) { notice = OrivNotice(message: message) }
}

/// Shows or hides a secret beside its field.
private struct RevealButton: View {
    @Environment(\.browserTheme) private var theme
    let shown: Bool
    let name: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: shown ? "eye.slash" : "eye")
                .frame(width: OrivTarget.touch.width, height: OrivTarget.touch.height)
                .contentShape(Rectangle())
        }
        .orivButton(.quiet)
        .foregroundStyle(theme.textSecondary)
        .accessibilityLabel(shown ? "Hide \(name)" : "Show \(name)")
    }
}

// MARK: Editing

/// Adds or edits a login or note. Nothing is saved until Save.
struct MobilePasswordEditor: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    // oriv:raw-metric Lines up the fields after the longest label, “User name”, at any text size.
    @ScaledMetric(relativeTo: .body) private var labelWidth: CGFloat = 96
    @State var draft: PasswordDraft
    let passwords: OrivPasswords
    /// The page this was opened from, while it's there. Without one, a scan reads the page in the current tab.
    var page: (() -> WKWebView?)? = nil
    let finished: (Bool) -> Void
    @State private var showsPassword = false
    @State private var replacedPassword = false
    @State private var confirmDiscard = false
    @State private var failures = 0
    @State private var suggestions = 0
    @State private var scanNote: PasswordsScanNote?
    /// The saved setup key is as secret as a password, so it starts hidden.
    @State private var showsCode = false
    @State private var scanning = false
    @State private var showsCamera = false
    @State private var choosesPicture = false
    @State private var picture: PhotosPickerItem?
    @FocusState private var titleFocused: Bool

    var body: some View {
        NavigationStack {
            ScrollViewReader { form in
            Form {
                if failures > 0 {
                    Section { OrivErrorLabel("Oriv couldn’t save this item. Try again.") }
                        .listRowBackground(theme.surfaceRaised)
                        .id(Self.failureRow)
                }
                Section {
                    labeled("Title") {
                        TextField("Title", text: $draft.title, prompt: Text(draft.kind == .note ? "Wi-Fi at home" : "GitHub"))
                            .focused($titleFocused)
                            .accessibilityIdentifier("passwordsTitleField")
                    }
                    if draft.kind == .login {
                        labeled(OrivStrings.userName) {
                            TextField(OrivStrings.userName, text: $draft.username, prompt: Text("Optional"))
                                .textContentType(.username)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .accessibilityIdentifier("passwordsUsernameField")
                        }
                        labeled("Password") {
                            Group {
                                // No password content type, so iOS AutoFill doesn't offer its own here.
                                if showsPassword { TextField("Password", text: $draft.password, prompt: Text("Enter password")) }
                                else { SecureField("Password", text: $draft.password, prompt: Text("Enter password")) }
                            }
                            .font(OrivType.body.monospaced())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("passwordsPasswordField")
                            RevealButton(shown: showsPassword, name: "password") { showsPassword.toggle() }
                        }
                        Button {
                            replacedPassword = !draft.isNew && draft.entry?.hasPassword == true
                            draft.password = PasswordGenerator.strongPassword()
                            showsPassword = true
                            suggestions += 1
                        } label: {
                            Label("Suggest Strong Password", systemImage: "key.horizontal").foregroundStyle(theme.accent)
                        }
                        .accessibilityIdentifier("passwordsSuggestButton")
                    }
                } footer: {
                    if replacedPassword { Text("The previous password moves to this login’s history.") }
                }
                .listRowBackground(theme.surfaceRaised)
                // A passkey-only login keeps its passkey in view, above the code.
                if let passkey = draft.entry?.passkey, passkeyFirst { passkeySection(passkey) }
                if draft.kind == .login {
                    Section {
                        HStack(spacing: OrivSpacing.small) {
                            Group {
                                if showsCode { TextField(OrivStrings.verificationCode, text: $draft.oneTimeCode, prompt: Text(PasswordsCodeText.fieldPrompt)) }
                                else { SecureField(OrivStrings.verificationCode, text: $draft.oneTimeCode, prompt: Text(PasswordsCodeText.fieldPrompt)) }
                            }
                            .font(OrivType.body.monospaced())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.asciiCapable)
                            .frame(minHeight: OrivTarget.touch.height)
                            .accessibilityIdentifier("passwordsCodeField")
                            if !draft.oneTimeCode.isEmpty {
                            RevealButton(shown: showsCode, name: "setup key") { showsCode.toggle() }
                            Button { draft.oneTimeCode = ""; scanNote = nil } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .frame(width: OrivTarget.touch.width, height: OrivTarget.touch.height)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(theme.textTertiary)
                            .accessibilityLabel("Remove verification code")
                            }
                        }
                        HStack(spacing: OrivSpacing.small) {
                            Menu {
                                Button(PasswordsCodeText.scanCamera, systemImage: "camera") { showsCamera = true }
                                    .accessibilityIdentifier("passwordsScanCamera")
                                Button(PasswordsCodeText.scanPicture, systemImage: "photo") { choosesPicture = true }
                                    .accessibilityIdentifier("passwordsScanPicture")
                                Button("On the Current Page", systemImage: "safari", action: scan)
                                    .disabled(pageIsUnavailable)
                                    .accessibilityIdentifier("passwordsScanCodeButton")
                            } label: {
                                Label("Scan QR Code", systemImage: "qrcode.viewfinder")
                                    .frame(maxWidth: .infinity, minHeight: OrivTarget.touch.height, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .disabled(scanning)
                            .accessibilityIdentifier("passwordsScanCodeMenu")
                            if scanning { ProgressView().controlSize(.small).accessibilityHidden(true) }
                        }
                        .frame(minHeight: OrivTarget.touch.height)
                    } header: {
                        Text(OrivStrings.verificationCode)
                    } footer: {
                        Text(draft.invalidCode ? PasswordsCodeText.invalid : scanNote?.text ?? PasswordsCodeText.help)
                            .foregroundStyle(draft.invalidCode ? theme.danger : scanNote.map { $0.isProblem ? theme.warning : theme.success } ?? theme.textSecondary)
                    }
                    .listRowBackground(theme.surfaceRaised)
                    if let passkey = draft.entry?.passkey, !passkeyFirst { passkeySection(passkey) }
                    Section {
                        ForEach(draft.sites.indices, id: \.self) { index in
                            HStack(spacing: OrivSpacing.small) {
                                TextField("Website", text: siteBinding(index), prompt: Text("example.com"))
                                    .keyboardType(.URL)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                if draft.sites.count > 1 {
                                    Button { removeSite(index) } label: {
                                        Image(systemName: "minus.circle.fill").foregroundStyle(theme.danger)
                                            .frame(width: OrivTarget.touch.width, height: OrivTarget.touch.height)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Remove website")
                                }
                            }
                            .frame(minHeight: OrivTarget.touch.height)
                        }
                        Button("Add Website", systemImage: "plus") { draft.sites.append("") }
                            .accessibilityIdentifier("passwordsAddWebsiteButton")
                    } header: { Text(draft.sites.count == 1 ? "Website" : "Websites") } footer: {
                        if let invalid = draft.invalidSites.first {
                            Text("“\(invalid)” isn’t a website address.").foregroundStyle(theme.danger)
                        }
                    }
                    .listRowBackground(theme.surfaceRaised)
                }
                Section("Notes") {
                    TextEditor(text: $draft.notes)
                        .font(OrivType.body)
                        .scrollContentBackground(.hidden)
                        // oriv:raw-metric Room for a few lines of notes before it scrolls.
                        .frame(minHeight: 112)
                        .accessibilityLabel("Notes")
                }
                .listRowBackground(theme.surfaceRaised)
            }
            .orivListStyle(theme)
            .scrollDismissesKeyboard(.interactively)
            // Save is in the bar, so the person may be far from the message at the top.
            .onChange(of: failures) { _, _ in form.scrollTo(Self.failureRow, anchor: .top) }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { if draft.isDirty { confirmDiscard = true } else { finished(false) } }
                        .accessibilityIdentifier("passwordsCancelButton")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(!draft.canSave || !draft.invalidSites.isEmpty)
                        .accessibilityIdentifier("passwordsDoneButton")
                }
            }
            .confirmationDialog("Discard your changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Discard Changes", role: .destructive) { finished(false) }
                Button("Keep Editing", role: .cancel) {}
            }
        }
        .interactiveDismissDisabled(draft.isDirty)
        .photosPicker(isPresented: $choosesPicture, selection: $picture, matching: .images)
        .onChange(of: picture) { _, item in if let item { read(item) } }
        .sheet(isPresented: $showsCamera) {
            MobileCodeCameraSheet(theme: theme) { text in
                let collector = PasswordsCodeCollector()
                collector.read(text)
                showsCamera = false
                use(collector)
            }
        }
        .sensoryFeedback(.selection, trigger: suggestions)
        .sensoryFeedback(.error, trigger: failures)
        .sensoryFeedback(trigger: scanNote) { _, note in note.map { $0.isProblem ? .error : .success } }
        .onAppear {
            showsCode = draft.oneTimeCode.isEmpty
            if draft.isNew { titleFocused = true }
        }
    }

    /// A field with its name on the left, like Contacts. At accessibility text sizes the name
    /// goes above the field instead, so neither has to wrap mid-word.
    @ViewBuilder private func labeled<Field: View>(_ label: String, @ViewBuilder field: () -> Field) -> some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                Text(label).font(OrivType.caption).foregroundStyle(theme.textSecondary)
                    .accessibilityHidden(true)
                HStack(spacing: OrivSpacing.small) { field() }
            }
            .frame(minHeight: OrivTarget.touch.height)
        } else {
            HStack(spacing: OrivSpacing.small) {
                Text(label).font(OrivType.body).foregroundStyle(theme.textSecondary)
                    .frame(width: labelWidth, alignment: .leading)
                    .accessibilityHidden(true)
                field()
            }
            .frame(minHeight: OrivTarget.touch.height)
        }
    }

    private static let failureRow = "failure"
    private var pageIsUnavailable: Bool { page.map { $0() == nil } ?? false }

    private var passkeyFirst: Bool { draft.entry.map(PasswordsPasskeyText.isPasskeyOnly) == true }

    private func passkeySection(_ passkey: VaultPasskeyInfo) -> some View {
        Section {
            PasskeySummary(passkey: passkey, username: draft.username)
            if draft.removesPasskey {
                Button("Keep Passkey") { draft.removesPasskey = false }
                    .frame(minHeight: OrivTarget.touch.height)
            } else {
                DestructiveRow(title: PasswordsPasskeyText.remove) { draft.removesPasskey = true }
                    .frame(minHeight: OrivTarget.touch.height)
                    .accessibilityIdentifier("passwordsRemovePasskey")
            }
        } header: {
            Text("Passkey")
        } footer: {
            Text(draft.removesPasskey ? PasswordsPasskeyText.removing : PasswordsPasskeyText.removeHelp)
                .foregroundStyle(draft.removesPasskey ? theme.danger : theme.textSecondary)
        }
        .listRowBackground(theme.surfaceRaised)
    }

    private var title: String {
        switch (draft.isNew, draft.kind) {
        case (true, .note): "New secure note"
        case (true, _): "New password"
        case (false, .note): "Edit note"
        case (false, _): draft.entry.map(PasswordsPasskeyText.isPasskeyOnly) == true ? "Edit passkey" : "Edit password"
        }
    }

    /// Stays safe while a row is being removed.
    private func siteBinding(_ index: Int) -> Binding<String> {
        Binding(get: { draft.sites.indices.contains(index) ? draft.sites[index] : "" },
                set: { if draft.sites.indices.contains(index) { draft.sites[index] = $0 } })
    }

    private func removeSite(_ index: Int) {
        guard draft.sites.indices.contains(index) else { return }
        draft.sites.remove(at: index)
    }

    private func save() {
        if let entry = draft.entry {
            guard passwords.update(entry, with: draft.edit) else { failures += 1; return }
        } else {
            guard passwords.add(draft.edit, kind: draft.kind) != nil else { failures += 1; return }
        }
        finished(true)
    }
}

// MARK: Importing

/// Imports another password manager's export: choose the file, review what it holds before
/// anything is saved, then offer to delete the unencrypted export.
struct MobilePasswordsImport: View {
    enum Step: Equatable {
        case choose
        case review(VaultImportPlan, source: PasswordImportSource)
        case done(VaultImportResult, source: PasswordImportSource, needsExport: Bool)
    }

    @Environment(\.browserTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let passwords: OrivPasswords
    /// Opens a website from the authenticator guides.
    let open: ((URL) -> Void)?
    /// Closes the whole sheet from a pushed screen.
    let close: () -> Void
    @State private var step: Step
    @State private var choosing = false
    @State private var reading: URL?
    @State private var error: String?
    @State private var useImported = false
    @State private var isSaving = false
    @State private var trash: TrashState = .notTried
    @State private var applied = 0
    @State private var failures = 0

    enum TrashState { case notTried, trashed, failed }

    init(passwords: OrivPasswords, step: Step = .choose, open: ((URL) -> Void)? = nil, close: @escaping () -> Void = {}) {
        self.passwords = passwords
        self.open = open
        self.close = close
        _step = State(initialValue: step)
    }

    var body: some View {
        Group {
            switch step {
            case .choose: choose
            case .review(let plan, let source): review(plan, source: source)
            case .done(let result, let source, let needsExport): done(result, source: source, needsExport: needsExport)
            }
        }
        .orivListStyle(theme)
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.commaSeparatedText, .json, .plainText]) { result in
            if case .success(let url) = result { reading = url }
        }
        .task(id: reading) {
            if let reading { await read(reading) }
        }
        .sensoryFeedback(.success, trigger: applied)
        .sensoryFeedback(.error, trigger: failures)
    }

    private func errorSection() -> some View {
        Section {
            if let error { OrivErrorLabel(error) }
        }
        .listRowBackground(theme.surfaceRaised)
    }

    private func bottomButton(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        MobilePasswordsBottomButton(title: title, id: id, action: action)
    }

    private var choose: some View {
        Form {
            if error != nil { errorSection() }
            Section {
                ForEach(["Apple Passwords (.csv)", "Chrome, Edge or Brave (.csv)", "Firefox (.csv)",
                         "Bitwarden (.csv, or .json without encryption)"], id: \.self) { format in
                    Label {
                        Text(format).font(OrivType.body).foregroundStyle(theme.text)
                    } icon: {
                        Image(systemName: "doc.text").foregroundStyle(theme.textSecondary)
                    }
                }
            } header: { Text("Supported exports") } footer: {
                VStack(alignment: .leading, spacing: OrivSpacing.small) {
                    Label("No file needed from Apple Passwords and apps that support it: choose Export Data to Another App there, then Oriv.", systemImage: "arrow.right.arrow.left")
                    Label("The file is read on this iPhone. Passwords are encrypted before they’re saved.", systemImage: "lock.shield")
                }
            }
            .listRowBackground(theme.surfaceRaised)
            if let open { MobileAuthenticatorRows(passwords: passwords, open: open, close: close) }
        }
        .navigationTitle("Import passwords")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        .safeAreaInset(edge: .bottom, spacing: .zero) {
            bottomButton("Choose File…", id: "passwordsImportChooseButton") { choosing = true }
                .disabled(reading != nil)
        }
    }

    private func review(_ plan: VaultImportPlan, source: PasswordImportSource) -> some View {
        let changes = plan.changes(replacingConflicts: useImported)
        let saving = changes.total
        let one = plan.conflicts.count == 1
        return Form {
            if error != nil { errorSection() }
            Section {
                ForEach(PasswordImportText.rows(changes), id: \.label) { row in
                    countRow(row.label, row.value, ink: theme.text)
                }
                if plan.alreadySaved > 0 {
                    countRow("Already saved", plan.alreadySaved, ink: theme.textSecondary)
                }
                if !plan.conflicts.isEmpty && changes.updated == 0 {
                    countRow("Keeping saved passwords", plan.conflicts.count, ink: theme.warning)
                }
            } header: {
                Text("Import summary")
            }
            .listRowBackground(theme.surfaceRaised)
            if !plan.conflicts.isEmpty {
                Section {
                    choice(one ? "Keep saved password" : "Keep saved passwords", selected: !useImported) { useImported = false }
                    choice(one ? "Use imported password" : "Use imported passwords", selected: useImported) { useImported = true }
                } header: {
                    Text(one ? "1 login has a different password" : "\(plan.conflicts.count) logins have a different password")
                } footer: {
                    Text(one ? "The replaced password moves to the login’s history." : "Replaced passwords move to each login’s history.")
                }
                .listRowBackground(theme.surfaceRaised)
                .disabled(isSaving)
                .accessibilityIdentifier("passwordsImportConflictChoice")
            }
            let skipped = PasswordImportText.skippedLines(plan)
            if !skipped.isEmpty {
                Section("Not imported") {
                    ForEach(skipped, id: \.self) { line in
                        Text(line).font(OrivType.detail).foregroundStyle(theme.textSecondary)
                    }
                }
                .listRowBackground(theme.surfaceRaised)
            }
            if saving == 0 && plan.conflicts.isEmpty && plan.differentCodes == 0 {
                Section {} footer: { Text("Everything here is already in Oriv Passwords.") }
            }
        }
        .navigationTitle("Review import")
        .navigationBarBackButtonHidden()
        .interactiveDismissDisabled(isSaving)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Group {
                    if source.exportFile == nil { Button("Cancel") { dismiss() } }
                    else { Button("Back") { error = nil; step = .choose } }
                }
                .disabled(isSaving)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: .zero) {
            if saving > 0 {
                bottomButton(PasswordImportText.action(changes), id: "passwordsImportConfirmButton") {
                    apply(plan, source: source)
                }
                .disabled(isSaving)
            } else {
                bottomButton("Done", id: "passwordsImportDoneButton") { dismiss() }
            }
        }
        .navigationSubtitle(source.subtitle(plan.file))
    }

    private func done(_ result: VaultImportResult, source: PasswordImportSource, needsExport: Bool) -> some View {
        Form {
            Section {
                Label {
                    Text(PasswordImportText.summary(result)).font(OrivType.body).foregroundStyle(theme.text)
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(theme.success)
                }
            }
            .listRowBackground(theme.surfaceRaised)
            if let file = source.exportFile, needsExport {
                Section {} footer: { Text(PasswordImportText.keepExport(file)) }
            } else if let file = source.exportFile {
                Section {
                    switch trash {
                    case .trashed:
                        Label {
                            VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                                Text("Export file moved to Recently Deleted").font(OrivType.headline).foregroundStyle(theme.text)
                                Text("Empty Recently Deleted in Files when you’re ready to remove it for good.")
                                    .font(OrivType.detail).foregroundStyle(theme.textSecondary)
                            }
                        } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(theme.success) }
                    case .failed:
                        Label {
                            Text("Oriv couldn’t remove this file automatically. Open Files and delete \(file.lastPathComponent), then empty Recently Deleted.")
                                .font(OrivType.detail).foregroundStyle(theme.text)
                        } icon: { Image(systemName: "info.circle").foregroundStyle(theme.warning) }
                    case .notTried:
                        Label {
                            VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                                Text("Delete your export file").font(OrivType.headline).foregroundStyle(theme.text)
                                Text("\(file.lastPathComponent) isn’t encrypted. Delete it so your passwords don’t stay readable on this iPhone.")
                                    .font(OrivType.detail).foregroundStyle(theme.textSecondary)
                            }
                        } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(theme.warning) }
                        DestructiveRow(title: "Delete Export File", symbol: "trash") { moveToTrash(file) }
                            .accessibilityIdentifier("passwordsImportTrashButton")
                    }
                }
                .listRowBackground(theme.surfaceRaised)
            }
        }
        .navigationTitle("Import complete")
        .navigationBarBackButtonHidden()
        .safeAreaInset(edge: .bottom, spacing: .zero) {
            bottomButton("Done", id: "passwordsImportDoneButton") { dismiss() }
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

    private func choice(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).font(OrivType.body).foregroundStyle(theme.text)
                Spacer(minLength: OrivSpacing.small)
                if selected { Image(systemName: "checkmark").foregroundStyle(theme.accent).accessibilityHidden(true) }
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: Actions

    private func read(_ url: URL) async {
        error = nil
        defer { reading = nil }
        do {
            let plan = try await passwords.importPlan(from: url)
            useImported = false
            step = .review(plan, source: .file(url))
        } catch {
            guard !Task.isCancelled else { return }
            self.error = PasswordImportText.message(for: error)
            failures += 1
        }
    }

    private func apply(_ plan: VaultImportPlan, source: PasswordImportSource) {
        guard !isSaving else { return }
        isSaving = true
        error = nil
        let replacing = useImported
        Task {
            defer { isSaving = false }
            do {
                let result = try await passwords.apply(plan, replacingConflicts: replacing)
                applied += 1
                step = .done(result, source: source,
                             needsExport: PasswordImportText.needsExport(result, of: plan, replacingConflicts: replacing))
            } catch {
                if let stopped = error as? VaultImportStopped { step = .review(stopped.rest, source: source) }
                self.error = PasswordImportText.stopped(error, replacingConflicts: replacing)
                failures += 1
            }
        }
    }

    private func moveToTrash(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            // Many file providers give read-only access; telling the person to delete it is expected then.
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            trash = .trashed
            applied += 1
        } catch {
            trash = .failed
        }
    }
}

extension MobilePasswordEditor {
    /// Reads the setup QR code from the page this was opened from, or the one open in the current tab.
    fileprivate func scan() {
        scanning = true
        Task {
            defer { scanning = false }
            guard !pageIsUnavailable else { return }
            let outcome = await PasswordsCodeScan.fromCurrentPage(page)
            // The page can go, or move on, while its picture is read.
            guard !pageIsUnavailable else { return }
            if case .found(let link, _) = outcome {
                draft.oneTimeCode = link
                showsCode = false
            }
            show(PasswordsScanNote(outcome, action: draft.isNew ? "Save" : "Done"))
        }
    }

    fileprivate func read(_ item: PhotosPickerItem) {
        scanning = true
        Task {
            defer { scanning = false; picture = nil }
            let collector = PasswordsCodeCollector()
            await collector.read(pictures: [(try? await item.loadTransferable(type: Data.self)) ?? Data()])
            use(collector)
        }
    }

    /// Puts a scanned setup into the draft, or says why it doesn't fit.
    private func use(_ collector: PasswordsCodeCollector) {
        let (note, link) = PasswordsScanNote.reading(collector, action: draft.isNew ? "Save" : "Done")
        if let link { draft.oneTimeCode = link; showsCode = false }
        show(note)
    }

    private func show(_ note: PasswordsScanNote) {
        scanNote = note
        AccessibilityNotification.Announcement(note.text).post()
    }
}
