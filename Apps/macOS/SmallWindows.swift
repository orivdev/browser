import AppKit
import BrowserCore
import BrowserEngine
import SwiftUI

/// Compact windows for links from other apps: one page each, no tabs or sidebar. The page is live and
/// can move into a full window without loading again.
@MainActor @Observable final class SmallWindows {
    private(set) var open: [SmallWindow] = []
    /// The small window typing goes to, which menu commands act on.
    private(set) var key: SmallWindow?
    @ObservationIgnored weak var profiles: BrowserProfiles?

    /// Private windows whose session lives only as long as their small windows do.
    var privateControllers: [BrowserController] {
        open.reduce(into: []) { found, item in
            if item.isPrivateSession, !found.contains(where: { $0 === item.controller }) { found.append(item.controller) }
        }
    }

    @discardableResult func show(_ url: URL, in controller: BrowserController, isPrivateSession: Bool, sourceName: String? = nil) -> SmallWindow? {
        let session = controller.session
        guard let tab = session.openWindowPage(url, isPrivate: isPrivateSession) else { return nil }
        session.bringWindowPageForward = { [weak self] tab in
            if let item = self?.open.first(where: { $0.tab === tab }) { self?.moveToFullWindow(item) }
        }
        session.openFromWindowPage = { [weak self] url, page, select, isPrivate in
            if let item = self?.open.first(where: { $0.tab === page }) { self?.openLink(url, from: item, select: select, isPrivate: isPrivate) }
        }
        let item = SmallWindow(tab: tab, controller: controller, isPrivateSession: isPrivateSession, sourceName: sourceName, owner: self)
        open.append(item)
        item.show(cascade: open.count - 1)
        return item
    }

    /// The live page becomes a tab: in its profile's window, or in a full private window.
    func moveToFullWindow(_ item: SmallWindow) {
        let session = item.controller.session
        guard let profiles, session.isWindowPage(item.tab) else { return }
        if item.isPrivateSession {
            guard let id = profiles.adoptPrivateWindow(item.controller) else { return }
            session.attachWindowPage(item.tab)
            dismiss(item)
            profiles.showPrivateWindow?(id)
        } else {
            guard comeForward(item.controller) else { return }
            session.attachWindowPage(item.tab)
            dismiss(item)
        }
    }

    /// Opens the page's address in a profile, signed in as that profile is, and closes this window.
    func open(_ item: SmallWindow, in profile: BrowserProfile) {
        guard let profiles, item.controller.session.isWindowPage(item.tab),
              let url = ExternalLinkRouting.movableURL(item.tab.url) else { return }
        if !item.isPrivateSession, item.controller.profile?.id == profile.id { moveToFullWindow(item); return }
        guard item.confirmClosing(), item.controller.session.isWindowPage(item.tab), item.tab.url == url else { return }
        profiles.perform {
            try profiles.select(profile.id)
            profiles.controller.openExternal(url)
            profiles.presentRegularWindow()
            closePage(item)
        }
    }

    private func openLink(_ url: URL, from item: SmallWindow, select: Bool, isPrivate: Bool) {
        // A private window has no tabs to add to, so its links get small windows sharing its session.
        if item.isPrivateSession { show(url, in: item.controller, isPrivateSession: true); return }
        if select {
            guard comeForward(item.controller) else { return }
            item.controller.session.addTab(url: url, isPrivate: isPrivate)
        } else { item.controller.session.addTab(url: url, isPrivate: isPrivate, select: false) }
    }

    private func comeForward(_ controller: BrowserController) -> Bool {
        guard let profiles, let profile = controller.profile else { return false }
        if profiles.controller !== controller { profiles.perform { try profiles.select(profile.id) } }
        guard profiles.controller === controller else { return false }
        profiles.presentRegularWindow()
        return true
    }

    func closePage(_ item: SmallWindow) {
        item.controller.session.closeWindowPage(item.tab)
        dismiss(item)
    }

    /// Takes the window away. A private session ends with the last window using it.
    func dismiss(_ item: SmallWindow) {
        guard let index = open.firstIndex(where: { $0 === item }) else { return }
        open.remove(at: index)
        item.controller.smallWindowNotices[item.tab.id] = nil
        if key === item { key = nil }
        item.close()
        if endsSession(item) { item.controller.shutdown() }
    }

