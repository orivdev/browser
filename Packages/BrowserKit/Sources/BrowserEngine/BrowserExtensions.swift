#if os(macOS)
import AppKit
import BrowserCore
import Observation
import WebKit

/// Runs the listed extensions a profile has added, in its regular tabs. A profile with none
/// has no controller at all, and private tabs are never given one.
@MainActor @Observable public final class BrowserExtensions {
    public enum State: Equatable, Sendable {
        /// `review`: Oriv lists a version that asks for more than the person agreed to.
        /// `notRemoved`: it's off, but its files are still here. It says whether it can come back.
        case adding, on, removing, review, failed(String), notRemoved(String)
    }

    public private(set) var states: [String: State] = [:]
    /// Added since Oriv opened. Pages in front get one when they're reloaded.
    public private(set) var added: Set<String> = []
    /// Moves when an extension changes its button's icon, title or badge.
    public private(set) var actionRevision = 0

    @ObservationIgnored weak var session: BrowserSession? { didSet { session?.tabs.forEach(opened) } }
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let storageID: UUID?
    @ObservationIgnored private let dataStore: WKWebsiteDataStore
    @ObservationIgnored private let catalog: [ListedExtension]
    @ObservationIgnored private var controller: WKWebExtensionController?
    @ObservationIgnored private var controllerAge: ContinuousClock.Instant?
    @ObservationIgnored private var delegate: ControllerDelegate?
    @ObservationIgnored private var contexts: [String: WKWebExtensionContext] = [:]
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var tabs: [UUID: ExtensionTab] = [:]
    /// Still starting since launch. Pages that arrived first are loaded again once, after the last.
    @ObservationIgnored private var starting: Set<String> = []
    @ObservationIgnored fileprivate lazy var window = ExtensionWindow(host: self)
    /// When the person last used each extension. An extension opens pages, tabs and links only then,
    /// so it can't interrupt with a welcome page or a question.
    @ObservationIgnored private var lastUse: [String: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var popUps: [String: WKWebExtension.Action] = [:]

    /// Shows an extension's pop-up from its button.
    @ObservationIgnored public var presentPopup: ((String, WKWebExtension.Action) -> Bool)?
    /// Shows one of an extension's own pages, such as its options.
    @ObservationIgnored public var openPage: ((ListedExtension, URL, WKWebViewConfiguration) -> Void)?
    @ObservationIgnored public var isPageOpen: ((ListedExtension) -> Bool)?
    /// Asks before opening another app's link for an extension.
    @ObservationIgnored public var openApp: ((ListedExtension, URL) -> Void)?
    @ObservationIgnored public var windowProvider: (() -> NSWindow?)?
    @ObservationIgnored var fetch: @Sendable (URL) async throws -> Data
    /// WebKit tells an extension it was just installed only when its controller is over five
    /// seconds old; before that it reports a browser launch. SponsorBlock makes its own ID on
    /// that message, and without one everybody would share an ID.
    @ObservationIgnored var settleTime: Duration = .milliseconds(5_300)

    /// WebKit crashes when the last holder of a process pool that served extensions goes away,
    /// so pools that did are kept until Oriv quits.
    private static var pools: [ObjectIdentifier: WKProcessPool] = [:]
    private static func keepPool(of configuration: WKWebViewConfiguration) {
        pools[ObjectIdentifier(configuration.processPool)] = configuration.processPool
    }
    /// Extensions' own pages share one pool, so turning them on and off keeps no more than that.
    private static let pagePool = WKProcessPool()

    init(directory: URL, storageID: UUID?, dataStore: WKWebsiteDataStore, catalog: [ListedExtension] = ListedExtension.all,
         fetch: @escaping @Sendable (URL) async throws -> Data = { try await ExtensionStore.fetch($0) }) {
        self.directory = directory
        self.storageID = storageID
        self.dataStore = dataStore
        self.catalog = catalog
        self.fetch = fetch
        let present = ExtensionStore.present(in: directory), removed = ExtensionStore.removed(in: directory)
        guard !present.isEmpty || !removed.isEmpty else { return }
        for item in catalog where present.contains(item.id) && !removed.contains(item.id) {
            guard let record = ExtensionStore.record(item.id, in: directory) else { continue }
            if record.version == item.version, record.access == item.access {
                startController()
                states[item.id] = .on
                starting.insert(item.id)
                tasks[item.id] = Task { [weak self] in
                    await self?.start(item)
                    self?.started(item)
                }
            } else if record.access == item.access {
                startController()
                states[item.id] = .adding
                tasks[item.id] = Task { [weak self] in await self?.replace(item, agreed: record) }
            } else { states[item.id] = .review }
        }
        for item in catalog where removed.contains(item.id) { states[item.id] = .removing }
        // One that left the list goes with everything it saved, like one whose removal didn't finish.
        let dropped = present.subtracting(catalog.map(\.id)).union(removed)
        if !dropped.isEmpty {
            Task { [weak self] in
                for id in dropped { await self?.finishRemoving(id, staysAway: true) }
            }
        }
    }

    public var available: [ListedExtension] { catalog }
    /// The ones that are running, in the list's order.
    public var active: [ListedExtension] { catalog.filter { states[$0.id] == .on } }

    // MARK: Adding and removing

    public func add(_ item: ListedExtension) {
        guard catalog.contains(item), states[item.id].map({ $0.isFailed || $0 == .review }) != false else { return }
        // Trying again isn't agreeing to more than before.
        let agreed = states[item.id]?.isFailed == true ? ExtensionStore.record(item.id, in: directory) : nil
        guard agreed == nil || agreed?.access == item.access else { states[item.id] = .review; return }
        states[item.id] = .adding
        startController()
        tasks[item.id] = Task { [weak self] in await self?.download(item, agreed: agreed) }
    }

    /// Takes the extension and everything it saved out of this profile.
    public func remove(_ item: ListedExtension) async {
        guard let state = states[item.id], state != .removing else { return }
        states[item.id] = .removing
        let staysAway = (try? ExtensionStore.markRemoved(item.id, in: directory)) != nil
        if let task = tasks.removeValue(forKey: item.id) {
            // It may be writing files, which would come back after this.
            task.cancel()
            await task.value
        }
        if let context = contexts.removeValue(forKey: item.id) { try? controller?.unload(context) }
        await finishRemoving(item.id, staysAway: staysAway)
        added.remove(item.id); lastUse[item.id] = nil; popUps[item.id] = nil
        stopControllerIfUnused()
        actionRevision += 1
        session?.sleepBackgroundPages { item.reaches($0) }
    }

    /// WebKit keeps a note of each identifier it has seen, even after its data is deleted, and would
    /// not tell an extension that's added again that it's new. So each addition has its own.
    private static func identifier(_ id: String, _ addition: UUID? = nil) -> String { "dev.oriv.extension.\(id)." + (addition?.uuidString ?? "") }

    /// Asking WebKit for local or sync sizes opens every extension's database and can break
    /// another extension's first write. Session records give us the identifiers even for
    /// unloaded extensions. We still delete all data types for the matching records.
    static func recordsForRemoval(in controller: WKWebExtensionController) async -> [WKWebExtension.DataRecord] {
        await controller.dataRecords(ofTypes: [.session])
    }

    /// `staysAway`: the removal is remembered, so what's left is deleted the next time Oriv opens.
    private func finishRemoving(_ id: String, staysAway: Bool) async {
        do {
            try await erase(id)
            states[id] = nil
        } catch {
            guard let name = catalog.first(where: { $0.id == id })?.name else { return }
            states[id] = .notRemoved(staysAway ? "\(name) is off, but Oriv couldn’t delete its files. It will try again the next time it opens."
                : "Oriv couldn’t remove \(name). It’s off for now, but it will be back the next time Oriv opens.")
        }
    }

    /// Deletes files and saved data, whether or not the extension ever started.
    private func erase(_ id: String) async throws {
        let controller = controller ?? makeController()
        let types = WKWebExtensionController.allExtensionDataTypes
        let records = await Self.recordsForRemoval(in: controller).filter { $0.uniqueIdentifier.hasPrefix(Self.identifier(id)) }
        if !records.isEmpty {
            await withCheckedContinuation { done in controller.removeData(ofTypes: types, from: records) { done.resume() } }
        }
        try ExtensionStore.remove(id, from: directory)
    }

    private func started(_ item: ListedExtension) {
        guard starting.remove(item.id) != nil, starting.isEmpty else { return }
        let running = active.filter { contexts[$0.id] != nil }
        session?.reloadEarlyPages { url in running.contains { $0.reaches(url) } }
    }

    /// Starts one that was added before, after checking its files again.
    private func start(_ item: ListedExtension) async {
        let directory = directory
        guard let folder = try? await Task.detached(priority: .userInitiated, operation: { try ExtensionStore.open(item, in: directory) }).value else {
            // Changed or damaged on this Mac, so it's downloaded again. That can take a while, too late to reload pages.
            started(item)
            guard !Task.isCancelled else { return }
            if let record = ExtensionStore.record(item.id, in: directory) { await replace(item, agreed: record) }
            else {
                states[item.id] = .failed("\(item.name) couldn’t start.")
                stopControllerIfUnused()
            }
            return
        }
        await load(item, from: folder, isNew: false)
    }
    private func replace(_ item: ListedExtension, agreed: ExtensionStore.Record) async {
        states[item.id] = .adding
        await download(item, agreed: agreed)
    }

    /// `agreed` is what the person accepted before; nil when they just did.
    private func download(_ item: ListedExtension, agreed: ExtensionStore.Record?) async {
        // Agreeing to a new version keeps what the old one saved.
        let fetch = fetch, directory = directory, kept = ExtensionStore.record(item.id, in: directory)?.addition
        do {
            let archive = try await fetch(item.download)
            try Task.checkCancellation()
            let folder: URL? = try await Task.detached(priority: .userInitiated) {
                if let agreed, try !agreed.covers(ExtensionStore.verified(archive, item).record) { return nil }
                return try ExtensionStore.install(archive, item, into: directory, addition: agreed?.addition ?? kept ?? UUID())
            }.value
            try Task.checkCancellation()
            guard let folder else { states[item.id] = .review; stopControllerIfUnused(); return }
            if agreed == nil, let age = controllerAge { try await Task.sleep(until: age + settleTime, clock: .continuous) }
            await load(item, from: folder, isNew: true)
        } catch {
            guard !Task.isCancelled else { return }
            states[item.id] = .failed((error as? ExtensionArchiveError)?.localizedDescription
                ?? "\(item.name) couldn’t be downloaded. Check your connection and try again.")
            stopControllerIfUnused()
        }
    }

    private func load(_ item: ListedExtension, from folder: URL, isNew: Bool) async {
        do {
            let webExtension = try await WKWebExtension(resourceBaseURL: folder)
            guard !Task.isCancelled, let controller else { return }
            guard let record = ExtensionStore.record(item.id, in: directory) else { throw CocoaError(.fileReadCorruptFile) }
            let context = WKWebExtensionContext(for: webExtension)
            // The same identifier at every launch keeps what the extension saved.
            context.uniqueIdentifier = Self.identifier(item.id, record.addition)
            // Adding it, after reading what it can see, is the consent to what this exact version declares.
            webExtension.requestedPermissions.forEach { context.setPermissionStatus(.grantedExplicitly, for: $0) }
            webExtension.allRequestedMatchPatterns.forEach { context.setPermissionStatus(.grantedExplicitly, for: $0) }
            try controller.load(context)
            contexts[item.id] = context
            states[item.id] = .on
            actionRevision += 1
            if isNew { added.insert(item.id); session?.sleepBackgroundPages { item.reaches($0) } }
        } catch {
            guard !Task.isCancelled else { return }
            states[item.id] = .failed("\(item.name) couldn’t start.")
            stopControllerIfUnused()
        }
    }

    func makeController() -> WKWebExtensionController {
        let configuration = storageID.map { WKWebExtensionController.Configuration(identifier: $0) } ?? .nonPersistent()
        let pages = WKWebViewConfiguration()
        // Extensions look for Safari's name to choose the code that suits WebKit.
        pages.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
        pages.processPool = Self.pagePool
        // Otherwise WebKit uses the Personal profile's cookies and caches for every profile.
        pages.websiteDataStore = dataStore
        configuration.webViewConfiguration = pages
        configuration.defaultWebsiteDataStore = dataStore
        return WKWebExtensionController(configuration: configuration)
    }

    private func startController() {
        guard controller == nil else { return }
        let controller = makeController(), delegate = ControllerDelegate(host: self)
        controller.delegate = delegate
        self.controller = controller; self.delegate = delegate
        controllerAge = .now
        controller.didOpenWindow(window)
        session?.tabs.forEach(opened)
    }

    private func stopControllerIfUnused() {
        guard contexts.isEmpty, !states.values.contains(where: { $0 == .adding || $0 == .on }) else { return }
        controller = nil; delegate = nil; controllerAge = nil; tabs = [:]
    }

    func shutdown() {
        tasks.values.forEach { $0.cancel() }; tasks = [:]
        contexts.values.forEach { try? controller?.unload($0) }; contexts = [:]
        controller = nil; delegate = nil; tabs = [:]
        presentPopup = nil; openPage = nil; isPageOpen = nil; openApp = nil; windowProvider = nil; popUps = [:]
    }

    /// Deletes what every extension saved for a profile that is being deleted.
    public static func removeData(storageID: UUID) async {
        let controller = WKWebExtensionController(configuration: .init(identifier: storageID))
        let types = WKWebExtensionController.allExtensionDataTypes, records = await recordsForRemoval(in: controller)
        guard !records.isEmpty else { return }
        await withCheckedContinuation { done in controller.removeData(ofTypes: types, from: records) { done.resume() } }
    }

    // MARK: Using one

    public func action(for item: ListedExtension) -> WKWebExtension.Action? {
        _ = actionRevision
        return contexts[item.id]?.action(for: session?.frontTab.flatMap(adapter(for:)))
    }

    /// What clicking the extension's button does.
    public func perform(_ item: ListedExtension) {
        lastUse[item.id] = .now
        contexts[item.id]?.performAction(for: session?.frontTab.flatMap(adapter(for:)))
    }

    public func hasOptions(_ item: ListedExtension) -> Bool { _ = actionRevision; return contexts[item.id]?.optionsPageURL != nil }
    /// What clicking Options does.
    public func openOptions(_ item: ListedExtension) {
        lastUse[item.id] = .now
        if let context = contexts[item.id], let url = context.optionsPageURL { show(url, in: context) }
    }

    /// Whether the person is using this extension now: its pop-up or page is open, or was a moment ago.
    fileprivate func isInUse(_ context: WKWebExtensionContext) -> Bool {
        guard session?.isProfileActive == true, let item = item(for: context) else { return false }
        return lastUse[item.id].map { ContinuousClock.now - $0 < .seconds(120) } == true
            || popUps[item.id]?.popupPopover?.isShown == true || isPageOpen?(item) == true
    }

    fileprivate func item(for context: WKWebExtensionContext) -> ListedExtension? {
        contexts.first { $0.value === context }.flatMap { found in catalog.first { $0.id == found.key } }
    }
    fileprivate func popUp(_ action: WKWebExtension.Action, for context: WKWebExtensionContext) -> Bool {
        guard isInUse(context), let item = item(for: context) else { return false }
        popUps[item.id] = action
        return presentPopup?(item.id, action) == true
    }

    /// Opens a page for an extension that's in use. Its own pages get their own window.
    fileprivate func open(_ url: URL, for context: WKWebExtensionContext, select: Bool) -> ExtensionTab? {
        guard isInUse(context), let session, let item = item(for: context) else { return nil }
        if url.scheme == context.baseURL.scheme, url.host() == context.baseURL.host() {
            show(url, in: context)
        } else if AddressResolver.isWebURL(url) {
            return adapter(for: session.addTab(url: url, select: select))
        } else if let scheme = url.scheme?.lowercased(), item.apps.contains(scheme) {
            openApp?(item, url)
        }
        return nil
    }
    private func show(_ url: URL, in context: WKWebExtensionContext) {
        guard let item = item(for: context), let configuration = context.webViewConfiguration else { return }
        openPage?(item, url, configuration)
    }
    fileprivate func openOptions(for context: WKWebExtensionContext) { if isInUse(context), let url = context.optionsPageURL { show(url, in: context) } }
    fileprivate func actionChanged() { actionRevision += 1 }

    // MARK: Tabs

    /// Gives a regular page the extensions, before WebKit creates its view.
    func prepare(_ configuration: WKWebViewConfiguration, isPrivate: Bool) {
        configuration.webExtensionController = isPrivate ? nil : controller
        if configuration.webExtensionController != nil { Self.keepPool(of: configuration) }
    }

    /// Whether a page needs a new view to get an extension: WebKit connects a view only as it's made.
    func needsNewView(_ view: WKWebView, at url: URL) -> Bool {
        guard let controller, view.configuration.webExtensionController !== controller else { return false }
        return active.contains { $0.reaches(url) }
    }

    fileprivate var visibleTabs: [BrowserTab] { session?.orderedTabs.filter { !$0.isPrivate } ?? [] }

    fileprivate func adapter(for tab: BrowserTab) -> ExtensionTab? {
        guard controller != nil, !tab.isPrivate else { return nil }
        if let known = tabs[tab.id], known.tab === tab { return known }
        let adapter = ExtensionTab(tab: tab, host: self)
        tabs[tab.id] = adapter
        return adapter
    }

    private func opened(_ tab: BrowserTab) { if let adapter = adapter(for: tab) { controller?.didOpenTab(adapter) } }

    func tabsChanged(from old: [BrowserTab], to new: [BrowserTab]) {
        guard let controller else { return }
        let before = Set(old.map(\.id)), after = Set(new.map(\.id))
        for id in before.subtracting(after) {
            if let adapter = tabs.removeValue(forKey: id) { controller.didCloseTab(adapter, windowIsClosing: false) }
        }
        new.filter { !before.contains($0.id) }.forEach(opened)
    }

    func selectionChanged(from old: BrowserTab?, to new: BrowserTab?) {
        guard let controller, let new, let adapter = adapter(for: new) else { return }
        controller.didActivateTab(adapter, previousActiveTab: old.flatMap(adapter(for:)))
    }

    func changed(_ tab: BrowserTab) {
        guard let controller, let adapter = tabs[tab.id] else { return }
        controller.didChangeTabProperties([.URL, .title, .loading, .pinned], for: adapter)
    }
}

extension BrowserExtensions.State {
    var isFailed: Bool { if case .failed = self { true } else { false } }
}

/// WebKit holds its delegate weakly, so this passes calls on.
@MainActor private final class ControllerDelegate: NSObject, WKWebExtensionControllerDelegate {
    weak var host: BrowserExtensions?
    init(host: BrowserExtensions) { self.host = host }

