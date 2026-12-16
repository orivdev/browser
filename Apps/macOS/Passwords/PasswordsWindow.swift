import AppKit
import OrivVault
import SwiftUI

/// Requests from menus, shortcuts and Settings that the Passwords window's views act on.
@MainActor @Observable final class PasswordsWindowState {
    var searchFocusRequest = 0
    var newItemRequest: VaultItem.Kind?
    /// Set by Settings → Import…; opens the import sheet once the window is unlocked.
    var importRequested = false
    /// Bumped whenever shown passwords must be hidden again: the window lost focus or locked.
    var maskGeneration = 0
}

/// Owns the one Passwords window. The window shows nothing until Touch ID, and locks again when
/// it closes, the screen locks, the Mac sleeps, or Oriv has been in the background for a while.
@MainActor final class PasswordsWindowPresenter: NSObject, NSWindowDelegate {
    static let shared = PasswordsWindowPresenter(passwords: .shared)
    static let identifier = "passwords"
    static let backgroundLockDelay: TimeInterval = 5 * 60

    let passwords: OrivPasswords
    let state = PasswordsWindowState()
    /// The browser's appearance; set by the app.
    var appearance: () -> BrowserAppearance = { .system }
    private(set) var window: NSWindow?
    private var keyMonitor: Any?
    var resignedActiveAt: Date?
    private var started = false

    init(passwords: OrivPasswords) { self.passwords = passwords }

    /// Watches for the moments the window must lock. Called once at launch.
    func start() {
        guard !started else { return }
        started = true
        let lock: @Sendable (Notification) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.lock() } }
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main, using: lock)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main, using: lock)
        workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main, using: lock)
        workspace.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main, using: lock)
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.resignedActiveAt = .now }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.returnedToForeground() }
        }
    }

    func returnedToForeground(now: Date = .now) {
        defer { resignedActiveAt = nil }
        if let resignedActiveAt, now.timeIntervalSince(resignedActiveAt) >= Self.backgroundLockDelay { lock() }
    }

    /// Opens the window, asking for Touch ID straight away.
    func show(importing: Bool = false) {
        if importing { state.importRequested = true }
        let window = self.window ?? makeWindow()
        BackgroundUIMode.show(window, key: true, activate: true)
        if passwords.isReady, !passwords.isWindowUnlocked, !OrivPasswords.isTesting, !BackgroundUIMode.isEnabled {
            Task { _ = await passwords.unlockWindow() }
        }
    }

    func lock() {
        passwords.lockWindow()
        state.maskGeneration += 1
    }

    func focusSearch() { state.searchFocusRequest += 1 }

    var isKey: Bool { window?.isKeyWindow == true }

    private func makeWindow() -> NSWindow {
        let hosting = NSHostingController(rootView: PasswordsWindowView(passwords: passwords, state: state)
            .browserAppearance(appearance()))
        hosting.sizingOptions = [.minSize]
        hosting.sceneBridgingOptions = [.toolbars, .title]
        let window = BackgroundUIMode.Window(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                             backing: .buffered, defer: false)
        window.identifier = NSUserInterfaceItemIdentifier(Self.identifier)
        window.contentViewController = hosting
        window.title = "Passwords"
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.delegate = self
        // oriv:raw-metric Comfortable two-pane Passwords window.
        window.setContentSize(NSSize(width: 860, height: 560))
        window.center()
        window.setFrameAutosaveName("OrivPasswordsWindow")
        self.window = window
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated { self?.handleKey(event) == true }
            return handled ? nil : event
        }
        return window
    }

    /// Window shortcuts that the browser's own menu items would otherwise take.
    private func handleKey(_ event: NSEvent) -> Bool {
        guard let window, event.window === window, passwords.isWindowUnlocked, window.attachedSheet == nil else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch (flags, event.charactersIgnoringModifiers?.lowercased()) {
        case ([.command], "f"): state.searchFocusRequest += 1
        case ([.command], "n"): state.newItemRequest = .login
        case ([.command, .shift], "i"): state.importRequested = true
        default: return false
        }
        return true
    }

    func windowDidResignKey(_ notification: Notification) { state.maskGeneration += 1 }

    func windowWillClose(_ notification: Notification) {
        lock()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        // A fresh window next time starts with no selection, search or draft in memory.
        window?.contentViewController = nil
        window = nil
    }
}

