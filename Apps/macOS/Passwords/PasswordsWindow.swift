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
    @ObservationIgnored weak var window: NSWindow?

    private var draft: PasswordDraft?
    private(set) var editID: UUID?

    /// What the person asked for that would lose an unsaved edit, while the window asks about it.
    enum Leaving { case edit, window, forImport }
    var leaving: Leaving?
    var hasUnsavedEdit: Bool { draft?.isDirty == true }

    func beginEditing(_ draft: PasswordDraft) {
        self.draft = draft
        editID = UUID()
    }

    func endEditing() {
        draft = nil
        editID = nil
        leaving = nil
    }

    /// AppKit can finish a field and SwiftUI can update its bindings after dismissal.
    /// A retired editor sees an empty form and cannot write into the next edit.
    func binding(for id: UUID) -> Binding<PasswordDraft> {
        Binding {
            if self.editID == id, let draft = self.draft { return draft }
            return PasswordDraft(kind: .login)
        } set: { value in
            if self.editID == id { self.draft = value }
        }
    }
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
    private var backgroundLock: Timer?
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
            MainActor.assumeIsolated { self?.wentToBackground() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.returnedToForeground() }
        }
    }

    /// Locks on time even if the person never comes back to Oriv. The check on return covers a
    /// timer the system held back.
    func wentToBackground(lockingAfter delay: TimeInterval = backgroundLockDelay) {
        resignedActiveAt = .now
        backgroundLock?.invalidate()
        backgroundLock = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.lock() }
        }
    }

    func returnedToForeground(now: Date = .now) {
        backgroundLock?.invalidate()
        backgroundLock = nil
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
        state.endEditing()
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
        state.window = window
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

    /// Closing asks about an unsaved edit first. Locking, quitting and turning Oriv Passwords off don't
    /// come through here: they never wait.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard passwords.isReady, passwords.isWindowUnlocked, state.hasUnsavedEdit else { return true }
        state.leaving = .window
        return false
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
    private static var expiring: [NSPasteboard.Name: (board: NSPasteboard, count: Int)] = [:]

    /// Whether the clipboard took it.
    @discardableResult
    static func copy(_ text: String, secret: Bool, pasteboard: NSPasteboard = .general) -> Bool {
        // Secrets stay on this Mac, out of Universal Clipboard.
        pasteboard.prepareForNewContents(with: secret ? .currentHostOnly : [])
        let took = pasteboard.setString(text, forType: .string)
        guard secret else { return took }
        pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        let count = pasteboard.changeCount
        expiring[pasteboard.name] = (pasteboard, count)
        Task {
            try? await Task.sleep(for: lifetime)
            if expiring[pasteboard.name]?.count == count { clearIfUnchanged(pasteboard) }
        }
        return took
    }

    static func clearOnQuit() {
        for copy in expiring.values { clearIfUnchanged(copy.board) }
    }

    /// A later copy, including the recovery key someone is saving, stays put.
    private static func clearIfUnchanged(_ pasteboard: NSPasteboard) {
        guard let copy = expiring.removeValue(forKey: pasteboard.name), pasteboard.changeCount == copy.count else { return }
        pasteboard.clearContents()
    }
}


// MARK: Window

struct PasswordsWindowView: View {
    @Environment(\.browserTheme) private var theme
    @Bindable var passwords: OrivPasswords
    let state: PasswordsWindowState
    @State private var selection: UUID?
    @State private var search = ""
    @State private var showImport = false
    @State private var importStep = PasswordsImportSheet.Step.choose
    @State private var importError: String?
    @State private var codes: CodesRequest?
    @State private var exportError: String?
    @State private var exporting = false
    @State private var removal: OrivPasswords.Removal?
    @State private var sharing: VaultEntry?
    @FocusState private var searchFocused: Bool
    @FocusState private var listFocused: Bool
    @State private var hovered: UUID?
    @State private var hoveredScope: PasswordsScope?
    @State private var scope: PasswordsScope
    @State private var pendingRemoval: VaultEntry?
    @State private var confirmsEmpty = false
    @State private var emptying: Set<UUID> = []

