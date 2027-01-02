import AppKit
import BrowserCore
import BrowserEngine
import WebKit

/// AppKit adapters stay in the Mac target. iPhone supplies UIKit dialogs and its own web-view wrapper.
@MainActor final class MacWebUIDelegate: NSObject, SessionWebUIDelegate {
    private weak var session: BrowserSession?
    private weak var tab: BrowserTab?
    private weak var pending: WebsitePanel?
    /// Closes a tab whose page closed itself.
    var closeTab: ((BrowserTab) -> Void)?

    func cancelPendingPanel() { pending?.cancel() }

    init(session: BrowserSession, tab: BrowserTab) { self.session = session; self.tab = tab }

    /// WebKit's private delegate call when Web Inspector docks into the page. Oriv keeps it in its own window.
    @objc(_webView:didAttachLocalInspector:)
    func webView(_ webView: WKWebView, didAttachLocalInspector inspector: NSObject) {
        WebInspector.keepInOwnWindow(inspector)
    }

    /// WebKit's private delegate call as the pointer moves over the page. It already knows the link
    /// under the pointer, in every frame, so no script has to watch the mouse.
    @objc(_webView:mouseDidMoveOverElement:withFlags:userInfo:)
    func webView(_ webView: WKWebView, mouseDidMoveOverElement element: NSObject, flags: NSEvent.ModifierFlags, userInfo: Any?) {
        let key = "absoluteLinkURL"
        guard element.responds(to: NSSelectorFromString(key)), let url = element.value(forKey: key) as? URL else {
            tab?.hoverLink(nil); return
        }
        tab?.hoverLink(url, occupied: webView.window.flatMap {
            Self.occupiedCorner(webView.convert($0.mouseLocationOutsideOfEventStream, from: nil), in: webView)
        })
    }

    /// The bottom corner of the page a point is in, wide enough for the longest link address.
    static func occupiedCorner(_ point: NSPoint, in view: NSView) -> BrowserTab.HoveredLink.Edge? {
        let height = view.isFlipped ? view.bounds.height - point.y : point.y
        guard height < 56, view.bounds.width > 0 else { return nil }
        return point.x < view.bounds.width / 2 ? .left : .right
    }

    func authenticate(_ challenge: URLAuthenticationChallenge,
                      completion: @escaping @MainActor @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard let tab, session?.isRunning(tab) == true, session?.isInFront(tab) == true, challenge.previousFailureCount < 3,
              let view = tab.webViewIfLoaded, view.window != nil else { completion(.cancelAuthenticationChallenge, nil); return }
        let revision = tab.documentRevision
        let space = challenge.protectionSpace
        let alert = NSAlert(); alert.messageText = "Sign in to \(space.host):\(space.port)"
        alert.informativeText = space.protocol == "https" ? "This website requires a user name and password. Credentials are used for this browsing session." : "This website uses an unencrypted connection. Your user name and password may be visible on the network."
        let username = NSTextField(), password = NSSecureTextField()
        username.placeholderString = OrivStrings.userName; password.placeholderString = "Password"
        username.setAccessibilityLabel("Website user name"); password.setAccessibilityLabel("Website password")
        let fields = NSStackView(views: [username, password]); fields.orientation = .vertical; fields.spacing = 10
        fields.frame = NSRect(x: 0, y: 0, width: 320, height: 60)
        username.widthAnchor.constraint(equalToConstant: 320).isActive = true
        password.widthAnchor.constraint(equalToConstant: 320).isActive = true
        alert.accessoryView = fields; alert.addButton(withTitle: "Sign In"); alert.addButton(withTitle: "Cancel")
        present(alert, on: view) { [weak tab] response in
            guard response == .alertFirstButtonReturn, let tab, tab.documentRevision == revision else { completion(.cancelAuthenticationChallenge, nil); return }
            completion(.useCredential, URLCredential(user: username.stringValue, password: password.stringValue, persistence: .forSession))
            password.stringValue = ""
        }
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        guard let session, session.isRunning(tab), let tab, tab.webViewIfLoaded === webView, session.isInFront(tab), webView.window != nil,
              let url = Self.url(of: origin) else {
            decisionHandler(.deny); return
        }
        let rule = session.settings.rule(for: url, isPrivate: tab.isPrivate)
        let camera = type == .camera || type == .cameraAndMicrophone
        let microphone = type == .microphone || type == .cameraAndMicrophone
        decisionHandler((camera && rule.camera == .block) || (microphone && rule.microphone == .block) ? .deny : .prompt)
    }

    private static func url(of origin: WKSecurityOrigin) -> URL? {
        var components = URLComponents()
        components.scheme = origin.protocol.lowercased(); components.host = origin.host.lowercased()
        if origin.port > 0 { components.port = origin.port }
        return components.url.flatMap { SiteOrigin($0) == nil ? nil : $0 }
    }

    // MARK: Location