/// Copies passwords so clipboard managers that honor it skip them, and clears them after 90 seconds.
@MainActor enum SecretPasteboard {
    static let lifetime: Duration = .seconds(90)

    static func copy(_ text: String, secret: Bool, pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        guard secret else { return }
        pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        let count = pasteboard.changeCount
        Task {
            try? await Task.sleep(for: lifetime)
            if pasteboard.changeCount == count { pasteboard.clearContents() }
        }
    }
}

extension VaultEntry {
    var displayTitle: String { title.isEmpty ? (kind == .note ? "Untitled Note" : displayHost ?? "Untitled") : title }

    var displayHost: String? {
        sites.first.flatMap(URL.init(string:))?.host(percentEncoded: false).map(OrivPasswords.SavePrompt.displayHost)
    }

    var subtitle: String {
        kind == .note ? "Secure note" : username.isEmpty ? (displayHost ?? "No user name") : username
    }

    func matches(_ search: String) -> Bool {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return true }
        return [title, username].contains { $0.localizedCaseInsensitiveContains(query) }
            || sites.contains { $0.localizedCaseInsensitiveContains(query) }
    }
}

// MARK: Window

struct PasswordsWindowView: View {
    @Environment(\.browserTheme) private var theme
    @Bindable var passwords: OrivPasswords
    let state: PasswordsWindowState
    @State private var selection: UUID?
    @State private var search = ""
    @State private var draft: PasswordDraft?
    @State private var showImport = false
    @State private var undo: VaultEntry?
    @FocusState private var searchFocused: Bool
    @FocusState private var listFocused: Bool
    @State private var hovered: UUID?

    init(passwords: OrivPasswords, state: PasswordsWindowState, selection: UUID? = nil) {
        self.passwords = passwords
        self.state = state
        _selection = State(initialValue: selection)
    }

    private var isOpen: Bool { passwords.isReady && passwords.isWindowUnlocked }
    private var entries: [VaultEntry] { passwords.vault.entries }
    private var shown: [VaultEntry] { entries.filter { $0.matches(search) } }
    private var selected: VaultEntry? { selection.flatMap { id in entries.first { $0.id == id } } }

    var body: some View {
        Group {
            if isOpen {
                if entries.isEmpty, draft == nil { emptyVault } else { panes }
            } else {
                PasswordsGate(passwords: passwords)
            }
        }
        // oriv:raw-metric The smallest size that keeps both panes readable.
        .frame(minWidth: 700, minHeight: 440)
        .navigationTitle("Passwords")
        .background(theme.canvas)
        .toolbar { if isOpen { toolbar } }
        .sheet(isPresented: $showImport) { PasswordsImportSheet(passwords: passwords) }
        .confirmDelete($pendingDelete, passwords: passwords, deleted: deleted)
        .onChange(of: isOpen, initial: true) { _, open in
            if open { takeRequests() } else { draft = nil; showImport = false; undo = nil }
        }
        .onChange(of: state.importRequested) { _, _ in takeRequests() }
        .onChange(of: state.newItemRequest) { _, _ in takeRequests() }
        .onChange(of: state.searchFocusRequest) { _, _ in if isOpen, draft == nil { searchFocused = true } }
        .onChange(of: entries.map(\.id)) { _, ids in if let id = selection, !ids.contains(id) { selection = nil } }
    }

    private func takeRequests() {
        guard isOpen else { return }
        if state.importRequested { state.importRequested = false; draft = nil; showImport = true }
        if let kind = state.newItemRequest { state.newItemRequest = nil; startNew(kind) }
    }

