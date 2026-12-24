import BrowserCore
import BrowserEngine
import SwiftUI
import WebKit

struct WebPageView: NSViewRepresentable {
    let tab: BrowserTab
    var chrome: PageChrome? = nil
    var contentUnderChrome = false
    var headerInset: CGFloat = 0
    var profileTransition = false
    var profileEpoch: UUID? = nil
    var fullscreenChanged: ((Bool) -> Void)? = nil
    /// Escape the page didn't use. Returns whether it was handled.
    var onEscape: (() -> Bool)? = nil
    /// Runs as a click reaches the page, before the page handles it.
    var onPageClick: (() -> Void)? = nil
    /// A preview is over this page, which then no longer follows the pointer underneath it.
    var isCovered = false
    /// Takes the keyboard as it appears, unless someone is typing elsewhere in Oriv.
    var takesFocus = false
    /// Whether the page still belongs here. A view on its way out can get one more update, and must not
    /// take back a page that has moved on, as when a preview becomes a tab.
    var showsPage: (() -> Bool)? = nil
    /// Drawn until the page paints for the first time, where loading shows elsewhere.
    var emptyFill: Color? = nil
    @Environment(\.browserReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> WebViewHost {
        let host = WebViewHost(webView: tab.webView, tab: tab, profileTransition: profileTransition, profileEpoch: profileEpoch)
        host.takesFocus = takesFocus
        return host
    }
    static func dismantleNSView(_ host: WebViewHost, coordinator: ()) { host.switchCover.cancel() }
    func updateNSView(_ host: WebViewHost, context: Context) {
        host.fullscreenChanged = fullscreenChanged
        host.onEscape = onEscape
        host.switchCover.reduceMotion = reduceMotion
        host.switchCover.emptyFill = emptyFill.map { NSColor($0) }
        host.setTab(tab, profileEpoch: profileEpoch)
        (host.webView as? PasswordContextWebView)?.willReceiveClick = onPageClick
        (host.webView as? PasswordContextWebView)?.personActed = { [weak tab] in tab?.personActed() }
        (host.webView as? PasswordContextWebView)?.hidePart = { [weak tab] point in tab?.hideItem(at: point) }
        host.isCovered = isCovered; host.showsPage = showsPage
        host.headerInset = headerInset; host.onGeometryChange = { chrome?.requestSample() }
        host.clipsToBounds = headerInset > 0 || !contentUnderChrome; host.attachIfWindowed(); host.needsLayout = true
    }
}

/// SwiftUI sizes this container. WebKit owns the child view's frame and can
/// move it into its fullscreen window without carrying SwiftUI constraints.
/// See WebKit bug 313802 and WKWebView.fullscreenState's reparenting contract.
final class WebViewHost: NSView {
    private(set) var webView: WKWebView
    var headerInset: CGFloat = 0
    var onGeometryChange: (() -> Void)?
    var fullscreenChanged: ((Bool) -> Void)?
    var onEscape: (() -> Bool)?
    private var fullscreenObservation: NSKeyValueObservation?
    private weak var pendingTab: BrowserTab?
    private var pendingProfileEpoch: UUID?
    private var profileEpoch: UUID?
    private var closingPresentation = false
    private weak var tab: BrowserTab?
    let switchCover = TabSwitchCover()
    var takesFocus = false
    var showsPage: (() -> Bool)?
    /// Set on every update: a page can arrive from a host that a preview still covered.
    var isCovered = false { didSet { if webView.ignoresPointerMovement != isCovered { webView.ignoresPointerMovement = isCovered } } }
    let fullscreenNotice = FullscreenNotice()

