import BrowserCore
import Foundation
import Observation
import WebKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor @Observable
public final class BrowserTab: NSObject, Identifiable, WKNavigationDelegate {
    public let id: UUID
    public let isPrivate: Bool
    /// Only the live tab owns this notice. Keeping the page private clears it.
    public struct PrivateLink {
        public var sourceName: String?
        public var destination: UUID
    }
    public var privateLink: PrivateLink?
    public private(set) var documentRevision = 0
    /// What the document on screen was loaded with, and from where. Kept here rather than by the
    /// screen that shows it, which comes and goes.
    private(set) var loadedProtections: (url: URL?, protections: SiteProtections)?
    @ObservationIgnored private var pendingProtections: (url: URL?, protections: SiteProtections)?
    public private(set) var isResettingSiteData = false
    @ObservationIgnored private var skipHistoryOnActivation = false
    @ObservationIgnored private var isReloadingForgottenSite = false
    public private(set) var title: String
    public private(set) var url: URL?
    public private(set) var content: TabContent
    public private(set) var isLoading = false
    public private(set) var progress = 0.0
    public private(set) var canGoBack = false
    public private(set) var canGoForward = false
    public private(set) var errorMessage: String?
    /// Develop overrides for this tab only. They last until the tab closes and are never saved or synced.
    public private(set) var allowsJavaScript = true
    public private(set) var userAgent = DeveloperUserAgent.standard
    /// Asks sites for their desktop layout, as iPhone Safari's Request Desktop Website does.
    public private(set) var prefersDesktopSite = false
    private static let refusedAddressMessage = "Oriv couldn't open this address."
    public static let opensAppMessage = "This address opens another app instead of a page. Try again to be asked once more."
    @ObservationIgnored private var requestedNavigation: (navigation: WKNavigation, url: URL)?
    @ObservationIgnored private var failedAddress: URL?
    public private(set) var hasLoaded = false
    public private(set) var isRestoringWebView = false {
        didSet { if !isRestoringWebView { notifyDocumentReady() } }
    }
    /// The committed document has painted, or completed as an empty document.
    /// Attachment still requires a native rendering barrier before revealing it.
    public private(set) var hasRenderedContent = false
    /// The native host owns this weak presentation marker until its destination
    /// cover is gone. Optional document work must not compete with that handoff.
    /// Set when this page moves, already painted, from one place on screen to another. The host
    /// that receives it clears this and shows no cover.
    @ObservationIgnored public var arrivesPainted = false
    public weak var switchPresentation: AnyObject? {
        didSet { if switchPresentation == nil { notifyDocumentReady() } }
    }
    public private(set) var lastPageBackground: ChromeColor?
    public var switchSnapshot: TabSnapshotCache.Snapshot? { snapshotCache?.snapshot(for: id) }
    @ObservationIgnored var snapshotCache: TabSnapshotCache?
    @ObservationIgnored private var snapshotGeneration = 0
    @ObservationIgnored private var expectedPaintDocument: Double?
    @ObservationIgnored private var paintedDocuments: Set<Double> = []
    public private(set) var isPinned: Bool
    public private(set) var pageZoom: Double = 1
    @ObservationIgnored private var temporaryZoom: (url: URL?, zoom: Double)?
    /// Open while the person is choosing parts of this page to hide.
    public private(set) var itemPicker: PageItemPicker?
    /// Set while this page is being translated or shown in another language.
    public private(set) var translator: PageTranslator?
    /// The language this page is in, when it's one the person doesn't read and Oriv can translate.
    public private(set) var foreignLanguage: Locale.Language?
    /// The site being read in translation. Its other pages are translated too, until the original is asked for.
    @ObservationIgnored private var translationSite: String?
    @ObservationIgnored private var keepsTranslationBar = true
    @ObservationIgnored private var checkedLanguageRevision = -1
    @ObservationIgnored var makeTranslate: PageTranslator.MakeTranslate?
    /// Open while the person is reading a summary of this page.
    public private(set) var summary: PageSummary?
    @ObservationIgnored var summaryModel = SummaryModel.apple
    /// This view has shown a page with hidden items, so a page it returns to may need them changed.
    @ObservationIgnored private var hasHiddenItems = false
    public private(set) var findResult: Bool?
    /// How many matches the last search found and which one is current (from 0), on Mac.
    /// Nil when unknown: WebKit's public find, used on iPhone, reports neither.
    public private(set) var findMatchCount: Int?
    public private(set) var findMatchIndex: Int?
    /// The last query WebKit matched. WebKit marks a match by selecting it in the page.
    @ObservationIgnored private var findMatchText: String?
    #if os(macOS)
    /// The search being shown, so a late result for an older one is ignored.
    @ObservationIgnored private var findQuery: (text: String, caseSensitive: Bool)?
    @ObservationIgnored private lazy var findDelegate: PageFind.Delegate = {
        let delegate = PageFind.Delegate()
        delegate.onResult = { [weak self] text, count, index in self?.finishFind(text, count: count, index: index) }
        return delegate
    }()
    #endif
    public private(set) var mediaSuspended = false
    @ObservationIgnored private weak var viewWithSuspendedMedia: WKWebView?
    /// Mac sidebar metadata, updated by media events without a row polling loop.
    public private(set) var isPlayingAudio = false
    #if os(macOS)
    /// Whether to show the speaker: on with sound, and for a moment after it stops, so it doesn't
    /// blink between songs or sentences.
    public private(set) var showsAudio = false
    @ObservationIgnored private var audioHold: Task<Void, Never>?
    @ObservationIgnored var audioHoldTime: Duration = .seconds(2)
    public private(set) var isAudioMuted = false
    /// The AI agent that may read this tab now, if any.
    public private(set) var agent: Agent?
    public struct Agent: Equatable, Sendable {
        public let name: String
        /// Whether the agent opened the tab. Otherwise the person let it read one of theirs.
        public let opened: Bool
        public init(name: String, opened: Bool) { self.name = name; self.opened = opened }
    }
    /// Where the agent may go. Checked on every step of a load it started, redirects included.
    @ObservationIgnored private var agentAllows: ((URL) -> Bool)?
    /// The agent, not the person, chose the page being loaded or shown.
    @ObservationIgnored private var agentLead = AgentLead.none
    private enum AgentLead { case none, loading, shown }
    /// Whether nobody but the agent has used the tab since the agent last loaded a page in it.
    public var agentLeads: Bool { agentLead != .none }
    /// A tab the person let an agent read went to another site.
    @ObservationIgnored private var agentLeft: (() -> Void)?
    /// Why the agent's last load stopped short.
    @ObservationIgnored public private(set) var agentStop: AgentStop?
    public enum AgentStop: Equatable, Sendable { case otherSite(URL), download }
    /// The number the next control read in this tab gets.
    @ObservationIgnored private var nextAgentNumber = 1
    /// The link under the pointer, for the address shown at the foot of the page.
    public private(set) var hoveredLink: HoveredLink?
    public struct HoveredLink: Equatable, Sendable {
        public enum Edge: Sendable { case left, right }
        public let text: URLDisplay.LinkText
        /// The bottom corner the pointer is in, where the address would cover the link.
        public let occupied: Edge?
    }
    public func hoverLink(_ url: URL?, occupied: HoveredLink.Edge? = nil) {
        let link = isClosed ? nil : url.flatMap(URLDisplay.linkText).map { HoveredLink(text: $0, occupied: occupied) }
        if hoveredLink != link { hoveredLink = link }
    }
    @ObservationIgnored private var audibleFrames: Set<String> = []
    @ObservationIgnored private var presentingFrames: Set<String> = []
    @ObservationIgnored private var muteRevision = 0
    @ObservationIgnored fileprivate let audioChannel = UUID().uuidString
    @ObservationIgnored private var mediaFrames: [String: WKFrameInfo] = [:]
    #endif
    public private(set) var isProfileActive = true
    public private(set) var isCapturingCamera = false
    public private(set) var isCapturingMicrophone = false
    public private(set) var hasOnlySecureContent = false
    /// True while the page holds text the person typed and hasn't sent; see `editedTextScript`.
    public private(set) var hasEditedFields = false
    @ObservationIgnored private var editedFrames: Set<String> = []
    public private(set) var hasRequestedDisplayCapture = false
    public private(set) var httpWarningURL: URL?
    private struct HTTPUpgradeAttempt {
        let url:URL
        var navigation:WKNavigation?
    }
    @ObservationIgnored private var pendingHTTPUpgrade: HTTPUpgradeAttempt?
    @ObservationIgnored private var pendingCleanedURL: URL?
    public var cleanedURL: URL? { url.map(URLCleaner.clean) }

    @ObservationIgnored public var onChange: (() -> Void)?
    /// Called instead of `onChange` when an open page that already had a title only changed it.
    @ObservationIgnored var onLaterTitle: (() -> Void)?
    @ObservationIgnored private var titledPage: (document: Int, url: URL?)?
    @ObservationIgnored var recordHistoryVisit: ((HistoryEntry, Bool) -> Void)?
    @ObservationIgnored var correctHistoryTitle: ((UUID, URL, String) -> Void)?
    @ObservationIgnored var discardHistoryVisit: ((UUID) -> Void)?
    @ObservationIgnored var onDocumentReady: ((URL) -> Void)?
    /// The page has drawn but may still be loading.
    @ObservationIgnored var onDocumentPainted: ((URL) -> Void)?
    @ObservationIgnored private var finishedDocumentRevision: Int?
    @ObservationIgnored private var committedDocumentRevision: Int?
    @ObservationIgnored public var onWebViewDiscarded: (() -> Void)?
    @ObservationIgnored public var onWebViewCreated: ((WKWebView) -> Void)?
    @ObservationIgnored public var onDownload: ((WKDownload) -> Void)?
    /// A link for another app, or for Oriv Passwords when it sets up verification codes.
    @ObservationIgnored public var onExternalURL: ((URL) -> Void)?
    /// Whether the page may still ask to open another app. What the person does allows one question: loading a
    /// page, so a sign-in can return to its app, or a click. Asking uses it up, and a page can't renew it itself.
    @ObservationIgnored private var mayAskForApp = false
    /// The site whose page last asked to open another app.
    @ObservationIgnored public private(set) var appLinkSite: URL?
    /// The last address this tab was let through to, which can be one that redirects to an app.
    @ObservationIgnored private var lastAllowedAddress: URL?
    #if os(iOS)
    @ObservationIgnored private var lastTap: TimeInterval?
    /// The person tapped the page. iOS doesn't tell a tapped link from one the page's own script clicked.
    public func personTapped() { lastTap = recoveryClock(); personActed() }
    #endif
    @ObservationIgnored public var onOpenLink: ((URL, Bool) -> Void)?
    /// Shows a Shift-clicked link over this page. Returns false to let WebKit handle the click.
    @ObservationIgnored public var onPreviewLink: ((URL) -> Bool)?
    /// Whether a clicked link meant for a new window opens here instead, as in a preview.
    @ObservationIgnored var staysInPlace: (() -> Bool)?
    @ObservationIgnored public var onAuthentication: ((URLAuthenticationChallenge, @escaping @MainActor @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) -> Void)?
    @ObservationIgnored var discardTimeout:Duration = .seconds(8)
    /// When this page last refused an idle discard because it holds media. Each attempt sends IPC
    /// that wakes its WebContent process, which WebKit suspends 8 minutes after hide, and a woken
    /// page left Oriv's display link running until the next attempt (3 December 2026 benchmarks).
    @ObservationIgnored private var discardRefusedAt: TimeInterval?
    @ObservationIgnored var lastSelectedTime = ProcessInfo.processInfo.systemUptime
    /// Whether this tab has been selected since it was created or restored.
    @ObservationIgnored var wasSelected = false
    /// When the tab was last selected or left, by the wall clock, so idle time survives relaunch.
    @ObservationIgnored public internal(set) var lastActiveAt = Date()
    /// The platform download owner includes active and resumable downloads.
    @ObservationIgnored public var hasActiveDownloads: (() -> Bool)? {
        didSet {
            #if os(macOS)
            updateInactiveScheduling()
            #endif
        }
    }
    @ObservationIgnored private var didStartDownload = false
    @ObservationIgnored private var savedInteractionState: Any?
    @ObservationIgnored private var savedViewSize: CGSize?
    @ObservationIgnored private var savedScrollOffset: CGPoint?
    @ObservationIgnored private var applyingRestoration = false
    @ObservationIgnored private var backingWebView: WKWebView?
    #if os(macOS)
    @ObservationIgnored public private(set) lazy var passwordFields = PasswordFieldFocus { [weak self] in
        self?.backingWebView === $0
    }
    #endif
    @ObservationIgnored public private(set) lazy var passwordForms = PasswordForms(tab: self) { [weak self] in
        self?.backingWebView === $0
    }
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var configuration: WKWebViewConfiguration?
    /// Where a tab whose page hasn't been needed yet will keep its website data.
    @ObservationIgnored private var unusedDataStore: WKWebsiteDataStore?
    var websiteDataStore: WKWebsiteDataStore? { configuration?.websiteDataStore ?? unusedDataStore }
    #if DEBUG
    /// Web configurations made so far, for tests.
    static var configurationCount = 0
    #endif
    @ObservationIgnored let adBlocker: AdBlocker?
    @ObservationIgnored let settings: BrowserSettings?
    public internal(set) var cookieBannerResult: String?

    func allowsCookieRejection(on url: URL?) -> Bool {
        !isClosed && settings?.privacy.cookieBannerMode == .reject &&
            settings?.privacy.isEnabled(.cookieBanners, for: url, isPrivate: isPrivate) == true
    }
    @ObservationIgnored private var policyGeneration = 0
    @ObservationIgnored private var isClosed = false
    @ObservationIgnored private var historyDocumentURL: URL?
    @ObservationIgnored private var activeHistoryVisit: HistoryEntry?
    @ObservationIgnored private var historyCandidate: Task<Void, Never>?
    @ObservationIgnored private var historyCandidateURL: URL?
    @ObservationIgnored private var historyResponseAllowed = true
    @ObservationIgnored private var historyNavigation: WKNavigation?
    @ObservationIgnored private var typedNavigation: WKNavigation?
    @ObservationIgnored private var typedURL: URL?
    @ObservationIgnored private var isSelected = false
    @ObservationIgnored private var contentProcessTerminated = false
    @ObservationIgnored private var pendingNavigationMethod: String?
    @ObservationIgnored private var committedNavigationMethod: String?
    @ObservationIgnored private var pendingNavigationHasBody = false
    @ObservationIgnored private var committedNavigationHasBody = false
    @ObservationIgnored private var lastAutomaticReload: TimeInterval?
    // Internal seams exercise real delegate paths without killing a WebKit process or replaying a form.
    @ObservationIgnored var recoveryClock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    @ObservationIgnored var createWebView: (WKWebViewConfiguration) -> WKWebView = { WKWebView(frame: .zero, configuration: $0) }
    #if DEBUG
    @ObservationIgnored var onScrollRestorationCheck: ((CGPoint, CGPoint, CGPoint?, Int) -> Void)?
    #endif

