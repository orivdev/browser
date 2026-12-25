import BrowserCore
import BrowserEngine
import OrivVault
import SwiftUI
import UIKit

/// The Passwords screen on iPhone, from Settings, the Library, or Passwords… above the keyboard.
/// It shows nothing until Face ID, hides passwords and covers itself while Oriv isn't in front,
/// and locks when Oriv goes to the background.
struct MobilePasswordsView: View {
    @Environment(\.browserTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.siteIcons) private var siteIcons
    @Bindable var passwords: OrivPasswords
    /// Opened from a login field: that site's logins come first and fill the field when tapped.
    var picker: MobilePasswordAssistant.Picker? = nil
    var fill: ((VaultEntry) async -> Bool)? = nil
    /// Opens a saved website in a new tab.
    let open: (URL) -> Void
    @State private var search = ""
    @State private var editor: EditorRequest?
    @State private var importing = false
    @State private var addingCodes = false
    @State private var receiving = false
    @State private var sharing: VaultEntry?
    @State private var exporting = false
    @State private var exportError: String?
    @State private var pendingDelete: VaultEntry?
    @State private var undo: VaultEntry?
    @State private var toast: String?
    @State private var veiled = false
    @State private var maskGeneration = 0
    @State private var feedback = Feedback()
    @State private var shownDetail: UUID?

    struct EditorRequest: Identifiable {
        let id = UUID()
        var draft: PasswordDraft
    }

    /// Haptic triggers.
    struct Feedback: Equatable {
        var success = 0, warning = 0, light = 0
    }

