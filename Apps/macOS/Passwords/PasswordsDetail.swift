import AppKit
import OrivVault
import SwiftUI

/// One login or note in the Passwords window. Passwords stay hidden until the person asks,
/// and hide again after a minute or when the window loses focus.
struct PasswordDetailView: View {
    @Environment(\.browserTheme) private var theme
    let entry: VaultEntry
    let passwords: OrivPasswords
    let state: PasswordsWindowState
    @State private var revealed: String?
    @State private var history: [Int: String] = [:]
    @State private var historyExpanded = false
    @State private var copied: Copied?
    @State private var revealCount = 0
    @State private var clearsHistory = false

    private enum Copied: Equatable { case username, password, code, history(Int) }

    var body: some View {
        let details = passwords.details(entry.id)
        ScrollView {
            VStack(alignment: .leading, spacing: OrivSpacing.large) {
                header
                if let date = entry.pendingPasswordDate {
                    PendingPasswordView(entry: entry, date: date, passwords: passwords).settingsGroupSurface()
                }
                if entry.kind == .login, let issue = passwords.securityIssues[entry.id] {
                    PasswordsSecurityCard(entry: entry, issue: issue, passwords: passwords)
                }
                if entry.kind == .login { credentials }
                if let notes = details?.notes, entry.kind == .note || !notes.isEmpty { notesCard(notes) }
                if entry.kind == .login, let changes = details?.passwordChanges, !changes.isEmpty { historyCard(changes) }
                if let details {
                    Text("Created \(details.createdAt.formatted(date: .abbreviated, time: .omitted)) · Changed \(entry.modifiedAt.recency)")
                        .font(OrivType.caption).foregroundStyle(theme.textTertiary)
                }
                if entry.kind == .login, entry.hidesSecurityWarnings {
                    PasswordsHiddenWarningRow(entry: entry, passwords: passwords)
                }
            }
            .padding(OrivSpacing.xl)
            .frame(maxWidth: OrivLayout.contentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .confirmationDialog("Clear the password history for “\(entry.displayTitle)”?", isPresented: $clearsHistory) {
            Button("Clear History", role: .destructive) { if passwords.clearHistory(entry) { mask() } }
                .accessibilityIdentifier("passwordsConfirmClearHistory")
        } message: { Text(PasswordsSharingText.clearHistoryDetail) }
        .onChange(of: state.maskGeneration) { _, _ in mask() }
        .task(id: revealCount) {
            // Shown passwords hide again when the Touch ID check that showed them runs out.
            guard revealCount > 0 else { return }
            try? await Task.sleep(for: .seconds(Vault.presenceLifetime - 5))
            if !Task.isCancelled { mask() }
        }
        .task(id: copied) {
            guard copied != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = nil }
        }
    }

    private func mask() {
        revealed = nil
        history = [:]
        historyExpanded = false
    }

    private var header: some View {
        HStack(spacing: OrivSpacing.medium) {
            PasswordsItemIcon(entry: entry, size: 40)
            VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                Text(entry.displayTitle).font(OrivType.windowTitle).foregroundStyle(theme.text)
                    .textSelection(.enabled)
                if let subtitle = PasswordsPasskeyText.subtitle(entry) {
                    Text(subtitle).font(OrivType.detail).foregroundStyle(theme.textSecondary)
                }
            }
        }
    }