    private func startNew(_ kind: VaultItem.Kind) {
        guard draft == nil else { return }
        draft = PasswordDraft(kind: kind)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Menu {
                Button("New Password", systemImage: "key") { startNew(.login) }.keyboardShortcut("n")
                Button("New Secure Note", systemImage: "note.text") { startNew(.note) }
                Divider()
                Button("Import…", systemImage: "square.and.arrow.down") { draft = nil; showImport = true }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
            } label: { Label("Add", systemImage: "plus") }
            .tint(theme.text)
            .help("Add a password or note")
            .disabled(draft != nil)
            .accessibilityLabel("Add password or note")
            .accessibilityIdentifier("passwordsAddMenu")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if draft == nil, let selected {
                Button("Edit") { Task { await edit(selected) } }
                    .help("Edit this item")
                    .accessibilityIdentifier("passwordsEditButton")
            }
            Button("Lock", systemImage: "lock") { PasswordsWindowPresenter.shared.lock() }
                .help("Lock Oriv Passwords")
                .accessibilityLabel("Lock Oriv Passwords")
                .accessibilityIdentifier("passwordsLockButton")
        }
    }

    private func edit(_ entry: VaultEntry) async {
        var password = ""
        if entry.kind == .login, entry.hasPassword {
            // Editing shows the password, so it needs the same check as revealing it.
            guard let revealed = await passwords.reveal(entry) else { return }
            password = revealed
        }
        guard passwords.isWindowUnlocked else { return }
        draft = PasswordDraft(entry: entry, password: password, notes: passwords.details(entry.id)?.notes ?? "")
    }

    // MARK: Panes

    private var panes: some View {
        HStack(spacing: .zero) {
            VStack(spacing: .zero) {
                OrivSearchField(text: $search, shortcut: searchFocused ? nil : "⌘F", focused: searchFocused, onClear: { searchFocused = true }) {
                    TextField("Search", text: $search)
                        .focused($searchFocused)
                        .accessibilityLabel("Search passwords")
                        .accessibilityIdentifier("passwordsSearchField")
                        .onKeyPress(.downArrow) {
                            guard let first = shown.first else { return .ignored }
                            selection = first.id
                            listFocused = true
                            return .handled
                        }
                }
                .padding(.horizontal, OrivSpacing.medium)
                .padding(.vertical, OrivSpacing.small)
                Divider()
                list
                Divider()
                PasswordsSyncFooter(passwords: passwords)
            }
            // oriv:raw-metric List pane width, like Apple Passwords.
            .frame(width: 260)
            .background(theme.surface)
            Divider()
            VStack(spacing: .zero) {
                detail.frame(maxWidth: .infinity, maxHeight: .infinity).background(theme.surface)
                if let undo {
                    Divider()
                    OrivBanner(message: undo.kind == .note ? "Note moved to Recently Deleted" : "Password moved to Recently Deleted",
                               dismiss: { self.undo = nil }) {
                        Button("Undo") {
                            if passwords.restore(undo) { selection = undo.id }
                            self.undo = nil
                        }.orivButton(.link)
                    }
                    .task(id: undo.id) {
                        try? await Task.sleep(for: .seconds(8))
                        if self.undo?.id == undo.id { self.undo = nil }
                    }
                }
            }
        }
    }

    @ViewBuilder private var list: some View {
        if shown.isEmpty {
            BrowserEmptyState("No results for “\(search.trimmingCharacters(in: .whitespaces))”.")
                .frame(maxHeight: .infinity, alignment: .top)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: OrivSpacing.xxs) {
                        ForEach(shown) { entry in
                            Button { selection = entry.id; listFocused = true } label: {
                                PasswordsListRow(entry: entry, selected: entry.id == selection, hovered: hovered == entry.id)
                            }
                            .buttonStyle(.plain)
                            .onHover { hovered = $0 ? entry.id : (hovered == entry.id ? nil : hovered) }
                            .contextMenu { rowMenu(entry) }
                            .id(entry.id)
                            .accessibilityAddTraits(entry.id == selection ? .isSelected : [])
                            .accessibilityIdentifier("passwordsRow-\(entry.id.uuidString)")
                        }
                    }
                    .padding(OrivSpacing.small)
                }
                .focusable()
                .focused($listFocused)
                .onMoveCommand { direction in
                    guard let next = step(direction) else { return }
                    selection = next
                    proxy.scrollTo(next)
                }
            }
            .disabled(draft != nil)
        }
    }

    /// The row an arrow key moves to.
    private func step(_ direction: MoveCommandDirection) -> UUID? {
        let ids = shown.map(\.id)
        guard !ids.isEmpty else { return nil }
        let current = selection.flatMap(ids.firstIndex)
        switch direction {
        case .up: return ids[max((current ?? ids.count) - 1, 0)]
        case .down: return ids[min((current ?? -1) + 1, ids.count - 1)]
        default: return nil
        }
    }

    @ViewBuilder private func rowMenu(_ entry: VaultEntry) -> some View {
        if entry.kind == .login {
            Button("Copy User Name") { SecretPasteboard.copy(entry.username, secret: false) }
                .disabled(entry.username.isEmpty)
            Button("Copy Password") {
                Task { if let password = await passwords.reveal(entry) { SecretPasteboard.copy(password, secret: true) } }
            }
            .disabled(!entry.hasPassword)
            Divider()
        }
        Button("Edit") { selection = entry.id; Task { await edit(entry) } }
        Button("Delete…", role: .destructive) { selection = entry.id; pendingDelete = entry }
    }

    @State private var pendingDelete: VaultEntry?

    @ViewBuilder private var detail: some View {
        if let draft = Binding($draft) {
            PasswordEditor(draft: draft, passwords: passwords, cancel: { self.draft = nil }, saved: { id in
                self.draft = nil
                if let id { selection = id; search = "" }
            }, delete: { entry in pendingDelete = entry })
        } else if let selected {
            PasswordDetailView(entry: selected, passwords: passwords, state: state)
                .id(selected.id)
        } else {
            BrowserEmptyState(shown.isEmpty ? "" : "Select a password to see its details.")
                .frame(maxHeight: .infinity)
        }
    }

    private var emptyVault: some View {
        VStack(spacing: .zero) {
            emptyVaultMessage
            Divider()
            PasswordsSyncFooter(passwords: passwords)
        }
    }

    private var emptyVaultMessage: some View {
        PasswordsCenteredState(symbol: "key.fill", ink: theme.accent, title: "No passwords yet",
                               message: "Save logins as you browse, add one here, or import them from another password manager.") {
            HStack(spacing: OrivSpacing.small) {
                Button("Import…", systemImage: "square.and.arrow.down") { showImport = true }
                    .orivButton(.secondary)
                    .accessibilityIdentifier("passwordsEmptyImport")
                Button("New Password", systemImage: "plus") { startNew(.login) }
                    .orivButton(.primary)
                    .accessibilityIdentifier("passwordsEmptyNew")
            }
        }
    }

    private func deleted(_ entry: VaultEntry) {
        draft = nil
        let index = shown.firstIndex { $0.id == entry.id }
        undo = entry
        let remaining = shown.filter { $0.id != entry.id }
        selection = index.flatMap { remaining.indices.contains($0) ? remaining[$0].id : remaining.last?.id }
    }
}

