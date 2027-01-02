import AppKit
import BrowserCore
import BrowserEngine
import Observation
import WebKit

@MainActor @Observable final class BrowserProfileUI {
    var address = "" {
        didSet {
            let hasText = !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if hasAddressText != hasText { hasAddressText = hasText }
        }
    }
    /// Whether `address` holds more than spaces. The window reads this instead, so it doesn't run for every key.
    private(set) var hasAddressText = false
    /// The tab `address` was last set for, and whether someone is typing in the field.
    @ObservationIgnored private var addressTab: UUID?
    @ObservationIgnored var editingAddress = false
    let addressMatches = AddressSuggestions()
    var findText = ""
    var findCaseSensitive = false
    var showFind = false
    var showProtection = false
    var siteToForget: BrowserSite?
    var showPasswords = false
    var showSiteInfo = false
    let pageChrome = PageChrome()
    var closeOthers: UUID? {
        didSet { if closeOthers == nil { closeCandidates = [] } }
    }
    var closeCandidates: Set<UUID> = []
    var closeToRight = false
    var closeOthersRisk: CloseRisk?

    /// Shows a newly selected tab's address in the same update as the tab itself. Left to the
    /// window's change handler alone, each switch laid the whole window out twice. An address
    /// being typed waits for that handler, which ends editing first.
    func show(addressOf tab: BrowserTab) {
        guard tab.id != addressTab, !editingAddress else { return }
        setAddress(of: tab)
    }

    func setAddress(of tab: BrowserTab?) {
        addressTab = tab?.id
        let next = tab?.url?.absoluteString ?? ""
        if address != next { address = next }
    }

    func dismissPresentations() {
        showProtection = false
        siteToForget = nil
        showPasswords = false
        showSiteInfo = false
        closeOthers = nil
        closeToRight = false
        closeOthersRisk = nil
    }
}

struct ProfileScoped<Value: Equatable>: Equatable {
    let owner: UUID
    let value: Value
}

@MainActor @Observable
final class BrowserController {
    let profile: BrowserProfile?
    @ObservationIgnored private let profileDefaults: UserDefaults?
    var appearance: BrowserAppearance { didSet { profileDefaults?.set(appearance.rawValue, forKey: "browserAppearance") } }
    private var storedSidebarLook: SidebarLook
    /// This profile's look on this Mac. Private windows always use the default.
    var sidebarLook: SidebarLook {
        get { storedSidebarLook }
        set {
            guard profile != nil, storedSidebarLook != newValue else { return }
            storedSidebarLook = newValue
            newValue.save(to: profileDefaults)
        }
    }
    var sidebarColor: SidebarColor {
        get { storedSidebarLook.color }
        set { sidebarLook.color = newValue }
    }

    func sidebarProfileColor(in profiles: BrowserProfiles?) -> ProfileColor? {
        guard let profile else { return nil }
        if let active = profiles?.active, active.id == profile.id { return active.color }
        return profile.color
    }

    let session: BrowserSession
    let downloads: DownloadManager
    var assistantOpen = false
    @ObservationIgnored var conversations: [UUID: AssistantConversation] = [:]
    @ObservationIgnored lazy var assistantPreferences: AssistantPreferences = testing ? AssistantPreferences(services: .make(testing: true)) : .shared
    let sidebar = SidebarPresentation()
    let testing: Bool
    let tabHoverCard = TabHoverCardState()
    let profileUI = BrowserProfileUI()

    func scoped<Value: Equatable>(_ value: Value) -> ProfileScoped<Value> {
        ProfileScoped(owner: sidebarDragID, value: value)
    }