    /// The page went by itself. Downloads left in its private session move to a full window.
    func pageLeft(_ item: SmallWindow) {
        guard open.contains(where: { $0 === item }) else { return }
        let full = endsSession(item) && !UnfinishedWork(in: [item.controller]).isEmpty ? profiles?.adoptPrivateWindow(item.controller) : nil
        dismiss(item)
        if let full { profiles?.showPrivateWindow?(full) }
    }

    /// Whether a private session has no window but this one.
    func endsSession(_ item: SmallWindow) -> Bool {
        item.isPrivateSession && !open.contains { $0 !== item && $0.controller === item.controller }
            && profiles?.privateWindows.values.contains { $0 === item.controller } != true
    }

    /// A full private window is closing and takes its session with it.
    func closeAll(using controller: BrowserController) {
        for item in open where item.controller === controller { closePage(item) }
    }

    func closeAll() { open.forEach(closePage) }
    /// A link that launched Oriv arrives before its first full window, which would then cover this one.
    func bringForward() {
        guard let window = open.last?.window else { return }
        DispatchQueue.main.async { [weak window] in
            if let window, window.isVisible { BackgroundUIMode.show(window, key: true) }
        }
    }

    func becameKey(_ item: SmallWindow) { key = item }
    func resignedKey(_ item: SmallWindow) { if key === item { key = nil } }
}

@MainActor @Observable final class SmallWindow: NSObject, NSWindowDelegate {
    static let identifier = "small-browser"
    static let defaultSize = NSSize(width: 880, height: 680)
    static let minimumSize = NSSize(width: 420, height: 320)
    private static let sizeKey = "smallWindowSize"

    let tab: BrowserTab
    let controller: BrowserController
    let isPrivateSession: Bool
    let sourceName: String?
    @ObservationIgnored private(set) weak var owner: SmallWindows?
    @ObservationIgnored private(set) var window: NSWindow?

    var showsFind = false
    var findText = ""
    var findCaseSensitive = false
    private(set) var findFocusRequest = 0

    init(tab: BrowserTab, controller: BrowserController, isPrivateSession: Bool, sourceName: String?, owner: SmallWindows) {
        self.tab = tab; self.controller = controller; self.isPrivateSession = isPrivateSession
        self.sourceName = sourceName; self.owner = owner
    }