private extension View {
    func confirmDelete(_ entry: Binding<VaultEntry?>, passwords: OrivPasswords, deleted: @escaping (VaultEntry) -> Void) -> some View {
        confirmationDialog(entry.wrappedValue.map { $0.kind == .note ? "Delete “\($0.displayTitle)”?" : "Delete the password for “\($0.displayTitle)”?" } ?? "",
                           isPresented: Binding(get: { entry.wrappedValue != nil }, set: { if !$0 { entry.wrappedValue = nil } }),
                           presenting: entry.wrappedValue) { item in
            Button("Delete", role: .destructive) {
                if passwords.moveToRecentlyDeleted(item) { deleted(item) }
            }
            .accessibilityIdentifier("passwordsConfirmDelete")
        } message: { _ in
            Text("It moves to Recently Deleted for 30 days before it’s removed for good.")
        }
    }
}

struct PasswordsListRow: View {
    @Environment(\.browserTheme) private var theme
    let entry: VaultEntry
    let selected: Bool
    var hovered = false

    var body: some View {
        HStack(spacing: OrivSpacing.medium) {
            PasswordsItemIcon(entry: entry, size: 28, selected: selected)
            VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                Text(entry.displayTitle)
                    .font(selected ? OrivType.bodyEmphasized : OrivType.body)
                    .foregroundStyle(theme.text).lineLimit(1)
                Text(entry.subtitle)
                    .font(OrivType.caption).foregroundStyle(theme.textSecondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, OrivSpacing.xs)
        .padding(.horizontal, OrivSpacing.small)
        .background(hovered && !selected ? theme.fillHover : .clear, in: RoundedRectangle(cornerRadius: OrivRadius.control))
        .modifier(ListSelection(selected: selected))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(entry.displayTitle), \(entry.subtitle)")
    }
}

/// A site's cached icon or monogram; never fetched from the network here.
struct PasswordsItemIcon: View {
    @Environment(\.browserTheme) private var theme
    let entry: VaultEntry
    let size: CGFloat
    var selected = false