    init(webView: WKWebView, tab: BrowserTab? = nil, profileTransition: Bool = false, profileEpoch: UUID? = nil) {
        self.webView = webView
        self.tab = tab
        self.profileEpoch = profileEpoch
        super.init(frame: .zero)
        clipsToBounds = true
        switchCover.fadesWhenReady = profileTransition
        addSubview(switchCover)
        // WebKit tracks the pointer itself and doesn't always say when it leaves the page.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        attachIfWindowed()
        if let tab { cover(tab, in: webView) }
        observeFullscreen()
    }
    /// Covers a page until it has painted at its new size. One that arrives painted needs no cover.
    private func cover(_ tab: BrowserTab, in view: WKWebView) {
        if tab.arrivesPainted { tab.arrivesPainted = false; switchCover.cancel() }
        else { switchCover.begin(tab, in: view, waitForLayout: true) }
    }
    func setTab(_ tab: BrowserTab, profileEpoch: UUID? = nil) {
        // A retained SwiftUI graph can receive one final update after close.
        // Do not invoke that same tab's lazy getter and resurrect its view.
        if self.tab === tab && !tab.isInstantiated { return }
        let view = tab.webView
        if webView !== view {
            // WebKit owns the view while it is in its fullscreen window. Close
            // that presentation and wait for its placeholder restoration before
            // changing children. Rapid selection keeps only the latest target.
            if webView.fullscreenState != .notInFullscreen {
                pendingTab = tab
                pendingProfileEpoch = profileEpoch
                guard !closingPresentation else { return }
                closingPresentation = true
                let outgoing = webView
                outgoing.closeAllMediaPresentations { [weak self,weak outgoing] in
                    guard let self, self.webView === outgoing else { return }
                    self.closingPresentation = false
                    self.finishPendingSelection()
                }
                return
            }
            pendingTab = nil; closingPresentation = false
            fullscreenObservation = nil
            let keepsPageFocus = pageHasKeyboardFocus
            // In split view the outgoing page may already sit in the other pane's host.
            if webView.superview === self { webView.removeFromSuperview() }
            if webView.ignoresPointerMovement { webView.ignoresPointerMovement = false }
            webView = view; self.tab = tab
            switchCover.fadesWhenReady = self.profileEpoch != profileEpoch
            self.profileEpoch = profileEpoch
            attachIfWindowed(); cover(tab, in: view); needsLayout = true; observeFullscreen()
            // Typing went to the page before the switch, so it goes to this page now. WebKit then
            // focuses the field that had focus in it, as in Safari (#27).
            if keepsPageFocus, let window, view.superview === self { window.makeFirstResponder(view) }
        } else { pendingTab = nil }
        switchCover.confirmIfReady(tab)
    }
    /// Whether keys go to the page shown here: the web view (or a view inside it) is first
    /// responder, or nothing is, as after its tab was closed. The address bar, sidebar and other
    /// controls keep their focus.
    var pageHasKeyboardFocus: Bool {
        guard let window else { return false }
        guard let responder = window.firstResponder, responder !== window else { return true }
        guard let view = responder as? NSView else { return false }
        return view === webView || view.isDescendant(of: webView)
    }
    private func finishPendingSelection() {
        guard webView.fullscreenState == .notInFullscreen, let pendingTab else { return }
        self.pendingTab = nil; closingPresentation = false
        guard pendingTab.isInstantiated else { return }
        setTab(pendingTab, profileEpoch: pendingProfileEpoch)
    }
    private func observeFullscreen() {
        fullscreenObservation = webView.observe(\.fullscreenState, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                // Wait until WebKit has finished restoring its placeholder.
                if let self {
                    self.fullscreenChanged?(self.webView.fullscreenState != .notInFullscreen)
                    self.updateFullscreenNotice()
                }
                self?.finishPendingSelection()
                self?.attachIfWindowed()
                self?.needsLayout = true
            }
        }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        tab?.hoverLink(nil)
    }

    private func updateFullscreenNotice() {
        guard webView.fullscreenState == .inFullscreen else { fullscreenNotice.remove(); return }
        guard fullscreenNotice.view == nil else { return }
        fullscreenNotice.show(site: tab?.url.flatMap(URLDisplay.site), in: webView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsLayout = true
        if let tab { switchCover.confirmIfReady(tab) }
        if takesFocus, let window, webView.superview === self {
            takesFocus = false
            let responder = window.firstResponder as? NSView
            if responder == nil || responder is WKWebView { window.makeFirstResponder(webView) }
        }
    }

    func attachIfWindowed() {
        guard webView.fullscreenState == .notInFullscreen, showsPage?() != false else { return }
        if webView.superview !== self {
            webView.translatesAutoresizingMaskIntoConstraints = true
            webView.autoresizingMask = [.width, .height]
            webView.frame = bounds
            addSubview(webView,positioned:.below,relativeTo:switchCover)
        }
    }

    /// WebKit passes a key press back up the responder chain when the page saw it but did
    /// not cancel it, for example YouTube's seek keys while its player is not focused. Left
    /// unclaimed, AppKit plays the alert sound. Absorb plain keys here, as browsers do; Escape,
    /// Tab and modified keys still continue to the window and its commands. Escape first closes
    /// the find bar when it is open.
    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        if modifiers.isEmpty, event.keyCode == 53, onEscape?() == true { return }
        if modifiers.isEmpty, event.keyCode != 53, event.keyCode != 48 { return }
        super.keyDown(with: event)
    }

