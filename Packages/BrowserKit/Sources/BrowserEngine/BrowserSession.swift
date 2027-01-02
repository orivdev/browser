import BrowserCore
import Foundation
import Observation
import WebKit

/// Why no bookmarks were imported.
public enum BookmarkImportError: LocalizedError {
    case savingPaused, notSaved(String)
    public var errorDescription: String? {
        switch self {
        case .savingPaused: "Oriv can’t save bookmarks here right now, so nothing was added."
        case .notSaved(let reason): "The bookmarks couldn’t be saved, so nothing was added. \(reason)"
        }
    }
}

@MainActor @Observable
public final class BrowserSession {
    public let isExternalPrivate: Bool
    public let adBlocker: AdBlocker
    public let siteIcons: SiteIconStore
    public let settings: BrowserSettings
    public let websiteData: WebsiteDataManager
    public let tabSnapshots = TabSnapshotCache()
    public static let recentLiveTabCount = 3
    public private(set) var tabs: [BrowserTab] = [] {
        didSet {
            #if os(macOS)
            extensions?.tabsChanged(from: oldValue, to: tabs)
            #endif
        }
    }
    public private(set) var selectedTabID: UUID? {
        didSet {
            updateTabSelection()
            #if os(macOS)
            if let extensions, selectedTabID != oldValue {
                extensions.selectionChanged(from: tabs.first { $0.id == oldValue }, to: selectedTab)
            }
            #endif
        }
    }
    #if os(macOS)
    /// This profile's extensions; nil in private windows.
    @ObservationIgnored public private(set) var extensions: BrowserExtensions?
    #endif
    public private(set) var bookmarks: [Bookmark] = [] { didSet { suggestionRevision += 1 } }
    public private(set) var historyRevision = 0
    /// Rises when history is deleted, here or on another device, but not when pages are added or renamed.
    public private(set) var historyRemovals = 0
    public var historyCount: Int { _ = historyRevision; return (try? historyStore?.count) ?? 0 }
    public var history: [HistoryEntry] { historyPage(limit: VisitHistoryStore.maximumVisits) }
    public func historyPage(search: String = "", offset: Int = 0, limit: Int = 100) -> [HistoryEntry] {
        _ = historyRevision
        writeLaterTitles()
        return (try? historyStore?.page(search: search, offset: offset, limit: limit)) ?? []
    }
    public func recentHistory(excluding urls: Set<URL>, limit: Int = 5) -> [HistoryEntry] {
        _ = historyRevision
        writeLaterTitles()
        let recent = (try? historyStore?.recentDistinct(limit: limit + urls.count)) ?? []
        return Array(recent.lazy.filter { !urls.contains($0.url) }.prefix(limit))
    }
    public func frequentHistory(excluding urls: Set<URL>, isPrivate: Bool) async -> [HistoryEntry] {
        guard !isPrivate, !isExternalPrivate, let historyStore else { return [] }
        let revision = historyRevision
        writeLaterTitles()
        let limit = 6
        // Over-fetch so that several pages of one site still leave six distinct sites.
        let ranked = await Task.detached(priority: .utility) {
            (try? historyStore.frequentDestinations(limit: limit * 10 + urls.count)) ?? []
        }.value
        guard !Task.isCancelled, !isShutDown, revision == historyRevision else { return [] }
        // One tile per site: the most visited page of each host wins.
        var seenSites = Set<String>(), tiles: [HistoryEntry] = []
        for entry in ranked where tiles.count < limit && !urls.contains(entry.url) {
            if seenSites.insert(Self.siteKey(entry.url)).inserted { tiles.append(entry) }
        }
        return tiles
    }
    nonisolated static func siteKey(_ url: URL) -> String {
        guard var host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty else { return url.absoluteString }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }
    public private(set) var persistenceNotice: String?
    public private(set) var canPersist = true
    public private(set) var isProfileActive = true
    public var selectedTab: BrowserTab? { tabs.first { $0.id == selectedTabID } }
    public var canReopenTab: Bool { !recentlyClosed.isEmpty }
    public var canUndoBookmarkRemoval: Bool { removedBookmark != nil }
    public var canUndoBookmarkImport: Bool { importedBookmarks != nil }
    /// The removal to offer Undo for on screen, new for each one. Undo itself outlasts the offer: the Mac's
    /// Edit menu still has it.
    public private(set) var bookmarkUndoOffer: UUID?
    private var removedBookmark: (bookmark: Bookmark, index: Int)? {
        if case .removed(let bookmark, let index) = bookmarkChange { (bookmark, index) } else { nil }
    }
    private var importedBookmarks: Set<UUID>? { if case .imported(let ids) = bookmarkChange { ids } else { nil } }
    /// The last one only: a later removal or import takes its place.
    private enum BookmarkChange { case removed(Bookmark, index: Int), imported(Set<UUID>) }
    private var bookmarkChange: BookmarkChange?
    /// Which tab each tab was opened from, for placing the next one. Memory only.
    @ObservationIgnored private var openers: [UUID: UUID] = [:]
    /// The selected tab was reached straight from the page that opened it, so closing it goes back there.
    @ObservationIgnored private var returnToOpener: (tab: UUID, opener: UUID)?
    /// The new id of each tab reopened after closing, so an earlier change can still find it. Memory only.
    @ObservationIgnored private var reopenedIDs: [UUID: UUID] = [:]
    /// History or a site was cleared, so every `TabListChange` must go: they hold closed tabs' addresses.
    @ObservationIgnored public var didForgetClosedTabs: (() -> Void)?
    /// Recently Closed keeps this many regular tabs.
    public nonisolated static let recentlyClosedLimit = 20
    public var orderedTabs: [BrowserTab] {
        let pinned = tabs.filter { $0.isPinned && !$0.isPrivate }
        let regular = tabs.filter { !$0.isPinned && !$0.isPrivate }
        let privatePins = tabs.filter { $0.isPinned && $0.isPrivate }
        let privateTabs = tabs.filter { !$0.isPinned && $0.isPrivate }
        #if os(macOS)
        return pinned + privatePins + regular + privateTabs
        #else
        return pinned + regular + privatePins + privateTabs
        #endif
    }
    /// Newest first, memory only. Private tabs never enter this list.
    public var recentlyClosedTabs: [TabRecord] { recentlyClosed.reversed() }
    public var tabsInSelectedMode: [BrowserTab] {
        guard let selectedTab else { return [] }
        return orderedTabs.filter { $0.isPrivate == selectedTab.isPrivate }
    }

    #if os(macOS)
    @ObservationIgnored public var makeWebView: ((WKWebViewConfiguration) -> WKWebView)?
    #endif
    @ObservationIgnored public var configureWebView: ((WKWebView, BrowserTab) -> Void)?
    @ObservationIgnored public var handleDownload: ((WKDownload) -> Void)?
    /// The tab a download began in, while `handleDownload` runs. The download's own web view can be gone by then.
    @ObservationIgnored public private(set) weak var downloadOrigin: BrowserTab?
    /// A link for another app, and the page it's on.
    @ObservationIgnored public var handleExternalURL: ((URL, BrowserTab) -> Void)?
    @ObservationIgnored public var shouldSelectTab: ((BrowserTab) -> Bool)?
    @ObservationIgnored public var didSelectTab: ((BrowserTab) -> Void)?
    public private(set) var linkPreview: LinkPreview?
    /// Visits made in the preview, kept until it becomes a tab.
    @ObservationIgnored private var previewVisits: [(entry: HistoryEntry, shared: Bool)] = []
    /// Whether Shift-clicking a link opens a preview.
    @ObservationIgnored public var previewsLinks = false
    /// Pages in small windows of their own (Mac). They aren't tabs: never saved, synced or listed.
    public private(set) var windowPages: [BrowserTab] = []
    /// Opens a link from a window page that asked for a tab: its address, its page, whether it
    /// comes forward and whether it's private.
    @ObservationIgnored public var openFromWindowPage: ((URL, BrowserTab, Bool, Bool) -> Void)?
    /// Moves a window page into its full window, which may first need its profile to come forward.
    @ObservationIgnored public var bringWindowPageForward: ((BrowserTab) -> Void)?
    @ObservationIgnored public var didCloseTab: ((UUID) -> Void)?
    @ObservationIgnored var onContinuitySnapshotChange: (() -> Void)?
    @ObservationIgnored public var onContinuityChange: (() -> Void)?
    @ObservationIgnored public var onContinuityHistoryRemoved: ((UUID) -> Void)?
    @ObservationIgnored public var onContinuityHistoryCleared: ((Date) -> Void)?
    @ObservationIgnored private let store: (any BrowserSessionStore)?
    @ObservationIgnored private var lastQueuedSnapshot: BrowserSnapshot?
    @ObservationIgnored private var lastSavedSnapshot: BrowserSnapshot?
    @ObservationIgnored let writer: OrderedSessionWriter?
    /// A crash loses what isn't saved yet, so a page that never stops changing can't hold a save back for long.
    @ObservationIgnored private(set) lazy var saveDelay = ChangeDelay(pause: .milliseconds(350), limit: .seconds(2)) { [weak self] in self?.saveNow() }
    /// Some pages change their title every second. Everything after a page's first title waits here
    /// for the next save, which any navigation, close, quit or profile switch brings forward.
    @ObservationIgnored private(set) lazy var titleDelay = ChangeDelay(pause: .seconds(5), limit: .seconds(10)) { [weak self] in self?.saveNow() }
    /// The latest title of each visit whose page changed it again. Kept until everyone has been told,
    /// so a sync applied in between can't put an older title back for good.
    @ObservationIgnored private var laterTitles: [UUID: (url: URL, title: String)] = [:]
    @ObservationIgnored private var laterTitlesWritten = true
    @ObservationIgnored private var laterTitlesChangedHistory = false
    @ObservationIgnored private let suggestionIndex = AddressSuggestionIndex()
    @ObservationIgnored private var historyStore: VisitHistoryStore?
    @ObservationIgnored private let recordsQAFixtureHistory: Bool
    @ObservationIgnored private var sharedHistory: [HistoryEntry] = []
    @ObservationIgnored private var appliedHistoryRemovals = Set<UUID>()
    @ObservationIgnored private var appliedHistoryClears = Set<ClosedRange<Date>>()
    @ObservationIgnored private var appliedSiteHistoryDeletions = Set<SiteHistoryDeletion>()
    @ObservationIgnored private(set) var siteHistoryDeletions: [UUID: SiteHistoryDeletion] = [:]
    /// History erased here that sync hasn't saved yet. The database has the same list.
    @ObservationIgnored private(set) var historyDeletions: [UUID: HistoryDeletion] = [:]
    /// The last changes from sync that this session has, saved in the same file as they are.
    @ObservationIgnored private(set) var appliedJournal: UUID?
    private var forgettingSite: BrowserSite?
    public private(set) var forgottenSiteRevision = 0
    @ObservationIgnored public var didResetSiteTab: ((UUID) -> Void)?
    private var suggestionRevision = 0
    private var legacyBookmarksImported = false
    private var importingLegacyBookmarks = false
    private var isShutDown = false
    private var appliedOpenRequests: Set<UUID> = []
    private var recentlyClosed: [TabRecord] = []
    /// Tabs auto-archive closed, newest first. Saved with the session on this device only.
    public private(set) var archivedTabs: [ArchivedTab] = []
    /// Pairs of tabs shown side by side. Regular pairs are saved with the session on this device only.
    public private(set) var splits: [TabSplit] = []
    /// Changes when earlier tabs are kept or erased, so a list of them can reload.
    public private(set) var tabBackupRevision = 0
    @ObservationIgnored private let tabBackups: TabBackupStore?
    /// Copies wait their turn behind everything else, except when erasing.
    @ObservationIgnored private let tabBackupWriter = OrderedFileWriter()
    /// When `lastSavedSnapshot` was saved: the tabs it holds belong to that day.
    @ObservationIgnored private var lastSavedAt: Date?
    @ObservationIgnored var now: () -> Date = { Date() }
    @ObservationIgnored private let regularDataStore: WKWebsiteDataStore
    @ObservationIgnored private var privateDataStore: WKWebsiteDataStore?
    /// Private stores whose pages have gone while a download still needs them. They end with the private
    /// session at the latest.
    @ObservationIgnored private var downloadStores: [WKWebsiteDataStore] = []
    /// Whether a download from this store is running or can go on.
    @ObservationIgnored public var downloadNeedsStore: ((WKWebsiteDataStore) -> Bool)?
    /// Whether a private download is running or can go on.
    @ObservationIgnored public var hasPrivateDownloads: (() -> Bool)?
    /// The last private tab has closed, so private downloads that haven't finished stop.
    @ObservationIgnored public var privateBrowsingEnded: (() -> Void)?
    @ObservationIgnored private var prewarmWebView: WKWebView?
    @ObservationIgnored private var prewarmReleaseTask: Task<Void, Never>?
    @ObservationIgnored private var didPrewarmWebKit = false
    var hasActivePrewarmWebView: Bool { prewarmWebView != nil }
    #if os(macOS)
    @ObservationIgnored private(set) var tabReclamationMonitor: TabReclamationMonitor?
    @ObservationIgnored private var tabReclamationTask: Task<Void, Never>?
    @ObservationIgnored private var isReclaimingTabs = false
    @ObservationIgnored private var pendingTabPressure = false
    /// Live pages kept in the active profile before idle ones are released; it scales with memory.
    @ObservationIgnored public var liveTabBudget = TabDiscardPolicy.liveTabBudget(physicalMemory: ProcessInfo.processInfo.physicalMemory)
    #endif