    func webExtensionController(_ controller: WKWebExtensionController, openWindowsFor extensionContext: WKWebExtensionContext) -> [any WKWebExtensionWindow] {
        host.map { [$0.window] } ?? []
    }
    func webExtensionController(_ controller: WKWebExtensionController, focusedWindowFor extensionContext: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        host?.window
    }
    func webExtensionController(_ controller: WKWebExtensionController, openNewTabUsing configuration: WKWebExtension.TabConfiguration, for extensionContext: WKWebExtensionContext) async throws -> (any WKWebExtensionTab)? {
        configuration.url.flatMap { host?.open($0, for: extensionContext, select: configuration.shouldBeActive) }
    }
    func webExtensionController(_ controller: WKWebExtensionController, openOptionsPageFor extensionContext: WKWebExtensionContext) async throws {
        host?.openOptions(for: extensionContext)
    }
    // An extension gets what its listed version declares, and nothing it asks for later.
    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissions permissions: Set<WKWebExtension.Permission>, in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext) async -> (Set<WKWebExtension.Permission>, Date?) { ([], nil) }
    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissionToAccess urls: Set<URL>, in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext) async -> (Set<URL>, Date?) { ([], nil) }
    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissionMatchPatterns matchPatterns: Set<WKWebExtension.MatchPattern>, in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext) async -> (Set<WKWebExtension.MatchPattern>, Date?) { ([], nil) }
    // No listed extension needs an app on this Mac.
    func webExtensionController(_ controller: WKWebExtensionController, sendMessage message: Any, toApplicationWithIdentifier applicationIdentifier: String?, for extensionContext: WKWebExtensionContext) async throws -> Any? {
        throw CocoaError(.featureUnsupported)
    }
    func webExtensionController(_ controller: WKWebExtensionController, connectUsing port: WKWebExtension.MessagePort, for extensionContext: WKWebExtensionContext) async throws {
        throw CocoaError(.featureUnsupported)
    }
    func webExtensionController(_ controller: WKWebExtensionController, didUpdate action: WKWebExtension.Action, forExtensionContext context: WKWebExtensionContext) {
        host?.actionChanged()
    }
    func webExtensionController(_ controller: WKWebExtensionController, presentActionPopup action: WKWebExtension.Action, for context: WKWebExtensionContext) async throws {
        guard host?.popUp(action, for: context) == true else { throw CocoaError(.featureUnsupported) }
    }
}