    public init(record: TabRecord = TabRecord(), isPrivate: Bool = false,
                configuration: WKWebViewConfiguration? = nil, dataStore: WKWebsiteDataStore = .default(),
                adBlocker: AdBlocker? = nil, settings: BrowserSettings? = nil) {
        id = record.id
        title = record.title
        url = record.url
        content = configuration != nil ? .web : record.content
        isPinned = record.isPinned && !isPrivate
        self.isPrivate = isPrivate
        self.settings = settings
        pageZoom = settings?.zoom(for: record.url, isPrivate: isPrivate) ?? settings?.defaultZoom ?? 1
        #if os(macOS) && ORIV_BENCH
        self.adBlocker = BenchmarkOptions.disabled.contains("content-blocker") ? nil : adBlocker
        #else
        self.adBlocker = adBlocker
        #endif
        if configuration == nil { unusedDataStore = isPrivate && dataStore.isPersistent ? .nonPersistent() : dataStore }
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(developerToolsChanged),
                                               name: DeveloperTools.didChange, object: developerTools)
        // WebKit shows a page's own window with exactly the configuration it supplied, at once.
        if let configuration { prepare(configuration) }
    }

    /// Most restored tabs stay asleep, so a tab sets up its scripts and handlers with its first page.
    private func readyConfiguration() -> WKWebViewConfiguration? {
        if let configuration { return configuration }
        guard !isClosed, let unusedDataStore else { return nil }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = unusedDataStore
        prepare(configuration)
        return configuration
    }

    private func prepare(_ configuration: WKWebViewConfiguration) {
        #if DEBUG
        Self.configurationCount += 1
        #endif
        self.configuration = configuration
        unusedDataStore = nil
        // WebKit popups can share their opener's controller. Give each tab its
        // own filtering state so a site's exception cannot disable another tab.
        // Oriv installs its own adapters after creation; preserve supplied scripts.
        let contentController = WKUserContentController()
        configuration.userContentController.userScripts.forEach { contentController.addUserScript($0) }
        configuration.userContentController = contentController
        BrowserWebConfiguration.apply(to: configuration)
        #if os(macOS)
        passwordFields.install(in: contentController)
        #endif
        if PasswordForms.isEnabled { passwordForms.install(in: contentController, isPrivate: isPrivate) }
        contentController.addScriptMessageHandler(CookieConsent(tab: self), contentWorld: CookieConsent.world, name: CookieConsent.handler)
        let world = WKContentWorld.world(name: "OrivTabState")
        #if os(macOS) && ORIV_BENCH
        let installPaint = !BenchmarkOptions.disabled.contains("tab-paint")
        let installEditTracker = !BenchmarkOptions.disabled.contains("edit-tracker")
        BenchmarkOptions.noteScript("tab-paint", source: Self.paintScript)
        #else
        let installPaint = true
        let installEditTracker = true
        #endif
        if installPaint {
            contentController.add(TabPaintHandler(tab: self), contentWorld: world, name: "tabPaint")
            if !contentController.userScripts.contains(where: { $0.source == Self.paintScript }) {
                contentController.addUserScript(WKUserScript(source: Self.paintScript, injectionTime: .atDocumentStart,
                    forMainFrameOnly: true, in: world))
            }
        }
        let editedFieldScript = WKUserScript(source: Self.editedTextScript, injectionTime: .atDocumentStart,
                                             forMainFrameOnly: false, in: world)
        if installEditTracker {
            contentController.add(EditedFieldHandler(tab: self), contentWorld: world, name: "editedField")
            if !contentController.userScripts.contains(where: { $0.source == editedFieldScript.source }) {
                contentController.addUserScript(editedFieldScript)
            }
        }
        #if os(macOS)
        #if ORIV_BENCH
        let installAudio = !BenchmarkOptions.disabled.contains("tab-audio")
        let installDisplayCapture = !BenchmarkOptions.disabled.contains("display-capture")
        BenchmarkOptions.noteScript("edit-tracker", source: editedFieldScript.source)
        #else
        let installAudio = true
        let installDisplayCapture = true
        #endif
        if installAudio {
            contentController.add(TabAudioHandler(tab: self), contentWorld: .page, name: "tabAudio")
            installTabAudioScript(in: contentController)
        }
        // Public WebKit has no display-capture state property. Conservatively
        // protect a document for its entire lifetime after any display request,
        // including a pending/denied request. Read no stream or page contents.
        let displayCaptureScript = WKUserScript(source: """
            (() => {
                const protect = () => {
                    try { window.webkit.messageHandlers.displayCaptureRequested.postMessage(true); } catch {}
                };
                try {
                    const proto = window.MediaDevices?.prototype;
                    const original = proto?.getDisplayMedia;
                    if (!original) return;
                    const wrapped = new Proxy(original, { apply(target, receiver, args) {
                        protect(); return Reflect.apply(target, receiver, args);
                    }});
                    proto.getDisplayMedia = wrapped;
                    if (proto.getDisplayMedia !== wrapped) protect();
                } catch { protect(); }
            })();
            """, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        #if ORIV_BENCH
        BenchmarkOptions.noteScript("display-capture", source: displayCaptureScript.source)
        #endif
        if installDisplayCapture {
            contentController.add(DisplayCaptureHandler(tab: self), contentWorld: .page, name: "displayCaptureRequested")
            if !contentController.userScripts.contains(where: { $0.source == displayCaptureScript.source }) {
                contentController.addUserScript(displayCaptureScript)
            }
        }
        #endif
    }

    /// Whether its address brings an open page back. What a site answered to a sent form can't be asked for again.
    var reopensFromAddress: Bool {
        backingWebView == nil || !pendingNavigationHasBody && !committedNavigationHasBody
            && [pendingNavigationMethod, committedNavigationMethod].allSatisfy { ($0 ?? "GET") == "GET" }
    }
    public var record: TabRecord {
        let restorableURL = url.flatMap { url -> URL? in
            #if os(macOS)
            if CrashReport.containsDraft(url) { return nil }
            #endif
            return AddressResolver.isWebURL(url) ? url : nil
        }
        return TabRecord(id: id, title: restorableURL == nil ? "New tab" : title,
                         url: restorableURL, isPinned: isPinned,
                         content: restorableURL == nil ? .home : .web)
    }
    public var displayTitle: String {
        // Presentation only: the legacy stored home title remains unchanged in record.
        if url == nil && (title.isEmpty || title == "New tab") { return "New Tab" }
        return title.isEmpty ? (url.flatMap(URLDisplay.site) ?? "New Tab") : (titleCount?.title ?? title)
    }
    /// The unread count in the page's title, for an open page. A sleeping tab's would be stale.
    public var unreadCount: TitleCount? { isInstantiated ? titleCount : nil }
    private var titleCount: TitleCount? { TitleCount(title, host: url?.host, isKnown: countedHost != nil && countedHost == url?.host) }
    /// The host whose page changed only the number in its title, so that number is a count.
    private var countedHost: String?
    public var hostname: String { url?.host ?? (isPrivate ? "Private browsing" : "Start page") }

    public var isSecure: Bool { url?.scheme == "https" && hasOnlySecureContent && !isLoading && errorMessage == nil }
    public var isInstantiated: Bool { backingWebView != nil }
    /// Turns Oriv Passwords' form script on or off for pages this tab loads from now on.
    public func updatePasswordForms() {
        guard !isClosed, let controller = configuration?.userContentController else { return }
        if PasswordForms.isEnabled { passwordForms.install(in: controller, isPrivate: isPrivate) }
        else { passwordForms.uninstall(from: controller) }
    }
    /// The live web view, without creating one for a discarded tab.
    public var webViewIfLoaded: WKWebView? { isClosed ? nil : backingWebView }

    /// The device's developer settings: the session's, or the shared ones for a tab without settings.
    var developerTools: DeveloperTools { settings?.developerTools ?? .shared }

    /// Applies a change to Allow Web Inspector to this tab's open page, so turning it off
    /// stops new inspection of pages already open, not only of tabs opened next.
    @objc private func developerToolsChanged() {
        backingWebView?.isInspectable = developerTools.allowsInspection(isPrivate: isPrivate)
        #if os(macOS)
        if let backingWebView { applyWebInspectorAccess(to: backingWebView) }
        #endif
    }

    /// Turns page scripts on or off for this tab and reloads it. Oriv's own isolated scripts keep running.
    public func setAllowsJavaScript(_ allowed: Bool) {
        guard allowsJavaScript != allowed else { return }
        allowsJavaScript = allowed
        reloadAfterDeveloperChange()
    }

    public func setUserAgent(_ agent: DeveloperUserAgent) {
        guard userAgent != agent else { return }
        userAgent = agent
        backingWebView?.customUserAgent = agent.value
        reloadAfterDeveloperChange()
    }

    public func setPrefersDesktopSite(_ desktop: Bool) {
        guard prefersDesktopSite != desktop else { return }
        prefersDesktopSite = desktop
        reloadAfterDeveloperChange()
    }

    private func reloadAfterDeveloperChange() {
        guard url != nil, backingWebView != nil else { return }
        reloadFromOrigin()
    }

    public var webView: WKWebView {
        if let backingWebView { return backingWebView }
        guard let configuration = readyConfiguration() else {
            // A view request during UI teardown cannot recreate the closed tab.
            let empty = WKWebViewConfiguration()
            empty.websiteDataStore = .nonPersistent()
            return WKWebView(frame: .zero, configuration: empty)
        }
        // A popup can execute in its initial about:blank document before a
        // navigation callback. Install the opener session's prepared protection now.
        adBlocker?.applyPrepared(to: configuration.userContentController, url: url, isPrivate: isPrivate)
        prepareHiddenItems(for: url, on: configuration.userContentController)
        let view = createWebView(configuration)
        hasRenderedContent = false
        if let size = savedViewSize { view.frame = CGRect(origin:.zero,size:size); savedViewSize = nil }
        view.pageZoom = pageZoom
        view.navigationDelegate = self
        view.allowsBackForwardNavigationGestures = true
        #if os(iOS)
        view.isFindInteractionEnabled = true
        let refresh = UIRefreshControl()
        refresh.addTarget(self, action: #selector(pullToRefresh), for: .valueChanged)
        view.scrollView.refreshControl = refresh
        view.scrollView.alwaysBounceVertical = true
        #endif
        view.isInspectable = developerTools.allowsInspection(isPrivate: isPrivate)
        view.customUserAgent = userAgent.value
        #if os(macOS)
        applyWebInspectorAccess(to: view)
        passwordFields.reset()
        #endif
        passwordForms.reset()
        backingWebView = view
        installObservations(on: view)
        WebContentProcesses.shared.track(self)
        onWebViewCreated?(view)
        applySiteSettings()
        updateMediaSuspension()
        if let state = savedInteractionState {
            savedInteractionState = nil; hasLoaded = true; isRestoringWebView = true
            // Only a committed GET can enter the saved-state path. WebKit may
            // restore it without sending a fresh navigation-action callback.
            pendingNavigationMethod = "GET"
            pendingNavigationHasBody = false
            view.interactionState = state
        }
        return view
    }

    private func installObservations(on view: WKWebView) {
        #if os(macOS) && ORIV_BENCH
        guard !BenchmarkOptions.disabled.contains("tab-kvo") else { return }
        #endif
        observations = [
            view.observe(\.title, options: [.new]) { [weak self] _, _ in Task { @MainActor in self?.refreshHistoryView() } },
            view.observe(\.url, options: [.new]) { [weak self] _, _ in Task { @MainActor in self?.refreshHistoryView() } },
            view.observe(\.isLoading, options: [.new]) { [weak self] _, _ in Task { @MainActor in self?.refresh() } },
            view.observe(\.estimatedProgress, options: [.new]) { [weak self] _, _ in Task { @MainActor in self?.refresh() } },
            view.observe(\.canGoBack, options: [.new]) { [weak self] _, _ in Task { @MainActor in self?.refresh() } },
            view.observe(\.canGoForward, options: [.new]) { [weak self] _, _ in Task { @MainActor in self?.refresh() } },
            view.observe(\.hasOnlySecureContent, options: [.new]) { [weak self] _, _ in Task { @MainActor in self?.refresh() } },
            view.observe(\.cameraCaptureState, options: [.new]) { [weak self] _, _ in Task { @MainActor in self?.refresh() } },
            view.observe(\.microphoneCaptureState, options: [.new]) { [weak self] _, _ in Task { @MainActor in self?.refresh() } }
        ]
        #if os(macOS)
        observations.append(view.observe(\.fullscreenState, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.updateInactiveScheduling() }
        })
        #else
        observations.append(view.scrollView.observe(\.contentSize,options:[.new]) { [weak self] _,_ in
            Task { @MainActor [weak self] in self?.restoreScrollPosition() }
        })
        #endif
    }

    /// Restored background tabs stay dormant until selected.
    public func activate() {
        guard !isClosed, !isResettingSiteData else { return }
        if savedInteractionState != nil { _ = webView; return }
        recoverContentProcessIfPossible()
        guard !hasLoaded, let url else { return }
        if skipHistoryOnActivation { loadAddress(url, typed: false, recordHistory: false) }
        else {
            // A tab that comes back by itself, as at launch, isn't the person asking for its page.
            let mayAsk = mayAskForApp
            navigate(to: url)
            mayAskForApp = mayAsk
        }
    }

    /// Reclaim only an unattached, idle GET page. Forms, private tabs, media,
    /// loading pages and selected tabs retain their live state. WebKit's public
    /// interaction state preserves its history and scroll position in memory.
    public func discardBackgroundWebView(minimumIdle: TimeInterval = 0, completion:@escaping @MainActor (Bool) -> Void) {
        guard let view = backingWebView, canDiscard(view, minimumIdle: minimumIdle) else { completion(false); return }
        // A page that kept media is asked again only after another idle interval. Memory
        // pressure and an over-budget working set (shorter minimum ages) still ask every time.
        if minimumIdle >= TabDiscardPolicy.idleInterval, let refused = discardRefusedAt,
           recoveryClock() - refused < TabDiscardPolicy.idleInterval {
            completion(false); return
        }
        let revision = documentRevision
        let request = DiscardRequest(timeout:discardTimeout,completion:completion)
        view.requestMediaPlaybackState { [weak self,weak view,request] playback in
            Task { @MainActor in
                if playback != .none { self?.discardRefusedAt = self?.recoveryClock() }
                guard request.isPending, let self, let view, playback == .none, self.canDiscard(view, minimumIdle: minimumIdle), self.documentRevision == revision else { request.finish(false); return }
                // An unattached WebKit page can have a DOM scroll position that
                // UIScrollView has not mirrored yet. Read only its coordinates.
                view.evaluateJavaScript("[scrollX,scrollY]") { [weak self,weak view,request] value,_ in
                    guard request.isPending, let view else { request.finish(false); return }
                    let offset = value as? [Double]
                    // Playback may start while JavaScript/IPC is in flight. Make
                    // its final query the last asynchronous step before release.
                    view.requestMediaPlaybackState { [weak self,weak view,request] playback in
                        if playback != .none { self?.discardRefusedAt = self?.recoveryClock() }
                        guard request.isPending, let self, let view, playback == .none,
                              self.canDiscard(view, minimumIdle: minimumIdle), self.documentRevision == revision,
                              let state = view.interactionState else { request.finish(false); return }
                        self.savedScrollOffset = offset.flatMap { $0.count == 2 && $0.allSatisfy(\.isFinite) ? CGPoint(x:$0[0],y:$0[1]) : nil }
                        #if os(iOS)
                        if self.savedScrollOffset == nil {
                            let scroll = view.scrollView
                            self.savedScrollOffset = CGPoint(x:scroll.contentOffset.x+scroll.contentInset.left,y:scroll.contentOffset.y+scroll.contentInset.top)
                        }
                        #endif
                        guard self.savedScrollOffset != nil else { request.finish(false); return }
                        self.savedViewSize = view.bounds.size
                        self.savedInteractionState = state
                        self.releaseWebView(view)
                        self.hasLoaded = false
                        self.hasRenderedContent = false
                        request.finish(true)
                    }
                }
            }
        }
    }

    #if os(macOS)
    /// Whether a page needs a new view to get the profile's extensions.
    @ObservationIgnored var needsNewView: ((WKWebView, URL) -> Bool)?
    @ObservationIgnored private var reloadsWhenReady = false

    /// Loads a page again that arrived before the profile's extensions started.
    func reloadIfEarly() {
        guard backingWebView != nil, committedDocumentRevision == documentRevision else { return }
        reloadsWhenReady = true
        reloadIfReady()
    }
    /// Tried once, when the page has loaded. Later, a reload would interrupt.
    private func reloadIfReady() {
        guard reloadsWhenReady, let view = backingWebView, !isLoading, !view.isLoading, !isRestoringWebView else { return }
        reloadsWhenReady = false
        if canRebuild(view, isSelected: false, isPinned: false) { view.reload() }
    }

    /// When the person reloads a page whose view can't have the profile's extensions, builds a new
    /// one with the same history. Like a background tab that slept, it loses its session storage.
    private func renewInsteadOfReloading() -> Bool {
        guard let view = backingWebView, !isClosed, let url = view.url, AddressResolver.isWebURL(url), needsNewView?(view, url) == true,
              committedNavigationMethod == "GET", !committedNavigationHasBody,
              hasActiveDownloads?() ?? didStartDownload == false, let state = view.interactionState else { return false }
        dismissError()
        savedScrollOffset = .zero
        savedViewSize = view.bounds.size
        savedInteractionState = state
        releaseWebView(view)
        hasLoaded = false
        hasRenderedContent = false
        activate()
        return true
    }
    #endif

    @MainActor private final class DiscardRequest {
        private var completion:(@MainActor (Bool) -> Void)?
        private var timeout:Task<Void,Never>?
        var isPending:Bool { completion != nil }
        init(timeout duration:Duration,completion:@escaping @MainActor (Bool) -> Void) {
            self.completion = completion
            // Keep the one-shot completion alive even if WebKit drops its
            // callback. The deadline or a reply breaks this bounded ownership.
            timeout = Task { @MainActor in
                do { try await Task.sleep(for:duration) } catch { return }
                self.finish(false)
            }
        }
        func finish(_ discarded:Bool) {
            guard let completion else { return }
            self.completion = nil; timeout?.cancel(); timeout = nil
            completion(discarded)
        }
    }

    private func restoreScrollPosition(force:Bool = false) {
        guard let target = savedScrollOffset, let view = backingWebView, isRestoringWebView,
              !applyingRestoration, view.url.map(AddressResolver.isWebURL) == true,
              force || (hasRenderedContent && !view.isLoading) else { return }
        #if os(iOS)
        guard !view.scrollView.isTracking else { savedScrollOffset = nil; isRestoringWebView = false; return }
        #endif
        applyingRestoration = true
        applySavedScroll(target,in:view,revision:documentRevision,attempt:0)
    }

    private func applySavedScroll(_ target:CGPoint,in view:WKWebView,revision:Int,attempt:Int) {
        // A scrollTo acknowledgement at didFinish is not a stable restored
        // viewport: WebKit can subsequently apply its own history scroll. Read
        // back layout, then verify once across a bounded settling interval.
        let script = """
            (() => {
            const e = document.scrollingElement || document.documentElement;
            const mx = Math.max(0,e.scrollWidth-innerWidth), my = Math.max(0,e.scrollHeight-innerHeight);
            const x = getComputedStyle(e).direction === 'rtl' ? Math.max(-mx,Math.min(0,\(target.x))) : Math.max(0,Math.min(mx,\(target.x)));
            const y = Math.max(0,Math.min(my,\(target.y)));
            window.scrollTo(x,y); return [x,y];
            })();
            """
        view.evaluateJavaScript(script) { [weak self,weak view] value,_ in
            guard let self, let view, !self.isClosed, self.backingWebView === view,
                  self.documentRevision == revision, self.isRestoringWebView else { return }
            guard let expected = value as? [Double], expected.count == 2 else { self.finishScrollRestoration(); return }
            self.verifySavedScroll(target,expected:CGPoint(x:expected[0],y:expected[1]),in:view,revision:revision,attempt:attempt)
        }
    }
    private func verifySavedScroll(_ target:CGPoint,expected:CGPoint,in view:WKWebView,revision:Int,attempt:Int,stableSamples:Int = 0) {
        Task { @MainActor [weak self,weak view] in
            do { try await Task.sleep(for:.milliseconds(50)) } catch { return }
            guard let self, let view, !self.isClosed, self.backingWebView === view,
                  self.documentRevision == revision, self.isRestoringWebView else { return }
            view.evaluateJavaScript("[scrollX,scrollY]") { [weak self,weak view] value,_ in
                guard let self, let view, !self.isClosed, self.backingWebView === view,
                      self.documentRevision == revision, self.isRestoringWebView else { return }
                let actual = (value as? [Double]).flatMap { $0.count == 2 ? CGPoint(x:$0[0],y:$0[1]) : nil }
                #if DEBUG
                self.onScrollRestorationCheck?(target,expected,actual,attempt)
                #endif
                // A smaller provisional layout can clamp the saved point;
                // give it the same bounded retry before accepting the clamp.
                let reachedTarget = abs(expected.x-target.x) <= 1 && abs(expected.y-target.y) <= 1
                let settled = reachedTarget && (actual.map { abs($0.x-expected.x) <= 1 && abs($0.y-expected.y) <= 1 } ?? false)
                if settled && stableSamples == 0 {
                    self.verifySavedScroll(target,expected:expected,in:view,revision:revision,attempt:attempt,stableSamples:1)
                } else if !settled && attempt < 2 {
                    self.applySavedScroll(target,in:view,revision:revision,attempt:attempt+1)
                } else { self.finishScrollRestoration() }
            }
        }
    }
    private func finishScrollRestoration() {
        savedScrollOffset = nil; isRestoringWebView = false; applyingRestoration = false
    }

    private func canDiscard(_ view:WKWebView, minimumIdle: TimeInterval) -> Bool {
        #if os(macOS)
        let protectsSelection = isSelected && isProfileActive
        #else
        let protectsSelection = isSelected
        #endif
        #if os(macOS)
        guard agent == nil else { return false }
        #endif
        return recoveryClock() - lastSelectedTime >= minimumIdle && view.superview == nil && view.window == nil &&
            canRebuild(view, isSelected: protectsSelection, isPinned: isPinned)
    }

    /// Whether nothing on the page would be lost by loading it again.
    private func canRebuild(_ view: WKWebView, isSelected: Bool, isPinned: Bool) -> Bool {
        #if os(macOS)
        guard !isPlayingAudio, presentingFrames.isEmpty, view.fullscreenState == .notInFullscreen,
              !WebInspector.isConnected(view) else { return false }
        #endif
        let policy = TabDiscardPolicy(isSelected: isSelected, isPinned: isPinned, isPrivate: isPrivate,
            hasEditedFields: hasEditedFields, isLoading: isLoading || view.isLoading || isRestoringWebView,
            isCapturing: isCapturingCamera || isCapturingMicrophone || hasRequestedDisplayCapture ||
                view.cameraCaptureState != .none || view.microphoneCaptureState != .none,
            hasDownloads: hasActiveDownloads?() ?? didStartDownload, hasTerminated: contentProcessTerminated,
            hasRequestBody: pendingNavigationHasBody || committedNavigationHasBody,
            committedMethod: committedNavigationMethod, pendingMethod: pendingNavigationMethod)
        return !isClosed && policy.allowsDiscard && view.url == url &&
            backingWebView === view && url.map(AddressResolver.isWebURL) == true
    }

    public func navigate(to destination: URL, typed: Bool = false) {
        guard AddressResolver.isWebURL(destination) else { return }
        let destination = settings?.privacy.cleanedNavigationURL(destination, isPrivate: isPrivate) ?? URLCleaner.clean(destination)
        mayAskForApp = true
        loadAddress(destination, typed: typed)
    }

    /// Explicit address entry and bookmark selection use a WebKit client load.
    /// WebKit blocks page-initiated top-frame data document loads.
    func navigateToUserDataURL(_ destination: URL) {
        guard AddressResolver.isDataURL(destination) else { return }
        loadAddress(destination, typed: false)
    }

    private func loadAddress(_ destination: URL, typed: Bool, recordHistory: Bool = true,
                             cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy) {
        guard !isClosed, !isResettingSiteData else { return }
        skipHistoryOnActivation = false
        isReloadingForgottenSite = !recordHistory
        invalidateSwitchSnapshot()
        savedInteractionState = nil; savedViewSize = nil; savedScrollOffset = nil; isRestoringWebView = false; applyingRestoration = false
        pendingHTTPUpgrade = nil
        httpWarningURL = nil
        pendingCleanedURL = nil
        let previous = record
        contentProcessTerminated = false
        dismissError()
        content = .web
        url = destination
        title = URLDisplay.site(destination) ?? "Website"
        hasLoaded = true
        isLoading = true
        typedURL = typed && !isPrivate ? destination : nil
        #if os(macOS)
        agentLead = .none; agentStop = nil
        #endif
        let navigation = webView.load(URLRequest(url: destination, cachePolicy: cachePolicy))
        requestedNavigation = navigation.map { ($0, destination) }
        typedNavigation = typedURL == nil ? nil : navigation
        if navigation == nil {
            showNavigationError(Self.refusedAddressMessage, destination: destination)
        }
        if record != previous { onChange?() }
    }

    public func goBack() { personActed(); httpWarningURL = nil; pendingHTTPUpgrade = nil; requestedNavigation = nil; dismissError(); backingWebView?.goBack() }
    public func goForward() { personActed(); httpWarningURL = nil; pendingHTTPUpgrade = nil; requestedNavigation = nil; dismissError(); backingWebView?.goForward() }
    public func go(to item: WKBackForwardListItem) {
        guard let view = backingWebView,
              (view.backForwardList.backList + view.backForwardList.forwardList).contains(where: { $0 === item }) else { return }
        personActed(); requestedNavigation = nil; dismissError(); view.go(to: item)
    }
    #if os(iOS)
    @objc private func pullToRefresh() { reload() }
    public func showFind() { webView.findInteraction?.presentFindNavigator(showingReplace: false) }
    #endif
    private func endRefreshing() {
        #if os(iOS)
        backingWebView?.scrollView.refreshControl?.endRefreshing()
        #endif
    }

    // Before the first commit WebKit has no document to reload and can stay stuck
    // loading. Restart only an address we requested ourselves (always a GET).
    private func restartFirstLoad() -> Bool {
        guard let request = requestedNavigation, let view = backingWebView,
              view.backForwardList.currentItem == nil, AddressResolver.isWebURL(request.url) else { return false }
        #if os(macOS)
        if needsNewView?(view, request.url) == true, hasActiveDownloads?() ?? didStartDownload == false {
            releaseWebView(view)
        }
        #endif
        loadAddress(request.url, typed: typedNavigation === request.navigation,
                    recordHistory: !isReloadingForgottenSite, cachePolicy: .reloadIgnoringLocalCacheData)
        return true
    }

    public func reload() {
        personActed()
        if let failedAddress {
            loadAddress(failedAddress, typed: false)
            return
        }
        if restartFirstLoad() { return }
        #if os(macOS)
        if renewInsteadOfReloading() { return }
        #endif
        dismissError()
        if backingWebView?.url != nil { backingWebView?.reload() }
        else if let url { navigate(to: url) }
    }
    public func stop() { policyGeneration += 1; requestedNavigation = nil; backingWebView?.stopLoading(); isLoading = false; finishScrollRestoration(); endRefreshing() }
    public func reloadFromOrigin() {
        personActed()
        if failedAddress == nil, restartFirstLoad() { return }
        #if os(macOS)
        if failedAddress == nil, renewInsteadOfReloading() { return }
        #endif
        if let failedAddress, backingWebView?.url != nil {
            loadAddress(failedAddress, typed: false, cachePolicy: .reloadIgnoringLocalCacheData)
        } else if backingWebView?.reloadFromOrigin() != nil {
            dismissError()
        }
    }

    /// A new browsing context discards sessionStorage and WebKit's cached
    /// back/forward documents. The tab's identity, URL and pin stay in place.
    func beginSiteDataReset() -> Bool {
        isResettingSiteData = true
        let wasLive = backingWebView != nil
        invalidateSwitchSnapshot()
        cancelPendingHistory()
        historyDocumentURL = nil
        finishedDocumentRevision = nil
        documentRevision += 1
        if let view = backingWebView {
            releaseWebView(view)
            view.loadHTMLString("", baseURL: nil)
        }
        savedInteractionState = nil; savedViewSize = nil; savedScrollOffset = nil
        isRestoringWebView = false; applyingRestoration = false
        hasLoaded = false; hasRenderedContent = false; isLoading = false
        canGoBack = false; canGoForward = false
        lastPageBackground = nil
        return wasLive
    }

    func finishSiteDataReset(reload: Bool) {
        isResettingSiteData = false
        skipHistoryOnActivation = true
        if reload { activate() }
    }
    public var canHideItems: Bool { url.map(AddressResolver.isWebURL) == true && errorMessage == nil && httpWarningURL == nil }
    /// Lets the person choose parts of this page to hide.
    public func startHidingItems() {
        guard itemPicker == nil, canHideItems, let view = backingWebView else { return }
        itemPicker = PageItemPicker(tab: self, webView: view)
    }
    /// Starts with what is at a point already chosen, for the page's own menu.
    public func hideItem(at point: CGPoint) {
        startHidingItems()
        guard let itemPicker else { return }
        Task { @MainActor in await itemPicker.choose(at: point) }
    }
    public func stopHidingItems() {
        guard let picker = itemPicker else { return }
        itemPicker = nil
        picker.detach()
    }
    public var canTranslate: Bool { canHideItems }
    /// Translates this page, into the language last chosen unless another is given.
    public func translatePage(to language: Locale.Language? = nil) {
        guard canTranslate, let view = backingWebView else { return }
        if let language { settings?.translationLanguage = language.minimalIdentifier }
        startTranslating(view, restoresFirst: translator != nil, showsBar: true)
    }
    public func showOriginalPage() {
        translationSite = nil
        let last = translator
        translator = nil
        last?.restore()
    }
    private func startTranslating(_ view: WKWebView, restoresFirst: Bool, showsBar: Bool) {
        translator?.detach()
        translationSite = url.flatMap(URLDisplay.site)
        translator = PageTranslator(webView: view, target: settings?.translationTarget ?? PageTranslator.preferredTarget(),
                                    showsBar: showsBar, restoresFirst: restoresFirst, translate: makeTranslate)
    }
    /// The page it belonged to is gone.
    private func leaveTranslation() {
        if let translator { keepsTranslationBar = translator.showsBar }
        translator?.detach()
        translator = nil
        foreignLanguage = nil
    }
    /// Goes on translating a site the person is reading that way. Otherwise finds out, once for
    /// each page they look at, whether to offer it.
    private func checkLanguage(of url: URL, in view: WKWebView) {
        guard isSelected, translator == nil, checkedLanguageRevision != documentRevision else { return }
        checkedLanguageRevision = documentRevision
        if let translationSite, translationSite == URLDisplay.site(url) {
            startTranslating(view, restoresFirst: false, showsBar: keepsTranslationBar)
            translator?.onSkip = { [weak self] in self?.translator = nil }
            return
        }
        translationSite = nil
        let revision = documentRevision, target = settings?.translationTarget ?? PageTranslator.preferredTarget()
        Task { @MainActor [weak self] in
            let language = await PageTranslator.foreignLanguage(in: view, target: target)
            guard let self, !self.isClosed, self.documentRevision == revision, self.backingWebView === view, self.translator == nil else { return }
            self.foreignLanguage = language
        }
    }
    public var canSummarize: Bool { canHideItems && !isLoading }
    /// Starts a summary of this page. It's made on this device, only when asked for, and never saved.
    public func summarizePage() {
        guard summary == nil, canSummarize, let view = backingWebView else { return }
        summary = PageSummary(webView: view, title: displayTitle, target: settings?.translationTarget ?? PageTranslator.preferredTarget(), model: summaryModel)
    }
    public func closeSummary() {
        guard let last = summary else { return }
        summary = nil
        last.cancel()
    }
    private func prepareHiddenItems(for url: URL?, on controller: WKUserContentController) {
        HiddenItems.install(settings?.hiddenItems(for: url, isPrivate: isPrivate) ?? [], on: controller)
    }
    /// Hides this site's hidden items on the page that is open, or brings back those no longer hidden.
    func applyHiddenItems() {
        guard let view = backingWebView, let settings else { return }
        let items = settings.hiddenItems(for: view.url, isPrivate: isPrivate)
        guard !items.isEmpty || hasHiddenItems else { return }
        hasHiddenItems = true
        prepareHiddenItems(for: view.url, on: view.configuration.userContentController)
        Task { @MainActor in await HiddenItems.apply(items, to: view) }
    }

    public func zoomIn() { setZoom(pageZoom + 0.1) }
    public func zoomOut() { setZoom(pageZoom - 0.1) }
    public func resetZoom() { setZoom(1) }
    /// Back to the default zoom from Settings, which is what an unzoomed site uses.
    public func resetToDefaultZoom() { setZoom(settings?.defaultZoom ?? 1) }
    public var usesDefaultZoom: Bool { pageZoom == settings?.defaultZoom ?? 1 }
    /// Whole percent for labels. 1.15 is stored a hair under 115, so truncating would show 114.
    public var zoomPercent: Int { Int((pageZoom * 100).rounded()) }
    private func setZoom(_ value: Double) {
        let zoom = min(max((value * 100).rounded() / 100, SiteZoom.range.lowerBound), SiteZoom.range.upperBound)
        // The settings hand a kept zoom to every tab on that site, this one included.
        if settings?.setZoom(zoom, for: url, isPrivate: isPrivate) != true { temporaryZoom = (url, zoom) }
        showZoom(zoom)
    }
    /// Shows this page at its site's zoom. A page that can't have its own, such as a data
    /// address, keeps what was chosen for it until the tab goes elsewhere.
    func applyZoom() {
        if let temporary = temporaryZoom, temporary.url != url { temporaryZoom = nil }
        showZoom(settings?.zoom(for: url, isPrivate: isPrivate) ?? temporaryZoom?.zoom ?? settings?.defaultZoom ?? 1)
    }
    private func showZoom(_ zoom: Double) {
        if pageZoom != zoom { pageZoom = zoom }
        if let view = backingWebView, view.pageZoom != zoom { view.pageZoom = zoom }
    }
    public func setPinned(_ value: Bool) {
        if updatePinned(value) { onChange?() }
    }

    @discardableResult func updatePinned(_ value: Bool) -> Bool {
        #if !os(macOS)
        guard !isPrivate else { return false }
        #endif
        guard isPinned != value else { return false }
        isPinned = value
        return true
    }
    public func find(_ text: String, backwards: Bool = false, caseSensitive: Bool = false) {
        guard !text.isEmpty else { clearFind(); return }
        #if os(macOS)
        if PageFind.isAvailable, let view = backingWebView {
            // A changed query or Match Case starts at the current match, so typing more of a
            // word stays on it instead of jumping ahead, as in other browsers. WebKit searches
            // from the end of the selection that marks the match, so move it to the start first.
            let restarts = findQuery.map { $0.text != text || $0.caseSensitive != caseSensitive } ?? false
            findQuery = (text, caseSensitive)
            let search = { [weak self, weak view] in
                guard let self, let view, self.findQuery?.text == text, self.findQuery?.caseSensitive == caseSensitive else { return }
                PageFind.find(text, backwards: backwards, caseSensitive: caseSensitive, in: view, reporting: self.findDelegate)
            }
            guard restarts, let match = findMatchText else { search(); return }
            view.callAsyncJavaScript("""
                const fold = value => value.toLowerCase().replace(/\\s+/g, ' ').trim();
                const selection = getSelection();
                if (selection && selection.rangeCount && fold(selection.toString()) === fold(text)) selection.collapseToStart();
                """, arguments: ["text": match], in: nil, in: .defaultClient) { _ in search() }
            return
        }
        #endif
        let options = WKFindConfiguration(); options.backwards = backwards; options.caseSensitive = caseSensitive; options.wraps = true
        backingWebView?.find(text, configuration: options) { [weak self] result in
            guard let self else { return }
            findResult = result.matchFound
            // WebKit shows a match by selecting it, and a miss keeps the previous selection.
            if result.matchFound { findMatchText = text } else { clearFindSelection() }
        }
    }
    /// The text selected in the page or in its focused text field, for Use Selection for Find.
    /// Read in an isolated world, so page scripts can't see the request.
    public func selectedText() async -> String? {
        guard let view = backingWebView else { return nil }
        let value = try? await view.callAsyncJavaScript("""
            const field = document.activeElement;
            if (field && typeof field.selectionStart === 'number' && field.type !== 'password') {
                try { return field.value.slice(field.selectionStart, field.selectionEnd); } catch (error) {}
            }
            return String(getSelection() || '');
            """, contentWorld: .defaultClient)
        let text = (value as? String)?.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return text.map { String($0.prefix(200)) }
    }
    #if os(macOS)
    private func finishFind(_ text: String, count: Int, index: Int?) {
        guard let query = findQuery, query.text == text else { return }
        // WebKit shows the current match by selecting it, and clears the selection on a miss.
        guard count > 0, count <= PageFind.maxCount, let view = backingWebView else {
            showFindResult(count: count, index: count > 0 ? index : nil)
            if count > 0 { findMatchText = text } else { clearFindSelection() }
            return
        }
        findMatchText = text
        // This macOS's WebKit restarts its "current match" number at 1 whenever the query
        // changes, even when the match is further down the page. Count the matches before the
        // current one instead, and use that only when the total agrees with WebKit's.
        view.callAsyncJavaScript(PageFind.matchPositionScript,
                                 arguments: ["text": text, "caseSensitive": query.caseSensitive],
                                 in: nil, in: .defaultClient) { [weak self] result in
            guard let self, self.findQuery?.text == text, self.findQuery?.caseSensitive == query.caseSensitive else { return }
            let position = (try? result.get()) as? [Int]
            let agreed = position.flatMap { $0.count == 2 && $0[1] == count && $0[0] < count ? $0[0] : nil }
            self.showFindResult(count: count, index: agreed)
        }
    }
    private func showFindResult(count: Int, index: Int?) {
        findResult = count > 0
        findMatchCount = count
        findMatchIndex = index
    }
    #endif
    /// Ends a search: forgets the result and removes the highlights and the selection that
    /// marked the last match.
    public func clearFind() {
        findResult = nil
        findMatchCount = nil
        findMatchIndex = nil
        #if os(macOS)
        let pending = findQuery?.text
        findQuery = nil
        if let view = backingWebView { PageFind.hide(in: view) }
        #else
        let pending: String? = nil
        #endif
        clearFindSelection(pending: pending)
    }
    /// `pending` is a search whose result hasn't arrived; WebKit may already have selected its match.
    private func clearFindSelection(pending: String? = nil) {
        let texts = [findMatchText, pending].compactMap { $0 }
        guard !texts.isEmpty else { return }
        findMatchText = nil
        // Remove the selection only while it is still the match, never one the user made since.
        // An isolated world shares the DOM selection without exposing anything to page scripts.
        backingWebView?.callAsyncJavaScript("""
            const fold = value => value.toLowerCase().replace(/\\s+/g, ' ').trim();
            const selection = getSelection();
            if (selection && texts.some(text => fold(selection.toString()) === fold(text))) selection.removeAllRanges();
            """, arguments: ["texts": texts], in: nil, in: .defaultClient) { _ in }
    }
    public func toggleMediaSuspension() { mediaSuspended.toggle(); updateMediaSuspension() }
    /// WebKit counts suspensions, and media goes on only once each has been ended. So it's told about changes only.
    private func updateMediaSuspension() {
        guard let view = backingWebView else { return }
        let suspends = mediaSuspended || !isProfileActive
        guard suspends != (viewWithSuspendedMedia === view) else { return }
        viewWithSuspendedMedia = suspends ? view : nil
        view.setAllMediaPlaybackSuspended(suspends, completionHandler: nil)
    }
    #if os(macOS)
    private static let tabAudioScriptPrefix = "// Oriv tab audio\n"

    // The current mute state is embedded for future documents. Existing frames
    // receive the revision directly, including frames restored from history.
    private func installTabAudioScript(in controller: WKUserContentController) {
        controller.removeUserScripts { $0.source.hasPrefix(Self.tabAudioScriptPrefix) }
        let source = Self.tabAudioScriptPrefix + """
            (() => {
                const key = '\(audioChannel)';
                const frame = globalThis.crypto?.randomUUID?.() ?? String(Math.random());
                const handler = window.webkit.messageHandlers.tabAudio;
                const post = handler.postMessage.bind(handler);
                const send = message => { try { post(message); } catch {} };
                let revision = \(muteRevision);
                let muted = \(isAudioMuted);
                let previous, previousPresentation;
                const mutedByTab = new WeakSet();
                const contexts = new Map();
                const contextEntries = new WeakMap();
                const contextFinalizers = new FinalizationRegistry(id => {
                    contexts.delete(id);
                    report();
                });
                let contextID = 0;
                const media = () => document.querySelectorAll('audio,video');
                const applyMute = element => {
                    if (!element.muted) { mutedByTab.add(element); element.muted = true; }
                };
                const restoreMute = element => {
                    if (mutedByTab.delete(element)) element.muted = false;
                };
                // A video file without a sound track, such as a looping background.
                const silent = m => m instanceof HTMLVideoElement && !m.srcObject && m.readyState > 0 && m.audioTracks?.length === 0;
                const report = event => {
                    if (event?.target instanceof HTMLMediaElement) {
                        (muted ? applyMute : restoreMute)(event.target);
                    }
                    const elements = media();
                    if (!elements.length && !contexts.size && previous === undefined && !document.fullscreenElement) return;
                    const audible = !muted && (
                        [...elements].some(m => !m.paused && !m.ended && !m.muted && m.volume > 0 && !silent(m)) ||
                        [...contexts.values()].some(ref => {
                            const context = ref.deref();
                            return context?.state === 'running' && contextEntries.get(context)?.connected;
                        })
                    );
                    const presenting = !!(document.fullscreenElement || document.pictureInPictureElement) ||
                        [...elements].some(m => m.webkitPresentationMode === 'picture-in-picture' || m.webkitPresentationMode === 'fullscreen');
                    if (audible === previous && presenting === previousPresentation) return;
                    previous = audible; previousPresentation = presenting;
                    send({key, frame, audible, presenting});
                };

                const Audio = globalThis.AudioContext ?? globalThis.webkitAudioContext;
                // An audio engine makes no sound until something reaches its output. Scripts that
                // fingerprint the browser often start one and never play anything.
                const connect = globalThis.AudioNode?.prototype.connect;
                if (connect) AudioNode.prototype.connect = function (target) {
                    const result = connect.apply(this, arguments);
                    if (target instanceof AudioDestinationNode) {
                        const entry = contextEntries.get(target.context);
                        if (entry && !entry.connected) { entry.connected = true; report(); }
                    }
                    return result;
                };
                const suspend = Audio?.prototype.suspend;
                const resume = Audio?.prototype.resume;
                const silence = (context, entry) => {
                    if (context.state === 'closed' || entry.silencing) return;
                    entry.restore ||= context.state === 'running';
                    entry.silencing = true;
                    suspend.call(context).catch(() => {}).finally(() => {
                        entry.silencing = false;
                        if (muted && context.state === 'running') silence(context, entry);
                    });
                };
                const restore = (context, entry) => {
                    if (!entry.restore && !entry.pending.length) return;
                    const pending = entry.pending.splice(0);
                    entry.restore = false;
                    const resumed = resume.call(context);
                    resumed.then(
                        () => pending.forEach(({resolve}) => resolve()),
                        error => pending.forEach(({reject}) => reject(error))
                    );
                };
                if (Audio) {
                    Audio.prototype.suspend = function () {
                        const entry = contextEntries.get(this);
                        if (entry) {
                            entry.restore = false;
                            entry.pending.splice(0).forEach(({reject}) => reject(new DOMException('Audio was suspended', 'AbortError')));
                        }
                        return suspend.call(this);
                    };
                    Audio.prototype.resume = function () {
                        const entry = contextEntries.get(this);
                        if (!muted || !entry || this.state === 'closed') return resume.call(this);
                        return new Promise((resolve, reject) => entry.pending.push({resolve, reject}));
                    };
                    const wrapped = new Proxy(Audio, {
                        construct(target, args, newTarget) {
                            const context = Reflect.construct(target, args, newTarget);
                            const id = ++contextID;
                            const entry = {restore: false, silencing: false, connected: false, pending: []};
                            contexts.set(id, new WeakRef(context));
                            contextEntries.set(context, entry);
                            contextFinalizers.register(context, id);
                            context.addEventListener('statechange', () => {
                                if (context.state === 'closed') {
                                    contexts.delete(id);
                                    restore(context, entry);
                                } else if (muted && context.state === 'running') {
                                    silence(context, entry);
                                }
                                report();
                            });
                            if (muted) silence(context, entry);
                            report();
                            return context;
                        }
                    });
                    Audio.prototype.constructor = wrapped;
                    if (globalThis.AudioContext === Audio) globalThis.AudioContext = wrapped;
                    if (globalThis.webkitAudioContext === Audio) globalThis.webkitAudioContext = wrapped;
                }

                globalThis.orivSetTabMute = (channel, id, value, version) => {
                    if (channel !== key || id !== frame || version < revision) return;
                    revision = version;
                    if (muted === value) return;
                    muted = value;
                    media().forEach(muted ? applyMute : restoreMute);
                    for (const ref of contexts.values()) {
                        const context = ref.deref();
                        if (!context) continue;
                        const entry = contextEntries.get(context);
                        if (muted && context.state === 'running') silence(context, entry);
                        else if (!muted) restore(context, entry);
                    }
                    report();
                };
                ['play','playing','pause','ended','volumechange','emptied','fullscreenchange',
                 'webkitpresentationmodechanged','enterpictureinpicture','leavepictureinpicture']
                    .forEach(e => document.addEventListener(e, report, true));
                window.addEventListener('pagehide', () => {
                    previous = undefined;
                    send({key, frame, audible: false, presenting: false, hidden: true});
                });
                window.addEventListener('pageshow', () => { previous = undefined; report(); });
                report();
            })();
            """
        #if ORIV_BENCH
        BenchmarkOptions.noteScript("tab-audio", source: source)
        #endif
        controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart,
            forMainFrameOnly: false, in: .page))
    }

    public func toggleAudioMute() {
        guard !isClosed, url != nil else { return }
        isAudioMuted.toggle()
        muteRevision += 1
        if let controller = backingWebView?.configuration.userContentController,
           controller.userScripts.contains(where: { $0.source.hasPrefix(Self.tabAudioScriptPrefix) }) {
            installTabAudioScript(in: controller)
        }
        for (id, frame) in mediaFrames { applyAudioMute(id: id, frame: frame) }
    }

    private func applyAudioMute(id: String, frame: WKFrameInfo) {
        backingWebView?.callAsyncJavaScript("globalThis.orivSetTabMute?.(channel, id, muted, version)",
            arguments: ["channel": audioChannel, "id": id, "muted": isAudioMuted, "version": muteRevision],
            in: frame, in: .page,
            completionHandler: nil)
    }

    fileprivate func updateMediaFrame(_ id: String, frame: WKFrameInfo, hidden: Bool) {
        guard !isClosed, id.count <= 80 else { return }
        if hidden { mediaFrames[id] = nil }
        else if mediaFrames[id] == nil && mediaFrames.count < 256 {
            mediaFrames[id] = frame
            // A restored or newly navigated frame may have a stale local mute.
            applyAudioMute(id: id, frame: frame)
        }
    }

    func recordAudio(frame: String, audible: Bool) {
        guard !isClosed, frame.count <= 80 else { return }
        if audible { if audibleFrames.count < 256 { audibleFrames.insert(frame) } }
        else { audibleFrames.remove(frame) }
        isPlayingAudio = !audibleFrames.isEmpty
        audioHold?.cancel(); audioHold = nil
        if isPlayingAudio { showsAudio = true }
        else if showsAudio {
            audioHold = Task { [weak self, audioHoldTime] in
                try? await Task.sleep(for: audioHoldTime)
                guard !Task.isCancelled else { return }
                self?.showsAudio = false
            }
        }
    }
    fileprivate func recordMediaPresentation(frame: String, active: Bool) {
        if active && presentingFrames.count < 256 { presentingFrames.insert(frame) }
        else if !active { presentingFrames.remove(frame) }
        updateInactiveScheduling()
    }

    // MARK: AI agents

    /// Marks the tab for an agent and keeps its page running in the background, or gives it back.
    /// `left` is called when a tab the person shared goes to a site `allows` refuses.
    public func setAgent(_ agent: Agent?, allows: ((URL) -> Bool)? = nil, left: (() -> Void)? = nil) {
        guard !isPrivate || agent == nil else { return }
        if agent == nil {
            // A page the agent asked for that hasn't arrived isn't loaded for anyone.
            if agentLead == .loading, isLoading { stop(); if let shown = backingWebView { refresh(from: shown) } }
            agentLead = .none; agentStop = nil
        }
        agentAllows = allows; agentLeft = left
        if self.agent != agent { self.agent = agent }
        updateInactiveScheduling()
    }
    /// Loads a page for the agent. It can lead only to sites the agent may read, and never to a file.
    public func agentNavigate(to url: URL) {
        guard let agent, agent.opened, agentAllows?(url) == true, !isClosed else { return }
        // oriv:raw-metric A usual window, for a page that isn't on screen yet.
        if webView.superview == nil, webView.frame.isEmpty { webView.frame = CGRect(x: 0, y: 0, width: 1280, height: 860) }
        navigate(to: url)
        mayAskForApp = false
        agentLead = .loading
    }
    /// In a tab the agent opened, unless the person is using it, nothing may download, open another
    /// app or bring a new tab forward.
    var refusesForAgent: Bool { agent?.opened == true && (agentLeads || !isSelected) }
    /// Whether a person's press led to this, also one through VoiceOver, which sends no click. False for a
    /// page's own scripts and timers.
    private static func isByPerson(_ action: WKNavigationAction) -> Bool {
        let key = "_isUserInitiated"
        return action.responds(to: NSSelectorFromString(key)) && action.value(forKey: key) as? Bool == true
    }

    public func notePerson(_ action: WKNavigationAction) { if agentLeads, isSelected, Self.isByPerson(action) { personActed() } }

    /// Reads the page, giving each control a number this tab hasn't used before.
    public func readForAgent() async -> AgentPage? {
        guard agent != nil, let view = webViewIfLoaded else { return nil }
        let page = await AgentPage.read(view, firstNumber: nextAgentNumber)
        if let page { nextAgentNumber = max(nextAgentNumber, page.nextNumber) }
        return page
    }
    /// Send only. Never wakes a discarded tab or grants an agent access.
    public func readForAssistant() async -> AgentPage? {
        guard !isPrivate, isProfileActive, !isLoading, let view = webViewIfLoaded,
              let url, let origin = SiteOrigin(url), view.url == url else { return nil }
        let revision = documentRevision
        guard let page = await AgentPage.read(view, firstNumber: 1, forAssistant: true),
              webViewIfLoaded === view, !isLoading, isProfileActive, revision == documentRevision,
              view.url == url, self.url == url, page.url == url,
              page.isOn({ SiteOrigin($0) == origin }) else { return nil }
        return page
    }

    public func agentLink(_ number: Int) async -> (origin: String, url: URL?)? {
        guard agent != nil, let view = webViewIfLoaded else { return nil }
        return await AgentPage.link(number, in: view)
    }
    /// Where the tab is, without reading the page.
    public func placeForAgent() async -> AgentPage? {
        guard agent != nil, let view = webViewIfLoaded else { return nil }
        return await AgentPage.place(view)
    }
    public func pictureForAgent(near number: Int?, allowed: (URL) -> Bool) async throws(AgentPage.PictureProblem) -> (data: Data, size: CGSize) {
        guard agent != nil, let view = webViewIfLoaded else { throw .failed }
        return try await AgentPage.picture(view, near: number, allowed: allowed)
    }

    /// WebKit handles media playback and camera/mic assertions. Keep detached
    /// pages schedulable while a download or a separate presentation is active.
    public func updateInactiveScheduling() {
        guard let view = backingWebView else { return }
        let exempt = agent != nil || isPlayingAudio || !presentingFrames.isEmpty || view.fullscreenState != .notInFullscreen ||
            hasRequestedDisplayCapture || (hasActiveDownloads?() ?? didStartDownload)
        let policy: WKPreferences.InactiveSchedulingPolicy = exempt ? .throttle : .suspend
        let preferences = view.configuration.preferences
        if preferences.inactiveSchedulingPolicy != policy { preferences.inactiveSchedulingPolicy = policy }
    }

    private func resetAudio() {
        audibleFrames.removeAll()
        mediaFrames.removeAll()
        presentingFrames.removeAll()
        isPlayingAudio = false
        audioHold?.cancel(); audioHold = nil
        showsAudio = false
    }
    #endif
    /// The person clicked or typed in the page, or used a command on it. In an agent's tab, from here on the page is theirs:
    /// its links and scripts work as in any tab, and the agent can't load another page in it. Until a page the
    /// agent asked for arrives, what they did was on the page before it.
    public func personActed() {
        mayAskForApp = true
        #if os(macOS)
        if isSelected, agentLeads, !(agentLead == .loading && isLoading) { agentLead = .none }
        #endif
    }
    /// The click that opened a window also counts in it, instead of on the page it came from.
    func takeAppQuestion(from opener: BrowserTab) {
        mayAskForApp = opener.mayAskForApp
        opener.mayAskForApp = false
    }
    /// Whether to ask about a link for another app. A page in a frame needs a click for it.
    private func asksForApp(_ action: WKNavigationAction, _ url: URL) -> Bool {
        guard isSelected, isProfileActive else { return false }
        #if os(macOS)
        guard !agentLeads, !refusesForAgent else { return false }
        let clicked = Self.isByPerson(action)
        #else
        // The page's own script can have used up the tap's question before its link arrives. VoiceOver and Switch
        // Control can take longer, but don't let a page ask again and again either.
        let clicked = action.navigationType == .linkActivated && mayAskForApp
            && (UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning || lastTap.map { recoveryClock() - $0 < 2 } == true)
        #endif
        // Setting up verification codes opens Oriv Passwords, so it always takes a click.
        if ExternalAppLink.setsUpCodes(url), !clicked || action.navigationType != .linkActivated { return false }
        guard clicked || (mayAskForApp && action.sourceFrame.isMainFrame && action.targetFrame?.isMainFrame != false) else { return false }
        mayAskForApp = false
        return true
    }
    /// Asks about a link for another app if the page may. A page can also open such a link as a new window, which
    /// would only stay empty. Returns false for any other address.
    public func handleAppLink(_ action: WKNavigationAction) -> Bool {
        guard let url = action.request.url, ExternalAppLink.mayOpen(url), let webView = backingWebView else { return false }
        let site = site(asking: action, in: webView)
        guard asksForApp(action, url) else { return true }
        appLinkSite = site
        onExternalURL?(url)
        return true
    }
    /// The site behind a link for another app: the page or frame it's on, or the address whose answer was a
    /// redirect to the app.
    private func site(asking action: WKNavigationAction, in webView: WKWebView) -> URL? {
        // WebKit already names the app's address as the page's only when a server redirected there.
        if webView.url == action.request.url { return lastAllowedAddress ?? url }
        let origin = action.sourceFrame.securityOrigin
        guard !origin.host.isEmpty else { return lastAllowedAddress ?? url }
        var parts = URLComponents()
        parts.scheme = origin.protocol; parts.host = origin.host
        if origin.port > 0 { parts.port = origin.port }
        return parts.url
    }
    public func setProfileActive(_ active: Bool) {
        #if os(macOS)
        if isProfileActive && !active && isSelected { lastSelectedTime = recoveryClock() }
        #endif
        isProfileActive = active
        if !active { stopCapture() }
        updateMediaSuspension()
        if active { recoverContentProcessIfPossible(); notifyDocumentReady() }
    }
    func setSelected(_ selected: Bool) {
        if isSelected && !selected { captureSwitchSnapshot() }
        if selected || isSelected { lastSelectedTime = recoveryClock(); lastActiveAt = Date() }
        if selected { wasSelected = true }
        #if os(iOS)
        if !selected {
            backingWebView?.findInteraction?.searchText = nil
            backingWebView?.findInteraction?.dismissFindNavigator()
            backingWebView?.endEditing(true)
            // Removing the interaction also handles a tab switch during the
            // navigator's presentation animation, when dismiss alone is ignored.
            backingWebView?.isFindInteractionEnabled = false
        } else { backingWebView?.isFindInteractionEnabled = true }
        #endif
        isSelected = selected
        if selected { recoverContentProcessIfPossible() }
    }
    public func stopCapture() {
        backingWebView?.setCameraCaptureState(.none, completionHandler: nil)
        backingWebView?.setMicrophoneCaptureState(.none, completionHandler: nil)
    }
    public func applySiteSettings() {
        guard let view = backingWebView else { return }
        let rule = settings?.rule(for: url, isPrivate: isPrivate) ?? SiteRule()
        view.configuration.preferences.javaScriptCanOpenWindowsAutomatically = rule.allowsAutomaticPopups
        if rule.camera == .block { view.setCameraCaptureState(.none, completionHandler: nil) }
        if rule.microphone == .block { view.setMicrophoneCaptureState(.none, completionHandler: nil) }
    }
    public func dismissError() { errorMessage = nil; failedAddress = nil }
    /// Consent applies only to the exact destination displayed by the prompt.
    public func continueToHTTP(_ destination:URL) {
        guard destination == httpWarningURL else { return }
        settings?.privacy.setException(true, .httpsUpgrade, for: destination, isPrivate: isPrivate)
        httpWarningURL = nil; pendingHTTPUpgrade = nil
        navigate(to: destination)
    }
    func recordHTTPUpgrade(_ request: URLRequest, kind: PrivacyNavigationKind) {
        pendingHTTPUpgrade = nil
        guard let destination = request.url, destination.scheme == "http", kind == .newNavigation,
              (request.httpMethod ?? "GET").uppercased() == "GET", request.httpBody == nil, request.httpBodyStream == nil else { return }
        pendingHTTPUpgrade = HTTPUpgradeAttempt(url:destination)
    }
    private static func sameHTTPAttempt(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let a = URLComponents(url: lhs, resolvingAgainstBaseURL: false),
              let b = URLComponents(url: rhs, resolvingAgainstBaseURL: false) else { return false }
        return a.scheme?.lowercased() == b.scheme?.lowercased() && a.host?.lowercased() == b.host?.lowercased()
            && (a.port ?? 80) == (b.port ?? 80)
            && (a.percentEncodedPath.isEmpty ? "/" : a.percentEncodedPath) == (b.percentEncodedPath.isEmpty ? "/" : b.percentEncodedPath)
            && a.percentEncodedQuery == b.percentEncodedQuery
    }
    public func cancelHTTPFallback() {
        httpWarningURL = nil; pendingHTTPUpgrade = nil; errorMessage = nil; isLoading = false
        // The failed/replaced navigation never committed a history item. Reveal
        // the current document instead of traversing past it or replaying a form.
        if let current = backingWebView?.backForwardList.currentItem {
            url = current.url; title = current.title.map(Self.pageTitle) ?? current.url.host ?? "Website"
        } else { url = nil; title = "New tab"; content = .home; hasLoaded = false }
        onChange?()
    }

    /// Reports whether a frame holds text the person typed and would have to type again: text in a
    /// text area or rich editor, or in two or more single-line fields. Search and filter boxes,
    /// passwords, checkboxes, menus and sliders never count, and neither does text that was deleted,
    /// emptied by the site after sending, or removed with its form. Submitting a form isn't enough:
    /// the site may send it by script and fail, with the text still there.
    /// Each frame reports under its own token so one frame can't clear another's text.
    static let editedTextScript = """
        (() => {
        if (window.orivEditTracking) return;
        window.orivEditTracking = true;
        const frame = Math.random().toString(36).slice(2) + Date.now().toString(36);
        const lineTypes = new Set(['text', 'email', 'tel', 'url', 'number']);
        const searchWords = /search|query|filter|find/i;
        const before = new WeakMap();
        const touched = new Set(), rich = new WeakSet(), submitted = new WeakMap();
        let edited = false, timer = 0, following = 0, observer = null, watching = '';
        function post(value) { window.webkit.messageHandlers.editedField.postMessage({frame, edited: value}); }
        function host(node) {
            let element = node instanceof Element ? node : node && node.parentElement;
            if (!element || !element.isContentEditable) return element;
            while (element.parentElement && element.parentElement.isContentEditable) element = element.parentElement;
            return element;
        }
        function kind(element) {
            if (!(element instanceof Element) || element.closest('[role=search],search')) return null;
            const role = (element.getAttribute('role') || '').toLowerCase();
            if (role === 'searchbox' || role === 'combobox' || element.getAttribute('name') === 'q') return null;
            const label = [element.getAttribute('name'), element.id, element.getAttribute('placeholder'),
                           element.getAttribute('aria-label')].join(' ');
            if (searchWords.test(label)) return null;
            if (element.isContentEditable || rich.has(element)) return 'text';
            if (element instanceof HTMLTextAreaElement) return 'text';
            if (element instanceof HTMLInputElement && lineTypes.has(element.type)) return 'line';
            return null;
        }
        // Sites lock fields while they send, so this counts only when typing starts.
        function locked(element) { return element.readOnly || element.disabled; }
        function read(element) { return (rich.has(element) || element.isContentEditable ? element.textContent : element.value) || ''; }
        function remember(event) {
            const element = host(event.target);
            if (element && !before.has(element) && !locked(element) && kind(element)) before.set(element, read(element));
        }
        function changed(element) {
            const now = read(element).trim();
            const start = before.has(element) ? before.get(element) : (element.defaultValue || '');
            return now !== '' && now !== String(start).trim();
        }
        function measure() {
            clearTimeout(timer); timer = 0;
            let lines = 0, text = false, awaited = false;
            for (const element of touched) {
                // A site can take a form away or hide it while it sends, and bring it back when that fails.
                const recent = performance.now() - submitted.get(element) < 120000;
                if (!element.isConnected) {
                    if (recent) awaited = true; else touched.delete(element);
                    continue;
                }
                const type = kind(element);
                if (!type || !changed(element)) continue;
                if (submitted.has(element) && !element.checkVisibility()) { awaited ||= recent; continue; }
                if (type === 'text') text = true; else lines += 1;
            }
            update(text || lines >= 2, awaited);
        }
        function update(value, awaited) {
            // Only a page with unsent text is watched, so a site that empties or removes it is noticed. While a
            // form just sent is away or hidden, that includes what can show it again.
            const watch = value ? 'text' : awaited ? 'form' : '';
            if (watch !== watching) {
                watching = watch;
                if (observer) observer.disconnect();
                observer = watch ? new MutationObserver(() => schedule()) : null;
                const changes = {childList: true, subtree: true, characterData: true};
                if (watch === 'form') changes.attributeFilter = ['class', 'style', 'hidden', 'open'];
                if (observer) observer.observe(document, changes);
            }
            if (value === edited) return;
            edited = value;
            post(value);
        }
        function schedule() { if (!timer) timer = setTimeout(measure, 250); }
        function recheck() { if (edited) { schedule(); setTimeout(schedule, 1500); } }
        function track(event) {
            if (!event.isTrusted) return;
            const element = host(event.target);
            if (!element || locked(element) || !kind(element)) return;
            if (element.isContentEditable) rich.add(element);
            touched.add(element); submitted.delete(element);
            measure();
        }
        // A site that has sent a form empties, hides or removes it, sometimes much later and without
        // changing anything the observer sees. So this looks again for two minutes, less and less often.
        function follow(delay) {
            clearTimeout(following);
            following = setTimeout(() => { measure(); if (touched.size && delay < 60000) follow(delay * 2); }, delay);
        }
        function sent(event) {
            const form = event.target;
            for (const element of touched) {
                if (element.form === form || form.contains(element)) submitted.set(element, performance.now());
            }
            follow(250);
        }
        document.addEventListener('focusin', remember, true);
        document.addEventListener('beforeinput', remember, true);
        document.addEventListener('input', track, true);
        document.addEventListener('change', track, true);
        document.addEventListener('submit', sent, true);
        document.addEventListener('reset', () => setTimeout(measure, 0), true);
        document.addEventListener('focusout', recheck, true);
        document.addEventListener('click', recheck, true);
        document.addEventListener('keydown', event => { if (event.key === 'Enter') recheck(); }, true);
        window.addEventListener('popstate', recheck);
        window.addEventListener('hashchange', recheck);
        window.addEventListener('pageshow', () => { if (edited) post(true); });
        // Timers all but stop in a page that isn't on screen.
        document.addEventListener('visibilitychange', () => { if (touched.size) measure(); });
        window.addEventListener('pagehide', () => { if (edited) post(false); });
        })();
        """

    private static let paintScript = """
        (() => {
            if (window.orivTabPaint) return;
            window.orivTabPaint = true;
            const observer = new PerformanceObserver(list => {
                if (list.getEntries().some(e => e.name === 'first-contentful-paint')) {
                    window.webkit.messageHandlers.tabPaint.postMessage(performance.timeOrigin);
                    observer.disconnect();
                }
            });
            observer.observe({type:'paint', buffered:true});
        })();
        """

    private func identifyPaintedDocument(_ view: WKWebView) {
        #if os(macOS) && ORIV_BENCH
        guard !BenchmarkOptions.disabled.contains("tab-paint") else { return }
        #endif
        let revision = documentRevision
        view.callAsyncJavaScript("return {id:performance.timeOrigin,painted:performance.getEntriesByType('paint').some(e=>e.name==='first-contentful-paint')};",
            arguments:[:],in:nil,in:.world(name:"OrivTabState")) { [weak self,weak view] result in
                guard let self, !self.isClosed, self.backingWebView === view, self.documentRevision == revision,
                      let value = (try? result.get()) as? [String:Any], let id = value["id"] as? Double else { return }
                self.expectedPaintDocument = id
                if value["painted"] as? Bool == true || self.paintedDocuments.contains(id) { self.markPainted() }
            }
    }
    func recordFirstPaint(_ id: Double) {
        guard !isClosed, id.isFinite else { return }
        // At most a few messages can race a commit; never retain an unbounded
        // document history or accept a previous document's delayed signal.
        if paintedDocuments.count >= 4 { paintedDocuments.removeAll() }
        paintedDocuments.insert(id)
        if expectedPaintDocument == id { markPainted() }
    }
    private func markPainted() {
        guard !hasRenderedContent else { return }
        hasRenderedContent = true
        guard isProfileActive, !isRestoringWebView, switchPresentation == nil,
              let url = backingWebView?.url, AddressResolver.isWebURL(url) else { return }
        onDocumentPainted?(url)
    }
    private func invalidateSwitchSnapshot() {
        snapshotGeneration += 1; snapshotCache?.remove(id)
    }
    #if os(macOS)
    public func captureProfileSwitchSnapshot() { captureSwitchSnapshot() }
    #endif

    private func captureSwitchSnapshot() {
        #if os(macOS) && ORIV_BENCH
        guard !BenchmarkOptions.disabled.contains("snapshot") else { return }
        #endif
        guard !isClosed, hasRenderedContent, !isRestoringWebView, let view = backingWebView,
              view.bounds.width > 0, view.bounds.height > 0, let cache = snapshotCache,
              let token = cache.beginCapture() else { return }
        let generation = snapshotGeneration, revision = documentRevision
        let viewport = view.bounds
        #if os(macOS)
        let topInset = view.obscuredContentInsets.top
        let scale = view.window?.backingScaleFactor ?? 2
        let color = view.underPageBackgroundColor.usingColorSpace(.sRGB)
        if let color { lastPageBackground = ChromeColor(color.redComponent,color.greenComponent,color.blueComponent) }
        #else
        let scale = view.traitCollection.displayScale
        let topInset: CGFloat = 0
        var r:CGFloat = 0, g:CGFloat = 0, b:CGFloat = 0, a:CGFloat = 0
        if view.underPageBackgroundColor.getRed(&r,green:&g,blue:&b,alpha:&a) { lastPageBackground = ChromeColor(r,g,b) }
        #endif
        let config = WKSnapshotConfiguration()
        config.rect = viewport
        config.snapshotWidth = NSNumber(value: min(view.bounds.width,view.bounds.width/view.bounds.height*CGFloat(TabSnapshotCache.maximumDimension),CGFloat(TabSnapshotCache.maximumDimension))/max(1,scale))
        // Flush pending drawing: didFinish can precede presentation on iOS.
        // The callback never blocks selection, nor initiates a page load.
        config.afterScreenUpdates = true
        view.takeSnapshot(with:config) { [weak self,weak view,weak cache] image,_ in
            guard let cache else { return }
            guard let self, let view, !self.isClosed,
                  self.snapshotGeneration == generation, self.documentRevision == revision,
                  self.backingWebView === view, view.bounds == viewport, let image else { _ = cache.finishCapture(token); return }
            #if os(macOS)
            let cg = image.cgImage(forProposedRect:nil,context:nil,hints:nil)
            #else
            let cg = image.cgImage
            #endif
            guard let cg else { _ = cache.finishCapture(token); return }
            // Scaling and compressing take a few milliseconds, just as the next page is about to
            // appear, so they stay off the main thread. The capture's deadline covers them too.
            Task { @MainActor [weak self, weak cache] in
                let snapshot = await TabSnapshotCache.compressed(cg, pointSize: viewport.size, topInset: topInset)
                guard let cache, cache.finishCapture(token), let self, !self.isClosed,
                      self.snapshotGeneration == generation, self.documentRevision == revision, let snapshot else { return }
                cache.insert(snapshot, for: self.id)
            }
        }
    }

    public func close() {
        guard !isClosed else { return }
        isClosed = true
        isLoading = false
        invalidateSwitchSnapshot()
        snapshotCache = nil
        cancelPendingHistory()
        if let view = backingWebView { releaseWebView(view) }
        onWebViewDiscarded = nil; onWebViewCreated = nil
        savedInteractionState = nil; savedViewSize = nil; savedScrollOffset = nil
        if let controller = configuration?.userContentController { adBlocker?.detach(from: controller) }
        configuration?.userContentController.removeScriptMessageHandler(forName: CookieConsent.handler, contentWorld: CookieConsent.world)
        configuration?.userContentController.removeScriptMessageHandler(forName: "editedField", contentWorld: .world(name: "OrivTabState"))
        configuration?.userContentController.removeScriptMessageHandler(forName: "tabPaint", contentWorld: .world(name: "OrivTabState"))
        #if os(macOS)
        configuration?.userContentController.removeScriptMessageHandler(forName: "tabAudio", contentWorld: .page)
        configuration?.userContentController.removeScriptMessageHandler(forName: "displayCaptureRequested", contentWorld: .page)
        if let controller = configuration?.userContentController { passwordFields.uninstall(from: controller) }
        #endif
        if let controller = configuration?.userContentController { passwordForms.uninstall(from: controller) }
        configuration = nil; unusedDataStore = nil
    }

    private func releaseWebView(_ view: WKWebView) {
        loadedProtections = nil; pendingProtections = nil
        stopHidingItems()
        leaveTranslation()
        closeSummary()
        checkedLanguageRevision = -1
        hasHiddenItems = false
        #if os(macOS)
        reloadsWhenReady = false
        // The page can outlive the tab; its inspector window goes with the tab.
        WebInspector.close(in: view)
        passwordFields.reset()
        hoverLink(nil)
        #endif
        passwordForms.reset()
        #if os(macOS)
        (view.uiDelegate as? any SessionWebUIDelegate)?.cancelPendingPanel()
        #endif
        // Unregister adapters while the outgoing view is still available.
        onWebViewDiscarded?()
        onAuthentication = nil
        policyGeneration += 1
        requestedNavigation = nil
        observations.removeAll()
        #if os(macOS)
        resetAudio()
        #else
        endRefreshing()
        view.findInteraction?.dismissFindNavigator()
        #endif
        // The view can outlive this tab: WebKit's fullscreen or Picture in Picture window,
        // or any other holder, keeps its page running. Silence it now instead of relying on
        // deallocation, so a closed or discarded tab never keeps playing.
        view.closeAllMediaPresentations(completionHandler: nil)
        view.setAllMediaPlaybackSuspended(true, completionHandler: nil)
        view.pauseAllMediaPlayback(completionHandler: nil)
        view.navigationDelegate = nil
        view.uiDelegate = nil
        view.stopLoading()
        backingWebView = nil
        WebContentProcesses.shared.tabDidChange()
        hasActiveDownloads = nil
        didStartDownload = false
    }

    public func refreshContentBlocking() {
        guard let view = backingWebView, let adBlocker else { return }
        // What is ready counts at once, above all Off and a site's exception.
        adBlocker.refreshPrepared(on: view.configuration.userContentController)
        guard !adBlocker.canApplyWithoutPreparing else { return }
        // The rest reaches the page by itself. Navigation reports a preparation failure before loading.
        Task { try? await adBlocker.prepare() }
    }

    private func refresh() {
        guard let view = backingWebView else { return }
        refresh(from: view)
    }

    private func refreshHistoryView() {
        guard let view = backingWebView else { return }
        refresh(from: view)
        observeHistory(from: view)
    }

    /// A single character can contain an arbitrary number of combining marks.
    private static func pageTitle(_ value: String) -> String {
        String(String(value.unicodeScalars.prefix(16_000)).prefix(4_000))
    }

    func refresh(from view: WKWebView) {
        guard !isClosed else { return }
        let previous = record
        // Display the actual document URL even for about/blob pages. Never leave an
        // earlier HTTPS origin in the address bar after the document has changed.
        // During a refused load WebKit can report the initial blank document.
        // Keep the address that the user can retry.
        // A redirect to another app's link isn't a page either.
        if failedAddress == nil, let current = view.url, !ExternalAppLink.mayOpen(current),
           requestedNavigation == nil || current.absoluteString != "about:blank" { url = current }
        if let currentTitle = view.title, !currentTitle.isEmpty { title = Self.pageTitle(currentTitle) }
        // WebKit may still report a provisional load while the failed page is shown.
        // Explicit loads and didStartProvisionalNavigation clear the error before retrying.
        isLoading = errorMessage == nil && view.isLoading
        progress = view.estimatedProgress
        canGoBack = view.canGoBack
        canGoForward = view.canGoForward
        hasOnlySecureContent = view.hasOnlySecureContent
        isCapturingCamera = view.cameraCaptureState != .none
        isCapturingMicrophone = view.microphoneCaptureState != .none
        let current = record
        if current != previous {
            var renamed = previous
            renamed.title = current.title
            let page = (document: documentRevision, url: current.url)
            if renamed == current, let titledPage, titledPage == page { onLaterTitle?() }
            else {
                titledPage = renamed == current ? page : nil
                onChange?()
            }
        }
        // An app-like site moved to another of its pages without loading one.
        if previous.url?.path != url?.path {
            if hasHiddenItems { applyHiddenItems() }
            closeSummary()
        }
        if previous.url?.host == url?.host, TitleCount.isCountChange(from: previous.title, to: title) { countedHost = url?.host }
        if previous.title != title || previous.url != url { observeHistory(from: view) }
    }

    private func observeHistory(from view: WKWebView) {
        guard recordHistoryVisit != nil, backingWebView === view,
              let previous = historyDocumentURL, let current = view.url else { return }
        if current == previous {
            historyCandidate?.cancel()
            historyCandidate = nil
            historyCandidateURL = nil
            if var visit = activeHistoryVisit, visit.url == current, let title = view.title,
               !title.isEmpty, visit.title != Self.pageTitle(title) {
                visit.title = Self.pageTitle(title)
                activeHistoryVisit = visit
                correctHistoryTitle?(visit.id, current, visit.title)
            }
            return
        }
        guard AddressResolver.isWebURL(current), historyCandidateURL != current else { return }
        historyCandidate?.cancel()
        historyCandidateURL = current
        historyCandidate = Task { @MainActor [weak self, weak view] in
            do {
                try await Task.sleep(for: .milliseconds(180))
                // A typed or clicked load changes the URL before didStartProvisionalNavigation,
                // which can arrive late. Wait for loading to settle: a real navigation then
                // resets historyDocumentURL and is recorded (or excluded) by its own callbacks.
                var waited = 0
                while let view, view.isLoading, waited < 300 { try await Task.sleep(for: .milliseconds(100)); waited += 1 }
            } catch { return }
            guard let self else { return }
            self.historyCandidate = nil
            self.historyCandidateURL = nil
            guard let view, !self.isClosed, self.backingWebView === view,
                  view.url == current, self.historyDocumentURL == previous else { return }
            self.saveHistoryVisit(current, title: view.title, typed: self.typedURL == current, shared: false)
            self.typedURL = nil
            self.typedNavigation = nil
        }
    }

    private func saveHistoryVisit(_ url: URL, title: String?, typed: Bool, shared: Bool) {
        guard AddressResolver.isWebURL(url), let recordHistoryVisit else { return }
        let title = title.flatMap { $0.isEmpty ? nil : $0 } ?? url.host ?? "Website"
        let visit = HistoryEntry(title: Self.pageTitle(title), url: url, typedCount: typed ? 1 : 0)
        historyDocumentURL = url
        activeHistoryVisit = visit
        recordHistoryVisit(visit, shared)
    }

    func cancelPendingHistory() {
        historyCandidate?.cancel()
        historyCandidate = nil
        historyCandidateURL = nil
        activeHistoryVisit = nil
        if historyDocumentURL != nil { historyDocumentURL = backingWebView?.url }
    }

    /// Optional document work starts only after navigation and restoration
    /// finish and the native destination cover is gone. Each readiness edge
    /// uses the store's coalescing/cache, never a sidebar presentation task.
    private func notifyDocumentReady() {
        guard !isClosed, isProfileActive, finishedDocumentRevision == documentRevision,
              !isLoading, !isRestoringWebView, hasRenderedContent, switchPresentation == nil,
              let view = backingWebView, !view.isLoading, let url = view.url,
              AddressResolver.isWebURL(url) else { return }
        onDocumentReady?(url)
        checkLanguage(of: url, in: view)
        #if os(macOS)
        reloadIfReady()
        #endif
    }

    public static let navigationStarted = Notification.Name("OrivNavigationStarted")

    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard !isClosed, backingWebView === webView else { return }
        #if os(macOS)
        passwordFields.reset()
        #endif
        passwordForms.reset()
        cancelPendingHistory()
        historyDocumentURL = nil
        historyNavigation = nil
        historyResponseAllowed = true
        finishedDocumentRevision = nil
        if applyingRestoration { finishScrollRestoration() }
        expectedPaintDocument = nil; paintedDocuments.removeAll(); hasRenderedContent = false
        // A retained discard image remains until restoration paints. Ordinary
        // navigation cannot reuse a screenshot of the previous document.
        if !isRestoringWebView { invalidateSwitchSnapshot() }
        // Server/HTTPS upgrade redirects keep their WKNavigation identity.
        // A replacement, including a script navigation, cannot inherit consent.
        if let previous = pendingHTTPUpgrade?.navigation, previous !== navigation {
            pendingHTTPUpgrade = nil
        } else { pendingHTTPUpgrade?.navigation = navigation }
        #if os(iOS)
        webView.findInteraction?.dismissFindNavigator()
        #endif
        NotificationCenter.default.post(name: Self.navigationStarted, object: webView)
        documentRevision += 1
        dismissError()
        hasLoaded = true
        findResult = nil; findMatchCount = nil; findMatchIndex = nil; findMatchText = nil
        #if os(macOS)
        findQuery = nil
        #endif
        refresh(from: webView)
    }
    #if DEBUG
    public static let navigationCommitted = Notification.Name("OrivNavigationCommitted")
    #endif
    #if os(iOS)
    public static let documentCommitted = Notification.Name("OrivDocumentCommitted")
    #endif

    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard !isClosed, backingWebView === webView else { return }
        committedDocumentRevision = documentRevision
        // A change made while the page was arriving came too late for it.
        loadedProtections = pendingProtections.flatMap { $0.url?.host == webView.url?.host ? $0 : nil }
            ?? protections(for: webView.url).map { (url: webView.url, protections: $0) }
        pendingProtections = nil
        #if os(macOS)
        if agentLead == .loading { agentLead = .shown }
        if let agent, !agent.opened, webView.url.map({ agentAllows?($0) == true }) != true { agentLeft?() }
        // The page that arrives now has the extensions already.
        reloadsWhenReady = false
        #endif
        // A cross-site navigation can move the tab to another web content process.
        WebContentProcesses.shared.tabDidChange()
        #if os(macOS)
        resetAudio()
        #endif
        if let request = requestedNavigation, request.navigation === navigation {
            // WebKit can substitute its initial blank document for a refused
            // request without delivering a provisional error to the delegate.
            if webView.url?.absoluteString == "about:blank" {
                showNavigationError(Self.refusedAddressMessage, destination: request.url)
                return
            }
            requestedNavigation = nil
        }
        cookieBannerResult = nil
        identifyPaintedDocument(webView)
        #if os(iOS)
        NotificationCenter.default.post(name:Self.documentCommitted,object:webView)
        #endif
        #if DEBUG
        NotificationCenter.default.post(name: Self.navigationCommitted, object: webView)
        #endif
        httpWarningURL = nil
        pendingHTTPUpgrade = nil
        committedNavigationMethod = pendingNavigationMethod
        committedNavigationHasBody = pendingNavigationHasBody
        pendingNavigationHasBody = false
        pendingNavigationMethod = nil
        contentProcessTerminated = false
        editedFrames.removeAll()
        hasEditedFields = false
        hasRequestedDisplayCapture = false
        #if os(macOS)
        updateInactiveScheduling()
        #endif
        refresh(from: webView)
        // Before the new page first draws, so it never appears at the last site's size.
        applyZoom()
        stopHidingItems()
        leaveTranslation()
        closeSummary()
        applyHiddenItems()
        #if os(macOS)
        hoverLink(nil)
        #endif
        if historyResponseAllowed, let committed = webView.url, AddressResolver.isWebURL(committed) {
            if isRestoringWebView || isReloadingForgottenSite {
                historyDocumentURL = committed
            } else {
                historyNavigation = navigation
                let typed = typedNavigation.map { $0 === navigation } ?? (typedURL == committed)
                saveHistoryVisit(committed, title: webView.title, typed: typed, shared: true)
            }
        }
        typedNavigation = nil
        typedURL = nil
        applySiteSettings()
    }
    /// Records whether one frame holds unsent typed text. The tab has edited fields while any frame does.
    func recordFieldEdit(_ edited: Bool = true, frame: String = "") {
        guard !isClosed else { return }
        if edited { editedFrames.insert(frame) } else { editedFrames.remove(frame) }
        if hasEditedFields == editedFrames.isEmpty { hasEditedFields = !editedFrames.isEmpty }
    }
    func recordDisplayCaptureRequest() {
        guard !isClosed else { return }
        hasRequestedDisplayCapture = true
        #if os(macOS)
        updateInactiveScheduling()
        #endif
    }
    fileprivate func ownsMessage(from view: WKWebView?) -> Bool {
        !isClosed && view != nil && view === backingWebView
    }
    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !isClosed, backingWebView === webView else { return }
        if let request = requestedNavigation, request.navigation === navigation {
            requestedNavigation = nil
            if webView.url == nil || webView.url?.absoluteString == "about:blank" {
                showNavigationError(Self.refusedAddressMessage, destination: request.url)
                return
            }
        }
        isReloadingForgottenSite = false
        restoreScrollPosition(force:true)
        // Empty pages, PDFs and unsupported Paint Timing documents must also
        // become usable. The host's afterScreenUpdates barrier still runs.
        hasRenderedContent = true
        endRefreshing()
        refresh(from: webView)
        finishedDocumentRevision = documentRevision
        notifyDocumentReady()
        observeHistory(from: webView)
    }
    public func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        guard backingWebView === webView else { return }
        adBlocker?.applyPrepared(to: webView.configuration.userContentController,
                                url: webView.url, isPrivate: isPrivate)
        prepareHiddenItems(for: webView.url, on: webView.configuration.userContentController)
    }
    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard !isClosed, backingWebView === webView else { return }
        handle(error, navigation: navigation, provisional: true)
    }
    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard !isClosed, backingWebView === webView else { return }
        let code = (error as NSError).code
        if let visit = activeHistoryVisit, historyNavigation === navigation, code != NSURLErrorCancelled, code != 102 {
            discardHistoryVisit?(visit.id)
            cancelPendingHistory()
            historyDocumentURL = nil
        }
        handle(error, navigation: navigation, provisional: false)
    }
    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard !isClosed, backingWebView === webView else { return }
        #if os(macOS)
        (webView.uiDelegate as? any SessionWebUIDelegate)?.cancelPendingPanel()
        #endif
        policyGeneration += 1
        WebContentProcesses.shared.tabDidChange()
        hasRenderedContent = false
        endRefreshing()
        isLoading = false
        contentProcessTerminated = true
        var message = "This tab’s website process stopped. Reload to continue."
        if hasEditedFields {
            message += " Automatic recovery is paused because this page contains edited fields."
        } else if (pendingNavigationMethod ?? committedNavigationMethod) != "GET" || committedNavigationMethod == "POST" || pendingNavigationHasBody || committedNavigationHasBody {
            message += " Automatic recovery cannot safely replay this page’s request."
        }
        errorMessage = message
        recoverContentProcessIfPossible()
    }

    private func recoverContentProcessIfPossible() {
        // Reload the existing view in its original (including ephemeral private) store.
        // No tab, navigation record, history entry or continuity record is exported here.
        guard contentProcessTerminated, isSelected, isProfileActive, !isClosed,
              !hasEditedFields, (pendingNavigationMethod ?? committedNavigationMethod) == "GET",
              !pendingNavigationHasBody, !committedNavigationHasBody,
              committedNavigationMethod != "POST", let view = backingWebView,
              view.url.map(AddressResolver.isWebURL) == true else { return }
        let now = recoveryClock()
        guard lastAutomaticReload.map({ now - $0 >= 30 }) ?? true else { return }
        lastAutomaticReload = now
        contentProcessTerminated = false
        errorMessage = nil
        isLoading = true
        view.reload()
    }

    func recordAllowedMainFrameNavigation(_ request: URLRequest) {
        lastAllowedAddress = request.url
        pendingNavigationMethod = request.httpMethod?.uppercased() ?? "GET"
        pendingNavigationHasBody = request.httpBody != nil || request.httpBodyStream != nil
        pendingProtections = protections(for: request.url).map { (url: request.url, protections: $0) }
    }
    private func handle(_ error: Error, navigation: WKNavigation?, provisional: Bool) {
        let request = requestedNavigation
        if let request, request.navigation !== navigation { return }
        requestedNavigation = nil
        isRestoringWebView = false; savedScrollOffset = nil; applyingRestoration = false
        endRefreshing()
        let nsError = error as NSError
        // Only a failed upgrade of an original HTTP GET may offer consent.
        // Explicit HTTPS URLs, certificate errors, unrelated/stale failures,
        // form submissions and history traversals never become bypasses.
        let connectionErrors = [NSURLErrorTimedOut, NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost,
                                NSURLErrorNetworkConnectionLost, NSURLErrorSecureConnectionFailed]
        let failedURL = nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL
            ?? (nsError.userInfo[NSURLErrorFailingURLStringErrorKey] as? String).flatMap(URL.init(string:))
        if nsError.domain == NSURLErrorDomain, connectionErrors.contains(nsError.code),
           let attempt = pendingHTTPUpgrade, attempt.navigation === navigation, let failedURL {
            let original = attempt.url
            var upgraded = URLComponents(url:original,resolvingAgainstBaseURL:false)
            upgraded?.scheme = "https"
            if upgraded?.port == 80 { upgraded?.port = nil }
            if Self.sameHTTPAttempt(original,failedURL) || upgraded?.url == failedURL {
                pendingHTTPUpgrade = nil; httpWarningURL = original
                errorMessage = nil; isLoading = false
                return
            }
        }
        let certificateCodes = [NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateUntrusted,
                                NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid,
                                NSURLErrorClientCertificateRejected, NSURLErrorClientCertificateRequired]
        if nsError.domain == NSURLErrorDomain && certificateCodes.contains(nsError.code) {
            pendingHTTPUpgrade = nil
            httpWarningURL = nil
        }
        // Stop, superseded loads, external handoffs and downloads are expected.
        guard !(nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled),
              !(nsError.domain == "WebKitErrorDomain" && nsError.code == 102 && request == nil) else { return }
        let attempted = provisional ? request?.url : nil
        showNavigationError(error.localizedDescription, destination: attempted)
    }

    private func showNavigationError(_ message: String, destination: URL?) {
        requestedNavigation = nil
        failedAddress = destination
        if let destination, url != destination {
            url = destination
            title = URLDisplay.site(destination) ?? "Website"
            onChange?()
        }
        isLoading = false
        endRefreshing()
        errorMessage = message
    }

    public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        self.webView(webView, decidePolicyFor: navigationAction, preferences: WKWebpagePreferences()) { policy, _ in decisionHandler(policy) }
    }
    public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                        preferences: WKWebpagePreferences,
                        decisionHandler preferencesHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        let decisionHandler: @MainActor (WKNavigationActionPolicy) -> Void = { preferencesHandler($0, preferences) }
        guard !isClosed, backingWebView === webView else { decisionHandler(.cancel); return }
        guard let url = navigationAction.request.url else { decisionHandler(.cancel); return }
        let mainFrame = navigationAction.targetFrame?.isMainFrame == true
        #if os(macOS)
        notePerson(navigationAction)
        if agent != nil, agentLeads, mainFrame, agentAllows?(url) != true {
            agentStop = .otherSite(url)
            requestedNavigation = nil
            decisionHandler(.cancel)
            return
        }
        #endif
        let kind: PrivacyNavigationKind = navigationAction.navigationType == .backForward ? .backForward : navigationAction.navigationType == .reload ? .reload : .newNavigation
        if !allowsJavaScript { preferences.allowsContentJavaScript = false }
        if prefersDesktopSite { preferences.preferredContentMode = .desktop }
        if mainFrame {
            settings?.privacy.apply(to: preferences, request: navigationAction.request, isPrivate: isPrivate)
            let enabled = (settings?.privacy.isEnabled(.linkCleaning, for: url, isPrivate: isPrivate) ?? true) && (settings?.privacy.isEnabled(.linkCleaning, for: webView.url, isPrivate: isPrivate) ?? true)
            if pendingCleanedURL == url { pendingCleanedURL = nil }
            else if !navigationAction.shouldPerformDownload,
                    let replacement = NavigationCleaningPolicy.replacement(for: navigationAction.request, source: webView.url ?? navigationAction.sourceFrame.request.url, isMainFrame: true, kind: kind, enabled: enabled),
                    settings?.privacy.isEnabled(.linkCleaning, for: replacement, isPrivate: isPrivate) ?? true {
                pendingCleanedURL = replacement
                let original = navigationAction.request
                var request = original
                if replacement.host != url.host || replacement.scheme != url.scheme || replacement.port != url.port {
                    // Never forward wrapper credentials, cookies or referrer headers to the destination.
                    request = URLRequest(url: replacement, cachePolicy: original.cachePolicy, timeoutInterval: original.timeoutInterval)
                } else {
                    request.url = replacement
                }
                let replacesRequestedNavigation = requestedNavigation?.url == url
                decisionHandler(.cancel)
                let navigation = webView.load(request)
                if replacesRequestedNavigation {
                    requestedNavigation = navigation.map { ($0, replacement) }
                    if navigation == nil { showNavigationError(Self.refusedAddressMessage, destination: replacement) }
                }
                return
            }
            if preferences.preferredHTTPSNavigationPolicy == .errorOnFailure {
                // A redirected HTTPS request belongs to the same upgrade;
                // preserve its original HTTP destination until commit/failure.
                // Explicit links/forms/history actions replace that attempt.
                if url.scheme == "http" || navigationAction.navigationType != .other {
                    recordHTTPUpgrade(navigationAction.request,kind:kind)
                }
            } else { pendingHTTPUpgrade = nil }
        }
        let scheme = url.scheme?.lowercased() ?? ""
        // WebKit rejects the document load but can ask the UI delegate to create a
        // blank popup first. Cancel the new-window request before creating a tab.
        if scheme == "data", navigationAction.targetFrame == nil, !navigationAction.shouldPerformDownload {
            decisionHandler(.cancel); return
        }
        if ["http", "https"].contains(scheme), !AddressResolver.isWebURL(url) { decisionHandler(.cancel); return }
        #if os(macOS)
        if navigationAction.navigationType == .linkActivated, navigationAction.modifierFlags.contains(.command), AddressResolver.isWebURL(url) {
            onOpenLink?(url, navigationAction.modifierFlags.contains(.shift)); decisionHandler(.cancel); return
        }
        if navigationAction.navigationType == .linkActivated, !navigationAction.shouldPerformDownload, AddressResolver.isWebURL(url) {
            if navigationAction.modifierFlags.intersection([.shift, .option, .control]) == .shift, onPreviewLink?(url) == true {
                decisionHandler(.cancel); return
            }
            if navigationAction.targetFrame == nil, staysInPlace?() == true {
                decisionHandler(.cancel); webView.load(navigationAction.request); return
            }
        }
        #endif
        if ["http", "https", "about", "blob", "data"].contains(scheme) {
            let policy: WKNavigationActionPolicy = navigationAction.shouldPerformDownload ? .download : .allow
            #if os(macOS)
            if policy == .download, refusesForAgent { decisionHandler(.cancel); return }
            #endif
            if policy == .download, mainFrame { requestedNavigation = nil }
            let isMainFrame = navigationAction.targetFrame?.isMainFrame == true
            if navigationAction.targetFrame?.isMainFrame == true, policy == .allow {
                prepareHiddenItems(for: url, on: webView.configuration.userContentController)
            }
            guard navigationAction.targetFrame?.isMainFrame == true, let adBlocker else {
                if isMainFrame && policy == .allow { recordAllowedMainFrameNavigation(navigationAction.request) }
                decisionHandler(policy); return
            }
            policyGeneration += 1
            let generation = policyGeneration
            if adBlocker.applyIfPrepared(to:webView.configuration.userContentController,url:url,isPrivate:isPrivate) {
                if policy == .allow { recordAllowedMainFrameNavigation(navigationAction.request) }
                decisionHandler(policy)
                return
            }
            Task { @MainActor [weak self] in
                do {
                    if adBlocker.requiresRulePreparation { try await adBlocker.prepare() }
                    guard let self, !self.isClosed, self.policyGeneration == generation else {
                        decisionHandler(.cancel); return
                    }
                    adBlocker.applyPrepared(to: webView.configuration.userContentController, url: url, isPrivate: self.isPrivate)
                    if policy == .allow { self.recordAllowedMainFrameNavigation(navigationAction.request) }
                    decisionHandler(policy)
                } catch {
                    guard let self, !self.isClosed, self.policyGeneration == generation else {
                        decisionHandler(.cancel); return
                    }
                    self.isLoading = false
                    self.errorMessage = adBlocker.preparationError
                    decisionHandler(.cancel)
                }
            }
        } else {
            let redirected = mainFrame && webView.url == url, started = requestedNavigation?.url ?? lastAllowedAddress
            if mainFrame { requestedNavigation = nil }
            decisionHandler(.cancel)
            // With no page to stay on, the tab says why it's empty. Trying again asks again.
            if handleAppLink(navigationAction), redirected, webView.backForwardList.currentItem == nil {
                showNavigationError(Self.opensAppMessage, destination: started)
            }
        }
    }
    public func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                        decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        guard !isClosed, backingWebView === webView else { decisionHandler(.cancel); return }
        let http = navigationResponse.response as? HTTPURLResponse
        let disposition = http?.value(forHTTPHeaderField: "Content-Disposition")?
            .split(separator: ";", maxSplits: 1).first?.trimmingCharacters(in: .whitespaces).lowercased()
        let downloads = disposition == "attachment" || !navigationResponse.canShowMIMEType
        if navigationResponse.isForMainFrame {
            if downloads { requestedNavigation = nil }
            historyResponseAllowed = (http?.statusCode ?? 200) < 400 && !downloads
        }
        #if os(macOS)
        if downloads, refusesForAgent {
            if navigationResponse.isForMainFrame { agentStop = .download }
            decisionHandler(.cancel); return
        }
        #endif
        decisionHandler(downloads ? .download : .allow)
    }
    public func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        // WebKit declines a download nobody claims. Cancelling it this early can make WebKit
        // report a failure to a receiver it has already removed.
        guard !isClosed, backingWebView === webView else { return }
        didStartDownload = true
        onDownload?(download)
        #if os(macOS)
        updateInactiveScheduling()
        #endif
    }
    public func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        // WebKit declines a download nobody claims. Cancelling it this early can make WebKit
        // report a failure to a receiver it has already removed.
        guard !isClosed, backingWebView === webView else { return }
        didStartDownload = true
        onDownload?(download)
        #if os(macOS)
        updateInactiveScheduling()
        #endif
    }
    public func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping @MainActor @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard !isClosed, backingWebView === webView else { completionHandler(.cancelAuthenticationChallenge, nil); return }
        let method = challenge.protectionSpace.authenticationMethod
        guard [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest, NSURLAuthenticationMethodDefault].contains(method),
              let onAuthentication else { completionHandler(.performDefaultHandling, nil); return }
        onAuthentication(challenge, completionHandler)
    }
}