    public init(store: (any BrowserSessionStore)? = nil, dataStore: WKWebsiteDataStore = .default(),
                adBlocker: AdBlocker = AdBlocker(), settings: BrowserSettings = BrowserSettings(), externalPrivate: Bool = false, faviconDirectory: URL? = nil,
                recordsQAFixtureHistory: Bool = false, reopensEveryTab: Bool = false) {
        siteIcons = SiteIconStore(directory: externalPrivate ? nil : faviconDirectory)
        isExternalPrivate = externalPrivate
        self.recordsQAFixtureHistory = recordsQAFixtureHistory
        self.store = externalPrivate ? nil : store
        writer = externalPrivate ? nil : store.map { OrderedSessionWriter(store: $0) }
        let sessionFile = externalPrivate ? nil : (store as? SessionFileStore)?.fileURL
        tabBackups = sessionFile.map { TabBackupStore(directory: $0.deletingLastPathComponent().appendingPathComponent("Earlier Tabs", isDirectory: true)) }
        self.adBlocker = adBlocker
        self.settings = settings
        websiteData = WebsiteDataManager(store: dataStore)
        regularDataStore = dataStore
        if !externalPrivate {
            do {
                let result = try store?.load()
                if let snapshot = result?.snapshot {
                    lastSavedSnapshot = snapshot; lastQueuedSnapshot = snapshot
                    lastSavedAt = sessionFile.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date }
                    legacyBookmarksImported = snapshot.legacyBookmarksImported == true
                    appliedOpenRequests = snapshot.appliedOpenRequests ?? []
                    appliedJournal = snapshot.appliedJournal
                    bookmarks = snapshot.bookmarks
                    tabs = (settings.restoreTabs || reopensEveryTab ? snapshot.tabs : snapshot.tabs.filter(\.isPinned)).map { makeTab(record: $0) }
                    // A tab with no saved time counts as used now, so an update never archives at once.
                    let activity = snapshot.tabLastActive ?? [:]
                    for tab in tabs { if let date = activity[tab.id.uuidString] { tab.lastActiveAt = date } }
                    archivedTabs = snapshot.archivedTabs ?? []
                    let restored = Set(tabs.map(\.id))
                    splits = (snapshot.splits ?? []).filter { $0.tabIDs.allSatisfy(restored.contains) }
                    selectedTabID = snapshot.selectedTabID
                    if !tabs.contains(where: { $0.id == selectedTabID }) { selectedTabID = tabs.first?.id }
                }
                let fileURL = (store as? SessionFileStore)?.fileURL.deletingLastPathComponent().appendingPathComponent("history.sqlite")
                var notices = result?.recoveredFromBackup == true ? ["Your last valid session was recovered from a backup."] : []
                do { try openHistory(at: fileURL, importing: result?.snapshot?.history ?? []) }
                catch {
                    // A newer app's files stay as they are, and history that's still in the session would be lost by saving it.
                    if case VisitHistoryError.newerVersion = error { throw error }
                    guard result?.snapshot?.history.isEmpty != false else { throw error }
                    historyStore = nil
                    notices.append(Self.historyUnavailable)
                }
                if historyStore?.replacesDamagedFile == true {
                    notices.append("Your browsing history was damaged, so it had to start again. Your tabs and bookmarks are safe.")
                }
                if !notices.isEmpty { persistenceNotice = notices.joined(separator: " ") }
                // Also scrub a legacy backup left after an interrupted migration.
                let legacyBackup = historyStore != nil && (store as? SessionFileStore).map {
                    FileManager.default.fileExists(atPath: $0.backupURL.path)
                        && ((try? SessionFileStore(fileURL: $0.backupURL).load().snapshot?.history.isEmpty) == false)
                } ?? false
                if let snapshot = result?.snapshot, !snapshot.history.isEmpty || legacyBackup {
                    var clean = snapshot
                    clean.history = []
                    try writer?.saveAndWait(clean, discardPrevious: true)
                    lastSavedSnapshot = clean; lastQueuedSnapshot = clean
                }
            } catch {
                canPersist = false
                persistenceNotice = error.localizedDescription + " Saving is paused to protect it."
            }
        }
        if tabs.isEmpty {
            let tab = makeTab(isPrivate: externalPrivate)
            tabs = [tab]
            selectedTabID = tab.id
        }
        adBlocker.privacy = settings.privacy
        adBlocker.cookieBannersEnabled = settings.privacy.isEnabled(.cookieBanners)
        settings.privacy.onChange = { [weak self] in
            guard let self else { return }
            self.adBlocker.cookieBannersEnabled = self.settings.privacy.isEnabled(.cookieBanners)
            self.adBlocker.dropSettledError()  // also without an open page
            self.livePages.forEach { $0.refreshContentBlocking() }
        }
        adBlocker.onChange = { [weak self] in self?.livePages.forEach { $0.refreshContentBlocking() } }
        settings.onRulesChanged = { [weak self] in self?.livePages.forEach { $0.applySiteSettings() } }
        settings.onZoomChanged = { [weak self] in self?.livePages.forEach { $0.applyZoom() } }
        settings.onHiddenItemsChanged = { [weak self] in self?.livePages.forEach { $0.applyHiddenItems() } }
        siteIcons.document = { [weak self] url, isPrivate in self?.iconPage(for: url, isPrivate: isPrivate, whileLoading: false) }
        siteIcons.paintedDocument = { [weak self] url, isPrivate in self?.iconPage(for: url, isPrivate: isPrivate, whileLoading: true) }
        updateTabSelection()
        keepTabsOfEarlierDay()
        // Restoring stamps the selected tab, and tabs saved without an idle time, as used now.
        // That alone isn't worth a write or a Continuity notice; it's saved with the next real change.
        if let saved = lastSavedSnapshot {
            var restored = snapshot()
            restored.tabLastActive = saved.tabLastActive
            if restored == saved { lastSavedSnapshot = snapshot(); lastQueuedSnapshot = lastSavedSnapshot }
        }
        #if os(macOS)
        tabReclamationMonitor = TabReclamationMonitor { [weak self] pressure in
            self?.scheduleTabReclamation(underMemoryPressure: pressure)
        }
        #endif
    }

    private static let historyUnavailable = "Oriv couldn’t open your browsing history. Until you quit Oriv and open it again, new visits aren’t saved and history can’t be erased. Your tabs and bookmarks are still saved."

    /// Reads all that a session needs of its history. A damaged file is set aside and a new one takes its place.
    private func openHistory(at fileURL: URL?, importing entries: [HistoryEntry]) throws {
        do { try readHistory(at: fileURL, importing: entries) }
        catch VisitHistoryError.damaged {
            guard let fileURL else { throw VisitHistoryError.damaged }
            try VisitHistoryStore.setAside(fileURL)
            try readHistory(at: fileURL, importing: entries)
        }
    }
    private func readHistory(at fileURL: URL?, importing entries: [HistoryEntry]) throws {
        let store = try VisitHistoryStore(fileURL: fileURL)
        let siteDeletions = try store.siteHistoryDeletions(), deletions = try store.historyDeletions()
        try store.migrate(entries.filter { historyAllows($0.url) })
        sharedHistory = try store.sharedHistory().map { var entry = $0; entry.typedCount = 0; return entry }
        siteHistoryDeletions = siteDeletions; historyDeletions = deletions
        historyStore = store
    }

    /// Whether sync can take part: without the history database it can't tell what was erased.
    var canSync: Bool { canPersist && historyStore != nil }
    /// A damaged database took the list of erased visits with it, so a visit from before that may be one of
    /// them. Sync neither brings it back here nor sends it.
    func mayHaveErased(_ visit: HistoryEntry) -> Bool { historyStore?.lostHistoryThrough.map { visit.visitedAt <= $0 } ?? false }
    var hasLostHistory: Bool { historyStore?.lostHistoryThrough != nil }

    /// An open page in the same section of the site whose icon links can be read now.
    private func iconPage(for url: URL, isPrivate: Bool, whileLoading: Bool) -> WKWebView? {
        guard isProfileActive, !isShutDown, let key = SiteIconStore.key(url, isPrivate: isPrivate) else { return nil }
        let section = SiteIconStore.sectionKey(url, isPrivate: isPrivate)
        return tabs.first {
            guard $0.isPrivate == isPrivate, $0.isInstantiated, whileLoading || !$0.isLoading, !$0.isRestoringWebView,
                  $0.hasRenderedContent, $0.switchPresentation == nil, let page = $0.url else { return false }
            return SiteIconStore.key(page, isPrivate: isPrivate) == key && SiteIconStore.sectionKey(page, isPrivate: isPrivate) == section
        }?.webView
    }

    /// The selected tab and, in a split, the tab beside it: both are on screen.
    private func updateTabSelection() {
        let partner = split(containing: selectedTabID)?.partner(of: selectedTabID)
        tabs.forEach { $0.setSelected($0.id == selectedTabID || $0.id == partner) }
        linkPreview?.tab.setSelected(visiblePreview != nil)
        // Hiding parts of a page belongs to the page in front.
        for page in tabs + [linkPreview?.tab].compactMap(\.self) where page !== frontTab { page.stopHidingItems() }
    }

    public func activateSelectedTab() {
        adBlocker.warmUp()
        if let selectedTab {
            if !selectedTab.isPrivate, let historyStore {
                let index = suggestionIndex
                Task(priority: .utility) { await index.refreshHistory(from: historyStore) }
            }
            didSelectTab?(selectedTab)
            selectedTab.activate()
            splitPartner?.activate()
        }
    }

    /// The data store of this session's regular (non-private) tabs.
    public var regularWebsiteDataStore: WKWebsiteDataStore { regularDataStore }

    /// A blank, detached web view in `store`, used to resume or retry a download after the
    /// tab that started it has closed. A private store only qualifies while one of this session's
    /// tabs, or an unfinished download, still uses it, and a private download never outlives its
    /// private session.
    public func makeDownloadHost(for store: WKWebsiteDataStore) -> WKWebView? {
        guard !isShutDown, store === regularDataStore || livePages.contains(where: { $0.websiteDataStore === store })
                || downloadStores.contains(where: { $0 === store }) else { return nil }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        return WKWebView(frame: .zero, configuration: configuration)
    }
    /// A private page can report a download after it closed. Once private browsing has ended, nothing may start.
    public func takesDownload(from tab: BrowserTab?) -> Bool { tab?.isPrivate != true || livePages.contains(where: \.isPrivate) }
    /// Call when a download has ended.
    public func releaseDownloadStores() { downloadStores.removeAll { downloadNeedsStore?($0) != true } }
    private func close(_ tab: BrowserTab) {
        if tab.isPrivate, let store = tab.websiteDataStore, !downloadStores.contains(where: { $0 === store }), downloadNeedsStore?(store) == true {
            downloadStores.append(store)
        }
        tab.close()
        didCloseTab?(tab.id)
    }

    /// Start WebKit and its networking process for the active regular profile at launch, along
    /// with the blocking rules, without loading lazy tabs. The temporary view loads nothing, so
    /// WebKit starts no page process for it. Never touches private data stores.
    public func prewarmWebKit(releaseAfter: Duration = .milliseconds(500)) {
        guard !isExternalPrivate, !isShutDown, !didPrewarmWebKit else { return }
        didPrewarmWebKit = true
        adBlocker.warmUp()  // also prepares cookie consent, only when banner handling is on
        guard !tabs.contains(where: \.isInstantiated) else { return }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = regularDataStore
        BrowserWebConfiguration.apply(to: configuration)
        prewarmWebView = WKWebView(frame: .zero, configuration: configuration)
        prewarmReleaseTask?.cancel()
        prewarmReleaseTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: releaseAfter) } catch { return }
            self?.releasePrewarmWebView()
        }
    }

    func releasePrewarmWebView() {
        prewarmReleaseTask?.cancel()
        prewarmReleaseTask = nil
        prewarmWebView = nil
    }

    /// Profile-less sessions receive settings by value and keep their own site state.
    public func inheritPrivatePreferences(from source: BrowserSession) {
        guard isExternalPrivate else { return }
        settings.searchEngine = source.settings.searchEngine
        adBlocker.setMode(source.adBlocker.mode)
        settings.privacy.skipYouTubeAds = source.settings.privacy.skipYouTubeAds
        settings.privacy.setCookieBannerMode(source.settings.privacy.cookieBannerMode)
        for layer in PrivacyLayer.allCases where layer != .cookieBanners {
            settings.privacy.setEnabled(source.settings.privacy.isEnabled(layer), layer)
        }
    }

    public func setProfileActive(_ active: Bool) {
        if !active { saveNow(); flushPersistence() }
        applyProfileActivity(active)
    }

    #if os(macOS)
    /// Enqueue one snapshot before changing activity. The profile registry
    /// writer runs the barrier before it publishes the new active profile.
    public func deactivateForProfileSwitch() -> @Sendable () -> Void {
        saveNow()
        applyProfileActivity(false)
        let writer = self.writer
        return {
            // Snapshot write failures also arrive through completeWrites().
            try? writer?.flush()
        }
    }
    #endif

    private func applyProfileActivity(_ active: Bool) {
        isProfileActive = active
        if active { adBlocker.warmUp() }
        // A small window stays on screen when the main window moves to another profile.
        (tabs + [linkPreview?.tab].compactMap { $0 }).forEach { $0.setProfileActive(active) }
    }
    public func shutdown() {
        releasePrewarmWebView()
        closePreview()
        saveNow(); flushPersistence()
        onContinuitySnapshotChange = nil; onContinuityChange = nil; onContinuityHistoryRemoved = nil; onContinuityHistoryCleared = nil
        siteIcons.shutdown()
        isShutDown = true
        #if os(macOS)
        extensions?.shutdown()
        tabReclamationMonitor?.stop(); tabReclamationMonitor = nil
        tabReclamationTask?.cancel(); tabReclamationTask = nil
        #endif
        windowPages.forEach { $0.close() }; windowPages = []; openFromWindowPage = nil; bringWindowPageForward = nil
        tabs.forEach { $0.close() }
        if isExternalPrivate {
            tabs.removeAll()
            selectedTabID = nil
        }
        privateDataStore = nil; downloadStores = []
        downloadNeedsStore = nil; hasPrivateDownloads = nil; privateBrowsingEnded = nil
        adBlocker.endPrivateSession()
        settings.endPrivateSession()
        tabSnapshots.removeAll()
        saveDelay.cancel(); titleDelay.cancel()
        configureWebView = nil; handleDownload = nil; handleExternalURL = nil; didCloseTab = nil; didForgetClosedTabs = nil; shouldSelectTab = nil; didSelectTab = nil
    }

    #if os(macOS)
    private func scheduleTabReclamation(underMemoryPressure: Bool) {
        guard !isShutDown else { return }
        if underMemoryPressure {
            tabSnapshots.removeAll()
            pendingTabPressure = true
        }
        guard tabReclamationTask == nil else { return }
        tabReclamationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            repeat {
                let pressure = self.pendingTabPressure
                self.pendingTabPressure = false
                _ = await self.reclaimBackgroundTabs(underMemoryPressure: pressure)
            } while self.pendingTabPressure && !Task.isCancelled
            self.tabReclamationTask = nil
        }
    }

    /// Reclaim oldest eligible views first. WebKit state stays in RAM and never
    /// enters session persistence or continuity. Each IPC request is bounded.
    ///
    /// Without memory pressure a page is only released when the profile holds more live pages
    /// than its budget, and then only after ten idle minutes, oldest first, so the pages you
    /// come back to keep their scroll, media position and in-page state. Pressure releases any
    /// eligible page unused for a minute.
    @discardableResult public func reclaimBackgroundTabs(underMemoryPressure: Bool = false) async -> Int {
        if underMemoryPressure { tabSnapshots.removeAll() }
        guard !isShutDown, !isReclaimingTabs else { return 0 }
        isReclaimingTabs = true
        defer { isReclaimingTabs = false }
        let candidates = tabs.filter(\.isInstantiated).sorted { $0.lastSelectedTime < $1.lastSelectedTime }
        var liveCount = candidates.count
        var reclaimed = 0
        for tab in candidates {
            guard !isShutDown, !Task.isCancelled else { break }
            // Recompute after each IPC: selection and profile may have changed while the
            // previous candidate was being checked. Pressure may use the reserve.
            let budget = isProfileActive ? liveTabBudget
                : TabDiscardPolicy.inactiveProfileBudget(liveTabBudget, reserve: Self.recentLiveTabCount)
            if !underMemoryPressure && liveCount <= budget { break }
            if !underMemoryPressure && isProfileActive && recentLiveTabIDs.contains(tab.id) { continue }
            let minimumIdle = underMemoryPressure ? TabDiscardPolicy.recentUseInterval : TabDiscardPolicy.idleInterval
            let discarded = await withCheckedContinuation { continuation in
                tab.discardBackgroundWebView(minimumIdle: minimumIdle) { continuation.resume(returning: $0) }
            }
            if discarded {
                reclaimed += 1
                liveCount -= 1
            }
        }
        return reclaimed
    }

    /// Runs the profile's extensions in this session's regular tabs.
    func use(_ extensions: BrowserExtensions) {
        guard !isExternalPrivate else { return }
        self.extensions = extensions
        extensions.session = self
    }

    /// Lets background pages go, so an extension that was just added or removed applies when they're next
    /// opened. A page in front, or one with something to lose, waits until the person reloads it.
    func sleepBackgroundPages(where matches: (URL) -> Bool) {
        for tab in tabs where !tab.isPrivate && tab.isInstantiated && tab.id != selectedTabID && tab.url.map(matches) == true {
            tab.discardBackgroundWebView { _ in }
        }
    }
    /// At launch, loads a page again if it was quicker to arrive than the extension.
    func reloadEarlyPages(where matches: (URL) -> Bool) {
        for tab in livePages where !tab.isPrivate && tab.url.map(matches) == true { tab.reloadIfEarly() }
    }
    #endif

    public var recentLiveTabIDs: Set<UUID> {
        Set(tabs.filter(\.isInstantiated).sorted { $0.lastSelectedTime > $1.lastSelectedTime }
            .prefix(Self.recentLiveTabCount).map(\.id))
    }

    /// Every tab, the selected one first, then the rest most recently used first. Tabs not yet
    /// selected since launch follow in sidebar order, so a fresh window doesn't jump to the last restored tab.
    public var tabsInRecentOrder: [BrowserTab] {
        let ordered = orderedTabs.filter { $0.id != selectedTabID }
        let used = ordered.filter(\.wasSelected).sorted { $0.lastSelectedTime > $1.lastSelectedTime }
        return (selectedTab.map { [$0] } ?? []) + used + ordered.filter { !$0.wasSelected }
    }

    /// Tabs in the order they were last selected, newest first, leaving out `excluding`.
    public func recentlySelectedTabs(isPrivate: Bool, excluding id: UUID? = nil, limit: Int) -> [BrowserTab] {
        Array(tabs.filter { $0.isPrivate == isPrivate && $0.id != id }
            .sorted { $0.lastSelectedTime > $1.lastSelectedTime }.prefix(max(0, limit)))
    }

    /// Adds a tab at the end, or next to `opener` when it opens from another tab's page.
    @discardableResult public func addTab(url: URL? = nil, isPrivate: Bool = false,
                                          configuration: WKWebViewConfiguration? = nil,
                                          select: Bool = true, load: Bool = true, from opener: BrowserTab? = nil) -> BrowserTab {
        insertTab(url: url, isPrivate: isPrivate, configuration: configuration, dataStore: nil, select: select, load: load, opener: opener)
    }

    /// Links from other apps never join a shared private store, even when isolation is off.
    @discardableResult public func openPrivateLink(_ url: URL, in profile: UUID, sourceName: String? = nil,
                                                    load: Bool = true) -> BrowserTab {
        let tab = insertTab(url: url, isPrivate: true, configuration: nil, dataStore: .nonPersistent(),
                            select: true, load: load)
        tab.privateLink = .init(sourceName: sourceName, destination: profile)
        return tab
    }

    /// Use WebKit's related configuration and the opener's store, including
    /// when the preference changed after the opener was created.
    public func openPopup(from opener: BrowserTab, url: URL?, configuration: WKWebViewConfiguration) -> WKWebView? {
        #if os(macOS)
        guard !opener.refusesForAgent else { return nil }
        #endif
        // The new page needs a tab to come back to, so a preview that opens one becomes a tab.
        if isPreview(opener) { keepPreview() } else if isWindowPage(opener) { bringWindowPageForward?(opener) }
        guard !isShutDown, isProfileActive, tabs.contains(where: { $0 === opener }),
              let dataStore = opener.websiteDataStore else { return nil }
        #if os(macOS)
        // WebKit can supply the opener's preferences by reference. Keep the
        // related-page configuration, with independent Oriv scheduling and settings.
        configuration.preferences = WKPreferences()
        #endif
        let tab = insertTab(url: url, isPrivate: opener.isPrivate, configuration: configuration,
                            dataStore: dataStore, select: true, load: false, opener: opener)
        tab.takeAppQuestion(from: opener)
        return tab.webView
    }

    private func insertTab(url: URL?, isPrivate: Bool, configuration: WKWebViewConfiguration?,
                           dataStore: WKWebsiteDataStore?, select: Bool, load: Bool, opener: BrowserTab? = nil) -> BrowserTab {
        let tab = makeTab(record: TabRecord(title: url?.host ?? "New tab", url: url),
                          isPrivate: isPrivate, configuration: configuration, openerStore: dataStore)
        tabs.insert(tab, at: insertionIndex(for: tab, after: opener))
        if let opener { openers[tab.id] = opener.id }
        if select {
            returnToOpener = opener.map { (tab.id, $0.id) }
            selectedTabID = tab.id; didSelectTab?(tab)
        }
        if load && select { tab.personActed(); tab.activate() }
        scheduleSave()
        return tab
    }

    /// A tab opened from a page goes right after it, and after the tabs that page already opened
    /// (and theirs), so links opened one after another keep their order. A tab opened from a pinned
    /// tab, or into the other privacy group, goes at the end of its group.
    private func insertionIndex(for tab: BrowserTab, after opener: BrowserTab?) -> Int {
        guard let opener, !opener.isPinned, !tab.isPinned, opener.isPrivate == tab.isPrivate,
              var index = tabs.firstIndex(where: { $0 === opener }) else { return tabs.endIndex }
        while index + 1 < tabs.count {
            let next = tabs[index + 1]
            let peer = next.isPrivate == tab.isPrivate && !next.isPinned
            guard !peer || descends(next.id, from: opener.id) else { break }
            index += 1
        }
        return index + 1
    }
    private func descends(_ id: UUID, from ancestor: UUID) -> Bool {
        var id = id
        for _ in 0..<openers.count {
            guard let parent = openers[id] else { return false }
            if parent == ancestor { return true }
            id = parent
        }
        return false
    }

    public func selectTab(_ id: UUID) {
        guard let target = tabs.first(where: { $0.id == id }), shouldSelectTab?(target) != false else { return }
        if id != selectedTabID {
            let previous = selectedTabID
            returnToOpener = previous != nil && openers[id] == previous ? (id, previous!) : nil
        }
        selectedTabID = id
        didSelectTab?(target)
        selectedTab?.activate()
        splitPartner?.activate()
        scheduleSave()
    }

    /// Leaves a pinned tab without closing it. A selected pin hands over to the most recently
    /// used unpinned tab in its privacy group, or to a new tab, and WebKit may then release its page.
    public func leavePinnedTab(_ id: UUID) {
        guard let pin = tabs.first(where: { $0.id == id }), pin.isPinned else { return }
        if selectedTabID == id {
            let previous = tabs.filter { !$0.isPinned && $0.isPrivate == pin.isPrivate }.max { $0.lastSelectedTime < $1.lastSelectedTime }
            if let previous { selectTab(previous.id) } else { addTab(isPrivate: pin.isPrivate) }
        }
        // The page view detaches after the next layout; only an idle page without forms or media is released.
        Task { @MainActor [weak self, weak pin] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, let pin, selectedTabID != pin.id, tabs.contains(where: { $0 === pin }) else { return }
            pin.discardBackgroundWebView { _ in }
        }
    }

    public func selectRelativeTab(_ offset: Int) {
        let ordered = orderedTabs
        guard let current = ordered.firstIndex(where: { $0.id == selectedTabID }) else { return }
        selectTab(ordered[(current + offset + ordered.count) % ordered.count].id)
    }

    /// The phone capsule has hard boundaries, unlike the Mac keyboard cycler.
    public func tabSwipeTarget(_ direction: Int) -> TabSwipeTarget {
        let peers = tabsInSelectedMode
        guard abs(direction) == 1, let current = peers.firstIndex(where: { $0.id == selectedTabID }) else { return .boundary }
        let next = current + direction
        if peers.indices.contains(next) { return .tab(peers[next].id) }
        return next == peers.count ? .newTab : .boundary
    }

    public func commitTabSwipe(_ direction: Int, from source: UUID) {
        guard isProfileActive, selectedTabID == source, let selectedTab else { return }
        switch tabSwipeTarget(direction) {
        case .tab(let id): selectTab(id)
        case .newTab: addTab(isPrivate: selectedTab.isPrivate)
        case .boundary: break
        }
    }

    public func closeTab(_ id: UUID) { removeTab(id, rememberInRecentlyClosed: true) }

    /// Closes several tabs. The one that stays, `kept` or the next in line, is selected before any of them
    /// goes, so none in between wakes up only to close.
    public func closeTabs(_ ids: [UUID], keeping kept: UUID? = nil) {
        if kept == nil, ids.count == 1 { closeTab(ids[0]); return }
        let closing = Set(ids)
        if let index = tabs.firstIndex(where: { $0.id == selectedTabID }), closing.contains(tabs[index].id) {
            let stays = { (tab: BrowserTab) in !closing.contains(tab.id) }
            // Selecting one side of a split wakes the other.
            splits.removeAll { $0.tabIDs.contains(where: closing.contains) }
            if let next = tabs.first(where: { $0.id == kept && stays($0) }) ?? tabs[index...].first(where: stays) ?? tabs.last(where: stays) {
                selectTab(next.id)
            }
        }
        // With no tab left to select, the selected one goes last.
        for id in ids where id != selectedTabID { closeTab(id) }
        if let selectedTabID, closing.contains(selectedTabID) { closeTab(selectedTabID) }
    }

    /// A page an agent opened that the person hasn't looked at or pinned. It isn't saved, synced or kept once the
    /// agent is done; its visits are in History.
    private func isUnseenAgentTab(_ tab: BrowserTab) -> Bool {
        #if os(macOS)
        tab.agent?.opened == true && !tab.wasSelected && !tab.isPinned
        #else
        false
        #endif
    }
    #if os(macOS)
    /// Opens a tab for an agent, in the background.
    public func addAgentTab(_ agent: BrowserTab.Agent, allows: @escaping (URL) -> Bool) -> BrowserTab? {
        guard !isShutDown, !isExternalPrivate else { return nil }
        let tab = addTab(select: false, load: false)
        tab.setAgent(agent, allows: allows)
        return tab
    }
    /// The agent is done with a tab. One the person has looked at or pinned stays as an ordinary tab.
    /// Returns whether the tab closed.
    @discardableResult public func endAgent(in tab: BrowserTab) -> Bool {
        let isUnseen = isUnseenAgentTab(tab)
        tab.setAgent(nil)
        if isUnseen { removeTab(tab.id, rememberInRecentlyClosed: false) }
        return isUnseen
    }
    #endif

    /// Whether auto-archive may close this tab: a regular, unpinned page in the background, at an address
    /// the archive can reopen, with nothing in progress that closing would lose or interrupt.
    public func canArchive(_ tab: BrowserTab) -> Bool {
        !tab.isPrivate && !tab.isPinned && tab.id != selectedTabID && tab.id != splitPartner?.id
            && tab.record.url != nil && tab.reopensFromAddress && !isBusy(tab)
    }

    /// Something on the page would be lost or interrupted by closing it.
    func isBusy(_ tab: BrowserTab) -> Bool {
        #if os(macOS)
        if tab.agent != nil { return true }
        #endif
        return linkPreview?.opener == tab.id
            || tab.hasEditedFields || tab.isPlayingAudio || tab.isCapturingCamera || tab.isCapturingMicrophone
            || tab.hasRequestedDisplayCapture || tab.hasActiveDownloads?() == true
    }

    /// Closes tabs unused for at least `interval` into the archive, newest first, and returns their ids.
    /// A full archive makes room only for a tab used since its oldest entry was archived. The rest stay
    /// open; otherwise, with more old tabs than it holds, each look would push out what the last put away.
    @discardableResult
    public func archiveIdleTabs(unusedFor interval: TimeInterval, now: Date = Date()) -> [UUID] {
        guard !isExternalPrivate, canPersist else { return [] }
        var kept = archivedTabs
        var idle = tabs.filter { canArchive($0) && now.timeIntervalSince($0.lastActiveAt) >= interval }
            .sorted { $0.lastActiveAt > $1.lastActiveAt }
        for (index, tab) in idle.enumerated() where index + kept.count >= ArchivedTab.limit {
            guard let oldest = kept.last, tab.lastActiveAt > oldest.archivedAt else { idle = Array(idle.prefix(index)); break }
            kept.removeLast()
        }
        guard !idle.isEmpty else { return [] }
        archivedTabs = idle.map { ArchivedTab(record: $0.record, archivedAt: now) } + kept
        for tab in idle { removeTab(tab.id, rememberInRecentlyClosed: false) }
        scheduleSave()
        return idle.map(\.id)
    }

    /// Reopens an archived tab at the end of the tab list, selected unless `select` is false.
    @discardableResult
    public func reopenArchivedTab(_ id: UUID, select: Bool = true) -> BrowserTab? {
        guard let index = archivedTabs.firstIndex(where: { $0.id == id }) else { return nil }
        var record = archivedTabs.remove(at: index).record
        record.id = UUID()
        let tab = makeTab(record: record)
        tabs.append(tab)
        if select { selectTab(tab.id) } else { scheduleSave() }
        return tab
    }

    public func removeArchivedTab(_ id: UUID) {
        guard archivedTabs.contains(where: { $0.id == id }) else { return }
        archivedTabs.removeAll { $0.id == id }
        scheduleSave()
    }

    public func clearArchivedTabs() {
        guard !archivedTabs.isEmpty else { return }
        archivedTabs = []
        scheduleSave()
    }

    private func removeTab(_ id: UUID, rememberInRecentlyClosed: Bool) {
        if linkPreview?.opener == id { closePreview() }
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let tab = tabs[index]
        // Closing one side of a split leaves the other on screen.
        let partner = split(containing: id)?.partner(of: id)
        splits.removeAll { $0.contains(id) }
        if rememberInRecentlyClosed, !tab.isPrivate {
            recentlyClosed.append(tab.record); recentlyClosed = Array(recentlyClosed.suffix(Self.recentlyClosedLimit))
        }
        // Releasing the view can synchronously finish a WebKit request and re-enter closeTab.
        tabs.remove(at: index)
        openers[id] = nil
        close(tab)
        if let privateDataStore, !tabs.contains(where: { $0.isPrivate && $0.websiteDataStore === privateDataStore }) {
            self.privateDataStore = nil
        }
        if !tabs.contains(where: \.isPrivate) {
            downloadStores = []
            privateBrowsingEnded?()
            siteIcons.endPrivateSession()
            adBlocker.endPrivateSession()
            settings.endPrivateSession()
        }
        if tabs.isEmpty {
            selectedTabID = nil
            if !isExternalPrivate { addTab() }
        }
        else if selectedTabID == id, let partner, tabs.contains(where: { $0.id == partner }) {
            selectTab(partner)
        }
        else if selectedTabID == id {
            // Back to the page it was opened from, as long as the person went straight from there to here.
            let back = returnToOpener?.tab == id
                ? tabs.first { $0.id == returnToOpener?.opener && $0.isPrivate == tab.isPrivate } : nil
            selectTab(back?.id ?? tabs[min(index, tabs.count - 1)].id)
            if let back, selectedTabID == back.id, let parent = openers[back.id] { returnToOpener = (back.id, parent) }
            if selectedTabID == id { addTab() }
        }
        scheduleSave()
    }

    // MARK: Link preview (Mac)

    /// A link opened over the page it's on. It isn't one of `tabs`, so it is never saved, synced or
    /// listed as closed, and its visits reach History only if it becomes a tab. It belongs to the tab
    /// it was opened from: it waits while another tab is selected, and closes with its own.
    public struct LinkPreview {
        public let tab: BrowserTab
        public let opener: UUID
    }
    /// The preview on screen: its tab is selected, or beside the selected one.
    public var visiblePreview: BrowserTab? {
        guard let linkPreview, linkPreview.opener == selectedTabID || linkPreview.opener == splitPartner?.id else { return nil }
        return linkPreview.tab
    }
    /// The page in front: what page commands act on.
    public var frontTab: BrowserTab? { visiblePreview ?? selectedTab }
    public func isInFront(_ tab: BrowserTab?) -> Bool {
        guard let tab else { return false }
        return tab.id == selectedTabID || visiblePreview === tab || isWindowPage(tab)
    }
    /// Whether a page may show dialogs and start downloads: its profile is on screen, or it has a window of its own.
    public func isRunning(_ tab: BrowserTab?) -> Bool { isProfileActive || isWindowPage(tab) }
    /// Every page that can be running: the tabs, the preview and the pages in small windows.
    public var livePages: [BrowserTab] { tabs + (linkPreview.map { [$0.tab] } ?? []) + windowPages }
    private func isPreview(_ tab: BrowserTab?) -> Bool { tab != nil && linkPreview?.tab === tab }

    @discardableResult public func openPreview(_ url: URL, from opener: BrowserTab) -> BrowserTab? {
        guard !isShutDown, isProfileActive, AddressResolver.isWebURL(url), tabs.contains(where: { $0 === opener }) else { return nil }
        setPreviewAside()
        let tab = makeTab(record: TabRecord(title: url.host ?? "Preview", url: url), isPrivate: opener.isPrivate)
        linkPreview = LinkPreview(tab: tab, opener: opener.id)
        updateTabSelection()
        tab.personActed()
        tab.activate()
        return tab
    }

    /// Moves the live page into the tab list, beside the tab it was opened from.
    @discardableResult public func keepPreview(select: Bool = true) -> BrowserTab? {
        guard let preview = linkPreview, let opener = tabs.first(where: { $0.id == preview.opener }) else { return nil }
        let tab = preview.tab, visits = previewVisits
        linkPreview = nil; previewVisits = []
        tabs.insert(tab, at: insertionIndex(for: tab, after: opener))
        openers[tab.id] = opener.id
        for visit in visits { tab.recordHistoryVisit?(visit.entry, visit.shared) }
        if select {
            // Its page is already painted on screen, so nothing needs covering while it moves.
            tab.arrivesPainted = tab.hasRenderedContent
            returnToOpener = (tab.id, opener.id)
            selectedTabID = tab.id; didSelectTab?(tab)
        } else { updateTabSelection() }
        if let url = tab.url, tab.hasRenderedContent { tab.onDocumentReady?(url) }
        scheduleSave()
        return tab
    }

    /// Keeps the preview as a tab, side by side with the one it was opened from.
    @discardableResult public func splitPreview() -> TabSplit? {
        guard let opener = linkPreview?.opener, let tab = keepPreview(select: false) else { return nil }
        tab.arrivesPainted = tab.hasRenderedContent
        return splitTab(opener, with: tab.id, focus: tab.id)
    }

    /// Makes way for something else over the same page. A preview holding text someone typed
    /// becomes a background tab instead of being thrown away.
    private func setPreviewAside() {
        if linkPreview?.tab.hasEditedFields == true { keepPreview(select: false) } else { closePreview() }
    }

    public func closePreview() {
        guard let preview = linkPreview else { return }
        linkPreview = nil; previewVisits = []
        close(preview.tab)
    }

    // MARK: Small windows (Mac)

    public func isWindowPage(_ tab: BrowserTab?) -> Bool { tab != nil && windowPages.contains { $0 === tab } }

    /// Opens a page for a small window. It counts as a visit, as any page someone opens does.
    public func openWindowPage(_ url: URL, isPrivate: Bool = false) -> BrowserTab? {
        guard !isShutDown, AddressResolver.isWebURL(url) else { return nil }
        let tab = makeTab(record: TabRecord(title: url.host ?? "Page", url: url), isPrivate: isPrivate)
        windowPages.append(tab)
        tab.setProfileActive(true); tab.setSelected(true)
        tab.personActed()
        tab.activate()
        return tab
    }

    /// Moves a small window's live page into the tab list and selects it. An unused empty tab makes way for it.
    @discardableResult public func attachWindowPage(_ tab: BrowserTab) -> Bool {
        guard !isShutDown, isWindowPage(tab) else { return false }
        windowPages.removeAll { $0 === tab }
        let unused = selectedTab.flatMap { !$0.isInstantiated && $0.url == nil && !$0.hasLoaded && !$0.isPinned && $0.isPrivate == tab.isPrivate ? $0.id : nil }
        tab.arrivesPainted = tab.hasRenderedContent
        tab.setProfileActive(isProfileActive)
        tabs.append(tab)
        selectedTabID = tab.id; didSelectTab?(tab)
        if let unused { removeTab(unused, rememberInRecentlyClosed: false) }
        if let url = tab.url, tab.hasRenderedContent { tab.onDocumentReady?(url) }
        scheduleSave()
        return true
    }

    public func closeWindowPage(_ tab: BrowserTab) {
        guard isWindowPage(tab) else { return }
        windowPages.removeAll { $0 === tab }
        close(tab)
    }

    // MARK: Split view

    public func split(containing tabID: UUID?) -> TabSplit? {
        guard let tabID else { return nil }
        return splits.first { $0.contains(tabID) }
    }
    /// The split on screen: the one holding the selected tab.
    public var visibleSplit: TabSplit? { split(containing: selectedTabID) }
    /// The tab shown beside the selected one.
    public var splitPartner: BrowserTab? {
        guard let id = visibleSplit?.partner(of: selectedTabID) else { return nil }
        return tabs.first { $0.id == id }
    }
    public func canSplit(_ id: UUID, with other: UUID) -> Bool {
        guard id != other, let tab = tabs.first(where: { $0.id == id }),
              let partner = tabs.first(where: { $0.id == other }) else { return false }
        return tab.isPrivate == partner.isPrivate
    }

    /// Shows `id` and `other` side by side, `other` on the trailing side, and selects `focus`.
    /// Either tab leaves any split it was in. `other` moves next to `id` in the sidebar
    /// when they share a section.
    @discardableResult
    public func splitTab(_ id: UUID, with other: UUID, focus: UUID? = nil) -> TabSplit? {
        guard canSplit(id, with: other) else { return nil }
        splits.removeAll { $0.contains(id) || $0.contains(other) }
        let split = TabSplit(leading: id, trailing: other)
        splits.append(split)
        place(other, after: id)
        let target = focus.flatMap { split.contains($0) ? $0 : nil } ?? id
        if selectedTabID == target { updateTabSelection(); splitPartner?.activate(); scheduleSave(notifyContinuity: false) }
        else { selectTab(target) }
        return split
    }

    /// The tab that stays on screen when `dragged` is dropped on the leading or trailing half of
    /// the page, or nil when that drop would change nothing or isn't allowed.
    public func splitDropPartner(for dragged: UUID, leading: Bool) -> UUID? {
        guard let selectedTabID else { return nil }
        let kept: UUID
        if let split = visibleSplit {
            kept = leading ? split.trailing : split.leading
            // Dropping a pane on its own side changes nothing.
            if dragged == (leading ? split.leading : split.trailing) { return nil }
            if dragged == kept { return kept }
        } else {
            kept = selectedTabID
        }
        return canSplit(kept, with: dragged) ? kept : nil
    }

    /// Shows `dragged` on the leading or trailing half of the page beside the tab on screen,
    /// replacing the pane on that side when a split is already shown, and selects it.
    @discardableResult
    public func dropTabInSplit(_ dragged: UUID, leading: Bool) -> TabSplit? {
        guard let kept = splitDropPartner(for: dragged, leading: leading) else { return nil }
        if kept == dragged {
            // The other pane was dragged across: swap the two.
            swapSplit(containing: dragged)
            selectTab(dragged)
            return split(containing: dragged)
        }
        guard splitTab(kept, with: dragged, focus: dragged) != nil else { return nil }
        if leading { swapSplit(containing: dragged) }
        return split(containing: dragged)
    }

    /// Opens a new tab, or `url`, beside `id` and selects it.
    @discardableResult
    public func splitTabWithNewTab(_ id: UUID, url: URL? = nil) -> BrowserTab? {
        guard let tab = tabs.first(where: { $0.id == id }) else { return nil }
        let opened = addTab(url: url, isPrivate: tab.isPrivate, select: false, load: false, from: tab)
        splitTab(id, with: opened.id, focus: opened.id)
        return opened
    }

    /// Ends the split holding `id`. Both tabs stay open, and the selected one stays selected.
    public func separateSplit(containing id: UUID) {
        guard split(containing: id) != nil else { return }
        splits.removeAll { $0.contains(id) }
        updateTabSelection()
        scheduleSave(notifyContinuity: false)
    }

    public func swapSplit(containing id: UUID) {
        guard let index = splits.firstIndex(where: { $0.contains(id) }) else { return }
        let split = splits[index]
        splits[index] = TabSplit(id: split.id, leading: split.trailing, trailing: split.leading, fraction: 1 - split.fraction)
        scheduleSave(notifyContinuity: false)
    }

    public func setSplitFraction(_ fraction: Double, containing id: UUID) {
        guard let index = splits.firstIndex(where: { $0.contains(id) }) else { return }
        let clamped = TabSplit.clamp(fraction)
        guard splits[index].fraction != clamped else { return }
        splits[index].fraction = clamped
        scheduleSave(notifyContinuity: false)
    }

    /// Moves `id` right after `anchor` when both are in the same sidebar section.
    private func place(_ id: UUID, after anchor: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }), let anchorTab = tabs.first(where: { $0.id == anchor }),
              tab.isPrivate == anchorTab.isPrivate, tab.isPinned == anchorTab.isPinned else { return }
        var reordered = tabs.filter { $0 !== tab }
        guard let index = reordered.firstIndex(where: { $0 === anchorTab }) else { return }
        reordered.insert(tab, at: index + 1)
        if !zip(reordered, tabs).allSatisfy({ $0 === $1 }) { tabs = reordered; if !tab.isPrivate { scheduleSave() } }
    }

    public func duplicateTab(_ id: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        addTab(url: tab.url, isPrivate: tab.isPrivate, from: tab)
    }

    public func togglePinned(_ id: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        tab.setPinned(!tab.isPinned)
    }

    /// An explicit drop on a section heading changes pin state, then appends
    /// within the source tab's privacy group.
    public func moveTab(_ id: UUID, intoPinnedSection pinned: Bool) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        tab.setPinned(pinned)
        guard tab.isPinned == pinned else { return }
        let peers = tabs.filter { $0.isPrivate == tab.isPrivate && $0.isPinned == pinned }
        if let position = peers.firstIndex(where: { $0.id == id }) { moveTab(id, offset: peers.count - position - 1) }
    }
    #if os(macOS)
    /// Publish a sidebar drop as one session edit. The save debounce captures
    /// the final order and pin state together, including for Continuity.
    public func placeSidebarTab(_ id: UUID, pinned: Bool, relativeTo anchor: UUID? = nil, after: Bool = false) {
        guard isProfileActive, let tab = tabs.first(where: { $0.id == id }) else { return }
        let peers = tabs.filter { $0.isPrivate == tab.isPrivate && $0.isPinned == pinned }
        var order = peers.filter { $0 !== tab }
        if let anchor {
            guard let index = order.firstIndex(where: { $0.id == anchor }) else { return }
            order.insert(tab, at: index + (after ? 1 : 0))
        } else {
            order.append(tab)
        }

        let changedPin = tab.updatePinned(pinned)
        let changedOrder = changedPin || !zip(order, peers).allSatisfy { $0 === $1 }
        if changedOrder {
            var next = order.makeIterator()
            let reordered = tabs.map { $0.isPrivate == tab.isPrivate && $0.isPinned == pinned ? next.next()! : $0 }
            if !zip(reordered, tabs).allSatisfy({ $0 === $1 }) { tabs = reordered }
            if !tab.isPrivate { scheduleSave(notifyContinuity: false) }
        }
    }
    #endif

    public func moveTab(_ id: UUID, offset: Int) {
        guard let source = tabs.firstIndex(where: { $0.id == id }) else { return }
        let tab = tabs[source]
        var peers = tabs.filter { $0.isPrivate == tab.isPrivate && $0.isPinned == tab.isPinned }
        guard let position = peers.firstIndex(where: { $0.id == id }), peers.indices.contains(position + offset) else { return }
        peers.insert(peers.remove(at: position), at: position + offset)
        var next = peers.makeIterator()
        tabs = tabs.map { $0.isPrivate == tab.isPrivate && $0.isPinned == tab.isPinned ? next.next()! : $0 }
        if !tab.isPrivate { scheduleSave() }
    }
    /// A drag cannot move a tab across pin or privacy sections.
    public func moveTab(_ id: UUID, to target: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }),
              let destination = tabs.first(where: { $0.id == target }),
              tab.isPrivate == destination.isPrivate, tab.isPinned == destination.isPinned else { return }
        let peers = orderedTabs.filter { $0.isPrivate == tab.isPrivate && $0.isPinned == tab.isPinned }
        guard let source = peers.firstIndex(where: { $0.id == id }), let end = peers.firstIndex(where: { $0.id == target }) else { return }
        moveTab(id, offset: end - source)
    }
    public func closeOtherTabs(_ id: UUID, toRight: Bool = false) {
        closeTabs(otherTabIDs(id, toRight: toRight), keeping: id)
    }
    /// The unpinned tabs in the same privacy group that Close Other Tabs (or Close Tabs to the Right) closes.
    public func otherTabIDs(_ id: UUID, toRight: Bool = false) -> [UUID] {
        let ordered = orderedTabs
        guard let selected = ordered.firstIndex(where: { $0.id == id }) else { return [] }
        let privateGroup = ordered[selected].isPrivate
        return ordered.enumerated().filter { $0.element.id != id && !$0.element.isPinned && $0.element.isPrivate == privateGroup && (!toRight || $0.offset > selected) }.map { $0.element.id }
    }
    public func closeDuplicateTabs(isPrivate: Bool) {
        duplicateTabIDs(isPrivate: isPrivate).forEach { closeTab($0) }
    }
    /// Pinned tabs keep the order you gave them.
    public func sortTabs(by sort: TabSort, isPrivate: Bool) {
        func moves(_ tab: BrowserTab) -> Bool { tab.isPrivate == isPrivate && !tab.isPinned }
        var next = sorted(tabs.filter(moves), by: sort).makeIterator()
        let reordered = tabs.map { moves($0) ? next.next()! : $0 }
        guard !zip(reordered, tabs).allSatisfy({ $0 === $1 }) else { return }
        tabs = reordered
        if !isPrivate { scheduleSave() }
    }
    public func selectNumberedTab(_ number: Int) {
        let ordered = orderedTabs
        if number == 9, let last = ordered.last { selectTab(last.id) }
        else if ordered.indices.contains(number - 1) { selectTab(ordered[number - 1].id) }
    }

    public func reopenClosedTab() {
        guard let id = recentlyClosed.last?.id else { return }
        reopenClosedTab(id)
    }
    public func reopenClosedTab(_ id: UUID) {
        guard let index = recentlyClosed.lastIndex(where: { $0.id == id }) else { return }
        let tab = reopen(recentlyClosed.remove(at: index))
        selectTab(tab.id)
    }
    private func reopen(_ closed: TabRecord) -> BrowserTab {
        var record = closed
        record.id = UUID()
        reopenedIDs[closed.id] = record.id
        let tab = makeTab(record: record)
        tabs.append(tab)
        return tab
    }

    // MARK: Undo

    /// Runs `edit`, which may close, pin, move or split tabs, and returns what `revert` needs to
    /// put them back. Nil when nothing that can be put back changed: private tabs and empty tabs
    /// aren't remembered once closed.
    public func recordingChange(_ name: String, _ edit: () -> Void) -> TabListChange? {
        let before = tabs.map { (record: $0.record, isPrivate: $0.isPrivate) }
        let oldSplits = splits, oldSelection = selectedTabID
        edit()
        let oldIDs = before.map(\.record.id), open = Set(tabs.map(\.id))
        var change = TabListChange(name: name, order: oldIDs)
        change.closed = before.filter { !$0.isPrivate && $0.record.url != nil && !open.contains($0.record.id) }.map(\.record)
        change.opened = tabs.filter { !oldIDs.contains($0.id) }.map { .init(id: $0.id, isBlank: $0.url == nil) }
        for (record, _) in before where open.contains(record.id) {
            if tabs.first(where: { $0.id == record.id })?.isPinned != record.isPinned { change.pins[record.id] = record.isPinned }
        }
        let reachable = open.union(change.closed.map(\.id))
        func same(_ a: TabSplit, _ b: TabSplit) -> Bool { a.id == b.id && a.tabIDs == b.tabIDs }
        change.endedSplits = oldSplits.filter { old in !splits.contains { same($0, old) } && old.tabIDs.allSatisfy(reachable.contains) }
        change.startedSplits = splits.filter { new in !oldSplits.contains { same($0, new) } }
        let kept = Set(oldIDs).intersection(open)
        let moved = oldIDs.filter(kept.contains) != tabs.map(\.id).filter(kept.contains)
        guard !change.closed.isEmpty || !change.pins.isEmpty || !change.endedSplits.isEmpty || !change.startedSplits.isEmpty
                || moved || change.opened.contains(where: { !$0.isBlank }) else { return nil }
        if oldSelection != selectedTabID { change.selection = oldSelection }
        return change
    }

    /// Puts back what `change` altered and leaves everything done since alone. Returns the change
    /// that does it again.
    @discardableResult
    public func revert(_ change: TabListChange) -> TabListChange? {
        recordingChange(change.name) {
            for record in change.closed where current(record.id) == nil {
                _ = reopen(record)
                recentlyClosed.removeAll { $0.id == record.id }
            }
            for (id, pinned) in change.pins { current(id)?.updatePinned(pinned) }
            restoreOrder(change.order)
            // Selected before anything closes, so no tab in between loads its page.
            if let selection = change.selection.flatMap({ current($0)?.id }), selection != selectedTabID { selectTab(selection) }
            // Tabs the change opened go again, unless they've been used or closing them would lose something.
            for opened in change.opened {
                guard let tab = current(opened.id), !opened.isBlank || tab.url == nil, closeRisk([tab.id]) == nil,
                      tabs.count > 1 else { continue }
                removeTab(tab.id, rememberInRecentlyClosed: tab.url != nil)
            }
            for started in change.startedSplits {
                let pair = Set(started.tabIDs.compactMap { current($0)?.id })
                splits.removeAll { Set($0.tabIDs) == pair }
            }
            for ended in change.endedSplits {
                guard let leading = current(ended.leading)?.id, let trailing = current(ended.trailing)?.id,
                      canSplit(leading, with: trailing), split(containing: leading) == nil, split(containing: trailing) == nil else { continue }
                splits.append(TabSplit(id: ended.id, leading: leading, trailing: trailing, fraction: ended.fraction))
            }
            updateTabSelection()
            splitPartner?.activate()
            scheduleSave()
        }
    }

    /// The open tab for `id`, following it through any time it was closed and reopened.
    private func current(_ id: UUID) -> BrowserTab? {
        var id = id
        while let next = reopenedIDs[id] { id = next }
        return tabs.first { $0.id == id }
    }

    /// Puts the tabs in `ids` back in that order. Tabs opened since stay after the tab they follow now.
    private func restoreOrder(_ ids: [UUID]) {
        var ordered = ids.compactMap { current($0) }
        for (index, tab) in tabs.enumerated() where !ordered.contains(where: { $0 === tab }) {
            let previous = index > 0 ? ordered.firstIndex { $0 === tabs[index - 1] } : nil
            ordered.insert(tab, at: previous.map { $0 + 1 } ?? 0)
        }
        if !zip(ordered, tabs).allSatisfy({ $0 === $1 }) { tabs = ordered }
    }

    public func navigate(_ input: String) throws {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let engine = settings.searchEngine
        let url = try AddressResolver.resolve(text, searchEngine: engine)
        if selectedTab == nil { addTab() }
        // The address bar belongs to the page underneath, so its new page shows.
        if visiblePreview != nil { setPreviewAside() }
        if AddressResolver.isDataURL(url) { selectedTab?.navigateToUserDataURL(url) }
        else { selectedTab?.navigate(to: url, typed: url != engine.searchURL(text)) }
    }

    /// Saved links reuse an empty regular tab; they never replace a private page or edited document.
    public func openSavedPage(_ url: URL, inNewTab: Bool = false) {
        guard AddressResolver.isBookmarkURL(url) else { return }
        let emptyTab = !inNewTab && selectedTab?.url == nil && selectedTab?.isPrivate == false ? selectedTab : nil
        if AddressResolver.isDataURL(url) {
            (emptyTab ?? addTab()).navigateToUserDataURL(url)
        } else if let emptyTab {
            emptyTab.navigate(to: url)
        } else { addTab(url: url) }
    }

    /// External URLs reuse an untouched empty regular tab so launching or
    /// reopening Oriv with a URL does not leave a blank tab behind.
    @discardableResult public func openExternalURL(_ url: URL) -> BrowserTab? {
        guard AddressResolver.isWebURL(url) else { return nil }
        // A tab that already has a web view (for example a page's `window.open('')` popup, which
        // its opener can still script) is never reused, only a never-loaded empty tab.
        if let selected = selectedTab, !selected.isInstantiated,
           selected.url == nil, !selected.hasLoaded, !selected.isPrivate, !selected.isPinned {
            selected.navigate(to: url)
            return selected
        }
        return addTab(url: url)
    }

    public func requiresCloseConfirmation(_ id: UUID) -> Bool { closeRisk([id]) != nil }

    /// Whether private browsing ends with these tabs while a private download hasn't finished.
    public func stopsPrivateDownloads(closing ids: Set<UUID>) -> Bool {
        let privateTabs = tabs.filter(\.isPrivate)
        return !privateTabs.isEmpty && privateTabs.allSatisfy { ids.contains($0.id) } && hasPrivateDownloads?() == true
    }

    /// What closing these tabs would lose that the person can't get back, or nil when nothing would be.
    /// `leaving` are tabs whose closing is settled, but which are still here until their animation ends.
    public func closeRisk(_ ids: [UUID], leaving: Set<UUID> = []) -> CloseRisk? {
        let risk = pageRisk(ids)
        return stopsPrivateDownloads(closing: leaving.union(ids)) ? .privateDownloads(and: risk) : risk
    }
    private func pageRisk(_ ids: [UUID]) -> CloseRisk? {
        let ids = Set(ids), closing = tabs.filter { ids.contains($0.id) }
        let edited = closing.filter(\.hasEditedFields)
            + (linkPreview.map { ids.contains($0.opener) && $0.tab.hasEditedFields ? [$0.tab] : [] } ?? [])
        if !edited.isEmpty { return .unsentText(pages: edited.map(\.displayTitle)) }
        let privateCount = closing.count { $0.isPrivate }
        if privateCount > 1 { return .privatePages(privateCount) }
        let regularCount = closing.count - privateCount
        if regularCount > Self.recentlyClosedLimit { return .beyondRecentlyClosed(regularCount) }
        return nil
    }

    /// Compatibility snapshot for noninteractive callers. Address editors use
    /// indexedSuggestions so normalization/matching never runs on the main actor.
    public func suggestions(for query: String, isPrivate: Bool) -> [BrowserSuggestion] {
        var index = LocalSuggestionIndex()
        if !isPrivate { index.update(history: history, bookmarks: bookmarks) }
        return index.matches(query, tabs: suggestionTabs(isPrivate: isPrivate), limit: 5)
    }
    private func suggestionTabs(isPrivate: Bool) -> [BrowserSuggestion] {
        tabs.filter { $0.isPrivate == isPrivate }.compactMap { tab in
            guard let url = tab.url, AddressResolver.isWebURL(url) else { return nil }
            return BrowserSuggestion(title: tab.displayTitle, url: url, tabID: tab.id)
        }
    }
    public func indexedSuggestions(for query: String, isPrivate: Bool) async -> [BrowserSuggestion] {
        if !isPrivate { writeLaterTitles() }
        return await suggestionIndex.matches(query, store: isPrivate ? nil : historyStore, bookmarks: isPrivate ? [] : bookmarks,
            revision: suggestionRevision, tabs: suggestionTabs(isPrivate: isPrivate), isPrivate: isPrivate)
    }

    public func isBookmarked(_ url: URL?) -> Bool {
        guard let url else { return false }
        return bookmarks.contains { $0.url == url }
    }

    public func toggleBookmark(_ page: BrowserTab? = nil) {
        guard let tab = page ?? selectedTab, !tab.isPrivate, let url = tab.url, AddressResolver.isBookmarkURL(url) else { return }
        if let existing = bookmarks.first(where: { $0.url == url }) { removeBookmark(existing.id); return }
        else { bookmarks.append(Bookmark(title: tab.displayTitle, url: url)) }
        saveNow()
    }

    /// Read the old saved links once, outside the browser's launch path; never mutate the old store.
    public func importLegacyBookmarks(from url: URL) async {
        guard canPersist, !isShutDown, !legacyBookmarksImported, !importingLegacyBookmarks else { return }
        importingLegacyBookmarks = true
        defer { importingLegacyBookmarks = false }
        let originalIDs = Set(bookmarks.map(\.id))
        do {
            let result = try await Task.detached(priority: .utility) { try LegacyBookmarkReader.read(at: url) }.value
            guard !Task.isCancelled, !isShutDown else { return }
            // Preserve new bookmarks made while reading. Existing retired records remain excluded.
            let currentIDs = Set(bookmarks.map(\.id))
            let removedWhileReading = originalIDs.subtracting(currentIDs)
            bookmarks.removeAll { originalIDs.contains($0.id) && (result.knownIDs.contains($0.id) || result.knownURLs.contains($0.url)) }
            var urls = Set(bookmarks.map(\.url)), ids = Set(bookmarks.map(\.id))
            for bookmark in result.bookmarks where !removedWhileReading.contains(bookmark.id) {
                if !urls.contains(bookmark.url) && !ids.contains(bookmark.id) { bookmarks.append(bookmark); urls.insert(bookmark.url); ids.insert(bookmark.id) }
            }
            legacyBookmarksImported = true
            saveNow()
        } catch { persistenceNotice = "Older saved links could not be imported. The original data is unchanged. \(error.localizedDescription)" }
    }

    @discardableResult public func importBookmarks(_ entries: [Bookmark]) -> Int {
        var urls = Set(bookmarks.map(\.url)), ids = Set(bookmarks.map(\.id))
        let incoming = entries.filter { AddressResolver.isBookmarkURL($0.url) && urls.insert($0.url).inserted && ids.insert($0.id).inserted }
        bookmarks.append(contentsOf: incoming); saveNow(); return incoming.count
    }

    /// Adds the new ones and returns how many, once they're on disk, with one Undo for all of them.
    /// If they can't be saved, none are added.
    public func importAndSaveBookmarks(_ entries: [Bookmark]) throws -> Int {
        guard !isExternalPrivate, !isShutDown, canPersist else { throw BookmarkImportError.savingPaused }
        let known = Set(bookmarks.map(\.id))
        guard importBookmarks(entries) > 0 else { return 0 }
        let added = Set(bookmarks.map(\.id)).subtracting(known)
        do { try writer?.confirmLatest() }
        catch {
            bookmarks.removeAll { added.contains($0.id) }
            saveNow()
            throw BookmarkImportError.notSaved(error.localizedDescription)
        }
        completeWrites()
        bookmarkChange = .imported(added); endBookmarkUndoOffer()
        return added.count
    }
    public func undoBookmarkImport() {
        guard let imported = importedBookmarks else { return }
        bookmarkChange = nil
        bookmarks.removeAll { imported.contains($0.id) }; saveNow()
    }

    public func removeBookmark(_ id: UUID) {
        guard let index = bookmarks.firstIndex(where: { $0.id == id }) else { return }
        bookmarkChange = .removed(bookmarks.remove(at: index), index: index)
        bookmarkUndoOffer = UUID()
        saveNow()
    }
    public func undoBookmarkRemoval() {
        guard let removed = removedBookmark else { return }
        dismissBookmarkUndo()
        guard !bookmarks.contains(where: { $0.id == removed.bookmark.id || $0.url == removed.bookmark.url }) else { return }
        bookmarks.insert(removed.bookmark, at: min(removed.index, bookmarks.count)); saveNow()
    }
    public func dismissBookmarkUndo() { if removedBookmark != nil { bookmarkChange = nil }; endBookmarkUndoOffer() }
    public func endBookmarkUndoOffer() { bookmarkUndoOffer = nil }
    public func clearHistory(since date: Date = .distantPast) {
        guard let historyStore else {
            if !isExternalPrivate, canPersist { persistenceNotice = Self.historyUnavailable }
            return
        }
        do {
            try historyStore.clear(since: date)
            eraseDamagedHistory()
            readHistoryDeletions()
            let index = suggestionIndex
            Task(priority: .utility) { await index.refreshHistory(from: historyStore) }
            livePages.forEach { $0.cancelPendingHistory() }; previewVisits = []
            refreshSharedHistory()
            historyRevision += 1; historyRemovals += 1
            recentlyClosed = []
            archivedTabs = []
            didForgetClosedTabs?()
            eraseEarlierTabs { try $0.removeAll() }
            onContinuityHistoryCleared?(date)
            Task { await siteIcons.clearRegular() }
            saveNow(discardPrevious: true)
        } catch { persistenceNotice = error.localizedDescription }
    }
    public func removeHistory(_ id: UUID) { removeVisit(id, isErased: true) }
    /// An erased page also leaves the copies kept elsewhere. A visit that never finished leaves only the list.
    private func removeVisit(_ id: UUID, isErased: Bool) {
        do {
            if let historyStore {
                let url = try historyStore.remove(id)
                historyDeletions[id] = .visit
                if isErased, let url { eraseEarlierTabs { try $0.removeTabs { $0.pageAddress == url.pageAddress } } }
            }
            refreshSharedHistory()
            historyRevision += 1; historyRemovals += 1
            onContinuityHistoryRemoved?(id)
            saveNow(discardPrevious: isErased)
        } catch { persistenceNotice = error.localizedDescription }
    }

    private func eraseDamagedHistory() {
        do { try historyStore?.eraseDamagedCopies() }
        catch { persistenceNotice = "An older copy of your browsing history could not be erased: \(error.localizedDescription)" }
    }
    private func readHistoryDeletions() {
        // If this can't be read now, it's read at the next launch.
        if let deletions = try? historyStore?.historyDeletions() { historyDeletions = deletions }
    }
    /// Sync has saved these deletions, so the database needn't keep them.
    func finishHistoryDeletions(_ ids: Set<UUID>) throws {
        try historyStore?.forgetHistoryDeletions(ids)
        for id in ids { historyDeletions[id] = nil }
    }

    public func forgettableSite(for tab: BrowserTab?) -> BrowserSite? {
        guard let tab, !tab.isPrivate, tabs.contains(where: { $0 === tab }), let url = tab.url else { return nil }
        return forgettableSite(forHistoryURL: url)
    }

    public func forgettableSite(forHistoryURL url: URL) -> BrowserSite? {
        guard !isExternalPrivate, canPersist, historyStore != nil else { return nil }
        return BrowserSite(url: url)
    }

    public func forgetSite(_ site: BrowserSite) async throws {
        guard !isExternalPrivate, !isShutDown, canPersist, let historyStore else { throw ContinuityError.invalidData }
        guard forgettingSite == nil, !websiteData.isWorking else {
            throw CocoaError(.fileLocking, userInfo: [NSLocalizedDescriptionKey: "Website data is busy. Try again when the other operation finishes."])
        }
        forgettingSite = site
        defer { forgettingSite = nil }

        siteHistoryDeletions = try historyStore.forget(site)
        eraseDamagedHistory()
        readHistoryDeletions()
        refreshSharedHistory()
        historyRevision += 1; historyRemovals += 1
        forgottenSiteRevision += 1
        recentlyClosed.removeAll { $0.url.map(site.contains) == true }
        archivedTabs.removeAll { $0.record.url.map(site.contains) == true }
        didForgetClosedTabs?()
        // The archive lives in the session and can also be recovered from its previous copy.
        saveNow(discardPrevious: true)
        eraseEarlierTabs { try $0.removeTabs(where: site.contains) }
        settings.forgetZooms(of: site)
        settings.forgetHiddenItems(of: site)
        previewVisits.removeAll { site.contains($0.entry.url) }
        if let preview = linkPreview?.tab, !preview.isPrivate, preview.url.map(site.contains) == true { closePreview() }
        for page in windowPages where !page.isPrivate && page.url.map(site.contains) == true { closeWindowPage(page) }
        let affected = tabs.filter { !$0.isPrivate && $0.url.map(site.contains) == true }
        let resetTabs = affected.map { tab in
            let wasLive = tab.beginSiteDataReset()
            didResetSiteTab?(tab.id)
            return (tab, wasLive)
        }
        defer {
            for (tab, wasLive) in resetTabs where tabs.contains(where: { $0 === tab }) {
                tab.finishSiteDataReset(reload: wasLive || tab.id == selectedTabID)
            }
        }
        try await websiteData.remove(site: site)
        try await siteIcons.forget(site)
        await suggestionIndex.refreshHistory(from: historyStore)
    }
    public func dismissNotice() { if canPersist { persistenceNotice = nil } }

    public func snapshot() -> BrowserSnapshot {
        let kept = tabs.filter { !$0.isPrivate && !isUnseenAgentTab($0) }
        let records = kept.map(\.record)
        let selected = records.contains { $0.id == selectedTabID } ? selectedTabID : records.first?.id
        var snapshot = BrowserSnapshot(tabs: records, selectedTabID: selected, bookmarks: bookmarks, legacyBookmarksImported: legacyBookmarksImported, appliedOpenRequests: appliedOpenRequests)
        if !kept.isEmpty {
            snapshot.tabLastActive = Dictionary(uniqueKeysWithValues: kept.map { ($0.id.uuidString, $0.lastActiveAt) })
        }
        if !archivedTabs.isEmpty { snapshot.archivedTabs = archivedTabs }
        let saved = Set(records.map(\.id))
        let savedSplits = splits.filter { $0.tabIDs.allSatisfy(saved.contains) }
        if !savedSplits.isEmpty { snapshot.splits = savedSplits }
        snapshot.appliedJournal = appliedJournal
        return snapshot
    }

    func continuitySnapshot() -> BrowserSnapshot {
        var snapshot = snapshot()
        // Idle times and the archive stay on this device.
        snapshot.tabLastActive = nil
        snapshot.archivedTabs = nil
        snapshot.splits = nil
        snapshot.appliedJournal = nil
        snapshot.history = sharedHistory
        return snapshot
    }

    private func refreshSharedHistory() {
        if let entries = try? historyStore?.sharedHistory() {
            sharedHistory = entries.map {
                var entry = $0
                entry.typedCount = 0
                return entry
            }
        }
    }

    /// Puts waiting titles in the database for a reader. Lists read history while they draw, so this
    /// changes nothing they observe and leaves the announcement, and any error, to `flushLaterTitles`.
    private func writeLaterTitles() { try? storeLaterTitles() }

    private func storeLaterTitles() throws {
        guard !laterTitlesWritten, let historyStore else { return }
        if try historyStore.updateTitles(laterTitles.map { ($0.key, $0.value.url, $0.value.title) }) { laterTitlesChangedHistory = true }
        laterTitlesWritten = true
    }

    /// Writes the waiting titles and announces them. Returns whether shared history changed, which
    /// the caller must then report to sync.
    private func flushLaterTitles() -> Bool {
        guard !laterTitles.isEmpty else { return false }
        laterTitlesWritten = false
        do { try storeLaterTitles() }
        catch { persistenceNotice = error.localizedDescription; return false }
        laterTitles = [:]
        guard laterTitlesChangedHistory else { return false }
        laterTitlesChangedHistory = false
        let shared = sharedHistory
        refreshSharedHistory()
        historyRevision += 1
        return sharedHistory != shared
    }

    private func historyAllows(_ url: URL) -> Bool {
        #if os(macOS)
        guard !CrashReport.containsDraft(url) else { return false }
        #endif
        guard AddressResolver.isWebURL(url) else { return false }
        let fixture = [8768, 18768].contains(url.port ?? 0) && ["127.0.0.1", "localhost", "::1", "[::1]"].contains(url.host ?? "")
        return recordsQAFixtureHistory || !fixture
    }

    public func saveNow(discardPrevious: Bool = false) {
        saveDelay.cancel(); titleDelay.cancel()
        completeWrites()
        guard !isShutDown else { return }
        _ = flushLaterTitles()
        guard canPersist else { return }
        let snapshot = snapshot()
        onContinuitySnapshotChange?()
        guard let writer, discardPrevious || snapshot != lastQueuedSnapshot else { return }
        if discardPrevious {
            // Privacy erasure is a durability boundary, including deletion of a prior backup.
            do {
                try writer.saveAndWait(snapshot, discardPrevious: true)
                completeWrites()
                let changed = snapshot != lastSavedSnapshot
                keepTabsOfEarlierDay()
                lastQueuedSnapshot = snapshot; lastSavedSnapshot = snapshot; lastSavedAt = now()
                if changed { onContinuityChange?() }
            } catch { lastQueuedSnapshot = nil; persistenceNotice = "Your session could not be saved: \(error.localizedDescription)" }
        } else {
            lastQueuedSnapshot = snapshot
            writer.enqueue(snapshot) { [weak self] in Task { @MainActor in self?.completeWrites() } }
        }
    }

    /// Queues the session as it is now if its last save failed. An idle session has no other reason to
    /// save, and sync waits until what it has is on disk.
    func saveAgainIfFailed() {
        guard let writer, writer.hasFailed, canPersist, !isShutDown else { return }
        completeWrites()
        let snapshot = snapshot()
        lastQueuedSnapshot = snapshot
        writer.enqueue(snapshot) { [weak self] in Task { @MainActor in self?.completeWrites() } }
    }

    private func completeWrites() {
        for completion in writer?.takeCompletions() ?? [] {
            switch completion.result {
            case .success(let wrote):
                keepTabsOfEarlierDay()
                lastSavedSnapshot = completion.snapshot; lastSavedAt = now()
                if wrote { onContinuityChange?() }
            case .failure(let error):
                if lastQueuedSnapshot == completion.snapshot { lastQueuedSnapshot = nil }
                persistenceNotice = "Your session could not be saved: \(error.localizedDescription)"
            }
        }
    }

    // MARK: Earlier tabs

    /// The first save of a new day, or the first launch, keeps the tabs the day before ended with.
    private func keepTabsOfEarlierDay() {
        guard let tabBackups, canPersist, let saved = lastSavedSnapshot, let savedAt = lastSavedAt,
              !Calendar.current.isDate(savedAt, inSameDayAs: now()) else { return }
        lastSavedAt = now()
        guard let backup = TabBackup(savedAt: savedAt, tabs: saved.tabs) else { return }
        tabBackupWriter.enqueue { [weak self] in
            do { try tabBackups.save(backup) }
            catch {
                Task { @MainActor in self?.persistenceNotice = "Earlier tabs could not be saved: \(error.localizedDescription)" }
            }
        }
        tabBackupRevision += 1
    }

    /// The tabs open at the end of each of the last days Oriv was used, newest first.
    public func earlierTabs() async -> [TabBackup] {
        guard let tabBackups else { return [] }
        return await withCheckedContinuation { continuation in
            tabBackupWriter.enqueue { continuation.resume(returning: tabBackups.load()) }
        }
    }

    /// Opens the pages that aren't open already, in the order they were in and without loading
    /// them. The tab on screen stays there.
    public func reopenEarlierTabs(_ records: [TabRecord]) {
        var open = Set(tabs.filter { !$0.isPrivate }.compactMap(\.url?.pageAddress))
        let opened = records.filter { $0.url.map { open.insert($0.pageAddress).inserted } == true }.map { closed in
            var record = closed; record.id = UUID()
            return makeTab(record: record)
        }
        guard !opened.isEmpty else { return }
        tabs += opened
        scheduleSave()
    }

    /// Shows an earlier page: its tab if it's still open, a new one if not.
    public func openEarlierTab(_ record: TabRecord) {
        guard let url = record.url else { return }
        if let tab = tabs.first(where: { !$0.isPrivate && $0.url?.pageAddress == url.pageAddress }) { selectTab(tab.id) }
        else { addTab(url: url) }
    }

    /// Erasing waits for the files, as clearing history does.
    private func eraseEarlierTabs(_ erase: @escaping @Sendable (TabBackupStore) throws -> Void) {
        guard let tabBackups else { return }
        // A day not kept yet is kept first, so it's erased with the others.
        keepTabsOfEarlierDay()
        do { try tabBackupWriter.writeAndWait { try erase(tabBackups) } }
        catch { persistenceNotice = "Earlier tabs could not be erased: \(error.localizedDescription)" }
        tabBackupRevision += 1
    }

    public func flushPersistence() {
        do { try writer?.flush() }
        catch { lastQueuedSnapshot = nil; persistenceNotice = "Your session could not be saved: \(error.localizedDescription)" }
        completeWrites()
        try? tabBackupWriter.flush()
    }

    /// Save the receipt atomically with the new regular tab, before activating its WebView.
    /// If the replica tombstone write fails, recovery observes this receipt and never opens a duplicate,
    /// even if the user has since closed the delivered tab or disabled session restoration.
    /// Without `select` the tab stays asleep at the end of the list.
    @discardableResult public func applyOpenRequest(_ request: ContinuityOpenRequest, select: Bool = true) throws -> Bool {
        _ = try request.validated()
        guard canPersist, !isExternalPrivate else { throw ContinuityError.invalidData }
        guard !appliedOpenRequests.contains(request.id) else { return false }
        let previousSelection = selectedTabID
        // Request bodies are untrusted. Even a request UUID colliding with an existing tab
        // must append a distinct tab, never create duplicate identities or replace that page.
        let tabID = tabs.contains { $0.id == request.id } ? UUID() : request.id
        let tab = makeTab(record: TabRecord(id: tabID, title: request.title, url: request.url))
        tabs.append(tab); appliedOpenRequests.insert(request.id)
        if select { selectedTabID = tab.id }
        do {
            let snapshot = snapshot()
            try writer?.saveAndWait(snapshot)
            if store != nil { completeWrites(); lastSavedSnapshot = snapshot; lastQueuedSnapshot = snapshot }
        } catch {
            tabs.removeAll { $0 === tab }; appliedOpenRequests.remove(request.id); selectedTabID = previousSelection
            tab.close(); throw error
        }
        if select, isProfileActive { tab.activate() }
        return true
    }

    /// Never replaces local tabs, website state or edited forms when receiving cloud changes.
    public func applyContinuity(bookmarks: [Bookmark], history: [HistoryEntry],
                                removedIDs: Set<UUID> = [],
                                clearRanges: [ClosedRange<Date>] = [],
                                siteDeletions: Set<SiteHistoryDeletion> = [],
                                journal: UUID? = nil) throws {
        guard canPersist, let historyStore else { throw ContinuityError.invalidData }
        // Data bookmarks are local documents and are outside the continuity URL policy.
        let bookmarks = bookmarks + self.bookmarks.filter { AddressResolver.isDataURL($0.url) }
        let history = history.filter { historyAllows($0.url) && !mayHaveErased($0) }
        let removedIDs = removedIDs.subtracting(appliedHistoryRemovals)
        let clearRanges = Set(clearRanges).subtracting(appliedHistoryClears)
        let siteDeletions = siteDeletions.subtracting(appliedSiteHistoryDeletions)
        // Goes into the file with the next save, here or later, so with any change made after this one.
        let oldJournal = appliedJournal
        if let journal { appliedJournal = journal }
        guard self.bookmarks != bookmarks || sharedHistory != history || !removedIDs.isEmpty || !clearRanges.isEmpty || !siteDeletions.isEmpty else { return }
        let oldBookmarks = self.bookmarks
        self.bookmarks = bookmarks
        let current = snapshot()
        do {
            try historyStore.applyShared(history, removedIDs: removedIDs, clearRanges: Array(clearRanges), siteDeletions: siteDeletions) {
                try writer?.saveAndWait(current, discardPrevious: true)
            }
            appliedHistoryRemovals.formUnion(removedIDs)
            appliedHistoryClears.formUnion(clearRanges)
            appliedSiteHistoryDeletions.formUnion(siteDeletions)
            if !siteDeletions.isEmpty { forgottenSiteRevision += 1 }
            if !clearRanges.isEmpty {
                livePages.forEach { $0.cancelPendingHistory() }; previewVisits = []
                Task { await siteIcons.clearRegular() }
            }
            refreshSharedHistory()
            historyRevision += 1
            if !removedIDs.isEmpty || !clearRanges.isEmpty || !siteDeletions.isEmpty { historyRemovals += 1 }
            if store != nil { completeWrites(); keepTabsOfEarlierDay(); lastSavedSnapshot = current; lastQueuedSnapshot = current; lastSavedAt = now() }
        } catch { self.bookmarks = oldBookmarks; appliedJournal = oldJournal; throw error }
    }

    private func scheduleSave(notifyContinuity: Bool = true) {
        if notifyContinuity { onContinuitySnapshotChange?() }
        saveDelay.schedule()
    }

    private func makeTab(record: TabRecord = TabRecord(), isPrivate: Bool = false,
                         configuration: WKWebViewConfiguration? = nil, openerStore: WKWebsiteDataStore? = nil) -> BrowserTab {
        let isPrivate = isPrivate || isExternalPrivate
        let dataStore: WKWebsiteDataStore
        if let openerStore { dataStore = openerStore }
        else if !isPrivate { dataStore = regularDataStore }
        else if settings.privateTabIsolation.isEnabled { dataStore = .nonPersistent() }
        else {
            let shared = privateDataStore ?? .nonPersistent()
            privateDataStore = shared
            dataStore = shared
        }
        configuration?.websiteDataStore = dataStore
        let tab = BrowserTab(record: record, isPrivate: isPrivate, configuration: configuration,
                             dataStore: dataStore, adBlocker: adBlocker, settings: settings)
        #if os(macOS)
        tab.createWebView = { [weak self] configuration in
            self?.extensions?.prepare(configuration, isPrivate: isPrivate)
            return self?.makeWebView?(configuration) ?? WKWebView(frame: .zero, configuration: configuration)
        }
        if !isPrivate { tab.needsNewView = { [weak self] view, url in self?.extensions?.needsNewView(view, at: url) == true } }
        #endif
        tab.snapshotCache = tabSnapshots
        tab.setProfileActive(isProfileActive)
        tab.onChange = { [weak self, weak tab] in
            guard let tab, !tab.isPrivate else { return }
            self?.scheduleSave()
            #if os(macOS)
            self?.extensions?.changed(tab)
            #endif
        }
        tab.onLaterTitle = { [weak self, weak tab] in
            guard let tab, !tab.isPrivate else { return }
            self?.titleDelay.schedule()
            #if os(macOS)
            self?.extensions?.changed(tab)
            #endif
        }
        #if os(macOS) && ORIV_BENCH
        let recordVisits = !isPrivate && !BenchmarkOptions.disabled.contains("history")
        #else
        let recordVisits = !isPrivate
        #endif
        if recordVisits {
            tab.recordHistoryVisit = { [weak self, weak tab] entry, shared in
                if let self, self.isPreview(tab) { self.previewVisits.append((entry, shared)); return }
                guard let self, !self.isShutDown, self.historyAllows(entry.url),
                      self.forgettingSite?.contains(entry.url) != true,
                      let historyStore = self.historyStore else { return }
                let retitled = self.flushLaterTitles()
                defer { if shared || retitled { self.onContinuitySnapshotChange?() } }
                do {
                    try historyStore.record(entry, shared: shared)
                    self.historyRevision += 1
                    if shared { self.refreshSharedHistory() }
                } catch { self.persistenceNotice = error.localizedDescription }
            }
            tab.discardHistoryVisit = { [weak self, weak tab] id in
                if let self, self.isPreview(tab) { self.previewVisits.removeAll { $0.entry.id == id }; return }
                self?.removeVisit(id, isErased: false)
            }
            var titledVisit: UUID?
            tab.correctHistoryTitle = { [weak self, weak tab] id, url, title in
                if let self, self.isPreview(tab) {
                    if let index = self.previewVisits.firstIndex(where: { $0.entry.id == id }) { self.previewVisits[index].entry.title = title }
                    return
                }
                guard let self, !self.isShutDown, self.historyStore != nil else { return }
                self.laterTitles[id] = (url, title)
                self.laterTitlesWritten = false
                // The first title belongs to the visit, which usually starts without one.
                guard titledVisit != id else { self.titleDelay.schedule(); return }
                titledVisit = id
                if self.flushLaterTitles() { self.onContinuitySnapshotChange?() }
            }
        }
        tab.onDocumentReady = { [weak self, weak tab] url in
            Task { @MainActor [weak self, weak tab] in
                guard let self, !self.isShutDown, self.isRunning(tab), !self.isPreview(tab), let isPrivate = tab?.isPrivate else { return }
                await self.siteIcons.load(url, isPrivate: isPrivate)
            }
        }
        tab.onDocumentPainted = { [weak self, weak tab] url in
            Task { @MainActor [weak self, weak tab] in
                guard let self, !self.isShutDown, self.isRunning(tab), !self.isPreview(tab), let isPrivate = tab?.isPrivate else { return }
                await self.siteIcons.loadEarly(url, isPrivate: isPrivate)
            }
        }
        tab.onWebViewCreated = { [weak self, weak tab] view in
            guard let tab else { return }
            self?.releasePrewarmWebView()
            self?.configureWebView?(view, tab)
        }
        tab.onDownload = { [weak self, weak tab] download in
            guard let self else { return }
            self.downloadOrigin = tab
            self.handleDownload?(download)
            self.downloadOrigin = nil
            // A link that turned out to be a file leaves nothing to preview.
            guard let tab, !tab.hasRenderedContent else { return }
            if self.isPreview(tab) { self.closePreview() }
            // The full window shows the download.
            else if self.isWindowPage(tab) { self.bringWindowPageForward?(tab) }
        }
        tab.onExternalURL = { [weak self, weak tab] url in
            guard let tab else { return }
            #if os(macOS)
            guard !tab.refusesForAgent else { return }
            #endif
            self?.handleExternalURL?(url, tab)
        }
        tab.onOpenLink = { [weak self, weak tab] url, select in
            guard let self, let tab else { return }
            if self.isWindowPage(tab) { self.openFromWindowPage?(url, tab, select, tab.isPrivate); return }
            let source = self.isPreview(tab) ? self.tabs.first { $0.id == self.linkPreview?.opener } : tab
            self.addTab(url: url, isPrivate: tab.isPrivate, select: select, from: source)
        }
        tab.onPreviewLink = { [weak self, weak tab] url in
            guard let self, self.previewsLinks, let tab else { return false }
            // One preview at a time: from inside it, or a small window, a link opens in place.
            if self.isPreview(tab) || self.isWindowPage(tab) { tab.webView.load(URLRequest(url: url)); return true }
            return self.openPreview(url, from: tab) != nil
        }
        tab.staysInPlace = { [weak self, weak tab] in self?.isPreview(tab) == true || self?.isWindowPage(tab) == true }
        return tab
    }
}

