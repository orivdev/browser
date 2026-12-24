#if os(macOS)
import AppKit
import BrowserCore
import Observation
import WebKit

/// Runs the listed extensions a profile has added, in its regular tabs. A profile with none
/// has no controller at all, and private tabs are never given one.
@MainActor @Observable public final class BrowserExtensions {
    public enum State: Equatable, Sendable {
        case adding, on, failed(String)
    }

    public private(set) var states: [String: State] = [:]
    /// Moves when an extension changes its button's icon, title or badge.
    public private(set) var actionRevision = 0

    @ObservationIgnored weak var session: BrowserSession? { didSet { session?.tabs.forEach(opened) } }
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let storageID: UUID?
    @ObservationIgnored private let catalog: [ListedExtension]
    @ObservationIgnored private var controller: WKWebExtensionController?
    @ObservationIgnored private var controllerAge: ContinuousClock.Instant?
    @ObservationIgnored private var delegate: ControllerDelegate?
    @ObservationIgnored private var contexts: [String: WKWebExtensionContext] = [:]
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var tabs: [UUID: ExtensionTab] = [:]
    @ObservationIgnored fileprivate lazy var window = ExtensionWindow(host: self)
    /// When the person last used an extension, and when each one started. Welcome and what's-new
    /// pages come right after a start, and stay closed unless it's being used.
    @ObservationIgnored private var lastUse: ContinuousClock.Instant?
    @ObservationIgnored private var starts: [String: ContinuousClock.Instant] = [:]

    /// Shows an extension's pop-up from its button.
    @ObservationIgnored public var presentPopup: ((String, WKWebExtension.Action) -> Bool)?
    /// Shows one of an extension's own pages, such as its options.
    @ObservationIgnored public var openPage: ((ListedExtension, URL, WKWebViewConfiguration) -> Void)?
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

    init(directory: URL, storageID: UUID?, catalog: [ListedExtension] = ListedExtension.all,
         fetch: @escaping @Sendable (URL) async throws -> Data = { try await ExtensionStore.fetch($0) }) {
        self.directory = directory
        self.storageID = storageID
        self.catalog = catalog
        self.fetch = fetch
        let added = catalog.compactMap { item in ExtensionStore.installed(item, in: directory).map { (item, $0) } }
        guard !added.isEmpty else { return }
        startController()
        for (item, copy) in added {
            states[item.id] = .on
            tasks[item.id] = Task { [weak self] in
                await self?.load(item, from: copy.folder, isNew: false)
                if copy.version != item.version { await self?.update(item) }
            }
        }
    }

    public var available: [ListedExtension] { catalog }
    /// The ones that are running, in the list's order.
    public var active: [ListedExtension] { catalog.filter { states[$0.id] == .on } }

    // MARK: Adding and removing

    public func add(_ item: ListedExtension) {
        guard catalog.contains(item), states[item.id] == nil || states[item.id]?.isFailed == true else { return }
        states[item.id] = .adding
        startController()
        let fetch = fetch, directory = directory
        tasks[item.id] = Task { [weak self] in
            do {
                let archive = try await fetch(item.download)
                let folder = try await Task.detached(priority: .userInitiated) {
                    try ExtensionStore.install(archive, item, into: directory)
                }.value
                guard let self, !Task.isCancelled else { return }
                if let age = controllerAge { try await Task.sleep(until: age + settleTime, clock: .continuous) }
                await load(item, from: folder, isNew: true)
            } catch {
                guard let self, !Task.isCancelled else { return }
                states[item.id] = .failed((error as? ExtensionArchiveError)?.localizedDescription
                    ?? "\(item.name) couldn’t be downloaded. Check your connection and try again.")
                stopControllerIfUnused()
            }
        }
    }

    /// Takes the extension and everything it saved out of this profile.
    public func remove(_ item: ListedExtension) async {
        tasks.removeValue(forKey: item.id)?.cancel()
        states[item.id] = nil
        if let context = contexts.removeValue(forKey: item.id), let controller {
            try? controller.unload(context)
            let types = WKWebExtensionController.allExtensionDataTypes
            if let record = await controller.dataRecord(ofTypes: types, for: context) {
                await withCheckedContinuation { done in controller.removeData(ofTypes: types, from: [record]) { done.resume() } }
            }
        }
        try? ExtensionStore.remove(item, from: directory)
        stopControllerIfUnused()
        actionRevision += 1
        session?.renewPages { item.reaches($0) }
    }

    private func update(_ item: ListedExtension) async {
        guard let archive = try? await fetch(item.download), !Task.isCancelled,
              let folder = try? ExtensionStore.install(archive, item, into: directory) else { return }
        if let old = contexts.removeValue(forKey: item.id) { try? controller?.unload(old) }
        await load(item, from: folder, isNew: false)
    }

    private func load(_ item: ListedExtension, from folder: URL, isNew: Bool) async {
        do {
            let webExtension = try await WKWebExtension(resourceBaseURL: folder)
            guard !Task.isCancelled, let controller else { return }
            let context = WKWebExtensionContext(for: webExtension)
            // The same identifier each time keeps what the extension saved.
            context.uniqueIdentifier = "dev.oriv.extension.\(item.id)"
            // Adding it, after reading what it can see, is the consent to what this exact version declares.
            webExtension.requestedPermissions.forEach { context.setPermissionStatus(.grantedExplicitly, for: $0) }
            webExtension.allRequestedMatchPatterns.forEach { context.setPermissionStatus(.grantedExplicitly, for: $0) }
            starts[item.id] = .now
            try controller.load(context)
            contexts[item.id] = context
            states[item.id] = .on
            actionRevision += 1
            // Pages that opened first don't have it yet.
            session?.renewPages(openedOnly: !isNew) { item.reaches($0) }
        } catch {
            states[item.id] = .failed("\(item.name) couldn’t start.")
        }
    }

