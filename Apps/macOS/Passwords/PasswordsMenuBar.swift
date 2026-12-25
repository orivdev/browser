import AppKit
import OrivVault
import SwiftUI

/// Oriv Passwords in the menu bar: search logins and copy a user name, password or code while
/// another app is in front. Off until the person turns it on in Settings.
@MainActor @Observable final class PasswordsMenuBar: NSObject, NSWindowDelegate {
    static let shared = PasswordsMenuBar(passwords: .shared, defaults: OrivPasswords.isTesting || BackgroundUIMode.isEnabled ? nil : .standard)
    private static let key = "OrivPasswordsMenuBar"
    /// Stays open this long after the panel closes, so copying a user name and then a password
    /// asks for Touch ID once.
    static let lockDelay: TimeInterval = Vault.presenceLifetime

    let passwords: OrivPasswords
    var isShown: Bool {
        didSet {
            guard isShown != oldValue else { return }
            defaults?.set(isShown, forKey: Self.key)
            update()
        }
    }
    /// Changes each time the panel opens, so it starts with an empty search.
    private(set) var opened = 0
    /// The page in front in Oriv, whose logins come first.
    private(set) var page: URL?

    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored var currentPage: () -> URL? = { nil }
    @ObservationIgnored var appearance: () -> BrowserAppearance = { .system }
    @ObservationIgnored private(set) var item: NSStatusItem?
    @ObservationIgnored private var panel: Panel?
    @ObservationIgnored private var closedAt = Date.distantPast
    @ObservationIgnored private var lockTimer: Timer?

    /// Takes typing without bringing Oriv's browser windows to the front.
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
    }

    init(passwords: OrivPasswords, defaults: UserDefaults?) {
        self.passwords = passwords
        self.defaults = defaults
        isShown = defaults?.bool(forKey: Self.key) ?? false
        super.init()
    }

    /// Called once at launch, and when Oriv Passwords is turned on or off.
    func update() {
        guard isShown, passwords.isEnabled, !BackgroundUIMode.isEnabled else {
            close()
            if let item { NSStatusBar.system.removeStatusItem(item) }
            item = nil
            return
        }
        guard item == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "key.fill", accessibilityDescription: "Oriv Passwords")
        item.button?.toolTip = "Oriv Passwords"
        item.button?.target = self
        item.button?.action = #selector(toggle)
        self.item = item
    }

    @objc private func toggle() {
        // The click that closed the panel arrives here too.
        if panel?.isVisible == true { close() } else if Date.now.timeIntervalSince(closedAt) > 0.3 { open() }
    }

    private func open() {
        guard let button = item?.button, let anchor = button.window?.convertToScreen(button.convert(button.bounds, to: nil)) else { return }
        lockTimer?.invalidate()
        page = currentPage()
        opened += 1
        let panel = panel ?? makePanel()
        (panel.contentViewController as? NSHostingController<AnyView>)?.rootView = content
        let size = PasswordsMenuBarView.size
        let screen = (button.window?.screen ?? NSScreen.main)?.visibleFrame ?? anchor
        let x = min(max(anchor.midX - size.width / 2, screen.minX + OrivSpacing.small), screen.maxX - size.width - OrivSpacing.small)
        panel.setFrame(NSRect(x: x, y: anchor.minY - OrivSpacing.xs - size.height, width: size.width, height: size.height), display: true)
        BackgroundUIMode.show(panel, key: true)
    }

    private var content: AnyView {
        AnyView(PasswordsMenuBarView(passwords: passwords, page: page, close: { [weak self] in self?.close() },
                                     refocus: { [weak self] in self?.panel?.makeKey() })
            .id(opened)
            .browserAppearance(appearance()))
    }

    func close() {
        guard let panel, panel.isVisible else { return }
        panel.orderOut(nil)
        closedAt = .now
        // Nothing found or shown stays in memory behind a closed panel.
        (panel.contentViewController as? NSHostingController<AnyView>)?.rootView = AnyView(EmptyView())
        lockSoon()
    }

    /// The Passwords window has its own rules while it's open.
    func lockSoon(after delay: TimeInterval = lockDelay, windowIsOpen: Bool = PasswordsWindowPresenter.shared.window != nil) {
        lockTimer?.invalidate()
        guard !windowIsOpen else {
            if !NSApp.isActive { PasswordsWindowPresenter.shared.wentToBackground() }
            return
        }
        lockTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, PasswordsWindowPresenter.shared.window == nil else { return }
                self.passwords.lockWindow()
            }
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        // Touch ID's own window takes the keyboard for a moment.
        if !passwords.isVerifying { close() }
    }

    private func makePanel() -> Panel {
        let panel = Panel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.animationBehavior = .utilityWindow
        panel.setAccessibilityIdentifier("passwordsMenuBarPanel")
        panel.setAccessibilityLabel("Oriv Passwords")
        panel.delegate = self
        let host = NSHostingController(rootView: AnyView(EmptyView()))
        host.sizingOptions = []
        panel.contentViewController = host
        self.panel = panel
        return panel
    }
}