    /// The Add Verification Codes sheet, with what a setup link brought, if anything.
    struct CodesRequest: Identifiable {
        let id = UUID()
        var collector: PasswordsCodeCollector?
        var step = PasswordsAddCodesSheet.Step.capture
    }

    init(passwords: OrivPasswords, state: PasswordsWindowState, selection: UUID? = nil, scope: PasswordsScope = .all) {
        self.passwords = passwords
        self.state = state
        _selection = State(initialValue: selection)
        _scope = State(initialValue: scope)
    }

    private var isOpen: Bool { passwords.isReady && passwords.isWindowUnlocked }
    private var entries: [VaultEntry] { passwords.sortedEntries }
    private var deletedEntries: [VaultEntry] {
        passwords.vault.recentlyDeleted.sorted { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
    }
    private var issues: [UUID: VaultSecurityIssue] { passwords.securityIssues }
    /// The current category's items, before search.
    private var scoped: [VaultEntry] {
        switch scope {
        case .all: return entries
        case .codes: return entries.filter(\.hasOneTimeCode)
        case .deleted: return deletedEntries
        case .security:
            let issues = issues
            return entries.filter { issues[$0.id] != nil }
                .sorted { (issues[$0.id]?.severity ?? 0) > (issues[$1.id]?.severity ?? 0) }
        }
    }
    private var shown: [VaultEntry] { scoped.filter { $0.matches(search) } }
    private var selected: VaultEntry? { selection.flatMap { id in scoped.first { $0.id == id } } }

    var body: some View {
        Group {
            if isOpen {
                if entries.isEmpty, deletedEntries.isEmpty, state.editID == nil { emptyVault } else { panes }
            } else {
                PasswordsGate(passwords: passwords)
            }
        }
        // oriv:raw-metric The smallest size that keeps both panes readable.
        .frame(minWidth: 700, minHeight: 440)
        .navigationTitle("Passwords")
        .background(theme.canvas)
        .toolbar { if isOpen { toolbar } }
        .sheet(isPresented: $showImport, onDismiss: { importStep = .choose; importError = nil; takeRequests() }) {
            PasswordsImportSheet(passwords: passwords, step: importStep, error: importError,
                                 addCodes: { showImport = false; codes = CodesRequest() })
        }
        .sheet(item: $sharing, onDismiss: takeRequests) { PasswordShareSheet(entry: $0, passwords: passwords) }
        .sheet(item: $codes, onDismiss: takeRequests) { PasswordsAddCodesSheet(passwords: passwords, collector: $0.collector, step: $0.step) }
        .alert(OrivStrings.couldNot("finish the export"), isPresented: Binding { exportError != nil } set: { if !$0 { exportError = nil } }) {
            Button("OK") { exportError = nil }
        } message: { Text(exportError ?? "") }
        .confirmationDialog(OrivStrings.discardChanges, isPresented: Binding { state.leaving != nil } set: { if !$0 { state.leaving = nil } },
                            presenting: state.leaving) { leaving in
            Button(OrivStrings.discard, role: .destructive) { finishLeaving(leaving) }
            Button(OrivStrings.keepEditing, role: .cancel) {}
        }
        .confirmDelete($pendingDelete, passwords: passwords, deleted: deleted)
        .modifier(PasswordsDeleteNowDialogs(pendingRemoval: $pendingRemoval, confirmsEmpty: $confirmsEmpty,
                                            everywhere: PasswordsSecurityText.everywhere(passwords),
                                            deletedCount: emptying.count, removeForGood: removeForGood,
                                            emptyAll: { if passwords.emptyRecentlyDeleted(emptying) { selection = nil } }))
        .onChange(of: isOpen, initial: true) { _, open in
            if open { takeRequests() } else {
                state.endEditing()
                showImport = false; codes = nil; removal = nil; sharing = nil
                pendingDelete = nil; pendingRemoval = nil; confirmsEmpty = false
            }
        }
        .onChange(of: state.importRequested) { _, _ in takeRequests() }
        .onChange(of: PasswordsExchange.shared.changes) { _, _ in takeRequests() }
        .onChange(of: PasswordsCodeSetup.shared.pending != nil) { _, _ in takeRequests() }
        // A setup link that arrived during an edit waits for it to finish.
        .onChange(of: state.editID == nil) { _, finished in if finished { takeRequests() } }
        .onChange(of: state.newItemRequest) { _, _ in takeRequests() }
        .onChange(of: state.searchFocusRequest) { _, _ in if isOpen, state.editID == nil { searchFocused = true } }
        .onChange(of: scoped.map(\.id)) { _, ids in if let id = selection, !ids.contains(id) { selection = nil } }
        .onChange(of: scope) { _, _ in selection = nil; search = ""; removal = nil }
    }

    private func takeRequests() {
        guard isOpen, !showImport, sharing == nil, codes == nil else { return }
        if state.importRequested { state.importRequested = false; leaveEdit(.forImport) }
        if PasswordsExchange.shared.hasPending, !showImport, state.editID == nil {
            // Another app sent its passwords with Credential Exchange: review them like a file.
            // They're read now that nothing is in the way, so the first call may bring nothing yet.
            let (file, error) = PasswordsExchange.shared.take()
            if let file, let plan = try? passwords.importPlan(for: file) {
                importStep = .review(plan, source: .app(file.sourceName))
                importError = nil
                showImport = true
            } else if file != nil || error != nil {
                importStep = .choose
                importError = error ?? PasswordsExchange.failedMessage
                showImport = true
            }
        }
        if !showImport, state.editID == nil, let collector = PasswordsCodeSetup.shared.take() {
            codes = CodesRequest(collector: collector, step: PasswordsAddCodesSheet.step(for: collector, passwords: passwords))
        }
        if let kind = state.newItemRequest { state.newItemRequest = nil; startNew(kind) }
    }

    /// Every way out of an edit that would lose it asks the same question first.
    private func leaveEdit(_ leaving: PasswordsWindowState.Leaving) {
        if state.hasUnsavedEdit { state.leaving = leaving } else { finishLeaving(leaving) }
    }

    private func finishLeaving(_ leaving: PasswordsWindowState.Leaving) {
        state.endEditing()
        switch leaving {
        case .edit: break
        case .forImport: showImport = true
        case .window:
            // The question is still closing, and closing the window takes this view away.
            Task { [weak window = state.window] in window?.close() }
        }
    }

    /// Sends every login and note to the password manager the person picks in macOS's sheet.
    private func exportToAnotherApp() {
        guard let window = PasswordsWindowPresenter.shared.window, !exporting else { return }
        exporting = true
        Task {
            exportError = await PasswordsExchange.shared.export(from: passwords, anchor: window)
            exporting = false
        }
    }

    private func startNew(_ kind: VaultItem.Kind) {
        guard state.editID == nil else { return }
        // A new item has no code yet and isn't deleted, so it wouldn't show in those lists.
        if scope == .deleted || scope == .codes { scope = .all }
        state.beginEditing(PasswordDraft(kind: kind))
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Menu {
                Button("New Password", systemImage: "key") { startNew(.login) }.keyboardShortcut("n")
                Button("New Secure Note", systemImage: "note.text") { startNew(.note) }
                Button("Verification Codes…", systemImage: "qrcode.viewfinder") { codes = CodesRequest() }
                Divider()
                Button("Import…", systemImage: "square.and.arrow.down") { leaveEdit(.forImport) }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
            } label: { Label("Add", systemImage: "plus") }
            .tint(theme.text)
            .help("Add a password or note")
            .disabled(state.editID != nil)
            .accessibilityLabel("Add password or note")
            .accessibilityIdentifier("passwordsAddMenu")
        }
        ToolbarItem(placement: .navigation) {
            Button("Export to Another App…", systemImage: "square.and.arrow.up") { exportToAnotherApp() }
                .tint(theme.text)
                .help("Send all your passwords and notes to another password manager")
                .disabled(entries.isEmpty || exporting || state.editID != nil)
                .accessibilityIdentifier("passwordsExportButton")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if state.editID == nil, scope != .deleted, let selected {
                if selected.kind == .login {
                    Button("Share", systemImage: "qrcode") { sharing = selected }
                        .help("Share this login with someone nearby")
                        .accessibilityLabel("Share with someone nearby")
                        .accessibilityIdentifier("passwordsShareButton")
                }
                Button("Edit") { Task { await edit(selected) } }
                    .help("Edit this item")
                    .accessibilityIdentifier("passwordsEditButton")
                    .browserGeometryMarker("passwordsEditButton")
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
        var code = ""
        if entry.hasOneTimeCode {
            guard let link = await passwords.oneTimeCodeLink(entry) else { return }
            code = link
        }
        guard isOpen, state.editID == nil, let current = passwords.vault.entry(entry.id), current.deletedAt == nil else { return }
        state.beginEditing(PasswordDraft(entry: entry, password: password, notes: passwords.details(entry.id)?.notes ?? "", oneTimeCode: code))
    }

    // MARK: Panes

    private var panes: some View {
        HStack(spacing: .zero) {
            VStack(spacing: .zero) {
                HStack(spacing: OrivSpacing.xs) {
                    OrivSearchField(text: $search, shortcut: "⌘F", focused: searchFocused, focus: $searchFocused) {
                        TextField(OrivStrings.search(scope == .codes ? "codes" : "passwords"), text: $search)
                            .focused($searchFocused)
                            .accessibilityIdentifier("passwordsSearchField")
                            .onKeyPress(.downArrow) {
                                guard let first = shown.first else { return .ignored }
                                selection = first.id
                                listFocused = true
                                return .handled
                            }
                    }
                    if scope == .all || scope == .codes { sortMenu }
                }
                .padding(.horizontal, OrivSpacing.medium)
                .padding(.vertical, OrivSpacing.small)
                if scope != .all {
                    PasswordsScopeHeader(scope: scope, back: { scope = .all }) {
                        if scope == .deleted, !deletedEntries.isEmpty {
                            Button("Delete All…", role: .destructive) { emptying = Set(deletedEntries.map(\.id)); confirmsEmpty = true }
                                .orivButton(.destructive).controlSize(.small)
                                .help("Delete Everything Now")
                                .accessibilityIdentifier("passwordsEmptyDeleted")
                        }
                        if scope == .security, selection != nil {
                            Button { selection = nil } label: {
                                Label("Overview", systemImage: "shield.lefthalf.filled").labelStyle(.iconOnly)
                                    .frame(width: OrivTarget.macCompact.width, height: OrivTarget.macCompact.height)
                            }
                            .orivButton(.quiet)
                            .help("Security Overview")
                            .accessibilityLabel("Security overview")
                            .accessibilityIdentifier("passwordsSecurityOverview")
                        }
                    }
                }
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
                if let removal, passwords.canUndo(removal) {
                    Divider()
                    PasswordsUndoBanner(removal: removal, passwords: passwords, restored: { selection = removal.itemID },
                                        ended: { if self.removal?.id == removal.id { self.removal = nil } })
                }
            }
        }
    }

    private var sortMenu: some View {
        Menu { PasswordsSortPicker(passwords: passwords) } label: {
            Label("Sort", systemImage: "arrow.up.arrow.down").labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .tint(theme.textSecondary)
        .fixedSize()
        .frame(minWidth: OrivTarget.macCompact.width, minHeight: OrivTarget.macCompact.height)
        .help("Sort by \(PasswordsSharingText.name(passwords.sort))")
        .accessibilityLabel("Sort by \(PasswordsSharingText.name(passwords.sort))")
        .accessibilityIdentifier("passwordsSortMenu")
    }

    /// Categories above the list, while nothing is searched.
    @ViewBuilder private var scopeRows: some View {
        if scope == .all, search.isBlank, state.editID == nil {
            let deleted = deletedEntries.count
            ForEach([PasswordsScope.codes, .security] + (deleted > 0 ? [.deleted] : []), id: \.self) { row in
                Button { scope = row } label: {
                    if row == .codes {
                        let codes = entries.count(where: \.hasOneTimeCode)
                        PasswordsScopeRow(scope: row, count: codes, ink: theme.accent,
                                          countLabel: PasswordsCodeText.count(codes), hovered: hoveredScope == row)
                    } else if row == .security {
                        PasswordsScopeRow(scope: row, count: issues.count,
                                          ink: issues.isEmpty ? theme.success : issues.hasLeaks ? theme.danger : theme.warning,
                                          symbol: issues.isEmpty ? "checkmark.shield.fill" : nil,
                                          countLabel: PasswordsSecurityText.count(issues), hovered: hoveredScope == row)
                    } else {
                        PasswordsScopeRow(scope: row, count: deleted, ink: theme.textSecondary,
                                          countLabel: PasswordImportText.count(deleted, "item", "items"), hovered: hoveredScope == row)
                    }
                }
                .buttonStyle(.plain)
                .onHover { hoveredScope = $0 ? row : (hoveredScope == row ? nil : hoveredScope) }
                .accessibilityIdentifier("passwordsScope-\(row)")
            }
            Divider().padding(.vertical, OrivSpacing.xxs)
        }
    }

    private var emptyListMessage: String {
        if !search.isBlank { return OrivStrings.noResults(for: search) }
        return switch scope {
        case .all: "No passwords. Recover items from Recently Deleted or add a new one."
        case .codes: PasswordsCodeText.empty
        case .security: "No passwords need attention."
        case .deleted: "Nothing here. Deleted items stay for 30 days."
        }
    }

    /// The second line of a row: the warning, or when a deleted item goes.
    private func rowDetail(_ entry: VaultEntry) -> String? {
        switch scope {
        case .all, .codes: nil
        case .security: issues[entry.id]?.summary
        case .deleted: entry.removalText()
        }
    }

    /// The warning's icon and colour, in Security.
    private func rowSymbol(_ entry: VaultEntry) -> (String, Color)? {
        guard scope == .security, let issue = issues[entry.id] else { return nil }
        return (issue.symbol, issue.isLeaked ? theme.danger : theme.warning)
    }

    @ViewBuilder private var list: some View {
        if shown.isEmpty {
            VStack(spacing: .zero) {
                if scope == .all, search.isBlank { VStack(spacing: OrivSpacing.xxs) { scopeRows }.padding(OrivSpacing.small) }
                BrowserEmptyState(emptyListMessage)
            }
            .frame(maxHeight: .infinity, alignment: .top)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: OrivSpacing.xxs) {
                        scopeRows
                        ForEach(shown) { entry in
                            Button { selection = entry.id; listFocused = true } label: {
                                if scope == .codes {
                                    PasswordsCodeRow(entry: entry, passwords: passwords, selected: entry.id == selection, hovered: hovered == entry.id)
                                } else {
                                    PasswordsRow(entry: entry, selected: entry.id == selection, hovered: hovered == entry.id,
                                                     detail: rowDetail(entry), detailSymbol: rowSymbol(entry))
                                }
                            }
                            .buttonStyle(.plain)
                            .overlay(alignment: .bottomTrailing) {
                                if scope == .codes { PasswordsCodeCopyButton(entry: entry, passwords: passwords) }
                            }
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
            .disabled(state.editID != nil)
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
        if scope == .deleted {
            Button("Recover") { recover(entry) }
            Button("Delete Now…", role: .destructive) { selection = entry.id; pendingRemoval = entry }
        } else {
            activeRowMenu(entry)
        }
    }

    @ViewBuilder private func activeRowMenu(_ entry: VaultEntry) -> some View {
        if entry.hasOneTimeCode {
            Button("Copy Verification Code") { copyCode(entry) }
        }
        if entry.kind == .login {
            Button("Copy User Name") { SecretPasteboard.copy(entry.username, secret: false) }
                .disabled(entry.username.isEmpty)
            Button("Copy Password") {
                Task { if let password = await passwords.reveal(entry) { SecretPasteboard.copy(password, secret: true) } }
            }
            .disabled(!entry.hasPassword)
            Divider()
            Button(PasswordsSharingText.menu) { selection = entry.id; sharing = entry }
        }
        Button("Edit") { selection = entry.id; Task { await edit(entry) } }
        Button("Delete…", role: .destructive) { selection = entry.id; pendingDelete = entry }
    }

    private func copyCode(_ entry: VaultEntry) {
        guard let code = passwords.oneTimeCode(entry) else { return }
        SecretPasteboard.copy(code.code, secret: true)
    }

    @State private var pendingDelete: VaultEntry?

    @ViewBuilder private var detail: some View {
        if let id = state.editID {
            PasswordEditor(draft: state.binding(for: id), passwords: passwords, cancel: { leaveEdit(.edit) }, saved: { id in
                state.endEditing()
                if let id { selection = id; search = "" }
            }, delete: { entry in pendingDelete = entry }, window: state.window)
            .id(id)
        } else if let selected, scope == .deleted {
            PasswordsDeletedDetail(entry: selected, everywhere: PasswordsSecurityText.everywhere(passwords), recover: { recover(selected) }, deleteNow: { pendingRemoval = selected })
                .id(selected.id)
        } else if let selected {
            PasswordDetailView(entry: selected, passwords: passwords, state: state)
                .id(selected.id)
        } else if scope == .security {
            PasswordsSecurityOverview(passwords: passwords, issues: issues)
        } else if shown.isEmpty {
            // The list says why there is nothing to select.
            Spacer().frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityHidden(true)
        } else {
            BrowserEmptyState(scope == .codes ? "Select a login to see its details." : "Select a password to see its details.")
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
        BrowserOnboardingState(symbol: "key.fill", title: "No passwords yet",
                               message: "Save logins as you browse, add one here, or import them from another password manager.",
                               primary: .init(title: "New Password", symbol: "plus", identifier: "passwordsEmptyNew") { startNew(.login) },
                               secondary: .init(title: "Import…", symbol: "square.and.arrow.down", identifier: "passwordsEmptyImport") { showImport = true })
    }

    private func recover(_ entry: VaultEntry) {
        let next = neighbor(of: entry)
        guard passwords.restore(entry) else { return }
        selection = next
    }

    private func removeForGood(_ entry: VaultEntry) {
        let next = neighbor(of: entry)
        guard passwords.deletePermanently(entry) else { return }
        selection = next
    }

    /// The row to select once `entry` leaves the list.
    private func neighbor(of entry: VaultEntry) -> UUID? {
        let index = shown.firstIndex { $0.id == entry.id }
        let remaining = shown.filter { $0.id != entry.id }
        return index.flatMap { remaining.indices.contains($0) ? remaining[$0].id : remaining.last?.id }
    }

    private func deleted(_ entry: VaultEntry) {
        state.endEditing()
        let index = shown.firstIndex { $0.id == entry.id }
        removal = passwords.removal(of: entry)
        let remaining = shown.filter { $0.id != entry.id }
        selection = index.flatMap { remaining.indices.contains($0) ? remaining[$0].id : remaining.last?.id }
    }
}

/// Offers to take back one removal. A later removal has an offer of its own.
struct PasswordsUndoBanner: View {
    let removal: OrivPasswords.Removal
    let passwords: OrivPasswords
    let restored: () -> Void
    let ended: () -> Void

    var body: some View {
        OrivBanner(message: removal.kind == .note ? "Note moved to Recently Deleted." : "Password moved to Recently Deleted.",
                   timing: .undo(removal.id, expired: ended), dismiss: ended) {
            Button(OrivStrings.undo) {
                if passwords.undo(removal) { restored() }
                ended()
            }
            .orivButton(.link)
            .accessibilityIdentifier("passwordsUndo")
        }
        .browserGeometryMarker("passwordsUndoBanner")
    }
}

/// One login as a QR code, over the Passwords window.
struct PasswordShareSheet: View {
    @Environment(\.dismiss) private var dismiss
    let entry: VaultEntry
    let passwords: OrivPasswords

    var body: some View {
        OrivSheet(title: "Share “\(entry.displayTitle)”", subtitle: entry.username.isEmpty ? nil : entry.username, size: .small) {
            PasswordShareCode(entry: entry, passwords: passwords)
        } actions: {
            OrivSheetDone(role: .primary, identifier: "passwordsShareDone") { dismiss() }
        }
    }
}

private extension View {
    func confirmDelete(_ entry: Binding<VaultEntry?>, passwords: OrivPasswords, deleted: @escaping (VaultEntry) -> Void) -> some View {
        confirmationDialog(entry.wrappedValue.map { $0.kind == .note ? "Delete “\($0.displayTitle)”?" : "Delete the password for “\($0.displayTitle)”?" } ?? "",
                           isPresented: Binding(get: { entry.wrappedValue != nil }, set: { if !$0 { entry.wrappedValue = nil } }),
                           presenting: entry.wrappedValue) { item in
            Button("Delete", role: .destructive) {
                if passwords.isWindowUnlocked, passwords.moveToRecentlyDeleted(item) { deleted(item) }
            }
            .accessibilityIdentifier("passwordsConfirmDelete")
        } message: { _ in
            Text("It moves to Recently Deleted for 30 days before it’s removed for good.")
        }
    }
}

/// A login in Codes: which account it is, with its current code below.
struct PasswordsCodeRow: View {
    let entry: VaultEntry
    let passwords: OrivPasswords
    let selected: Bool
    var hovered = false

    var body: some View {
        PasswordsRow(entry: entry, selected: selected, hovered: hovered) {
            OneTimeCodeView(entry: entry, passwords: passwords, selectable: false)
                .frame(minHeight: OrivTarget.macCompact.height)
        }
    }
}

/// Copies a code straight from its row. It sits over the row, not in it, so a click here
/// doesn't also select the login.
struct PasswordsCodeCopyButton: View {
    let entry: VaultEntry
    let passwords: OrivPasswords

    var body: some View {
        OrivCopyButton(name: "Copy verification code for \(entry.displayTitle), \(entry.subtitle)", title: nil,
                       announcement: "Verification code copied") {
            guard let code = passwords.oneTimeCode(entry) else { return false }
            return SecretPasteboard.copy(code.code, secret: true)
        }
        .padding(.trailing, OrivSpacing.xs)
        .accessibilityIdentifier("passwordsCopyCode-\(entry.id.uuidString)")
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
            case .partial(let warning):
                Image(systemName: "exclamationmark.icloud").foregroundStyle(theme.warning).accessibilityHidden(true)
                Text(warning).fixedSize(horizontal: false, vertical: true)
            case .waiting:
                Image(systemName: "icloud").accessibilityHidden(true)
                Text("Waiting to sync")
            case .thisDeviceOnly:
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
                    .help("\(OrivStrings.count(passwords.vault.unreadableCount, "item", "items")) came from a newer Oriv or another key. Oriv keeps \(passwords.vault.unreadableCount == 1 ? "it" : "them") unchanged.")
                    .accessibilityLabel("\(OrivStrings.count(passwords.vault.unreadableCount, "item", "items")) can’t be read on this Mac")
            }
        }
        .font(OrivType.caption).foregroundStyle(theme.textSecondary)
        .padding(.horizontal, OrivSpacing.medium)
        .frame(minHeight: OrivLayout.sidebarFooterHeight)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("passwordsSyncStatus")
    }
}

/// The Delete Now and Delete All confirmations for Recently Deleted. Kept apart from the window's
/// body so the compiler checks them on their own.
private struct PasswordsDeleteNowDialogs: ViewModifier {
    @Binding var pendingRemoval: VaultEntry?
    @Binding var confirmsEmpty: Bool
    let everywhere: String
    let deletedCount: Int
    let removeForGood: (VaultEntry) -> Void
    let emptyAll: () -> Void

    private var title: String { pendingRemoval.map { "Delete “\($0.displayTitle)” now?" } ?? "" }
    private var removing: Binding<Bool> { Binding { pendingRemoval != nil } set: { if !$0 { pendingRemoval = nil } } }
    private var allMessage: String {
        "\(PasswordImportText.count(deletedCount, "item is", "items are")) removed from \(everywhere). This can’t be undone."
    }

    func body(content: Content) -> some View {
        content
            .confirmationDialog(title, isPresented: removing, presenting: pendingRemoval) { entry in
                Button("Delete Now", role: .destructive) { removeForGood(entry) }
                    .accessibilityIdentifier("passwordsConfirmDeleteNow")
            } message: { _ in
                Text("It’s removed from \(everywhere). This can’t be undone.")
            }
            .confirmationDialog("Delete everything in Recently Deleted now?", isPresented: $confirmsEmpty) {
                Button("Delete All", role: .destructive, action: emptyAll)
            } message: {
                Text(allMessage)
            }
    }
}