/// A regular tab, as extensions see it.
@MainActor final class ExtensionTab: NSObject, WKWebExtensionTab {
    fileprivate weak var tab: BrowserTab?
    private weak var host: BrowserExtensions?
    fileprivate init(tab: BrowserTab, host: BrowserExtensions) { self.tab = tab; self.host = host }

    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { host?.window }
    func indexInWindow(for context: WKWebExtensionContext) -> Int { host?.visibleTabs.firstIndex { $0 === tab } ?? NSNotFound }
    /// A sleeping tab stays asleep: extensions reach only pages that are loaded.
    func webView(for context: WKWebExtensionContext) -> WKWebView? { tab.flatMap { $0.isInstantiated ? $0.webView : nil } }
    func title(for context: WKWebExtensionContext) -> String? { tab?.displayTitle }
    func url(for context: WKWebExtensionContext) -> URL? { tab?.url }
    func isPinned(for context: WKWebExtensionContext) -> Bool { tab?.isPinned ?? false }
    func isLoadingComplete(for context: WKWebExtensionContext) -> Bool { !(tab?.isLoading ?? false) }
    func isPlayingAudio(for context: WKWebExtensionContext) -> Bool { tab?.isPlayingAudio ?? false }
    func isMuted(for context: WKWebExtensionContext) -> Bool { tab?.isAudioMuted ?? false }
    func zoomFactor(for context: WKWebExtensionContext) -> Double { tab?.pageZoom ?? 1 }
    func isSelected(for context: WKWebExtensionContext) -> Bool { tab.map { $0.id == host?.session?.selectedTabID } ?? false }
    // What an extension does to tabs happens only while it's being used.
    private func usable(_ context: WKWebExtensionContext) throws -> BrowserTab {
        guard let tab, host?.isInUse(context) == true else { throw CocoaError(.userCancelled) }
        return tab
    }
    func activate(for context: WKWebExtensionContext) async throws { host?.session?.selectTab(try usable(context).id) }
    func loadURL(_ url: URL, for context: WKWebExtensionContext) async throws {
        let tab = try usable(context)
        if AddressResolver.isWebURL(url) { tab.navigate(to: url) } else { _ = host?.open(url, for: context, select: true) }
    }
    func reload(fromOrigin: Bool, for context: WKWebExtensionContext) async throws { let tab = try usable(context); fromOrigin ? tab.reloadFromOrigin() : tab.reload() }
    func goBack(for context: WKWebExtensionContext) async throws { try usable(context).goBack() }
    func goForward(for context: WKWebExtensionContext) async throws { try usable(context).goForward() }
    func close(for context: WKWebExtensionContext) async throws { host?.session?.closeTab(try usable(context).id) }
}

