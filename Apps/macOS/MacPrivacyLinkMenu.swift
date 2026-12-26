import AppKit
import BrowserCore
import BrowserEngine
import WebKit

/// Intercepts only trusted link-context gestures in an isolated world. All other
/// WebKit menus (text, forms, media) keep their native behavior.
@MainActor final class MacPrivacyLinkMenu: NSObject, WKScriptMessageHandler {
    weak var tab: BrowserTab?
    weak var session: BrowserSession?
    private var destination: URL?
    private var revision = 0
    private var hidePoint = CGPoint.zero
    /// Copies a link, with its parameters when `true`, and says so over the page.
    private let copy: (URL, Bool) -> Void
    private weak var contentController: WKUserContentController?
    private static let script = """
        document.addEventListener('contextmenu', event => {
            const link = event.target.closest && event.target.closest('a[href]');
            if (!event.isTrusted || !link || !/^https?:/.test(link.href)) return;
            event.preventDefault();
            window.webkit.messageHandlers.privacyLink.postMessage({url:link.href});
        }, true);
        """
    init(tab: BrowserTab, session: BrowserSession, view: WKWebView, copy: @escaping (URL, Bool) -> Void) {
        self.tab = tab; self.session = session; self.copy = copy
        super.init()
        #if ORIV_BENCH
        guard !BenchmarkOptions.disabled.contains("link-menu") else { return }
        BenchmarkOptions.noteScript("link-menu", source: Self.script)
        #endif
        contentController = view.configuration.userContentController
        let world = WKContentWorld.world(name: "OrivLinkMenu")
        view.configuration.userContentController.add(self, contentWorld: world, name: "privacyLink")
        if !view.configuration.userContentController.userScripts.contains(where: { $0.source == Self.script }) {
            view.configuration.userContentController.addUserScript(WKUserScript(source: Self.script,
                injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world))
        }
    }
    func invalidate() {
        contentController?.removeScriptMessageHandler(forName: "privacyLink", contentWorld: .world(name: "OrivLinkMenu"))
        contentController = nil; destination = nil
    }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let tab, let session, session.isRunning(tab), session.isInFront(tab),
              let view = message.webView, view.window != nil,
              let raw = (message.body as? [String: Any])?["url"] as? String, raw.count <= 32_768,
              let url = URL(string: raw), AddressResolver.isWebURL(url) else { return }
        destination = url; revision = tab.documentRevision
        let menu = NSMenu(title: url.host ?? "Link")
        // Inside a preview or a small window "Open Link" already stays in it.
        let inPreview = session.linkPreview?.tab === tab || session.isWindowPage(tab)
        for (title, selector) in [("Open Link", #selector(openLink)), ("Preview Link", #selector(previewLink)), ("Open in New Tab", #selector(openTab)), ("Open in Background", #selector(openBackground)), ("Open Link in Split View", #selector(openSplit)), ("Open in Private Tab", #selector(openPrivate)), ("Download Linked File", #selector(downloadLink)), (OrivStrings.copyLink, #selector(copyLink)), ("Copy Original Link", #selector(copyOriginal)), ("Share Link", #selector(shareLink))] {
            if inPreview, selector == #selector(previewLink) || selector == #selector(openSplit) { continue }
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: ""); item.target = self; menu.addItem(item)
        }
        let place = view.convert(view.window!.mouseLocationOutsideOfEventStream, from: nil)
        hidePoint = place
        menu.addItem(.separator())
        let hide = NSMenuItem(title: OrivStrings.hidePart, action: #selector(hidePart), keyEquivalent: ""); hide.target = self; menu.addItem(hide)
        menu.popUp(positioning: nil, at: place, in: view)
    }
    private var current: URL? { tab?.documentRevision == revision && session?.isRunning(tab) == true && session?.isInFront(tab) == true ? destination : nil }
    @objc private func hidePart() { if current != nil { tab?.hideItem(at: hidePoint) } }
    @objc private func openLink() { if let url = current { tab?.navigate(to: url) } }
    @objc private func previewLink() { if let url = current, let tab { session?.openPreview(url, from: tab) } }
    /// The tab new tabs open beside: the page's own, or the one its preview was opened from.
    private var placement: BrowserTab? {
        guard let session, let preview = session.linkPreview, preview.tab === tab else { return tab }
        return session.tabs.first { $0.id == preview.opener }
    }
    /// Hands a link in a small window to the window its tabs live in.
    private func opensElsewhere(_ url: URL, select: Bool, isPrivate: Bool? = nil) -> Bool {
        guard let session, let tab, session.isWindowPage(tab) else { return false }
        session.openFromWindowPage?(url, tab, select, isPrivate ?? tab.isPrivate)
        return true
    }
    @objc private func openTab() { if let url = current, !opensElsewhere(url, select: true) { session?.addTab(url: url, isPrivate: tab?.isPrivate ?? false, from: placement) } }
    @objc private func openBackground() { if let url = current, !opensElsewhere(url, select: false) { session?.addTab(url: url, isPrivate: tab?.isPrivate ?? false, select: false, from: placement).activate() } }
    /// Opens the link beside this page. In a split, it takes the other pane's place; that tab stays open.
    @objc private func openSplit() {
        if let url = current, let tab { session?.splitTabWithNewTab(tab.id, url: url) }
    }
    @objc private func openPrivate() { if let url = current, !opensElsewhere(url, select: true, isPrivate: true) { session?.addTab(url: url, isPrivate: true, from: placement) } }
    @objc private func downloadLink() {
        if let url = current, let tab { tab.webView.startDownload(using: URLRequest(url: url)) { [weak tab] download in tab?.onDownload?(download) } }
    }
    @objc private func copyLink() { if let url = current { copy(url, false) } }
    @objc private func copyOriginal() { if let url = current { copy(url, true) } }
    @objc private func shareLink() {
        if let url = current, let view = tab?.webView {
            NSSharingServicePicker(items: [URLCleaner.clean(url)]).show(relativeTo: .zero, of: view, preferredEdge: .minY)
        }
    }
}