    override func layout() {
        super.layout()
        guard webView.fullscreenState == .notInFullscreen, webView.superview === self else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if let window {
            let rect = convert(bounds, to: nil)
            let extensionHeight: CGFloat
            let top: CGFloat
            if headerInset > 0 {
                // In v3 the page card clips both the toolbar band and WebViewHost.
                // WebViewHost already fills the card; never extend webView above the card clip.
                extensionHeight = 0
                top = headerInset
            } else {
                extensionHeight = abs(rect.maxY - window.contentLayoutRect.maxY) < 1
                    ? max(0, window.contentView!.bounds.height - window.contentLayoutRect.maxY) : 0
                top = max(0, rect.maxY + extensionHeight - window.contentLayoutRect.maxY)
            }
            let frame = NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height + extensionHeight)
            if webView.frame != frame { webView.frame = frame; onGeometryChange?() }
            if abs(webView.obscuredContentInsets.top - top) > 0.1 {
                webView.obscuredContentInsets = NSEdgeInsets(top: top, left: 0, bottom: 0, right: 0)
                onGeometryChange?()
            }
        } else { webView.frame = bounds }
        // Cover the same point viewport WebKit captured, including the portion
        // beneath the toolbar. A shorter host-sized cover stretched that image.
        switchCover.frame = webView.frame
        switchCover.layoutSubtreeIfNeeded()
        if let tab { switchCover.layoutDidSettle(tab) }
    }
}

/// The start page has no WebKit cover. Reveal it over its own window canvas.
struct HomeProfileFade: NSViewRepresentable {
    let epoch: UUID
    let color: Color
    let startsOnMount: Bool
    let reduceMotion: Bool

    func makeNSView(context: Context) -> Veil {
        let view = Veil()
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: Veil, context: Context) {
        let changed = view.epoch.map { $0 != epoch } ?? startsOnMount
        view.epoch = epoch
        guard changed, let layer = view.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.backgroundColor = NSColor(color).cgColor
        layer.opacity = 0
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = OrivMacV3.Motion.caFadeDuration(reduceMotion: reduceMotion)
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(fade, forKey: "profileFade")
        CATransaction.commit()
    }

    final class Veil: NSView {
        var epoch: UUID?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// The anchor is reparented with NSToolbar's items in fullscreen and on reveal.
/// Place a non-interactive fill in the full-width toolbar ancestor, above AppKit's
/// window backing and below the controls. Never tint a fullscreen host's entire
/// window surface: WindowServer may group that surface with the document window.
struct BrowserToolbarBackdrop: NSViewRepresentable {
    var color: Color
    var adaptive: Bool
    var reduceMotion: Bool
    func makeNSView(context:Context) -> Anchor { Anchor() }
    func updateNSView(_ view:Anchor,context:Context) {
        view.color = NSColor(color).withAlphaComponent(adaptive ? 0 : 1)
        view.reduceMotion = reduceMotion; view.configure()
    }
    final class Fill: NSView {
        override func hitTest(_ point:NSPoint) -> NSView? { nil }
    }
    final class Anchor: NSView {
        var color = NSColor.clear
        var reduceMotion = true
        private let fill = Fill()
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); configure() }
        override func viewDidMoveToSuperview() { super.viewDidMoveToSuperview(); configure() }
        override func layout() { super.layout(); configure() }
        func configure() {
            guard let window else { fill.removeFromSuperview(); return }
            var ancestor = superview
            while let candidate = ancestor {
                if candidate.bounds.width >= window.frame.width-2 && candidate.bounds.height >= 28 && candidate.bounds.height <= 150 {
                    if fill.superview !== candidate {
                        fill.removeFromSuperview(); fill.frame = candidate.bounds
                        fill.autoresizingMask = [.width,.height]; fill.wantsLayer = true
                        candidate.addSubview(fill,positioned:.below,relativeTo:nil)
                    }
                    let target = color.cgColor
                    if reduceMotion { fill.layer?.removeAnimation(forKey:"pageTint") }
                    if fill.layer?.backgroundColor != target {
                        let previous = fill.layer?.presentation()?.backgroundColor ?? fill.layer?.backgroundColor
                        fill.layer?.removeAnimation(forKey:"pageTint")
                        fill.layer?.backgroundColor = target
                        if !reduceMotion, let previous {
                            let animation = CABasicAnimation(keyPath:"backgroundColor")
                            animation.fromValue = previous; animation.toValue = target; animation.duration = OrivMacV3.Motion.standardDuration
                            fill.layer?.add(animation,forKey:"pageTint")
                        }
                    }
                    return
                }
                ancestor = candidate.superview
            }
        }
    }
}

private extension WKWebView {
    /// A page follows the pointer over its whole frame, even where another view covers it, so links
    /// under a preview would light up and change the pointer. Uses WebKit's `_setIgnoresMouseMoveEvents:`,
    /// checked first so a WebKit without it changes nothing.
    var ignoresPointerMovement: Bool {
        get { responds(to: Self.getter) && value(forKey: "_ignoresMouseMoveEvents") as? Bool == true }
        set { if responds(to: Self.setter) { setValue(newValue, forKey: "ignoresMouseMoveEvents") } }
    }
    private static var getter: Selector { NSSelectorFromString("_ignoresMouseMoveEvents") }
    private static var setter: Selector { NSSelectorFromString("_setIgnoresMouseMoveEvents:") }
}