    func leaveProfile() {
        // Resign the old field editor while its bindings still target this profile.
        sidebarWindow?.makeFirstResponder(nil)
        // Once the session is inactive it can no longer accept the landed move.
        sidebarWithPendingDrop?.detach()
        dismissKeyboardPanels()
        forgetUndo()
        sidebarWindow = nil
        sidebar.cancel()
        tabHoverCard.dismiss()
        tabSearchReturnFocus = nil
        if tabSearchPanel { dismissTabSearch() }
        profileUI.dismissPresentations()
        profileUI.pageChrome.observe(nil)
    }
    var compactSidebar: Bool {
        get { sidebar.preferredRail }
        set {
            let changed = sidebar.preferredRail != newValue
            sidebar.setPreference(newValue)
            if changed { profileDefaults?.set(newValue, forKey: "compactSidebar") }
        }
    }
    var hoverSidebar: Bool {
        get { sidebar.hoverEnabled }
        set {
            guard sidebar.hoverEnabled != newValue else { return }
            sidebar.hoverEnabled = newValue
            profileDefaults?.set(newValue, forKey: "hoverSidebar")
        }
    }
    var sidebarToggleRequest = 0
    @ObservationIgnored weak var sidebarWindow: NSWindow?
    @ObservationIgnored weak var tabSearchReturnFocus: NSResponder?
    var tabSearchPanel = false
    var tabSearch = ""
    var tabSearchPrivacyOverride: Bool?
    var tabSearchIsPrivate: Bool {
        tabSearchPrivacyOverride ?? session.selectedTab?.isPrivate ?? session.isExternalPrivate
    }
    var tabSearchHasBothScopes: Bool {
        session.tabs.contains(where: \.isPrivate) && session.tabs.contains { !$0.isPrivate }
    }
    var tabSearchRequest: ProfileScoped<SidebarTabQuery> {
        scoped(SidebarTabQuery(text: tabSearch, isPrivate: tabSearchIsPrivate))
    }
    var tabSearchIsFiltering: Bool {
        tabSearchPanel || tabSearchPrivacyOverride != nil || !tabSearchRequest.value.text.isEmpty
    }

    func tabSearchResults(_ request: ProfileScoped<SidebarTabQuery>) -> [BrowserTab] {
        guard request.owner == sidebarDragID else { return [] }
        return session.orderedTabs.filter { request.value.matches($0) }
    }