    /// macOS 27's name for the question below.
    @objc(webView:requestGeolocationPermissionForOrigin:initiatedByFrame:decisionHandler:)
    func webView(_ webView: WKWebView, requestGeolocationPermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        decideLocation(webView, origin: origin, frame: frame, decide: decisionHandler)
    }
    /// The same question on macOS 26, where no header lists it.
    @objc(_webView:requestGeolocationPermissionForOrigin:initiatedByFrame:decisionHandler:)
    func webView(_ webView: WKWebView, requestLocationFor origin: WKSecurityOrigin,
                 frame: WKFrameInfo, decision: @escaping @MainActor (WKPermissionDecision) -> Void) {
        decideLocation(webView, origin: origin, frame: frame, decide: decision)
    }

    private func decideLocation(_ webView: WKWebView, origin: WKSecurityOrigin, frame: WKFrameInfo,
                                decide: @escaping @MainActor (WKPermissionDecision) -> Void) {
        guard let session, session.isRunning(tab), let tab, tab.webViewIfLoaded === webView, session.isInFront(tab), webView.window != nil,
              let page = Self.url(of: origin), let url = Self.url(of: frame.securityOrigin) else { decide(.deny); return }
        // `origin` is always the page's own site, even when a site embedded in it is the one asking.
        let embedded = SiteOrigin(page) != SiteOrigin(url)
        var rule = session.settings.rule(for: url, isPrivate: tab.isPrivate)
        guard rule.location != .block, session.settings.rule(for: page, isPrivate: tab.isPrivate).location != .block,
              PageLocation.shared.attach(to: webView) else { decide(.deny); return }
        guard !PageLocation.shared.source.isRefused else {
            decide(.deny)
            explainRefusedLocation(webView)
            return
        }
        // An embedded site is named with the page it's in, and is asked about every time.
        if rule.location == .allow, !embedded { decide(.grant); return }
        let host = SiteOrigin(url)?.displayName ?? frame.securityOrigin.host
        let alert = NSAlert()
        alert.messageText = "Allow “\(host)” to use your location?"
        alert.informativeText = embedded
            ? "This site is part of the page from \(SiteOrigin(page)?.displayName ?? origin.host). Your location goes to \(host)."
            : "The site can use it while this page is open."
        alert.addButton(withTitle: "Allow"); alert.addButton(withTitle: "Don’t Allow")
        alert.buttons.last?.keyEquivalent = "\u{1b}"
        alert.showsSuppressionButton = !embedded
        alert.suppressionButton?.title = "Remember for this site"
        let revision = tab.documentRevision
        present(alert, on: webView) { [weak tab] response in
            guard let tab, tab.documentRevision == revision else { decide(.deny); return }
            let allowed = response == .alertFirstButtonReturn
            if alert.suppressionButton?.state == .on, allowed || response == .alertSecondButtonReturn {
                rule = session.settings.rule(for: url, isPrivate: tab.isPrivate)
                rule.location = allowed ? .allow : .block
                session.settings.setRule(rule, for: url, isPrivate: tab.isPrivate)
            }
            decide(allowed ? .grant : .deny)
        }
    }
    /// Once for each page: a site may ask again and again.
    private var explainedLocation: Int?
    private func explainRefusedLocation(_ webView: WKWebView) {
        guard let revision = tab?.documentRevision, explainedLocation != revision else { return }
        explainedLocation = revision
        let alert = NSAlert()
        alert.messageText = "Location is turned off for Oriv"
        alert.informativeText = "This page asked for your location. To allow it, turn on Oriv in System Settings → Privacy & Security → Location Services, then reload the page."
        alert.addButton(withTitle: "Open System Settings"); alert.addButton(withTitle: "Not Now")
        present(alert, on: webView) { response in
            guard response == .alertFirstButtonReturn,
                  let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") else { return }
            NSWorkspace.shared.open(settings)
        }
    }

    /// What a page is told when it checks a permission without using it. Left unanswered, WebKit says
    /// "denied", and some sites then never ask.
    @objc(_webView:queryPermission:forOrigin:completionHandler:)
    func webView(_ webView: WKWebView, queryPermission name: String, origin: WKSecurityOrigin,
                 completion: @escaping @MainActor (WKPermissionDecision) -> Void) {
        guard let session, let tab, tab.webViewIfLoaded === webView, let url = Self.url(of: origin) else { completion(.deny); return }
        let rule = session.settings.rule(for: url, isPrivate: tab.isPrivate)
        switch name {
        case "geolocation": completion(rule.location == .block ? .deny : rule.location == .allow ? .grant : .prompt)
        case "camera": completion(rule.camera == .block ? .deny : .prompt)
        case "microphone": completion(rule.microphone == .block ? .deny : .prompt)
        default: completion(.deny)
        }
    }

    // MARK: Printing