/// The profile's window, as extensions see it. Private tabs aren't in it.
@MainActor final class ExtensionWindow: NSObject, WKWebExtensionWindow {
    private weak var host: BrowserExtensions?
    fileprivate init(host: BrowserExtensions) { self.host = host }

    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] {
        host.map { host in host.visibleTabs.compactMap(host.adapter(for:)) } ?? []
    }
    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? {
        host.flatMap { host in host.session?.frontTab.flatMap(host.adapter(for:)) }
    }
    func windowType(for context: WKWebExtensionContext) -> WKWebExtension.WindowType { .normal }
    func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState {
        guard let window = host?.windowProvider?() else { return .normal }
        return window.styleMask.contains(.fullScreen) ? .fullscreen : window.isMiniaturized ? .minimized : .normal
    }
    func isPrivate(for context: WKWebExtensionContext) -> Bool { false }
    func frame(for context: WKWebExtensionContext) -> CGRect { host?.windowProvider?()?.frame ?? .null }
    func screenFrame(for context: WKWebExtensionContext) -> CGRect { host?.windowProvider?()?.screen?.frame ?? .null }
    func focus(for context: WKWebExtensionContext) async throws { if host?.isInUse(context) == true { host?.windowProvider?()?.makeKeyAndOrderFront(nil) } }
}
#endif