public enum TabSwipeTarget: Equatable, Sendable {
    case tab(UUID), newTab, boundary
}

/// Why closing tabs asks first: something would be lost that the person can't get back.
public indirect enum CloseRisk: Equatable, Sendable {
    /// Titles of the pages holding text the person typed and hasn't sent.
    case unsentText(pages: [String])
    /// Private tabs can't be reopened. One at a time closes without asking, like a regular tab.
    case privatePages(Int)
    /// More regular tabs than Recently Closed keeps.
    case beyondRecentlyClosed(Int)
    /// Private downloads stop when the last private tab closes, whatever else closing would lose.
    case privateDownloads(and: CloseRisk?)

    public var title: String {
        switch self {
        case .unsentText(let pages): pages.count == 1 ? "Close a page with unsent text?" : "Close pages with unsent text?"
        case .privatePages(let count): "Close \(count) private tabs?"
        case .beyondRecentlyClosed(let count): "Close \(count) tabs?"
        case .privateDownloads(let other): other?.title ?? "Close your last private tab?"
        }
    }
    public var message: String {
        switch self {
        case .unsentText(let pages):
            pages.count == 1 ? "You typed text on \(pages[0]) that hasn’t been sent. Closing the tab may lose it."
                : "You typed text on \(pages.count) pages that hasn’t been sent. Closing the tabs may lose it."
        case .privatePages: "Private tabs can’t be reopened from History or Recently Closed."
        case .beyondRecentlyClosed: "Recently Closed keeps the last \(BrowserSession.recentlyClosedLimit) tabs, so some of these can’t be reopened."
        case .privateDownloads(let other): [other?.message, "Private downloads that haven’t finished will stop."].compactMap(\.self).joined(separator: " ")
        }
    }
}