#if os(macOS)
@MainActor private final class TabAudioHandler: NSObject, WKScriptMessageHandler {
    private weak var tab: BrowserTab?
    init(tab: BrowserTab) { self.tab = tab }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let tab, tab.ownsMessage(from: message.webView), let body = message.body as? [String: Any],
              body["key"] as? String == tab.audioChannel, let frame = body["frame"] as? String,
              let audible = body["audible"] as? Bool else { return }
        tab.updateMediaFrame(frame, frame: message.frameInfo, hidden: body["hidden"] as? Bool == true)
        tab.recordAudio(frame: frame, audible: audible)
        guard frame.count <= 80 else { return }
        tab.recordMediaPresentation(frame: frame, active: body["presenting"] as? Bool == true)
    }
}

@MainActor private final class DisplayCaptureHandler: NSObject, WKScriptMessageHandler {
    private weak var tab: BrowserTab?
    init(tab: BrowserTab) { self.tab = tab }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if tab?.ownsMessage(from: message.webView) == true, message.body as? Bool == true { tab?.recordDisplayCaptureRequest() }
    }
}
#endif

@MainActor private final class EditedFieldHandler: NSObject, WKScriptMessageHandler {
    weak var tab: BrowserTab?
    init(tab: BrowserTab) { self.tab = tab }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard tab?.ownsMessage(from: message.webView) == true else { return }
        if let body = message.body as? [String: Any], let frame = body["frame"] as? String, let edited = body["edited"] as? Bool {
            tab?.recordFieldEdit(edited, frame: frame)
        } else if let edited = message.body as? Bool {
            tab?.recordFieldEdit(edited)
        }
    }
}

@MainActor private final class TabPaintHandler: NSObject, WKScriptMessageHandler {
    weak var tab: BrowserTab?
    init(tab: BrowserTab) { self.tab = tab }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard tab?.ownsMessage(from: message.webView) == true, message.frameInfo.isMainFrame, let id = message.body as? Double else { return }
        tab?.recordFirstPaint(id)
    }
}