    var body: some View {
        Group {
            if entry.kind == .login, let url = entry.sites.first.flatMap(URL.init(string:)) {
                SiteIdentity(url: url, size: size, isSelected: selected, cachedOnly: true)
            } else {
                Image(systemName: entry.kind == .note ? "note.text" : "key.fill")
                    .font(size > 32 ? OrivType.title : OrivType.detail)
                    .foregroundStyle(selected ? theme.text : theme.textSecondary)
                    .frame(width: size, height: size)
                    .background(theme.fill, in: RoundedRectangle(cornerRadius: size * 0.27))
            }
        }
        .accessibilityHidden(true)
    }
}

struct PasswordsSyncFooter: View {
    @Environment(\.browserTheme) private var theme
    let passwords: OrivPasswords
    @State private var showsMessage = false

    var body: some View {
        HStack(spacing: OrivSpacing.xs) {
            switch passwords.syncStatus {
            case .syncing:
                ProgressView().controlSize(.mini)
                Text("Syncing…")
            case .synced(let date):
                Image(systemName: "icloud").accessibilityHidden(true)
                Text("Synced \(date.recency)")
            case .waiting:
                Image(systemName: "icloud").accessibilityHidden(true)
                Text("Waiting to sync")
            case .thisMacOnly:
                Image(systemName: "laptopcomputer").accessibilityHidden(true)
                Text("This Mac only")
            case .paused(let message):
                Button { showsMessage = true } label: {
                    HStack(spacing: OrivSpacing.xs) {
                        Image(systemName: "exclamationmark.icloud").foregroundStyle(theme.warning).accessibilityHidden(true)
                        Text("Sync paused")
                    }
                }
                .buttonStyle(.plain)
                .help(message)
                .popover(isPresented: $showsMessage) {
                    Text(message).font(OrivType.detail).foregroundStyle(theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                        // oriv:raw-metric Readable line length for a short status message.
                        .frame(width: 260, alignment: .leading)
                        .padding(OrivSpacing.large)
                }
            }
            Spacer(minLength: 0)
            if passwords.vault.unreadableCount > 0 {
                Image(systemName: "info.circle")
                    .help("\(passwords.vault.unreadableCount) items came from a newer Oriv or another key. They’re kept unchanged.")
                    .accessibilityLabel("\(passwords.vault.unreadableCount) items can’t be read on this Mac")
            }
        }
        .font(OrivType.caption).foregroundStyle(theme.textSecondary)
        .padding(.horizontal, OrivSpacing.medium)
        .frame(minHeight: OrivLayout.sidebarFooterHeight)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("passwordsSyncStatus")
    }
}

/// An icon, a heading, a line of text and actions, centered in the window.
struct PasswordsCenteredState<Actions: View>: View {
    @Environment(\.browserTheme) private var theme
    let symbol: String?
    var ink: Color? = nil
    let title: String
    var message: String? = nil
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(spacing: OrivSpacing.large) {
            if let symbol {
                Image(systemName: symbol).font(OrivType.windowTitle).foregroundStyle(ink ?? theme.textSecondary)
                    // oriv:raw-metric Prominent state emblem.
                    .frame(width: 48, height: 48)
                    .background(theme.fill, in: .circle)
                    .accessibilityHidden(true)
            } else {
                ProgressView()
            }
            VStack(spacing: OrivSpacing.xs) {
                Text(title).font(OrivType.title).foregroundStyle(theme.text).accessibilityAddTraits(.isHeader)
                if let message {
                    Text(message).font(OrivType.body).foregroundStyle(theme.textSecondary)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
            }
            actions()
        }
        // oriv:raw-metric Centered column width for gate and empty states.
        .frame(maxWidth: 380)
        .padding(OrivSpacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// What the window shows until Oriv Passwords is on, open, and unlocked with Touch ID.
struct PasswordsGate: View {
    @Environment(\.browserTheme) private var theme
    @Bindable var passwords: OrivPasswords
    @State private var unlocking = false
    @State private var cancelled = false
    @State private var recoveryText = ""
    @State private var recoveryError: String?
    @State private var recovering = false

    var body: some View {
        if !passwords.isEnabled {
            PasswordsCenteredState(symbol: "key.fill", title: "Oriv Passwords is off",
                                   message: "Turn it on to save, fill and manage passwords in Oriv.") {
                Badge(text: "Beta")
                Button("Turn On Oriv Passwords") { passwords.isEnabled = true }
                    .orivButton(.primary)
                    .accessibilityIdentifier("passwordsTurnOnButton")
            }
        } else {
            switch passwords.status {
            case .off, .starting:
                PasswordsCenteredState(symbol: nil, title: "Opening your passwords…") { EmptyView() }
            case .needsRecoveryKey:
                PasswordsCenteredState(symbol: "key.viewfinder", ink: theme.accent, title: "Enter your recovery key",
                                       message: "Passwords from your other devices are in iCloud. Enter the recovery key you saved when you set up Oriv Passwords.") {
                    VStack(spacing: OrivSpacing.small) {
                        TextField("Recovery key", text: $recoveryText, prompt: Text("XXXX-XXXX-XXXX-XXXX-XXXX-XXXX-XXXX"))
                            .textFieldStyle(.roundedBorder)
                            .font(OrivType.body.monospaced())
                            .onSubmit(recover)
                            .accessibilityIdentifier("passwordsRecoveryField")
                        if let recoveryError {
                            Text(recoveryError).font(OrivType.caption).foregroundStyle(theme.danger)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Button("Unlock", action: recover)
                            .orivButton(.primary, busy: recovering)
                            .disabled(recovering || recoveryText.isEmpty)
                    }
                }
            case .failed(let message):
                PasswordsCenteredState(symbol: "exclamationmark.triangle.fill", ink: theme.warning,
                                       title: "Oriv Passwords couldn’t open", message: message) {
                    Button("Try Again") { passwords.retry() }.orivButton(.primary)
                }
            case .ready:
                PasswordsCenteredState(symbol: "lock.fill", ink: theme.accent, title: "Oriv Passwords is locked",
                                       message: cancelled ? "Touch ID or your Mac password is needed to see your passwords."
                                       : "Use Touch ID or your Mac password to see your saved passwords.") {
                    Button("Unlock") { unlock() }
                        .orivButton(.primary, busy: unlocking)
                        .keyboardShortcut(.defaultAction)
                        .disabled(unlocking)
                        .accessibilityLabel("Unlock Oriv Passwords")
                        .accessibilityIdentifier("passwordsUnlockButton")
                }
            }
        }
    }

    private func unlock() {
        unlocking = true
        Task {
            cancelled = !(await passwords.unlockWindow())
            unlocking = false
        }
    }

    private func recover() {
        guard !recovering else { return }
        recovering = true
        Task {
            recoveryError = await passwords.recover(with: recoveryText)
            if recoveryError == nil { recoveryText = "" }
            recovering = false
        }
    }
}

extension Date {
    /// “just now” for the last minute, then “5 minutes ago”, “yesterday”…
    var recency: String {
        abs(timeIntervalSinceNow) < 60 ? "just now" : formatted(.relative(presentation: .named))
    }
}