/// The menu bar panel: a search field over the logins, then one login with its copy buttons.
struct PasswordsMenuBarView: View {
    // oriv:raw-metric As wide as Apple's menu bar panels, and tall enough for seven logins.
    static let size = CGSize(width: 320, height: 440)

    @Environment(\.browserTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast
    let passwords: OrivPasswords
    let page: URL?
    let close: () -> Void
    var refocus: () -> Void = {}
    @State private var search = ""
    @State private var selection: UUID?
    @State private var shown: UUID?
    @State private var hovered: UUID?
    @FocusState private var searching: Bool

    init(passwords: OrivPasswords, page: URL?, shown: UUID? = nil, close: @escaping () -> Void, refocus: @escaping () -> Void = {}) {
        self.passwords = passwords
        self.page = page
        self.close = close
        self.refocus = refocus
        _shown = State(initialValue: shown)
    }

    private var isOpen: Bool { passwords.isReady && passwords.isWindowUnlocked }
    private var forPage: [VaultEntry] {
        guard search.isBlank, let page else { return [] }
        return passwords.vault.entries(for: page)
    }
    private var rest: [VaultEntry] {
        let first = Set(forPage.map(\.id))
        return passwords.sortedEntries.filter { $0.kind == .login && !first.contains($0.id) && $0.matches(search) }
    }

    var body: some View {
        VStack(spacing: .zero) {
            if isOpen {
                if let entry = shown.flatMap(passwords.vault.entry), !(entry.deletedAt != nil) {
                    PasswordsMenuBarDetail(entry: entry, passwords: passwords, back: { shown = nil; searching = true }, close: close)
                } else {
                    list
                }
                Divider()
                footer
            } else {
                PasswordsGate(passwords: passwords, unlocksOnAppear: true)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        // The panel's window draws the shadow, so it stays off the rows inside.
        .background(theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: OrivRadius.panel))
        .overlay {
            RoundedRectangle(cornerRadius: OrivRadius.panel)
                .strokeBorder(contrast == .increased ? theme.separatorStrong : theme.separator, lineWidth: OrivOutline.hairline)
        }
        .onExitCommand { if shown != nil { shown = nil } else { close() } }
        .onChange(of: passwords.isVerifying) { _, verifying in if !verifying { refocus() } }
        .onChange(of: isOpen, initial: true) { _, open in if open { searching = true } else { shown = nil; search = "" } }
        .onChange(of: search) { _, _ in selection = nil }
    }

    private var list: some View {
        let forPage = forPage, rest = rest
        let ids = (forPage + rest).map(\.id)
        return VStack(spacing: .zero) {
            OrivSearchField(text: $search, shortcut: nil, focused: searching, onClear: { searching = true }) {
                TextField("Search passwords", text: $search)
                    .focused($searching)
                    .accessibilityLabel("Search passwords")
                    .accessibilityIdentifier("passwordsMenuBarSearch")
                    .onKeyPress(.downArrow) { move(1, in: ids) }
                    .onKeyPress(.upArrow) { move(-1, in: ids) }
                    .onSubmit { shown = selection ?? (search.isBlank ? nil : ids.first) }
            }
            .padding(OrivSpacing.medium)
            Divider()
            if ids.isEmpty {
                BrowserEmptyState(search.isBlank ? "No passwords yet." : "No results for “\(search.trimmingCharacters(in: .whitespaces))”.")
                    .frame(maxHeight: .infinity, alignment: .top)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                            if !forPage.isEmpty {
                                heading("For \(page?.host(percentEncoded: false).map(OrivPasswords.SavePrompt.displayHost) ?? "this website")")
                                ForEach(forPage) { row($0) }
                                if !rest.isEmpty { heading("All Passwords") }
                            }
                            ForEach(rest) { row($0) }
                        }
                        .padding(OrivSpacing.small)
                    }
                    .onChange(of: selection) { _, id in if let id { proxy.scrollTo(id) } }
                }
            }
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(OrivType.caption).foregroundStyle(theme.textSecondary)
            .padding(.horizontal, OrivSpacing.small).padding(.top, OrivSpacing.xs)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ entry: VaultEntry) -> some View {
        Button { shown = entry.id } label: {
            PasswordsListRow(entry: entry, selected: selection == entry.id, hovered: hovered == entry.id)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? entry.id : (hovered == entry.id ? nil : hovered) }
        .id(entry.id)
        .accessibilityHint("Shows its user name, password and codes to copy")
        .accessibilityIdentifier("passwordsMenuBarRow-\(entry.id.uuidString)")
    }