    private func startController() {
        guard controller == nil else { return }
        let configuration = storageID.map { WKWebExtensionController.Configuration(identifier: $0) } ?? .nonPersistent()
        let pages = WKWebViewConfiguration()
        // Extensions look for Safari's name to choose the code that suits WebKit.
        pages.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
        pages.processPool = Self.pagePool
        configuration.webViewConfiguration = pages
        let controller = WKWebExtensionController(configuration: configuration), delegate = ControllerDelegate(host: self)
        controller.delegate = delegate
        self.controller = controller; self.delegate = delegate
        controllerAge = .now
        controller.didOpenWindow(window)
        session?.tabs.forEach(opened)
    }

    private func stopControllerIfUnused() {
        guard contexts.isEmpty, !states.values.contains(where: { !$0.isFailed }) else { return }
        controller = nil; delegate = nil; controllerAge = nil; tabs = [:]
    }

    func shutdown() {
        tasks.values.forEach { $0.cancel() }; tasks = [:]
        contexts.values.forEach { try? controller?.unload($0) }; contexts = [:]
        controller = nil; delegate = nil; tabs = [:]
        presentPopup = nil; openPage = nil; windowProvider = nil
    }

    /// Deletes what every extension saved for a profile that is being deleted.
    public static func removeData(storageID: UUID) async {
        let controller = WKWebExtensionController(configuration: .init(identifier: storageID))
        let types = WKWebExtensionController.allExtensionDataTypes, records = await controller.dataRecords(ofTypes: types)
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
        lastUse = .now
        contexts[item.id]?.performAction(for: session?.frontTab.flatMap(adapter(for:)))
    }

    public func hasOptions(_ item: ListedExtension) -> Bool { _ = actionRevision; return contexts[item.id]?.optionsPageURL != nil }
    public func openOptions(_ item: ListedExtension) {
        lastUse = .now
        if let context = contexts[item.id], let url = context.optionsPageURL { show(url, in: context) }
    }

    fileprivate func item(for context: WKWebExtensionContext) -> ListedExtension? {
        contexts.first { $0.value === context }.flatMap { found in catalog.first { $0.id == found.key } }
    }
    fileprivate func popUp(_ action: WKWebExtension.Action, for context: WKWebExtensionContext) -> Bool {
        lastUse = .now
        return item(for: context).map { presentPopup?($0.id, action) == true } ?? false
    }

    /// Opens a page for an extension. Its own pages get their own window.
    fileprivate func open(_ url: URL, for context: WKWebExtensionContext, select: Bool) -> ExtensionTab? {
        guard let session, let item = item(for: context) else { return nil }
        let now = ContinuousClock.now
        guard lastUse.map({ now - $0 < .seconds(120) }) == true || starts[item.id].map({ now - $0 > .seconds(30) }) == true else { return nil }
        if url.scheme == context.baseURL.scheme, url.host() == context.baseURL.host() {
            show(url, in: context)
            return nil
        }
        if AddressResolver.isWebURL(url) { return adapter(for: session.addTab(url: url, select: select)) }
        // Another app's link, such as obsidian://. Oriv asks before opening it, as for any page.
        if item.reach == .everySite { session.handleExternalURL?(url) }
        return nil
    }
    private func show(_ url: URL, in context: WKWebExtensionContext) {
        guard let item = item(for: context), let configuration = context.webViewConfiguration else { return }
        openPage?(item, url, configuration)
    }
    fileprivate func openOptions(for context: WKWebExtensionContext) { item(for: context).map(openOptions) }
    fileprivate func actionChanged() { actionRevision += 1 }

    // MARK: Tabs

    /// Gives a regular page the extensions, before WebKit creates its view.
    func prepare(_ configuration: WKWebViewConfiguration, isPrivate: Bool) {
        configuration.webExtensionController = isPrivate ? nil : controller
        if configuration.webExtensionController != nil { Self.keepPool(of: configuration) }
    }

    /// Whether the page's view can run what this profile has added.
    func isConnected(to view: WKWebView) -> Bool { controller == nil || view.configuration.webExtensionController === controller }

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
    func activate(for context: WKWebExtensionContext) async throws { if let tab { host?.session?.selectTab(tab.id) } }
    func loadURL(_ url: URL, for context: WKWebExtensionContext) async throws {
        if AddressResolver.isWebURL(url) { tab?.navigate(to: url) } else { _ = host?.open(url, for: context, select: true) }
    }
    func reload(fromOrigin: Bool, for context: WKWebExtensionContext) async throws { fromOrigin ? tab?.reloadFromOrigin() : tab?.reload() }
    func goBack(for context: WKWebExtensionContext) async throws { tab?.goBack() }
    func goForward(for context: WKWebExtensionContext) async throws { tab?.goForward() }
    func close(for context: WKWebExtensionContext) async throws { if let tab { host?.session?.closeTab(tab.id) } }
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
    func focus(for context: WKWebExtensionContext) async throws { host?.windowProvider?()?.makeKeyAndOrderFront(nil) }
}
#endif