    private var credentials: some View {
        VStack(alignment: .leading, spacing: OrivSpacing.medium) {
            field("User Name") {
                Text(entry.username.isEmpty ? "Not set" : entry.username)
                    .font(OrivType.body).foregroundStyle(entry.username.isEmpty ? theme.textTertiary : theme.text)
                    .textSelection(.enabled)
            } actions: {
                if !entry.username.isEmpty {
                    copyButton(.username, label: "Copy user name") { SecretPasteboard.copy(entry.username, secret: false) }
                        .accessibilityIdentifier("passwordsCopyUsername")
                }
            }
            // A login that signs in with a passkey alone has no password to show.
            if entry.hasPassword || entry.passkey == nil {
                SettingsRowDivider()
                field("Password") {
                    if !entry.hasPassword {
                        Text("Not set").font(OrivType.body).foregroundStyle(theme.textTertiary)
                    } else if let revealed {
                        Text(revealed).font(OrivType.body.monospaced()).foregroundStyle(theme.text)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("passwordsPasswordValue")
                    } else {
                        // A fixed mask, so the length isn't shown before Touch ID.
                        Button { Task { await reveal() } } label: {
                            Text("••••••••••••").font(OrivType.body.monospaced()).foregroundStyle(theme.text)
                        }
                        .buttonStyle(.plain)
                        .help("Show password")
                        .accessibilityLabel("Password, hidden")
                        .accessibilityHint("Shows the password after Touch ID")
                        .accessibilityIdentifier("passwordsPasswordValue")
                    }
                } actions: {
                    if entry.hasPassword {
                        Button { if revealed == nil { Task { await reveal() } } else { revealed = nil } } label: {
                            Image(systemName: revealed == nil ? "eye" : "eye.slash")
                                .frame(width: OrivTarget.macCompact.width, height: OrivTarget.macCompact.height)
                        }
                        .orivButton(.quiet)
                        .help(revealed == nil ? "Show password" : "Hide password")
                        .accessibilityLabel(revealed == nil ? "Show password" : "Hide password")
                        .accessibilityIdentifier("passwordsRevealButton")
                        copyButton(.password, label: "Copy password") {
                            Task {
                                guard let password = await passwords.reveal(entry) else { return }
                                SecretPasteboard.copy(password, secret: true)
                                copied = .password
                                announce("Password copied")
                            }
                        }
                        .accessibilityIdentifier("passwordsCopyPassword")
                    }
                }
            }
            if entry.hasOneTimeCode {
                SettingsRowDivider()
                field("Verification Code") {
                    OneTimeCodeView(entry: entry, passwords: passwords)
                } actions: {
                    copyButton(.code, label: "Copy verification code") {
                        guard let code = passwords.oneTimeCode(entry) else { return }
                        SecretPasteboard.copy(code.code, secret: true)
                        copied = .code
                        announce("Verification code copied")
                    }
                    .accessibilityIdentifier("passwordsCopyCode")
                }
            }
            if let passkey = entry.passkey {
                SettingsRowDivider()
                field("Passkey") { PasskeySummary(passkey: passkey, username: entry.username) } actions: { EmptyView() }
            }
            if !entry.sites.isEmpty {
                SettingsRowDivider()
                field(entry.sites.count == 1 ? "Website" : "Websites") {
                    VStack(alignment: .leading, spacing: .zero) {
                        ForEach(entry.sites, id: \.self) { site in
                            HStack(spacing: OrivSpacing.small) {
                                Text(PasswordDraft.display(site)).font(OrivType.body).foregroundStyle(theme.text)
                                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                                Spacer(minLength: 0)
                                Button { open(site) } label: {
                                    Image(systemName: "arrow.up.forward.square")
                                        .frame(width: OrivTarget.macCompact.width, height: OrivTarget.macCompact.height)
                                }
                                .orivButton(.quiet)
                                .help("Open in Oriv")
                                .accessibilityLabel("Open \(PasswordDraft.display(site)) in Oriv")
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } actions: { EmptyView() }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsGroupSurface()
    }

    private func notesCard(_ notes: String) -> some View {
        field("Notes") {
            Text(notes.isEmpty ? "No notes" : notes)
                .font(OrivType.body).foregroundStyle(notes.isEmpty ? theme.textTertiary : theme.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        } actions: { EmptyView() }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsGroupSurface()
    }

    private func historyCard(_ changes: [Date]) -> some View {
        DisclosureGroup(isExpanded: Binding(get: { historyExpanded }, set: { open in
            if open { Task { await revealHistory(count: changes.count) } } else { historyExpanded = false; history = [:] }
        })) {
            VStack(alignment: .leading, spacing: OrivSpacing.small) {
                ForEach(Array(changes.enumerated()), id: \.offset) { index, date in
                    if index > 0 { SettingsRowDivider() }
                    HStack(spacing: OrivSpacing.small) {
                        VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                            Text(history[index] ?? "••••••••••••").font(OrivType.body.monospaced()).foregroundStyle(theme.text)
                                .textSelection(.enabled)
                            Text("Replaced \(date.formatted(date: .abbreviated, time: .shortened))")
                                .font(OrivType.caption).foregroundStyle(theme.textSecondary)
                        }
                        Spacer(minLength: 0)
                        if let password = history[index] {
                            copyButton(.history(index), label: "Copy the password replaced \(date.formatted(date: .abbreviated, time: .omitted))") {
                                SecretPasteboard.copy(password, secret: true)
                                copied = .history(index)
                                announce("Password copied")
                            }
                        }
                    }
                }
                SettingsRowDivider()
                Button("Clear History…", role: .destructive) { clearsHistory = true }
                    .buttonStyle(.plain)
                    .font(OrivType.body).foregroundStyle(theme.danger)
                    .frame(minHeight: OrivTarget.macCompact.height)
                    .contentShape(Rectangle())
                    .accessibilityIdentifier("passwordsClearHistory")
            }
            .padding(.top, OrivSpacing.small)
        } label: {
            HStack(spacing: OrivSpacing.small) {
                Text("Password History").font(OrivType.bodyEmphasized).foregroundStyle(theme.text)
                Badge(text: "\(changes.count)", kind: .count, padsLabel: false)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Password history, \(changes.count) previous \(changes.count == 1 ? "password" : "passwords")")
        }
        .accessibilityIdentifier("passwordsHistoryDisclosure")
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsGroupSurface()
    }

    private func field<Value: View, Actions: View>(_ label: String, @ViewBuilder value: () -> Value,
                                                   @ViewBuilder actions: () -> Actions) -> some View {
        HStack(alignment: .center, spacing: OrivSpacing.small) {
            VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                Text(label).font(OrivType.caption).foregroundStyle(theme.textSecondary)
                value()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            actions()
        }
    }

    private func copyButton(_ kind: Copied, label: String, action: @escaping () -> Void) -> some View {
        Button {
            action()
            if kind == .username { copied = .username; announce("User name copied") }
        } label: {
            // Sized for “Copied” so the buttons beside it stay put when it changes.
            ZStack(alignment: .leading) {
                Label("Copied", systemImage: "checkmark").hidden()
                Label(copied == kind ? "Copied" : "Copy", systemImage: copied == kind ? "checkmark" : "doc.on.doc")
            }
                .font(OrivType.detail)
                .foregroundStyle(theme.textSecondary)
                .padding(.horizontal, OrivSpacing.small)
                .frame(minHeight: OrivTarget.macCompact.height)
                .contentShape(Rectangle())
        }
        .orivButton(.quiet)
        .accessibilityLabel(label)
    }

    private func reveal() async {
        guard let password = await passwords.reveal(entry) else { return }
        revealed = password
        revealCount += 1
    }

    private func revealHistory(count: Int) async {
        var shown: [Int: String] = [:]
        for index in 0..<count {
            guard let password = await passwords.revealHistory(entry, at: index) else { return }
            shown[index] = password
        }
        history = shown
        historyExpanded = true
        revealCount += 1
    }

    private func open(_ site: String) {
        guard let url = URL(string: site) else { return }
        NSWorkspace.shared.open([url], withApplicationAt: Bundle.main.bundleURL, configuration: NSWorkspace.OpenConfiguration())
    }

    private func announce(_ text: String) {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
}

// MARK: Editing


struct PasswordEditor: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast
    @Binding var draft: PasswordDraft
    let passwords: OrivPasswords
    let cancel: () -> Void
    /// Called with the saved item's ID, or nil when nothing could be saved.
    let saved: (UUID?) -> Void
    let delete: (VaultEntry) -> Void
    weak var window: NSWindow? = nil
    @State private var saving = false
    @State private var showsPassword = false
    @State private var replacedPassword = false
    @State private var confirmDiscard = false
    @State private var failed = false
    @State private var scanNote: PasswordsScanNote?
    /// The saved setup key is as secret as a password, so it starts hidden.
    @State private var showsCode = false
    @State private var scanning = false
    @State private var choosesPicture = false
    @FocusState private var titleFocused: Bool

    var body: some View {
        VStack(spacing: .zero) {
            HStack(spacing: OrivSpacing.small) {
                Text(heading).font(OrivType.headline).foregroundStyle(theme.text)
                    .lineLimit(1).truncationMode(.tail)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button("Cancel") { if draft.isDirty { confirmDiscard = true } else { cancel() } }
                    .orivButton(.secondary)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("passwordsCancelButton")
                Button(draft.isNew ? "Save" : "Done", action: save)
                    .orivButton(.primary)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!draft.canSave || !draft.invalidSites.isEmpty)
                    .help("Save (⌘Return)")
                    .accessibilityIdentifier("passwordsDoneButton")
            }
            .padding(.horizontal, OrivSpacing.xl)
            .padding(.vertical, OrivSpacing.medium)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: OrivSpacing.large) {
                    fields
                    notes
                    if failed {
                        Text("Oriv couldn’t save this item. Try again.").font(OrivType.caption).foregroundStyle(theme.danger)
                    }
                    if let entry = draft.entry {
                        let button = Button(PasswordsPasskeyText.deleteLabel(entry), role: .destructive) { delete(entry) }
                            .accessibilityIdentifier("passwordsDeleteButton")
                        // A borderless button exposes an NSButton to the off-screen test host.
                        if BackgroundUIMode.isEnabled, ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
                            button.buttonStyle(.borderless).browserGeometryMarker("passwordsDeleteButton")
                        } else {
                            button.orivButton(.destructive)
                        }
                    }
                }
                .padding(OrivSpacing.xl)
                .frame(maxWidth: OrivLayout.contentMaxWidth, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onAppear {
            showsPassword = draft.isNew
            showsCode = draft.oneTimeCode.isEmpty
            if draft.isNew { titleFocused = true }
        }
        .confirmationDialog("Discard your changes?", isPresented: $confirmDiscard) {
            Button("Discard Changes", role: .destructive, action: cancel)
            Button("Keep Editing", role: .cancel) {}
        }
    }

    private var heading: String {
        switch (draft.isNew, draft.kind) {
        case (true, .login): "New Password"
        case (true, .note): "New Secure Note"
        case (false, _): "Edit \(draft.entry?.displayTitle ?? "")"
        }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: OrivSpacing.medium) {
            labeled("Title") {
                TextField("Title", text: $draft.title, prompt: Text(draft.kind == .note ? "Wi-Fi at home" : "GitHub"))
                    .focused($titleFocused)
            }
            if draft.kind == .login {
                SettingsRowDivider()
                labeled("User Name") {
                    TextField("User Name", text: $draft.username, prompt: Text("Email or user name"))
                        .textContentType(.username)
                }
                SettingsRowDivider()
                labeled("Password") {
                    VStack(alignment: .leading, spacing: OrivSpacing.small) {
                        HStack(spacing: OrivSpacing.small) {
                            Group {
                                if showsPassword { TextField("Password", text: $draft.password) }
                                else { SecureField("Password", text: $draft.password) }
                            }
                            .font(OrivType.body.monospaced())
                            Button { showsPassword.toggle() } label: {
                                Image(systemName: showsPassword ? "eye.slash" : "eye")
                                    .frame(width: OrivTarget.macCompact.width, height: OrivTarget.macCompact.height)
                            }
                            .orivButton(.quiet)
                            .help(showsPassword ? "Hide password" : "Show password")
                            .accessibilityLabel(showsPassword ? "Hide password" : "Show password")
                            .browserGeometryMarker("togglePassword")
                        }
                        Button("Suggest Strong Password", systemImage: "key.horizontal") {
                            replacedPassword = !draft.isNew && draft.entry?.hasPassword == true
                            draft.password = PasswordGenerator.strongPassword()
                            showsPassword = true
                        }
                        .orivButton(.secondary)
                        .accessibilityIdentifier("passwordsSuggestButton")
                        if replacedPassword {
                            Text("The previous password moves to this login’s history.")
                                .font(OrivType.caption).foregroundStyle(theme.textSecondary)
                        }
                    }
                }
                SettingsRowDivider()
                labeled("Verification Code") {
                    VStack(alignment: .leading, spacing: OrivSpacing.small) {
                        HStack(spacing: OrivSpacing.small) {
                            Group {
                                if showsCode { TextField("Verification Code", text: $draft.oneTimeCode, prompt: Text(PasswordsCodeText.fieldPrompt)) }
                                else { SecureField("Verification Code", text: $draft.oneTimeCode, prompt: Text(PasswordsCodeText.fieldPrompt)) }
                            }
                            .font(OrivType.body.monospaced())
                            .accessibilityIdentifier("passwordsCodeField")
                            if !draft.oneTimeCode.isEmpty {
                            Button { showsCode.toggle() } label: {
                                Image(systemName: showsCode ? "eye.slash" : "eye")
                                    .frame(width: OrivTarget.macCompact.width, height: OrivTarget.macCompact.height)
                            }
                            .orivButton(.quiet)
                            .help(showsCode ? "Hide setup key" : "Show setup key")
                            .accessibilityLabel(showsCode ? "Hide setup key" : "Show setup key")
                            Button { draft.oneTimeCode = ""; scanNote = nil } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .frame(width: OrivTarget.macCompact.width, height: OrivTarget.macCompact.height)
                            }
                            .orivButton(.quiet)
                            .help("Remove verification code")
                            .accessibilityLabel("Remove verification code")
                            }
                        }
                        HStack(spacing: OrivSpacing.small) {
                            Button(PasswordsCodeText.scanCurrentPage, systemImage: "qrcode.viewfinder", action: scan)
                                .orivButton(.secondary, busy: scanning)
                                .accessibilityIdentifier("passwordsScanCodeButton")
                            Button(PasswordsCodeText.scanPicture) { choosesPicture = true }
                                .orivButton(.secondary)
                                .help("Read the QR code in a picture or screenshot")
                                .accessibilityIdentifier("passwordsScanPicture")
                        }
                        .disabled(scanning)
                        .fileImporter(isPresented: $choosesPicture, allowedContentTypes: [.image]) { result in
                            if case .success(let url) = result { read(url) }
                        }
                        Text(draft.invalidCode ? PasswordsCodeText.invalid : scanNote?.text ?? PasswordsCodeText.help)
                            .font(OrivType.caption).foregroundStyle(codeNoteInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let passkey = draft.entry?.passkey {
                    SettingsRowDivider()
                    labeled("Passkey") {
                        VStack(alignment: .leading, spacing: OrivSpacing.xs) {
                            PasskeySummary(passkey: passkey, username: draft.username)
                            if draft.removesPasskey {
                                Text(PasswordsPasskeyText.removing).font(OrivType.caption).foregroundStyle(theme.danger)
                                Button("Keep Passkey") { draft.removesPasskey = false }.orivButton(.secondary)
                            } else {
                                Button(PasswordsPasskeyText.remove, role: .destructive) { draft.removesPasskey = true }
                                    .orivButton(.destructive)
                                    .accessibilityIdentifier("passwordsRemovePasskey")
                                Text(PasswordsPasskeyText.removeHelp).font(OrivType.caption).foregroundStyle(theme.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                SettingsRowDivider()
                labeled(draft.sites.count > 1 ? "Websites" : "Website") {
                    VStack(alignment: .leading, spacing: OrivSpacing.small) {
                        ForEach(draft.sites.indices, id: \.self) { index in
                            HStack(spacing: OrivSpacing.small) {
                                TextField("Website", text: Binding(
                                    get: { draft.sites.indices.contains(index) ? draft.sites[index] : "" },
                                    set: { if draft.sites.indices.contains(index) { draft.sites[index] = $0 } }
                                ), prompt: Text("example.com"))
                                    .textContentType(.URL)
                                if draft.sites.count > 1 {
                                    Button { if draft.sites.indices.contains(index) { draft.sites.remove(at: index) } } label: {
                                        Image(systemName: "minus.circle")
                                            .frame(width: OrivTarget.macCompact.width, height: OrivTarget.macCompact.height)
                                    }
                                    .orivButton(.quiet)
                                    .foregroundStyle(theme.textSecondary)
                                    .accessibilityLabel("Remove website")
                                }
                            }
                        }
                        ForEach(draft.invalidSites, id: \.self) { site in
                            Text("“\(site)” isn’t a website address.").font(OrivType.caption).foregroundStyle(theme.danger)
                        }
                        Button("Add Website", systemImage: "plus") { draft.sites.append("") }
                            .orivButton(.link)
                            .accessibilityIdentifier("passwordsAddWebsiteButton")
                            .browserGeometryMarker("passwordsAddWebsiteButton")
                    }
                }
            }
        }
        .textFieldStyle(.roundedBorder)
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsGroupSurface()
    }

    private var notes: some View {
        labeled("Notes") {
            TextEditor(text: $draft.notes)
                .font(OrivType.body)
                .scrollContentBackground(.hidden)
                .padding(.vertical, OrivSpacing.small)
                .padding(.horizontal, OrivSpacing.xs)
                // oriv:raw-metric Room for a few lines of notes.
                .frame(minHeight: 96)
                .background(theme.canvas, in: RoundedRectangle(cornerRadius: OrivRadius.control))
                .overlay {
                    RoundedRectangle(cornerRadius: OrivRadius.control)
                        .strokeBorder(theme.separator, lineWidth: contrast == .increased ? OrivOutline.enhanced : OrivOutline.hairline)
                }
                .accessibilityLabel("Notes")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsGroupSurface()
    }

    private func labeled<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: OrivSpacing.xs) {
            Text(label).font(OrivType.caption).foregroundStyle(theme.textSecondary)
            content()
        }
    }

    private func save() {
        guard !saving else { return }
        // Commit marked text before reading the final field value.
        if let text = window?.firstResponder as? NSTextView, text.hasMarkedText() { text.unmarkText() }
        guard window?.makeFirstResponder(nil) != false, draft.canSave, draft.invalidSites.isEmpty else { return }
        saving = true
        if let entry = draft.entry {
            guard passwords.update(entry, with: draft.edit) else { saving = false; failed = true; return }
            saved(entry.id)
        } else {
            guard let entry = passwords.add(draft.edit, kind: draft.kind) else { saving = false; failed = true; return }
            saved(entry.id)
        }
    }
}

extension PasswordEditor {
    /// Reads the setup QR code from the page open in the front browser window.
    fileprivate func scan() {
        scanning = true
        Task {
            defer { scanning = false }
            let outcome = await PasswordsCodeScan.fromCurrentPage()
            if case .found(let link, _) = outcome {
                draft.oneTimeCode = link
                showsCode = false
            }
            show(PasswordsScanNote(outcome, action: draft.isNew ? "Save" : "Done"))
        }
    }

    fileprivate func read(_ url: URL) {
        scanning = true
        Task {
            defer { scanning = false }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let collector = PasswordsCodeCollector()
            await collector.read(pictures: [(try? Data(contentsOf: url, options: .mappedIfSafe)) ?? Data()])
            let (note, link) = PasswordsScanNote.reading(collector, action: draft.isNew ? "Save" : "Done")
            if let link { draft.oneTimeCode = link; showsCode = false }
            show(note)
        }
    }

    private func show(_ note: PasswordsScanNote) {
        scanNote = note
        AccessibilityNotification.Announcement(note.text).post()
    }

    fileprivate var codeNoteInk: Color {
        if draft.invalidCode { return theme.danger }
        guard let scanNote else { return theme.textSecondary }
        return scanNote.isProblem ? theme.warning : theme.success
    }
}