    /// Escape and ⌘. close it like any other small panel, when the page has no use for them.
    private final class Window: BackgroundUIMode.Window {
        override func cancelOperation(_ sender: Any?) { performClose(sender) }
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            let flags = event.modifierFlags.intersection([.control, .shift, .command, .option])
            if event.type == .keyDown, flags == [.command, .option], event.charactersIgnoringModifiers?.lowercased() == "r",
               let page = (delegate as? SmallWindow)?.tab, page.url != nil {
                page.reloadFromOrigin()
                return true
            }
            return super.performKeyEquivalent(with: event)
        }
    }

    func show(cascade: Int) {
        let window = Window(contentRect: NSRect(origin: .zero, size: Self.savedSize), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                            backing: .buffered, defer: false)
        window.identifier = NSUserInterfaceItemIdentifier(Self.identifier)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.minSize = Self.minimumSize
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        // An empty compact toolbar gives the titlebar room for the header beside the window's buttons.
        window.toolbar = NSToolbar(identifier: "small-browser")
        window.toolbarStyle = .unifiedCompact
        window.titlebarSeparatorStyle = .none
        // Private windows are always dark, and so are their buttons.
        if isPrivateSession { window.appearance = NSAppearance(named: .darkAqua) }
        window.delegate = self
        self.window = window
        let titlebar = window.frame.height - window.contentLayoutRect.height
        let hosting = NSHostingController(rootView: SmallWindowView(item: self, titlebarHeight: titlebar)
            .browserAppearance(controller.appearance).environment(\.siteIcons, controller.session.siteIcons))
        hosting.sizingOptions = []
        window.contentViewController = hosting
        window.setContentSize(Self.savedSize)
        window.title = tab.displayTitle
        place(window, cascade: cascade)
        BackgroundUIMode.show(window, key: true, activate: true)
    }

    /// On the display being used, where the link was clicked, rather than wherever Oriv's window is.
    private func place(_ window: NSWindow, cascade: Int) {
        guard let area = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame else { return }
        let step = CGFloat(cascade % 6) * OrivSpacing.xl
        let size = NSSize(width: min(window.frame.width, area.width), height: min(window.frame.height, area.height))
        let origin = NSPoint(x: min(area.midX - size.width / 2 + step, area.maxX - size.width),
                             y: max(area.midY - size.height / 2 - step, area.minY))
        window.setFrame(NSRect(origin: origin, size: size), display: false)
    }

    private static var savedSize: NSSize {
        guard !SessionFactory.isTesting, let text = UserDefaults.standard.string(forKey: sizeKey) else { return defaultSize }
        let size = NSSizeFromString(text)
        return size.width >= minimumSize.width && size.height >= minimumSize.height ? size : defaultSize
    }

    // MARK: Commands
    func keep() { owner?.moveToFullWindow(self) }
    /// Downloads are listed in the full window, so the page moves there.
    func showDownloads() { let controller = controller; keep(); if controller.session.isWindowPage(tab) == false { controller.library = .downloads } }
    func requestClose() { window?.performClose(nil) }
    func confirmClosing() -> Bool {
        // The last window of a private session takes its downloads with it.
        if owner?.endsSession(self) == true, UnfinishedWork(in: [controller]).losesDownloads { return controller.confirmEndingSession() }
        return controller.confirmClosing(tab, title: "Keep Window", close: "Close Window", closing: "Closing the window")
    }
    /// Closes what floats over the page first, then the window.
    func escape() -> Bool {
        if tab.itemPicker == nil, showsFind { closeFind() } else if !tab.closePageBar() { requestClose() }
        return true
    }
    func find() { showsFind = true; findFocusRequest += 1; if !findText.isEmpty { search() } }
    func findNext(backwards: Bool) { if findText.isEmpty { find() } else { showsFind = true; search(backwards: backwards) } }
    @discardableResult func useSelectionForFind() -> Task<Void, Never> {
        let query = findText, revision = tab.documentRevision
        return Task {
            guard let text = await tab.selectedText(), !text.isEmpty, controller.session.isWindowPage(tab),
                  tab.documentRevision == revision, findText == query else { return }
            findText = text
        }
    }
    func search(backwards: Bool = false) { tab.find(findText, backwards: backwards, caseSensitive: findCaseSensitive) }
    func closeFind() {
        showsFind = false
        tab.clearFind()
        if let page = tab.webViewIfLoaded, page.window === window { window?.makeFirstResponder(page) }
    }
    func fillPassword() {
        guard let window, tab.passwordFields.kind?.supportsPasswordFill == true else { return }
        if PasswordAssistant.shared.requestSuggestions(in: tab) { return }
        Task { _ = await ApplePasswords.requestFill(in: tab, window: window, picker: AppKitPasswordPicker()) { window.isVisible } }
    }

    // MARK: Window
    /// The page left by itself: it closed its window, or its site's data was removed.
    func pageLeft() { owner?.pageLeft(self) }
    func close() {
        guard let window else { return }
        self.window = nil
        window.delegate = nil
        window.close()
        window.contentViewController = nil
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { confirmClosing() }
    func windowWillClose(_ notification: Notification) {
        // Already closing: only its page and content are left to let go of.
        let closing = window
        window = nil
        closing?.delegate = nil
        owner?.closePage(self)
        closing?.contentViewController = nil
    }
    func windowDidBecomeKey(_ notification: Notification) { owner?.becameKey(self) }
    func windowDidResignKey(_ notification: Notification) { owner?.resignedKey(self) }
    func windowDidEndLiveResize(_ notification: Notification) {
        guard let window, !SessionFactory.isTesting else { return }
        UserDefaults.standard.set(NSStringFromSize(window.frame.size), forKey: Self.sizeKey)
    }
}