    @discardableResult
    func activateSidebarTab(_ id: UUID, request: ProfileScoped<SidebarTabQuery>?) -> Bool {
        guard session.isProfileActive,
              let tab = session.tabs.first(where: { $0.id == id }),
              request.map({ $0 == tabSearchRequest && $0.value.matches(tab) }) ?? !tabSearchIsFiltering else { return false }
        if session.selectedTabID != id { session.selectTab(id) }
        return session.selectedTabID == id
    }
    var tabSearchFocusRequest = 0
    /// ⌃Tab's switcher, stepping through tabs most recently used first while Control is held.
    let tabSwitcher = TabSwitcherModel()
    /// Starts a ⌃Tab switch, closing the command bar and tab search first so keys reach the switcher.
    @discardableResult func beginTabSwitch(backward: Bool) -> Bool {
        guard tabSwitcher.begin(in: session, backward: backward) else { return false }
        if commandBarPresented { dismissCommandBar(restoreFocus: false) }
        if tabSearchPanel { dismissTabSearch() }
        tabHoverCard.dismiss()
        return true
    }
    /// The ⌘T command bar. While it's open no tab is created; Esc closes it without one.
    var commandBarPresented = false
    /// What the bar shows. It starts empty each time the bar opens.
    let commandBar = CommandBarModel()
    /// Whether the bar finds and opens private pages: the selected tab's privacy when it opened.
    private(set) var commandBarIsPrivate = false
    @ObservationIgnored weak var commandBarReturnFocus: NSResponder?
    func showCommandBar(isPrivate: Bool? = nil) {
        tabHoverCard.dismiss()
        if tabSearchPanel { dismissTabSearch() }
        if !commandBarPresented {
            let responder = sidebarWindow?.firstResponder
            commandBarReturnFocus = (responder as? NSTextView)?.delegate as? NSView ?? responder
        }
        commandBarIsPrivate = isPrivate ?? session.selectedTab?.isPrivate ?? session.isExternalPrivate
        if !commandBarPresented { commandBar.reset() }
        commandBarPresented = true
    }
    /// Closes the bar. Focus goes back where it was unless a result moved it.
    func dismissCommandBar(restoreFocus: Bool = true) {
        guard commandBarPresented else { return }
        commandBarPresented = false
        if restoreFocus, let responder = commandBarReturnFocus, let window = responder as? NSWindow ?? (responder as? NSView)?.window {
            window.makeFirstResponder(responder)
        }
        commandBarReturnFocus = nil
    }
    func dismissKeyboardPanels() {
        tabSwitcher.cancel()
        dismissCommandBar(restoreFocus: false)
        // Rows hold command closures that can retain this controller and its profile. An ordinary
        // close keeps them, so the bar doesn't empty while it fades.
        commandBar.reset()
    }
    /// Opens a command bar result in a new tab, or behind the current one.
    func openFromCommandBar(_ url: URL, background: Bool, typed: Bool) {
        let isPrivate = commandBarIsPrivate
        dismissCommandBar(restoreFocus: background)
        if background {
            let cleaned = session.settings.privacy.cleanedNavigationURL(url, isPrivate: isPrivate)
            session.addTab(url: cleaned, isPrivate: isPrivate, select: false).activate()
        } else {
            // The new page takes focus once it's in the window, as after Return in the address field.
            sidebarWindow?.makeFirstResponder(nil)
            session.addTab(isPrivate: isPrivate).navigate(to: url, typed: typed)
        }
    }
    let sidebarDragID = UUID()
    func searchTabs() {
        tabHoverCard.dismiss()
        if sidebar.reservesRail {
            if !tabSearchPanel {
                let responder = sidebarWindow?.firstResponder
                tabSearchReturnFocus = (responder as? NSTextView)?.delegate as? NSView ?? responder
            }
            tabSearchPanel = true; sidebar.searchOpen = true
        }
        tabSearchFocusRequest += 1
    }
    func dismissTabSearch() {
        tabSearchPanel = false
        tabSearch = ""
        tabSearchPrivacyOverride = nil
        sidebar.searchOpen = false
    }
    func toggleSidebar() {
        let previous = compactSidebar
        let next = sidebar.toggle()
        if previous != next { profileDefaults?.set(next, forKey: "compactSidebar") }
        tabHoverCard.dismiss(); dismissTabSearch()
    }
    var addressFocusRequest = 0
    private(set) var addressFocusRequestAtProfileSwitch: Int?
    private(set) var addressFocusDismissRequest = 0
    private var suppressedAddressFocusRequest: Int?
    var activeAddressFocusRequest: Int {
        if addressFocusRequest == addressFocusRequestAtProfileSwitch
            || addressFocusRequest == suppressedAddressFocusRequest { return 0 }
        return addressFocusRequest
    }
    var findRequest = 0
    var findNextRequest = 0
    var findSelectionRequest = 0
    var findBackwards = false
    @discardableResult func useSelectionForFind() -> Task<Void, Never>? {
        guard let tab = session.frontTab else { return nil }
        let revision = tab.documentRevision, request = findSelectionRequest, query = profileUI.findText
        return Task {
            guard let text = await tab.selectedText(), !text.isEmpty,
                  session.isProfileActive, session.frontTab === tab, tab.documentRevision == revision,
                  findSelectionRequest == request, profileUI.findText == query else { return }
            profileUI.findText = text
        }
    }
    var passwordsGuideRequest = 0
    var passwordFillRequest = 0
    var canAutoFillPassword: Bool {
        guard let tab = session.frontTab, tab.isInstantiated else { return false }
        return tab.passwordFields.kind?.supportsPasswordFill == true
    }
    var library: LibrarySection?
    /// Why the address just entered can't open, shown under the address field until it's edited.
    var addressProblem: AddressProblem?
    var browserError: BrowserActionError?
    var browserNotice: String? { didSet { noticeOffersImportUndo = false } }
    /// The notice tells of a bookmark import, so it has Undo while that can still be undone.
    var noticeOffersImportUndo = false
    /// A short confirmation over the page, such as “Link copied”.
    var pageNotice: OrivNotice?
    /// The same for pages in small windows, by tab.
    var smallWindowNotices: [UUID: OrivNotice] = [:]
    var showWebsiteData = false
    var showClearBrowsingData = false
    var isExportingPage = false
    var readerCapture: PageCapture?
    var isPreparingReader = false
    var pageSource: PageSource?
    var isPreparingSource = false
    @ObservationIgnored private var bookmarkMigration: Task<Void, Never>?
    @ObservationIgnored private var privacyMenus: [UUID: MacPrivacyLinkMenu] = [:]
    @ObservationIgnored private var adapters: [UUID: MacWebUIDelegate] = [:]

