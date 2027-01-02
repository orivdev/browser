import BrowserCore
import BrowserEngine
import Observation
import UIKit
import WebKit

@MainActor @Observable final class MobileController {
    let session: BrowserSession
    let downloads: MobileDownloads
    let profileID: UUID
    @ObservationIgnored private let profileDefaults: UserDefaults?
    var appearance: BrowserAppearance { didSet { profileDefaults?.set(appearance.rawValue, forKey: "browserAppearance") } }
    var sheet: MobileSheet? {
        // These can hold something from a private page, so they go with their sheet.
        didSet {
            // A password editor goes with the sheet it was opened from.
            if sheet != oldValue { passwordAssistant.isEditing = false }
            if sheet != .images, pageImages != nil { pageImages = nil }
            if sheet != .source, pageSource != nil { pageSource = nil }
            sharedAddress = sheet == .share ? session.selectedTab?.url.map { URLCleaner.clean($0) } : nil
            sheetTab = sheet?.isAboutPage == true ? session.selectedTabID : nil
        }
    }
    /// The tab the open sheet is about, whichever is selected later. The sheet closes with it.
    var sheetTab: UUID?
    var sheetPage: BrowserTab? { session.tabs.first { $0.id == sheetTab } }
    private(set) var sharedAddress: URL?
    /// What a page's own menus opened over the browser. It closes with the page too.
    @ObservationIgnored var pageCover: MobilePageCover?
    /// The question a link to another app asks. It closes with its page as well.
    @ObservationIgnored private var appQuestion: MobilePageCover?
    var pageSource: PageSource?
    var pageImages: MobilePageImageList?
    var addressFocusRequest = 0
    var failure: MobileFailure?
    /// A short confirmation, shown wherever the person is: over the page, the tab grid or a Library list.
    var notice: OrivNotice?
    /// Kept apart from the list of downloads, whose progress changes many times a second.
    private(set) var activeDownloads = 0
    /// Counts downloads that finished, for the haptic.
    private(set) var finishedDownloads = 0
    /// Downloads started from a page that haven't said so yet, because their file name isn't known.
    @ObservationIgnored private var unannouncedDownloads: [UUID: OrivNotice.Page?] = [:]
    var isMakingPicture = false
    let tabPresentation = MobileTabPresentation()
    let tabSwipe = MobileTabSwipe()
    let gridMorph = MobileGridMorph()
    let topChrome = MobileTopChrome()
    let viewportLayout = MobileViewportLayout()
    @ObservationIgnored private var chromes: [UUID:PageChrome] = [:]
    @ObservationIgnored private let homeChrome = PageChrome()
    /// The home screen's colour, which a tab also shows until its first page has a colour of its own.
    @ObservationIgnored private var homeColor: ChromeColor?
    func setHomeColor(_ color: ChromeColor) {
        homeColor = color
        homeChrome.setEmptyPageColor(color)
        for tab in session.tabs where !tab.isPrivate { chromes[tab.id]?.setEmptyPageColor(color) }
    }
    private func makeChrome(for tab: BrowserTab) -> PageChrome {
        let chrome = PageChrome()
        if let homeColor, !tab.isPrivate { chrome.setEmptyPageColor(homeColor) }
        return chrome
    }
    func chrome(for tab:BrowserTab?) -> PageChrome {
        guard let tab, tab.url != nil || tab.hasLoaded else { return homeChrome }
        // configureWebView and onWebViewDiscarded own observer attachment.
        // A render-time lookup must stay read-only: reconnecting here can
        // publish PageChrome changes recursively during a hosting-graph update.
        if let chrome = chromes[tab.id] { return chrome }
        let chrome = makeChrome(for: tab); chromes[tab.id] = chrome
        if tab.isInstantiated { chrome.observe(tab.webView,isPrivate:tab.isPrivate) }
        return chrome
    }
    @ObservationIgnored weak var closeConfirmation: UIAlertController?
    @ObservationIgnored var pendingTabClose: MobileTabCloseConfirmation?
    /// Tabs on their way out. They're still open until their cards have flown away.
    @ObservationIgnored var leavingTabs: Set<UUID> = []
    weak var profiles: MobileProfiles?
    @ObservationIgnored var passwordAssistant = MobilePasswordAssistant.shared
    @ObservationIgnored private var protectionWarmup: Task<Void,Never>?
    @ObservationIgnored private var memoryObserver: MobileMemoryObserver?
    @ObservationIgnored private var trimTask: Task<Void,Never>?
    @ObservationIgnored private var lastUsed: [UUID:Double] = [:]
    @ObservationIgnored private var bookmarkMigration: Task<Void, Never>?
    @ObservationIgnored private var delegates: [UUID: MobileWebDelegate] = [:]
    /// Opens a link in its app and says whether there was one. Tests answer for themselves.
    @ObservationIgnored var openLinkInApp: (URL, @escaping @MainActor (Bool) -> Void) -> Void = { url, done in
        UIApplication.shared.open(url) { opened in Task { @MainActor in done(opened) } }
    }