    private func move(_ step: Int, in ids: [UUID]) -> KeyPress.Result {
        guard !ids.isEmpty else { return .ignored }
        guard let index = selection.flatMap(ids.firstIndex) else { selection = step > 0 ? ids.first : ids.last; return .handled }
        selection = ids[min(max(index + step, 0), ids.count - 1)]
        return .handled
    }

    private var footer: some View {
        HStack {
            Button("Open Passwords…") { close(); PasswordsWindowPresenter.shared.show() }
                .orivButton(.quiet)
                .accessibilityIdentifier("passwordsMenuBarOpen")
            Spacer(minLength: 0)
            Button { PasswordsWindowPresenter.shared.lock(); passwords.lockWindow(); close() } label: {
                Image(systemName: "lock").frame(width: OrivTarget.macCompact.width, height: OrivTarget.macCompact.height)
            }
            .orivButton(.quiet)
            .help("Lock Oriv Passwords")
            .accessibilityLabel("Lock Oriv Passwords")
            .accessibilityIdentifier("passwordsMenuBarLock")
        }
        .font(OrivType.detail)
        .padding(.horizontal, OrivSpacing.medium)
        .padding(.vertical, OrivSpacing.xs)
    }
}

/// One login in the menu bar panel. The password itself isn't shown here, only copied.
private struct PasswordsMenuBarDetail: View {
    @Environment(\.browserTheme) private var theme
    let entry: VaultEntry
    let passwords: OrivPasswords
    let back: () -> Void
    let close: () -> Void
    @State private var copied: String?

    var body: some View {
        VStack(spacing: .zero) {
            HStack(spacing: OrivSpacing.small) {
                Button(action: back) {
                    Image(systemName: "chevron.backward").frame(width: OrivTarget.macCompact.width, height: OrivTarget.macCompact.height)
                }
                .orivButton(.quiet)
                .help("Back")
                .accessibilityLabel("Back to the list")
                .accessibilityIdentifier("passwordsMenuBarBack")
                PasswordsItemIcon(entry: entry, size: 28)
                Text(entry.displayTitle).font(OrivType.bodyEmphasized).foregroundStyle(theme.text).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(OrivSpacing.medium)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: OrivSpacing.medium) {
                    if !entry.username.isEmpty {
                        field("User Name", copy: "Copy user name") {
                            SecretPasteboard.copy(entry.username, secret: false)
                            copied = "User Name"
                        } value: {
                            Text(entry.username).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    if entry.hasPassword {
                        field("Password", copy: "Copy password") {
                            Task {
                                guard let password = await passwords.reveal(entry) else { return }
                                SecretPasteboard.copy(password, secret: true)
                                copied = "Password"
                            }
                        } value: {
                            Text("••••••••••••").accessibilityLabel("Hidden")
                        }
                    }
                    if entry.hasOneTimeCode {
                        field("Verification Code", copy: "Copy verification code") {
                            guard let code = passwords.oneTimeCode(entry) else { return }
                            SecretPasteboard.copy(code.code, secret: true)
                            copied = "Verification Code"
                        } value: {
                            OneTimeCodeView(entry: entry, passwords: passwords, selectable: false)
                        }
                    }
                    if let site = entry.sites.first {
                        Button { open(site) } label: {
                            Label("Open \(PasswordDraft.display(site))", systemImage: "arrow.up.forward.square").lineLimit(1)
                        }
                        .orivButton(.quiet)
                        .accessibilityIdentifier("passwordsMenuBarWebsite")
                    }
                }
                .padding(OrivSpacing.large)
            }
        }
        .task(id: copied) {
            guard copied != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = nil }
        }
    }

    private func field<Value: View>(_ label: String, copy: String, action: @escaping () -> Void, @ViewBuilder value: () -> Value) -> some View {
        HStack(spacing: OrivSpacing.small) {
            VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                Text(label).font(OrivType.caption).foregroundStyle(theme.textSecondary)
                value().font(OrivType.body).foregroundStyle(theme.text)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(copied == label ? "Copied" : "Copy", systemImage: copied == label ? "checkmark" : "doc.on.doc", action: action)
                .orivButton(.secondary)
                .accessibilityLabel(copied == label ? "Copied" : copy)
        }
    }

    private func open(_ site: String) {
        guard let url = URL(string: site) else { return }
        close()
        NSWorkspace.shared.open([url], withApplicationAt: Bundle.main.bundleURL, configuration: NSWorkspace.OpenConfiguration())
    }
}