    init(profile: BrowserProfile? = .personal, rootDirectory: URL? = nil, testing: Bool? = nil, websiteStore: WKWebsiteDataStore? = nil,
         privateTabIsolation: PrivateTabIsolation? = nil) {
        self.profile = profile
        let isTesting = testing ?? SessionFactory.isTesting
        self.testing = isTesting
        if !isTesting, let width = UserDefaults.standard.object(forKey: SidebarPresentation.widthPreferenceKey) as? Double {
            sidebar.setExpandedWidth(CGFloat(width))
        }
        let factory = SessionFactory(profile: profile, rootOverride: rootDirectory,
            testing: isTesting,
            bundleID: Bundle.main.bundleIdentifier ?? "local.personalbrowser.mac", websiteStore: websiteStore,
            privateTabIsolation: privateTabIsolation)
        let defaults = factory.defaults
        profileDefaults = defaults
        downloads = DownloadManager(storageDirectory: factory.downloadsDirectory)
        storedSidebarLook = SidebarLook.saved(defaults, legacyGlass: isTesting ? nil : SidebarGlassOpacity.legacy)
        sidebar.preferredRail = defaults?.bool(forKey: "compactSidebar") ?? false
        sidebar.hoverEnabled = defaults?.bool(forKey: "hoverSidebar") ?? false
        appearance = BrowserAppearance.saved(defaults?.string(forKey: "browserAppearance"))
        session = factory.session
        session.makeWebView = { [weak self] configuration in
            let view = PasswordContextWebView(frame: .zero, configuration: configuration)
            view.refusesKeyboardFocus = { [weak self, weak view] in
                guard let self else { return false }
                // The page under a preview waits its turn, as every page does for the command bar.
                if let preview = self.session.visiblePreview, let view, preview.webViewIfLoaded !== view { return true }
                return self.commandBarPresented
            }
            return view
        }
        bookmarkMigration = factory.importLegacyBookmarks()
        session.configureWebView = { [weak self] view, tab in
            #if DEBUG
            ChromeTiming.install(on: view)
            #endif
            PageChrome.install(on: view, isPrivate: tab.isPrivate)
            guard let self else { return }
            let adapter = MacWebUIDelegate(session: self.session, tab: tab)
            adapter.closeTab = { [weak self] in self?.closeByPage($0) }
            self.adapters[tab.id] = adapter
            SessionFactory.attach(adapter, to: view, tab: tab)
            self.privacyMenus.removeValue(forKey: tab.id)?.invalidate()
            self.privacyMenus[tab.id] = MacPrivacyLinkMenu(tab: tab, session: self.session, view: view) { [weak self, weak tab] url, original in
                self?.copyLink(url, original: original, on: tab)
            }
            let id = tab.id
            tab.onWebViewDiscarded = { [weak self] in
                self?.adapters.removeValue(forKey: id)
                self?.privacyMenus.removeValue(forKey: id)?.invalidate()
            }
            tab.hasActiveDownloads = { [weak self, weak view] in
                guard let view else { return false }
                return self?.downloads.items.contains { $0.sourceView === view && (!$0.isFinished || $0.isPaused || $0.isCancelling) } == true
            }
        }
        session.didCloseTab = { [weak self] id in
            self?.smallWindowNotices[id] = nil
            if self?.pageNotice?.page?.id == id { self?.pageNotice = nil }
            OrivPasswords.shared.tabClosed(id)
            if let self, !self.conversations.isEmpty {
                self.conversations.removeValue(forKey: id)?.clear()
                for conversation in self.conversations.values { conversation.tabClosed(id) }
            }
            self?.adapters.removeValue(forKey: id)
            self?.privacyMenus.removeValue(forKey: id)?.invalidate()
        }
        session.didSelectTab = { [weak self] tab in self?.profileUI.show(addressOf: tab) }
        session.didForgetClosedTabs = { [weak self] in self?.forgetUndo() }
        downloads.started = { [weak self] item in
            guard let self else { return }
            let page = session.livePages.first { $0.isInstantiated && $0.webView === item.sourceView }
            // A page that has gone already is still private when its download is.
            let source = page.map { OrivNotice.Page(id: $0.id, isPrivate: $0.isPrivate) } ?? (item.isPrivate ? .init(id: UUID(), isPrivate: true) : nil)
            confirm(.downloading(item.name, from: source, action: .init(title: "Open") { [weak self] in self?.showDownloads(from: page) }), on: page)
        }
        downloads.makeHostWebView = { [weak self] store in self?.session.makeDownloadHost(for: store) }
        downloads.ended = { [weak self] in self?.session.releaseDownloadStores() }
        session.downloadNeedsStore = { [weak self] in self?.downloads.needsStore($0) == true }
        session.hasPrivateDownloads = { [weak self] in self?.downloads.hasPrivateDownloads == true }
        session.privateBrowsingEnded = { [weak self] in self?.downloads.endPrivate() }
        downloads.restore(dataStore: session.regularWebsiteDataStore)
        downloads.activityChanged = { [weak self] view in
            self?.session.livePages.first { $0.isInstantiated && $0.webView === view }?.updateInactiveScheduling()
        }
        session.handleDownload = { [weak self] download in
            // Left unclaimed, WebKit declines the download itself.
            guard let self, self.session.isRunning(self.session.downloadOrigin), self.session.takesDownload(from: self.session.downloadOrigin) else { return }
            self.downloads.begin(download, from: self.session.downloadOrigin)
        }
        session.extensions?.openPage = { [weak session] item, url, configuration in
            if let session { ExtensionPageWindow.show(item, url: url, configuration: configuration, session: session) }
        }
        session.extensions?.isPageOpen = { [weak session] in ExtensionPageWindow.isKey($0, of: session) }
        session.extensions?.openApp = { [weak self] item, url in
            if Self.question(url, "Open another application for \(item.name)?").runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(url) }
        }
        session.handleExternalURL = { [weak self] url, tab in
            guard let self, self.session.isProfileActive || !self.session.windowPages.isEmpty else { return }
            if OrivPasswords.shared.isEnabled, PasswordsCodeSetup.shared.receive(url, page: tab.url) { return }
            guard let view = tab.webViewIfLoaded else { return }
            guard let app = appForLink(url) else {
                confirm(OrivNotice(message: ExternalAppText.nothingOpensIt, tone: .danger), on: tab)
                return
            }
            guard !Self.runsFilesOrScripts(app) else { return }
            let alert = Self.appQuestion(url, app: app, on: tab)
            // A page can lead to an app while the person is typing, so Return doesn't answer at once.
            alert.buttons[0].isEnabled = false
            Task { try? await Task.sleep(for: .milliseconds(800)); alert.buttons[0].isEnabled = true }
            adapters[tab.id]?.present(alert, on: view) { [weak self] in
                if $0 == .alertFirstButtonReturn { self?.openLinkInApp(url, app) }
            }
        }
    }

    /// Downloads are listed in the full window, so a page in a small window moves there first.
    private func showDownloads(from page: BrowserTab?) {
        if let page, session.isWindowPage(page) { session.bringWindowPageForward?(page) }
        if page.map(session.isWindowPage) != true { library = .downloads }
    }

    /// Shows a confirmation where the person is looking: over the page it's about.
    func confirm(_ notice: OrivNotice, on page: BrowserTab? = nil) {
        if let page, session.isWindowPage(page) { smallWindowNotices[page.id] = notice } else { pageNotice = notice }
    }
    func copyLink(_ url: URL, original: Bool = false, on page: BrowserTab? = nil) {
        if PrivacyPasteboard.copy(url, original: original) { confirm(OrivNotice(message: OrivStrings.linkCopied), on: page) }
    }

    /// The app macOS opens a link with, and opening it there. Tests answer for themselves.
    @ObservationIgnored var appForLink: (URL) -> URL? = { NSWorkspace.shared.urlForApplication(toOpen: $0) }
    @ObservationIgnored var openLinkInApp: (URL, URL) -> Void = { url, app in
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }
    /// Apps that open files, run commands or show other apps' scripts, whatever a link's scheme is called. A page's
    /// link never reaches them, nor Oriv itself.
    static func runsFilesOrScripts(_ app: URL) -> Bool {
        guard let id = Bundle(url: app)?.bundleIdentifier?.lowercased() else { return true }
        return id == Bundle.main.bundleIdentifier?.lowercased() || [
            "com.apple.finder", "com.apple.terminal", "com.googlecode.iterm2", "com.apple.scripteditor2",
            "com.apple.automator", "com.apple.shortcuts", "com.apple.helpviewer", "com.apple.installer",
        ].contains(id)
    }
    static func appQuestion(_ url: URL, app: URL, on tab: BrowserTab) -> NSAlert {
        let name = FileManager.default.displayName(atPath: app.path)
        let app = name.hasSuffix(".app") ? String(name.dropLast(4)) : name
        let alert = NSAlert()
        alert.messageText = ExternalAppText.title
        alert.informativeText = ExternalAppText.question(url, from: tab.appLinkSite ?? tab.url, app: app, isPrivate: tab.isPrivate)
        alert.addButton(withTitle: "Open \(app)")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        return alert
    }

    private static func question(_ url: URL, _ question: String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = question
        alert.informativeText = ExternalAppText.detail(url)
        alert.addButton(withTitle: "Open")
        alert.addButton(withTitle: "Cancel")
        return alert
    }

    @ObservationIgnored weak var sidebarWithPendingDrop: SidebarCollectionData?

    func saveSession(terminating: Bool = false) {
        if terminating { sidebarWithPendingDrop?.commitPendingDropForSave() }
        session.saveNow()
        session.flushPersistence()
    }

    func shutdown() {
        dismissKeyboardPanels()
        closeAssistant()
        conversations.removeAll()
        forgetUndo(); sidebar.cancel(); tabHoverCard.dismiss(); bookmarkMigration?.cancel(); ExtensionPageWindow.closeAll(of: session); session.shutdown(); downloads.shutdown()
    }

    var savedBookmarks: [Bookmark] { session.bookmarks }
    func saveCurrentPage() { session.toggleBookmark() }

    var continuitySource: ContinuitySource {
        ContinuitySource(session: session, preferences: { [weak self] in
            guard let self else { return [:] }
            let saved = self.profileDefaults?.string(forKey: "browserAppearance").flatMap(BrowserAppearance.init(rawValue:))
            return ContinuityPreferences.snapshot(session: self.session, appearance: saved?.rawValue)
        }, applyPreferences: { [weak self] values in
            guard let self else { return }
            ContinuityPreferences.apply(values, session: self.session) { value in
                if let appearance = BrowserAppearance(rawValue: value),
                   self.profileDefaults?.string(forKey: "browserAppearance") != value {
                    self.appearance = appearance
                }
            }
        })
    }
    func newTab(isPrivate: Bool? = nil) { session.addTab(isPrivate: isPrivate ?? session.selectedTab?.isPrivate ?? session.isExternalPrivate); focusAddress() }
    func focusAddress() {
        suppressedAddressFocusRequest = nil
        addressFocusRequest += 1
    }
    func dismissAddressFocus() {
        suppressedAddressFocusRequest = addressFocusRequest
        addressFocusDismissRequest += 1
    }

    // MARK: Split view
    /// Whether the window has room for both panes of the split on screen.
    var splitPanesShown = false
    /// Opens a new tab beside the selected one and puts the cursor in its address field.
    func splitWithNewTab() {
        guard let id = session.selectedTabID else { return }
        if commandBarPresented { dismissCommandBar(restoreFocus: false) }
        undoably("Open in Split View") { session.splitTabWithNewTab(id) }
        focusAddress()
    }
    /// Shows `id` beside the selected tab and moves to it.
    func openInSplit(_ id: UUID) {
        guard let current = session.selectedTabID, session.canSplit(current, with: id) else { return }
        undoably("Open in Split View") { session.splitTab(current, with: id, focus: id) }
    }
    /// Let AppKit finish dragging, but only split the pages that were under the pointer.
    func scheduleSplitDrop(_ drop: SplitDropHover) {
        let selected = session.selectedTabID, split = session.visibleSplit
        DispatchQueue.main.async { [weak self] in
            guard let self, session.isProfileActive, session.selectedTabID == selected,
                  session.visibleSplit == split else { return }
            undoably("Open in Split View") { session.dropTabInSplit(drop.tab, leading: drop.leading) }
        }
    }
    func separateSplit() { if let id = session.selectedTabID { separateSplit(containing: id) } }
    func separateSplit(containing id: UUID) { undoably("Separate Split View") { session.separateSplit(containing: id) } }
    func swapSplit() { if let id = session.selectedTabID { session.swapSplit(containing: id) } }
    func equalizeSplit() { if let id = session.selectedTabID { session.setSplitFraction(TabSplit.defaultFraction, containing: id) } }
    /// ⌥⌘\: a split with a new tab, or back to one tab when a split is on screen.
    func toggleSplitView() { if session.visibleSplit != nil { separateSplit() } else { splitWithNewTab() } }
    /// Closes one side of the split on screen, asking first if that page has unsent text.
    func closeSplitPane(leading: Bool) {
        guard let split = session.visibleSplit else { return }
        requestCloseTab(leading ? split.leading : split.trailing)
    }
    /// Moves to the other side of the split on screen.
    func focusSplitPartner() { if let partner = session.splitPartner { session.selectTab(partner.id) } }
    func prepareForProfileSwitch() {
        // Only requests made after selection should reach the retained address field.
        addressFocusRequestAtProfileSwitch = addressFocusRequest
    }
    func closeTabOrPanel() {
        // A browser shortcut must never close a background tab while Settings is active.
        if session.isExternalPrivate {
            if library != nil { library = nil }
            else if session.visiblePreview != nil { requestClosePreview() }
            else if let id = session.selectedTabID { requestCloseTab(id) }
            return
        }
        let window = NSApp.keyWindow
        if library != nil, window?.identifier?.rawValue == "browser" || window?.sheetParent?.identifier?.rawValue == "browser" {
            library = nil
        } else if let window, window.identifier?.rawValue != "browser" {
            window.performClose(nil)
            if window.identifier?.rawValue == "com_apple_SwiftUI_Settings_window" {
                BackgroundUIMode.showBrowserWindow(NSApp.windows.first(where: { $0.identifier?.rawValue == "browser" }))
            }
        } else if session.visiblePreview != nil {
            requestClosePreview()
        } else if let id = session.selectedTabID {
            requestCloseTab(id)
        }
    }
    /// Closes the link preview, asking first if its page has unsent text.
    func requestClosePreview() {
        guard let preview = session.visiblePreview,
              confirmClosing(preview, title: "Keep Preview", close: "Close Preview", closing: "Closing the preview"),
              session.visiblePreview === preview else { return }
        session.closePreview()
    }
    // Tests answer the question without a dialog on screen.
    @ObservationIgnored var askBeforeClosing: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }
    /// Asks before closing a page outside the tab list that holds unsent text.
    func confirmClosing(_ page: BrowserTab, title keep: String, close: String, closing: String) -> Bool {
        guard page.hasEditedFields else { return true }
        let alert = NSAlert(); alert.messageText = CloseRisk.unsentText(pages: [page.displayTitle]).title
        alert.informativeText = "You typed text on \(page.displayTitle) that hasn’t been sent. \(closing) may lose it."
        alert.addButton(withTitle: keep); alert.addButton(withTitle: close)
        return askBeforeClosing(alert) == .alertSecondButtonReturn
    }
    func keepPreview() { if session.visiblePreview != nil { session.keepPreview() } }
    func splitPreview() { if session.visiblePreview != nil { session.splitPreview() } }
    func confirmClosingTab(_ id: UUID) -> Bool {
        // A private window closes with its last tab.
        if session.isExternalPrivate, session.tabs.map(\.id) == [id] { return confirmEndingSession() }
        guard let risk = session.closeRisk([id]) else { return true }
        let alert = NSAlert(); alert.messageText = risk.title
        alert.informativeText = risk.message
        alert.addButton(withTitle: "Keep Tab"); alert.addButton(withTitle: OrivStrings.closeTab)
        return askBeforeClosing(alert) == .alertSecondButtonReturn
    }
    func requestCloseTab(_ id: UUID) {
        guard let tab = session.tabs.first(where: { $0.id == id }) else { return }
        // Closing never deletes a pin; unpin it first. ⌘W leaves it for the last normal tab.
        if tab.isPinned { session.leavePinnedTab(id); return }
        guard confirmClosingTab(id) else { return }
        undoably("Close Tab") { session.closeTab(id) }
    }
    func requestCloseOtherTabs(_ id: UUID, toRight: Bool) {
        let ids = session.otherTabIDs(id, toRight: toRight)
        guard let risk = session.closeRisk(ids) else { return closeOtherTabs(id, toRight: toRight) }
        profileUI.closeCandidates = Set(ids)
        profileUI.closeToRight = toRight
        profileUI.closeOthersRisk = risk
        profileUI.closeOthers = id
    }
    func confirmCloseOtherTabs() {
        guard let id = profileUI.closeOthers else { return }
        closeOtherTabs(id, toRight: profileUI.closeToRight, confirmed: profileUI.closeCandidates)
        profileUI.closeOthers = nil
    }
    func closeOtherTabs(_ id: UUID, toRight: Bool, confirmed: Set<UUID>? = nil) {
        // New arrivals were never confirmed. A tab pinned or moved out of scope also stays.
        let ids = session.otherTabIDs(id, toRight: toRight).filter { confirmed?.contains($0) ?? true }
        guard !ids.isEmpty else { return }
        undoably(ids.count == 1 ? "Close Tab" : "Close \(ids.count) Tabs") { session.closeTabs(ids, keeping: id) }
    }
    /// Works on one kind of tab, regular or private: the kind on screen unless told.
    func closeDuplicateTabs(isPrivate: Bool? = nil) {
        let isPrivate = isPrivate ?? (session.selectedTab?.isPrivate == true)
        let count = session.duplicateTabIDs(isPrivate: isPrivate).count
        guard count > 0 else { NSSound.beep(); return }
        undoably(count == 1 ? "Close Tab" : "Close \(count) Tabs") { session.closeDuplicateTabs(isPrivate: isPrivate) }
    }
    func sortTabs(by sort: TabSort, isPrivate: Bool? = nil) {
        undoably("Sort Tabs") { session.sortTabs(by: sort, isPrivate: isPrivate ?? (session.selectedTab?.isPrivate == true)) }
    }
    func reopenEarlierTabs(_ records: [TabRecord]) {
        undoably("Open Tabs") { session.reopenEarlierTabs(records) }
    }
    func togglePinned(_ id: UUID) {
        guard let tab = session.tabs.first(where: { $0.id == id }) else { return }
        undoably(tab.isPinned ? "Unpin Tab" : "Pin Tab") { session.togglePinned(id) }
    }

    // MARK: Undo
    /// Makes a change to the tab list that ⌘Z takes back. It joins the window's own undo list, so it
    /// takes its turn with typing, and the Edit menu names it.
    func undoably(_ name: String, _ edit: () -> Void) {
        if let change = session.recordingChange(name, edit) { registerUndo(change) }
    }
    private func registerUndo(_ change: TabListChange) {
        guard let manager = sidebarWindow?.undoManager else { return }
        manager.registerUndo(withTarget: session) { [weak self] session in
            MainActor.assumeIsolated {
                // Registered while undoing, this becomes Redo.
                if let again = session.revert(change) { self?.registerUndo(again) }
            }
        }
        manager.setActionName(change.name)
    }
    /// Undo must not reach into a profile that's no longer on screen.
    func forgetUndo() { sidebarWindow?.undoManager?.removeAllActions(withTarget: session) }

    func openReader() {
        guard let tab = session.frontTab, !isPreparingReader else { return }
        isPreparingReader = true
        Task {
            defer { isPreparingReader = false }
            do {
                let capture = try await PageCaptureService.readerText(tab)
                guard session.frontTab === tab else { return }
                guard !capture.text.isEmpty else { browserError = BrowserActionError(title: OrivStrings.couldNot("read page text"), message: "No readable text was found on this page."); return }
                readerCapture = capture
            } catch { browserError = BrowserActionError(title: OrivStrings.couldNot("read page text"), message: error.localizedDescription) }
        }
    }
    func navigate(_ input: String) {
        do { try session.navigate(input); addressProblem = nil }
        catch { addressProblem = AddressProblem(input: input, message: error.localizedDescription) }
    }
    func searchForAddressProblem() {
        guard let problem = addressProblem, problem.canSearch else { return }
        navigate(session.settings.searchEngine.searchURL(problem.query).absoluteString)
    }
    func openExternal(_ url: URL) {
        guard AddressResolver.isWebURL(url) else { return }
        dismissAddressFocus()
        session.openExternalURL(url)
    }
    func suggestions(for query: String, isPrivate: Bool) -> [BrowserSuggestion] {
        session.suggestions(for: query, isPrivate: isPrivate)
    }
}