    init(profile: BrowserProfile = .personal, privateTabIsolation: PrivateTabIsolation? = nil, forceEphemeral: Bool = false) {
        #if DEBUG && targetEnvironment(simulator)
        let liveCapture = ChromeVisualFixture.liveURL != nil
        #else
        let liveCapture = false
        #endif
        let testing = forceEphemeral || SessionFactory.isTesting || ChromeVisualFixture.mode != nil || liveCapture
        profileID = profile.id
        downloads = MobileDownloads(stagingDirectory: SessionFactory.downloadStagingDirectory(for: profile.id))
        let factory = SessionFactory(profile: profile, testing: testing, bundleID: Bundle.main.bundleIdentifier ?? "OrivMobile",
                                     privateTabIsolation: privateTabIsolation)
        let defaults = factory.defaults
        profileDefaults = defaults
        appearance = BrowserAppearance.saved(defaults?.string(forKey: "browserAppearance"))
        session = factory.session
        tabSwipe.topChrome = topChrome
        tabSwipe.chromeForTab = { [weak self] id in
            guard let self, let tab = session.tabs.first(where:{ $0.id == id }) else { return (ChromeColor(0,0,0),1) }
            let chrome = chrome(for:tab)
            return (MobileTopChrome.rgb(UIColor(chrome.color)),chrome.showsContentUnderChrome ? 0 : 1)
        }
        bookmarkMigration = factory.importLegacyBookmarks()
        memoryObserver = MobileMemoryObserver { [weak self] in
            self?.session.tabSnapshots.removeAll()
            self?.tabPresentation.releaseCachedSnapshots()
            self?.trimBackgroundTabs(limit:1)
        }
        session.configureWebView = { [weak self] view, tab in
            #if DEBUG
            ChromeTiming.install(on: view)
            #endif
            PageChrome.install(on: view, isPrivate: tab.isPrivate)
            guard let self else { return }
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
            viewportLayout.prepare(view,window:scene?.keyWindow)
            let chrome = chromes[tab.id] ?? makeChrome(for: tab); chromes[tab.id] = chrome
            chrome.observe(view,isPrivate:tab.isPrivate)
            let adapter = MobileWebDelegate(session: session, tab: tab); adapter.controller = self
            let id = tab.id
            tab.onWebViewDiscarded = { [weak self] in
                // Detach WebKit ownership but retain the tab's measured tint for
                // its next restoration and the first interactive swipe frame.
                self?.chromes[id]?.observe(nil)
                self?.delegates.removeValue(forKey:id)?.invalidate()
            }
            delegates[tab.id] = adapter
            SessionFactory.attach(adapter, to: view, tab: tab)
            // Mobile downloads own their progress/delegate lifetime. Protect all
            // tabs while that owner reports an active transfer.
            tab.hasActiveDownloads = { [weak self] in (self?.downloads.activeCount ?? 0) > 0 }
            adapter.installContextTracking(on: view)
        }
        session.didSelectTab = { [weak self] selected in
            guard let self else { return }
            for (id, delegate) in delegates where id != selected.id { delegate.cancelDialog() }
        }
        session.didCloseTab = { [weak self] id in
            OrivPasswords.shared.tabClosed(id)
            self?.forgetNotices(of: id)
            self?.closeWhatIsAbout(id)
            if let swipe = self?.tabSwipe, swipe.sourceID == id || swipe.destinationID == id { swipe.cancel() }
            self?.lastUsed[id] = nil
            self?.delegates.removeValue(forKey: id)?.invalidate()
            self?.tabPresentation.remove(id)
            self?.chromes.removeValue(forKey: id)?.observe(nil)
        }
        session.didResetSiteTab = { [weak self] id in self?.tabPresentation.remove(id) }
        session.handleDownload = { [weak self] download in
            // Before a destination is chosen, WebKit declines an unclaimed download.
            // Explicit cancellation here can remove its IPC receiver before DidFail arrives.
            guard let self, session.isProfileActive else { return }
            begin(download, from: session.downloadOrigin)
        }
        downloads.makeHostWebView = { [weak self] store in self?.session.makeDownloadHost(for: store) }
        downloads.ended = { [weak self] in self?.session.releaseDownloadStores() }
        session.downloadNeedsStore = { [weak self] in self?.downloads.needsStore($0) == true }
        session.hasPrivateDownloads = { [weak self] in self?.downloads.hasPrivateDownloads == true }
        session.privateBrowsingEnded = { [weak self] in self?.downloads.endPrivate() }
        session.handleExternalURL = { [weak self] url, tab in
            guard self?.session.isProfileActive == true else { return }
            if OrivPasswords.shared.isEnabled, PasswordsCodeSetup.shared.receive(url, page: tab.url) { return }
            guard self?.appQuestion?.controller?.presentingViewController == nil else { return }
            let detail = ExternalAppText.question(url, from: tab.appLinkSite ?? tab.url, app: nil, isPrivate: tab.isPrivate)
            let alert = UIAlertController(title: ExternalAppText.title, message: detail, preferredStyle: .alert)
            let page = OrivNotice.Page(id: tab.id, isPrivate: tab.isPrivate)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            alert.addAction(UIAlertAction(title: "Open", style: .default) { [weak self] _ in
                guard self?.session.isProfileActive == true, self?.isOpen(page.id) == true else { return }
                self?.openLinkInApp(url) { [weak self] opened in
                    if !opened { self?.notice = OrivNotice(message: ExternalAppText.nothingOpensIt, tone: .danger, page: page) }
                }
            })
            self?.askAboutApp(alert, on: tab.id)
        }
        followDownloads()
        if !testing { warmProtection() }
    }
    /// A sheet that is still closing isn't a reason to lose the question: a page opened from it can lead straight
    /// to an app. Anything that stays open is.
    private func askAboutApp(_ alert: UIAlertController, on tab: UUID) {
        if let presenter = MobileWebDelegate.idlePresenter {
            presenter.present(alert, animated: true)
            appQuestion = MobilePageCover(tab: tab, controller: alert)
            return
        }
        Task { [weak self] in
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, session.isProfileActive, session.selectedTabID == tab,
                      appQuestion?.controller?.presentingViewController == nil else { return }
                if MobileWebDelegate.idlePresenter != nil { askAboutApp(alert, on: tab); return }
            }
        }
    }
    /// A download from a page. It says so there once the file has a name.
    func begin(_ download: WKDownload, from tab: BrowserTab? = nil) {
        guard session.takesDownload(from: tab) else { return }
        let page = tab.map { OrivNotice.Page(id: $0.id, isPrivate: $0.isPrivate) } ?? page(of: download.webView)
        downloads.begin(download, isPrivate: page?.isPrivate == true)
        if let id = downloads.entries.first?.id { unannouncedDownloads.updateValue(page, forKey: id) }
    }
    /// A page that has gone already counts as private when it kept nothing, or when nobody can say which it was.
    private func page(of view: WKWebView?) -> OrivNotice.Page? {
        if let view, let tab = session.tabs.first(where: { $0.webViewIfLoaded === view }) { return .init(id: tab.id, isPrivate: tab.isPrivate) }
        return view?.configuration.websiteDataStore.isPersistent == true ? nil : .init(id: UUID(), isPrivate: true)
    }
    /// A page can close itself while something about it is open, and a profile can go with all its pages (nil).
    /// What only shows the page goes too. What the person is writing stays when the page goes, but only a message
    /// opened from Share can outlast its profile.
    func closeWhatIsAbout(_ tab: UUID? = nil) {
        if let question = appQuestion, tab == nil || question.tab == tab { appQuestion = nil; question.close() }
        if let cover = pageCover, tab == nil || (cover.tab == tab && !cover.isEdited()) { pageCover = nil; cover.close() }
        // Before the list opens, or behind an editor that stays, there is no longer a page to fill.
        if let picker = passwordAssistant.picker, tab.map({ $0 == picker.tabID }) ?? isOpen(picker.tabID) { passwordAssistant.picker = nil }
        guard let sheetTab, tab == nil || sheetTab == tab else { return }
        if tab != nil, sheet == .passwords, passwordAssistant.isEditing { self.sheetTab = nil }
        else if tab != nil, sheet == .share, MobileWebDelegate.isUsingSharedItem {
            Task { [weak self] in
                while self?.sheetTab == sheetTab, MobileWebDelegate.isUsingSharedItem { try? await Task.sleep(for: .milliseconds(200)) }
                if self?.sheetTab == sheetTab { self?.sheet = nil }
            }
        } else { sheet = nil }
    }
    private func forgetNotices(of tab: UUID) {
        if notice?.page?.id == tab { notice = nil }
        // Nothing to say later about a private page that has gone.
        for (id, page) in unannouncedDownloads where page?.id == tab && page?.isPrivate == true { unannouncedDownloads.removeValue(forKey: id) }
    }
    private func followDownloads() {
        let entries = withObservationTracking { downloads.entries } onChange: { [weak self] in
            Task { @MainActor in self?.followDownloads() }
        }
        let active = entries.count(where: \.isActive), finished = entries.count { $0.url != nil }
        if activeDownloads != active { activeDownloads = active }
        if finishedDownloads != finished { finishedDownloads = finished }
        guard !unannouncedDownloads.isEmpty else { return }
        for (id, page) in unannouncedDownloads {
            guard let entry = entries.first(where: { $0.id == id }) else { unannouncedDownloads.removeValue(forKey: id); continue }
            // “Download” is its name until the server has answered.
            if entry.isActive, entry.name == "Download" { continue }
            unannouncedDownloads.removeValue(forKey: id)
            announce(entry, from: page)
        }
    }
    private func announce(_ entry: MobileDownloads.Entry, from page: OrivNotice.Page?) {
        let open = OrivNotice.Action(title: "Open") { [weak self] in self?.sheet = .downloads }
        if entry.isActive {
            notice = .downloading(entry.name, from: page, action: open)
        } else if entry.url != nil {
            notice = .downloaded(entry.name, from: page, action: open)
        } else if entry.status != "Cancelled" {
            notice = OrivNotice(message: OrivStrings.couldNot("start the download"), tone: .danger, action: open, page: page)
        }
    }
    /// Compile ahead of address entry without awaiting launch or weakening the
    /// navigation policy. An immediate first URL still waits for protection.
    func warmProtection() {
        guard protectionWarmup == nil, session.adBlocker.requiresRulePreparation else { return }
        protectionWarmup = Task { @MainActor [weak blocker = session.adBlocker] in
            guard let blocker else { return }
            do { try await blocker.prepare() }
            catch { /* The existing navigation policy reports preparation errors. */ }
        }
    }
    func trimBackgroundTabs(limit:Int = 8) {
        if let id = session.selectedTabID { lastUsed[id] = ProcessInfo.processInfo.systemUptime }
        trimTask?.cancel()
        trimTask = Task { @MainActor [weak self] in
            // Each request has its own deadline and cannot act after expiring. A page that's busy,
            // or whose process is slow to answer, gets a few later chances. Without them the pages
            // of a profile left behind would stay in memory until a memory warning.
            for delay in [1, 0, 4, 15] {
                try? await Task.sleep(for:.seconds(delay))
                guard !Task.isCancelled, self != nil, self?.tabPresentation.activeID == nil, (self?.session.isProfileActive == false || self?.sheet != .tabs),
                      let live = self?.session.tabs.filter(\.isInstantiated).sorted(by:{
                          (self?.lastUsed[$0.id,default:0] ?? 0) < (self?.lastUsed[$1.id,default:0] ?? 0)
                      }) else { return }
                guard live.count > limit else { return }
                // Independent WebKit IPC requests overlap in bounded waves. Never
                // retain the controller across an await. Each wave is bounded by the known excess.
                var remaining = live.count, index = 0
                while remaining > limit && index < live.count {
                    guard !Task.isCancelled, self != nil, self?.tabPresentation.activeID == nil, (self?.session.isProfileActive == false || self?.sheet != .tabs) else { return }
                    let count = min(4,min(remaining-limit,live.count-index))
                    let wave = Array(live[index..<(index+count)]); index += count
                    let reclaimed:Int = await withCheckedContinuation { continuation in
                        var outstanding = wave.count, successes = 0
                        for tab in wave {
                            tab.discardBackgroundWebView { discarded in
                                if discarded { successes += 1 }
                                outstanding -= 1
                                if outstanding == 0 { continuation.resume(returning:successes) }
                            }
                        }
                    }
                    remaining -= reclaimed
                }
            }
        }
    }
    /// Runs something that can fail, naming it in the alert: “open this address”.
    func perform(_ action: String, _ operation: () throws -> Void) { do { try operation() } catch { fail(action, error) } }
    func open(_ url: URL) {
        guard AddressResolver.isBookmarkURL(url) else { return }
        session.openSavedPage(url); sheet = nil
    }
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
    func newTab(isPrivate: Bool = false, animated:Bool = true) {
        guard !animated || (!tabPresentation.inserting && tabPresentation.pendingNewTab == nil) else { return }
        if sheet == .tabs && animated {
            tabPresentation.pendingNewTab = isPrivate; sheet = nil; return
        }
        tabPresentation.inserting = animated
        session.addTab(isPrivate:isPrivate); sheet = nil; addressFocusRequest += 1
    }
    func route(_ url: URL) {
        guard AddressResolver.isWebURL(url) else { return }
        session.addTab(url: url); sheet = nil
    }
    /// The tab grid is on its private tabs.
    @ObservationIgnored var gridShowsPrivate = false
    /// A private tab's page, card or title is on screen, also behind a sheet or beside what opened over it.
    var showsPrivatePages: Bool {
        let about = [session.selectedTabID, sheetTab, pageCover?.openTab, appQuestion?.openTab]
        return session.tabs.contains { $0.isPrivate && (about.contains($0.id) || (sheet == .tabs && gridShowsPrivate)) }
    }
    private func discardTransitions() {
        tabSwipe.cancel()
        gridMorph.cancel(to: sheet == .tabs ? 1 : 0)
        tabPresentation.discard()
    }
    func shutdown() {
        trimTask?.cancel()
        bookmarkMigration?.cancel()
        protectionWarmup?.cancel()
        memoryObserver = nil
        discardTransitions()
        closeWhatIsAbout()
        pageImages = nil; pageSource = nil
        session.shutdown()
        downloads.shutdown()
        delegates.values.forEach { $0.invalidate() }
        delegates.removeAll()
        chromes.values.forEach { $0.observe(nil) }
        chromes.removeAll()
    }
    func foreground() {
        tabPresentation.resume(); session.setProfileActive(true); session.activateSelectedTab(); trimBackgroundTabs()
        downloads.resumeInterrupted()
    }
    func background(leavingProfile: Bool = false) {
        discardTransitions()
        session.saveNow()
        session.setProfileActive(false)
        if leavingProfile {
            delegates.values.forEach { $0.cancelDialog() }
            trimBackgroundTabs(limit: 1)
        }
    }
}