    /// When someone last cancelled a print the page asked for.
    private var cancelledPrint: ContinuousClock.Instant?
    /// A page's own Print button. WebKit holds the page until `completion`.
    @objc(_webView:printFrame:pdfFirstPageSize:completionHandler:)
    func webView(_ webView: WKWebView, printFrame frame: NSObject, firstPageSize: CGSize, completion: @escaping @MainActor () -> Void) {
        // A page that prints again the moment it's cancelled would hold its window.
        if let cancelledPrint, .now - cancelledPrint < .seconds(2) { completion(); return }
        guard let tab, session?.isRunning(tab) == true, session?.isInFront(tab) == true,
              PagePrinter.print(webView, frame: frame, title: tab.displayTitle, finished: { [weak self] printed in
                  self?.cancelledPrint = printed ? nil : .now
                  completion()
              }) else { completion(); return }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // Window creation can reach the UI delegate before navigation policy.
        guard navigationAction.targetFrame == nil, navigationAction.request.url?.scheme?.lowercased() != "data",
              let session, session.isRunning(tab), let tab, tab.webViewIfLoaded === webView else { return nil }
        tab.notePerson(navigationAction)
        if tab.handleAppLink(navigationAction) { return nil }
        // WebKit loads the original request, preserving POST bodies and opener semantics.
        return session.openPopup(from: tab, url: navigationAction.request.url, configuration: configuration)
    }

    func webViewDidClose(_ webView: WKWebView) {
        guard let tab, tab.webViewIfLoaded === webView else { return }
        if session?.linkPreview?.tab === tab { session?.closePreview() }
        else if session?.isWindowPage(tab) == true { session?.closeWindowPage(tab) }
        else if let closeTab { closeTab(tab) } else { session?.closeTab(tab.id) }
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor ([URL]?) -> Void) {
        guard let tab, let window = presentationWindow(for: webView) else { completionHandler(nil); return }
        let revision = tab.documentRevision
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.canChooseFiles = !parameters.allowsDirectories
        panel.message = "Choose files for \(frame.securityOrigin.host)"
        let reply = WebsitePanel(window: window, sheet: panel) { [weak tab] result in
            completionHandler(result == .OK && tab?.documentRevision == revision ? panel.urls : nil)
        }
        pending = reply
        panel.beginSheetModal(for: window) { reply.finish($0) }
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void) {
        let alert = dialog(message, frame: frame)
        alert.addButton(withTitle: "OK")
        present(alert, on: webView) { _ in completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void) {
        let alert = dialog(message, frame: frame)
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        present(alert, on: webView) { response in completionHandler(response == .alertFirstButtonReturn) }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor (String?) -> Void) {
        let alert = dialog(prompt, frame: frame)
        let field = NSTextField(string: defaultText ?? "")
        field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        present(alert, on: webView) { result in completionHandler(result == .alertFirstButtonReturn ? field.stringValue : nil) }
    }

    private func dialog(_ message: String, frame: WKFrameInfo) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = frame.securityOrigin.host.isEmpty ? "Website message" : frame.securityOrigin.host
        alert.informativeText = String(String(message.unicodeScalars.prefix(16_000)).prefix(4_000))
        return alert
    }

    /// Asks over the page. The question is cancelled when the page closes.
    func present(_ alert: NSAlert, on webView: WKWebView,
                         completion: @escaping @MainActor (NSApplication.ModalResponse) -> Void) {
        guard let window = presentationWindow(for: webView) else { completion(.cancel); return }
        let reply = WebsitePanel(window: window, sheet: alert.window, completion: completion)
        pending = reply
        alert.beginSheetModal(for: window) { reply.finish($0) }
    }

    private func presentationWindow(for webView: WKWebView) -> NSWindow? {
        guard tab?.webViewIfLoaded === webView, session?.isRunning(tab) == true, session?.isInFront(tab) == true,
              let window = webView.window, window.attachedSheet == nil, pending?.isPending != true else { return nil }
        return window
    }
}

/// AppKit may finish dismissing a sheet after WebKit has already lost its page.
/// Consume the reply before ending the sheet, even if that re-enters the callback.
@MainActor private final class WebsitePanel: NSObject {
    private weak var window: NSWindow?
    private weak var sheet: NSWindow?
    private var completion: ((NSApplication.ModalResponse) -> Void)?
    var isPending: Bool { completion != nil }

    init(window: NSWindow, sheet: NSWindow, completion: @escaping @MainActor (NSApplication.ModalResponse) -> Void) {
        self.window = window
        self.sheet = sheet
        self.completion = completion
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(windowClosing(_:)), name: NSWindow.willCloseNotification, object: window)
    }

    @objc private func windowClosing(_ notification: Notification) { cancel() }

    func cancel() {
        guard isPending else { return }
        finish(.cancel)
        if let sheet, let window, window.attachedSheet === sheet { window.endSheet(sheet, returnCode: .cancel) }
    }

    func finish(_ response: NSApplication.ModalResponse) {
        let reply = completion
        completion = nil
        NotificationCenter.default.removeObserver(self)
        reply?(response)
    }
}