struct AddressProblem: Equatable {
    let input: String
    let message: String
    var query: String { input.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Offered only on request: an address someone mistyped isn't sent to a search engine unasked.
    var canSearch: Bool { !query.isEmpty && query.count <= 200 && !query.lowercased().hasPrefix("data:") }
}

enum LibrarySection: String, Identifiable, CaseIterable {
    case bookmarks = "Bookmarks", history = "History", archived = "Archived Tabs", earlier = "Earlier Tabs", downloads = "Downloads", devices = "devices"
    /// The sidebar footer's library buttons. Archived and earlier tabs open from the Library and the command bar.
    static let footer: [LibrarySection] = [.bookmarks, .history, .downloads, .devices]
    var id: String { rawValue }
    var title: String {
        switch self {
        case .bookmarks: OrivStrings.bookmarks
        case .history: OrivStrings.history
        case .archived: OrivStrings.archivedTabs
        case .earlier: OrivStrings.earlierTabs
        case .downloads: OrivStrings.downloads
        case .devices: OrivStrings.otherDevices
        }
    }
    var symbol: String {
        switch self {
        case .bookmarks: "bookmark"
        case .history: "clock.arrow.circlepath"
        case .archived: "archivebox"
        case .earlier: "calendar"
        case .downloads: "arrow.down.circle"
        case .devices: "laptopcomputer.and.iphone"
        }
    }
}