enum MobileSheet: String, Identifiable {
    case library, bookmarks, history, downloads, tabs, settings, profiles, sync, site, share, source, images, passwords
    var id: String { rawValue }
    var isAboutPage: Bool { [.site, .share, .source, .images].contains(self) }
}

@MainActor struct MobilePageCover {
    let tab: UUID
    weak var controller: UIViewController?
    /// Nil once the person has closed it.
    var openTab: UUID? { controller?.presentingViewController == nil ? nil : tab }
    /// The person has typed something in it.
    var isEdited: () -> Bool = { false }
    var closed: () -> Void = {}
    /// At once, since what it shows can't be emptied first. Only Share waits, for a message opened from it. UIKit
    /// doesn't promise to say when that has gone, so this looks, and holds neither the page nor its controller.
    func close() {
        guard controller is UIActivityViewController, controller?.presentedViewController != nil else { finish(); return }
        Task {
            while controller?.presentedViewController != nil { try? await Task.sleep(for: .milliseconds(200)) }
            finish()
        }
    }
    private func finish() { controller?.presentingViewController?.dismiss(animated: false); closed() }
}

@MainActor private final class MobileMemoryObserver: NSObject {
    private let action: () -> Void
    init(_ action:@escaping () -> Void) {
        self.action = action; super.init()
        NotificationCenter.default.addObserver(self,selector:#selector(receive),name:UIApplication.didReceiveMemoryWarningNotification,object:nil)
    }
    @objc private func receive() { action() }
    deinit { NotificationCenter.default.removeObserver(self) }
}