    private var isOpen: Bool { passwords.isReady && passwords.isWindowUnlocked }
    private var entries: [VaultEntry] { passwords.sortedEntries }
    private var trimmedSearch: String { search.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        Group {
            if isOpen {
                if entries.isEmpty, passwords.vault.recentlyDeleted.isEmpty { emptyVault } else { list }
            } else {
                ScrollView {
                    PasswordsGate(passwords: passwords, unlocksOnAppear: true)
                        .containerRelativeFrame(.vertical, alignment: .center)
                }
                .defaultScrollAnchor(.center, for: .alignment)
                .background(theme.canvas)
            }
        }
        .navigationTitle("Passwords")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .overlay { if veiled { veil } }
        .sheet(item: $editor) { request in
            MobilePasswordEditor(draft: request.draft, passwords: passwords) { saved in
                editor = nil
                if saved { feedback.success += 1 }
            }
            .passwordsSheetEnvironment(theme: theme, scheme: colorScheme, siteIcons: siteIcons)
        }
        .alert("Export Didn’t Finish", isPresented: Binding { exportError != nil } set: { if !$0 { exportError = nil } }) {
            Button("OK") { exportError = nil }
        } message: { Text(exportError ?? "") }
        .sheet(isPresented: $importing) {
            NavigationStack { MobilePasswordsImport(passwords: passwords, open: open, close: { importing = false }) }
                .passwordsSheetEnvironment(theme: theme, scheme: colorScheme, siteIcons: siteIcons)
        }
        .sheet(isPresented: $addingCodes) {
            NavigationStack { MobilePasswordsAddCodes(passwords: passwords, open: open, close: { addingCodes = false }) }
                .passwordsSheetEnvironment(theme: theme, scheme: colorScheme, siteIcons: siteIcons)
        }
        .sheet(isPresented: $receiving) {
            NavigationStack { MobileSharedLoginView(passwords: passwords, close: { receiving = false }) }
                .passwordsSheetEnvironment(theme: theme, scheme: colorScheme, siteIcons: siteIcons)
        }
        .sheet(item: $sharing) { entry in
            NavigationStack { MobileShareLoginView(entry: entry, passwords: passwords) }
                .passwordsSheetEnvironment(theme: theme, scheme: colorScheme, siteIcons: siteIcons)
        }
        .confirmationDialog(pendingDelete.map(Self.deleteTitle) ?? "",
                            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible, presenting: pendingDelete) { item in
            Button("Delete", role: .destructive) { delete(item) }
                .accessibilityIdentifier("passwordsConfirmDelete")
        } message: { _ in
            Text("It moves to Recently Deleted for 30 days before it’s removed for good.")
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: veiled = false
            // Face ID makes Oriv inactive too, so this only hides; it doesn't lock.
            case .inactive: veiled = true; maskGeneration += 1
            case .background: veiled = true; maskGeneration += 1; passwords.lockWindow()
            @unknown default: break
            }
        }
        .onChange(of: isOpen) { _, open in
            if !open { pendingDelete = nil; shownDetail = nil; editor = nil; importing = false; addingCodes = false; receiving = false; sharing = nil; undo = nil }
        }
        .sensoryFeedback(.success, trigger: feedback.success)
        .sensoryFeedback(.warning, trigger: feedback.warning)
        .sensoryFeedback(.impact(weight: .light), trigger: feedback.light)
    }

    static func deleteTitle(_ entry: VaultEntry) -> String {
        entry.kind == .note ? "Delete “\(entry.displayTitle)”?" : "Delete the password for “\(entry.displayTitle)”?"
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if picker != nil {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        }
        if isOpen {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Lock", systemImage: "lock") { passwords.lockWindow() }
                    .accessibilityLabel("Lock Oriv Passwords")
                    .accessibilityIdentifier("passwordsLockButton")
                moreMenu
                addMenu
            }
        }
    }

    private var moreMenu: some View {
        Menu {
            PasswordsSortPicker(passwords: passwords)
            Divider()
            Button("Export to Another App…", systemImage: "square.and.arrow.up") { exportToAnotherApp() }
                .disabled(passwords.vault.entries.isEmpty || exporting)
                .accessibilityIdentifier("passwordsExportButton")
        } label: { Label("More", systemImage: "ellipsis") }
            .accessibilityLabel("More")
            .accessibilityIdentifier("passwordsMoreMenu")
    }

    /// Sends every login and note to the password manager the person picks in iOS's sheet.
    private func exportToAnotherApp() {
        guard let window = passwordsPresentationAnchor(), !exporting else { return }
        exporting = true
        Task {
            exportError = await PasswordsExchange.shared.export(from: passwords, anchor: window)
            exporting = false
        }
    }

    private var addMenu: some View {
        Menu {
            Button("New Password", systemImage: "key") { editor = EditorRequest(draft: PasswordDraft(kind: .login)) }
            Button("New Secure Note", systemImage: "note.text") { editor = EditorRequest(draft: PasswordDraft(kind: .note)) }
            Button("Verification Codes…", systemImage: "qrcode.viewfinder") { addingCodes = true }
                .accessibilityIdentifier("passwordsAddCodes")
            Button(PasswordsSharingText.receive, systemImage: "person.2") { receiving = true }
                .accessibilityIdentifier("passwordsReceiveLogin")
            Divider()
            Button("Import…", systemImage: "square.and.arrow.down") { importing = true }
        } label: { Label("Add", systemImage: "plus") }
            .accessibilityLabel("Add password or note")
            .accessibilityIdentifier("passwordsAddMenu")
    }

    // MARK: States

    private var veil: some View {
        ZStack {
            theme.canvas.ignoresSafeArea()
            Image(systemName: "lock.fill").font(OrivType.windowTitle).foregroundStyle(theme.textSecondary)
        }
        .accessibilityHidden(true)
    }

    private var emptyVault: some View {
        ScrollView {
            PasswordsCenteredState(symbol: "key.fill", ink: theme.accent, title: "No passwords yet",
                                   message: "Save logins as you browse, add one here, or import them from another password manager.") {
                // As wide as the wider of the two, so they read as a pair.
                VStack(spacing: OrivSpacing.small) {
                    Button { editor = EditorRequest(draft: PasswordDraft(kind: .login)) } label: {
                        Label("New Password", systemImage: "plus").frame(maxWidth: .infinity)
                    }
                    .orivButton(.primary)
                    .accessibilityIdentifier("passwordsEmptyNew")
                    Button { importing = true } label: {
                        Label("Import…", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity)
                    }
                    .orivButton(.secondary)
                    .accessibilityIdentifier("passwordsEmptyImport")
                }
                .controlSize(.large)
                .fixedSize(horizontal: true, vertical: false)
            }
            .containerRelativeFrame(.vertical, alignment: .center)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .background(theme.canvas)
        .safeAreaInset(edge: .bottom, spacing: .zero) { MobilePasswordsSyncBar(passwords: passwords) }
    }

    // MARK: List

    private var list: some View {
        let shown = entries.filter { $0.matches(search) }
        let forSite = picker.map { picker in passwords.entries(for: picker.origin) } ?? []
        return List {
            if picker == nil, trimmedSearch.isEmpty {
                MobilePasswordsCategoryRows(passwords: passwords, maskGeneration: maskGeneration, open: open,
                                            edit: { draft in editor = EditorRequest(draft: draft) },
                                            delete: { pendingDelete = $0 })
            }
            if let picker, trimmedSearch.isEmpty, !forSite.isEmpty {
                Section {
                    ForEach(forSite) { entry in pickerRow(entry) }
                } header: { Text("For \(picker.host)") } footer: { Text("Tap a login to fill it on the page.") }
                .listRowBackground(theme.surfaceRaised)
            }
            if shown.isEmpty {
                BrowserEmptyState(trimmedSearch.isEmpty ? "No passwords. Recover items from Recently Deleted or add a new one."
                                  : "No results for “\(trimmedSearch)”.")
                    .listRowBackground(theme.surfaceRaised).listRowSeparator(.hidden)
            } else if trimmedSearch.isEmpty, passwords.sort == .title, shown.count >= Self.sectionThreshold {
                ForEach(Self.sections(shown), id: \.letter) { section in
                    Section(section.letter) {
                        ForEach(section.entries) { entry in row(entry) }
                    }
                    .listRowBackground(theme.surfaceRaised)
                }
            } else {
                Section {
                    ForEach(shown) { entry in row(entry) }
                } header: {
                    if picker != nil, trimmedSearch.isEmpty, !forSite.isEmpty { Text("All Passwords") }
                }
                .listRowBackground(theme.surfaceRaised)
            }
        }
        .orivListStyle(theme)
        .listStyle(.insetGrouped)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search passwords")
        .navigationDestination(item: $shownDetail) { id in
            MobilePasswordDetail(id: id, passwords: passwords, maskGeneration: maskGeneration, open: open,
                                 edit: { draft in editor = EditorRequest(draft: draft) },
                                 delete: { pendingDelete = $0 })
        }
        .safeAreaInset(edge: .bottom, spacing: .zero) {
            VStack(spacing: .zero) {
                banner
                MobilePasswordsSyncBar(passwords: passwords)
            }
        }
    }

    /// Letter sections help only once most letters hold several items.
    static let sectionThreshold = 30

    /// Alphabetical sections, with anything that doesn't start with a letter under #.
    static func sections(_ entries: [VaultEntry]) -> [(letter: String, entries: [VaultEntry])] {
        var order: [String] = []
        var groups: [String: [VaultEntry]] = [:]
        for entry in entries {
            let first = entry.displayTitle.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).prefix(1).uppercased()
            let letter = first.first?.isLetter == true ? first : "#"
            if groups[letter] == nil { order.append(letter) }
            groups[letter, default: []].append(entry)
        }
        let sorted = order.filter { $0 != "#" }.sorted() + (order.contains("#") ? ["#"] : [])
        return sorted.map { ($0, groups[$0] ?? []) }
    }

    private func label(_ entry: VaultEntry) -> some View {
        HStack(spacing: OrivSpacing.medium) {
            PasswordsItemIcon(entry: entry, size: OrivSpacing.xxl)
            VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                Text(entry.displayTitle).font(OrivType.body).foregroundStyle(theme.text).rowTitleLines()
                Text(entry.subtitle).font(OrivType.detail).foregroundStyle(theme.textSecondary)
                    .lineLimit(1).truncationMode(.middle)
            }
        }
        .frame(minHeight: OrivTarget.touch.height)
        .accessibilityElement(children: .combine)
    }

    private func row(_ entry: VaultEntry) -> some View {
        NavigationLink {
            MobilePasswordDetail(id: entry.id, passwords: passwords, maskGeneration: maskGeneration, open: open,
                                 edit: { draft in editor = EditorRequest(draft: draft) },
                                 delete: { pendingDelete = $0 })
        } label: { label(entry) }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button("Delete", systemImage: "trash", role: .destructive) { pendingDelete = entry }
            }
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                if entry.kind == .login, entry.hasPassword {
                    Button("Copy Password", systemImage: "doc.on.doc") { copyPassword(entry) }.tint(theme.accent)
                }
            }
            .contextMenu { menu(entry) }
    }

    private func pickerRow(_ entry: VaultEntry) -> some View {
        HStack(spacing: OrivSpacing.small) {
            Button {
                Task {
                    guard let fill, await fill(entry) else { return }
                    dismiss()
                }
            } label: { label(entry).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()) }
                // Borderless, not plain: it still shows a press, and the info button stays separate.
                .buttonStyle(.borderless)
                .accessibilityLabel(entry.subtitle == entry.displayTitle
                                    ? "Fill \(entry.displayTitle) on \(picker?.host ?? "this website")"
                                    : "Fill \(entry.displayTitle), \(entry.subtitle), on \(picker?.host ?? "this website")")
            Button { shownDetail = entry.id } label: {
                Image(systemName: "info.circle").font(OrivType.body).foregroundStyle(theme.accent)
                    .frame(width: OrivTarget.touch.width, height: OrivTarget.touch.height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Details for \(entry.displayTitle)")
        }
        .contextMenu { menu(entry) }
    }

    @ViewBuilder private func menu(_ entry: VaultEntry) -> some View {
        if entry.hasOneTimeCode {
            Button("Copy Verification Code", systemImage: "lock.rotation") {
                guard let code = passwords.oneTimeCode(entry) else { return }
                SecretPasteboard.copy(code.code, secret: true)
                show("Verification code copied")
            }
        }
        if entry.kind == .login, !entry.username.isEmpty {
            Button("Copy User Name", systemImage: "person") {
                SecretPasteboard.copy(entry.username, secret: false)
                show("User name copied")
            }
        }
        if entry.kind == .login, entry.hasPassword {
            Button("Copy Password", systemImage: "doc.on.doc") { copyPassword(entry) }
        }
        if entry.kind == .login {
            Button(PasswordsSharingText.menu, systemImage: "qrcode") { sharing = entry }
        }
        Divider()
        Button("Edit", systemImage: "pencil") { Task { await startEdit(entry) } }
        Button("Delete…", systemImage: "trash", role: .destructive) { pendingDelete = entry }
    }

    @ViewBuilder private var banner: some View {
        if let undo {
            OrivBanner(message: undo.kind == .note ? "Note moved to Recently Deleted" : "Password moved to Recently Deleted",
                       dismiss: { self.undo = nil }) {
                Button("Undo") {
                    if passwords.restore(undo) { feedback.success += 1 }
                    self.undo = nil
                }
                .orivButton(.link)
                .frame(minHeight: OrivTarget.touch.height)
            }
            .overlay(alignment: .top) { Divider() }
            .task(id: undo.id) {
                try? await Task.sleep(for: .seconds(8))
                if self.undo?.id == undo.id { self.undo = nil }
            }
        } else if let toast {
            OrivBanner(message: toast, tone: .success) { EmptyView() }
                .overlay(alignment: .top) { Divider() }
                .task(id: toast) {
                    try? await Task.sleep(for: .seconds(2))
                    if self.toast == toast { self.toast = nil }
                }
        }
    }

    // MARK: Actions

    private func show(_ message: String) {
        toast = message
        feedback.light += 1
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    private func copyPassword(_ entry: VaultEntry) {
        Task {
            guard let password = await passwords.reveal(entry) else { return }
            SecretPasteboard.copy(password, secret: true)
            show("Password copied")
        }
    }

    private func startEdit(_ entry: VaultEntry) async {
        guard let draft = await Self.draft(for: entry, passwords: passwords) else { return }
        editor = EditorRequest(draft: draft)
    }

    /// Editing shows the password, so it needs the same check as revealing it.
    static func draft(for entry: VaultEntry, passwords: OrivPasswords) async -> PasswordDraft? {
        var password = ""
        if entry.kind == .login, entry.hasPassword {
            guard let revealed = await passwords.reveal(entry) else { return nil }
            password = revealed
        }
        var code = ""
        if entry.hasOneTimeCode {
            guard let link = await passwords.oneTimeCodeLink(entry) else { return nil }
            code = link
        }
        guard passwords.isWindowUnlocked, let current = passwords.vault.entry(entry.id), current.deletedAt == nil else { return nil }
        return PasswordDraft(entry: entry, password: password, notes: passwords.details(entry.id)?.notes ?? "", oneTimeCode: code)
    }

    private func delete(_ entry: VaultEntry) {
        guard isOpen, passwords.moveToRecentlyDeleted(entry) else { return }
        feedback.warning += 1
        toast = nil
        undo = entry
    }
}

/// Sync status under the Passwords list.
struct MobilePasswordsSyncBar: View {
    @Environment(\.browserTheme) private var theme
    let passwords: OrivPasswords
    @State private var message: String?
    @State private var showsUnreadable = false

    var body: some View {
        HStack(spacing: OrivSpacing.xs) {
            switch passwords.syncStatus {
            case .syncing:
                ProgressView().controlSize(.mini)
                Text("Syncing…")
            case .synced(let date):
                Image(systemName: "icloud").accessibilityHidden(true)
                Text("Synced \(date.recency)")
            case .partial(let warning):
                Image(systemName: "exclamationmark.icloud").foregroundStyle(theme.warning).accessibilityHidden(true)
                Text(warning).fixedSize(horizontal: false, vertical: true)
            case .waiting:
                Image(systemName: "icloud").accessibilityHidden(true)
                Text("Waiting to sync")
            case .thisDeviceOnly:
                Image(systemName: "iphone").accessibilityHidden(true)
                Text("This iPhone only")
            case .paused(let text):
                Button { message = text } label: {
                    HStack(spacing: OrivSpacing.xs) {
                        Image(systemName: "exclamationmark.icloud").foregroundStyle(theme.warning).accessibilityHidden(true)
                        Text("Sync paused")
                    }
                    .frame(minHeight: OrivTarget.touch.height)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows why")
            }
            Spacer(minLength: 0)
            if passwords.vault.unreadableCount > 0 {
                Button { showsUnreadable = true } label: {
                    Image(systemName: "info.circle")
                        .frame(width: OrivTarget.touch.width, height: OrivTarget.touch.height)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(passwords.vault.unreadableCount) items can’t be read on this iPhone")
            }
        }
        .font(OrivType.caption).foregroundStyle(theme.textSecondary)
        // Lined up with the inset list's cards.
        .padding(.horizontal, OrivSpacing.larger)
        .padding(.vertical, OrivSpacing.xs)
        .frame(minHeight: OrivSpacing.xxl)
        .frame(maxWidth: .infinity)
        .background(theme.surface.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Divider() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("passwordsSyncStatus")
        .alert("Sync paused", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") { message = nil }
        } message: { Text(message ?? "") }
        .alert("Some items can’t be read", isPresented: $showsUnreadable) {
            Button("OK") {}
        } message: {
            Text("\(passwords.vault.unreadableCount) items came from a newer Oriv or another key. They’re kept unchanged.")
        }
    }
}

extension View {
    /// Carries the browser's theme and site icons into a sheet.
    func passwordsSheetEnvironment(theme: Theme, scheme: ColorScheme, siteIcons: SiteIconStore?) -> some View {
        environment(\.browserTheme, theme).environment(\.colorScheme, scheme).environment(\.siteIcons, siteIcons)
    }
}
