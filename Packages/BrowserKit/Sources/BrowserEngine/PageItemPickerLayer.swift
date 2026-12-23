import WebKit

#if os(macOS)
import AppKit

/// The clear layer over a page while something on it is being chosen. Return hides the choice,
/// the arrow keys make it larger or smaller, and Escape steps back out.
final class PageItemPickerLayer: NSView {
    private weak var picker: PageItemPicker?
    private weak var webView: WKWebView?
    private let mark = CALayer()
    private var measuring: Task<Void, Never>?

    init(picker: PageItemPicker, webView: WKWebView) {
        self.picker = picker; self.webView = webView
        super.init(frame: webView.bounds)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        layer?.masksToBounds = true
        mark.isHidden = true
        mark.cornerRadius = 3
        layer?.addSublayer(mark)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Page. Click something to hide.")
    }
    required init?(coder: NSCoder) { nil }

    func attach() {
        guard let webView else { return }
        webView.addSubview(self)
        webView.window?.makeFirstResponder(self)
    }
    func detach() {
        measuring?.cancel()
        // Keys return to the page unless they have already moved on.
        if let window, window.firstResponder === self { window.makeFirstResponder(webView) }
        removeFromSuperview()
    }
    func outline(_ frame: CGRect?, chosen: Bool) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        mark.isHidden = frame == nil
        guard let frame else { return }
        mark.frame = frame.insetBy(dx: -1, dy: -1)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            mark.borderColor = NSColor.controlAccentColor.cgColor
            mark.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(chosen ? 0.28 : 0.14).cgColor
        }
        mark.borderWidth = chosen ? 3 : 2
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }
    override func mouseMoved(with event: NSEvent) { NSCursor.crosshair.set(); picker?.hover(point(event)) }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = point(event)
        Task { @MainActor [weak picker] in await picker?.choose(at: point) }
    }
    override func rightMouseDown(with event: NSEvent) { mouseDown(with: event) }
    /// The page scrolls as usual, and the outline follows its item.
    override func scrollWheel(with event: NSEvent) {
        webView?.scrollWheel(with: event)
        follow()
    }
    override func magnify(with event: NSEvent) { webView?.magnify(with: event); follow() }
    override func setFrameSize(_ size: NSSize) { super.setFrameSize(size); follow() }
    private func follow() {
        guard measuring == nil else { return }
        measuring = Task { @MainActor [weak self] in
            // Once more after the scroll settles, which can be later than its last event.
            for delay in [0, 60, 250] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled else { return }
                await self?.picker?.remeasure()
            }
            self?.measuring = nil
        }
    }
    override func keyDown(with event: NSEvent) {
        guard let picker, event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { super.keyDown(with: event); return }
        switch event.keyCode {
        case 53: cancelOperation(nil)
        case 36, 76: picker.hide()
        case 126: Task { @MainActor in await picker.grow() }
        case 125: Task { @MainActor in await picker.shrink() }
        default: super.keyDown(with: event)
        }
    }
    /// Lets go of the choice first, then closes.
    override func cancelOperation(_ sender: Any?) {
        guard let picker else { return }
        if picker.isChosen { Task { @MainActor in await picker.unchoose() } } else { picker.finish() }
    }
}
#else
import UIKit

/// The clear layer over a page while something on it is being chosen. It lies inside the page's
/// scroll view, so a drag still scrolls and the outline moves with the page.
final class PageItemPickerLayer: UIView {
    private weak var picker: PageItemPicker?
    private weak var webView: WKWebView?
    private let mark = UIView()
    private var observations: [NSKeyValueObservation] = []
    private var measuring: Task<Void, Never>?

    init(picker: PageItemPicker, webView: WKWebView) {
        self.picker = picker; self.webView = webView
        super.init(frame: .zero)
        backgroundColor = .clear
        mark.isHidden = true
        mark.isUserInteractionEnabled = false
        mark.layer.cornerRadius = 4
        addSubview(mark)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        isAccessibilityElement = true
        accessibilityLabel = "Page"
        accessibilityHint = "Tap something to hide."
        accessibilityTraits = .allowsDirectInteraction
    }
    required init?(coder: NSCoder) { nil }

    func attach() {
        guard let scroll = webView?.scrollView else { return }
        webView?.endEditing(true)
        scroll.addSubview(self)
        cover()
        observations = [
            scroll.observe(\.contentSize) { [weak self] _, _ in MainActor.assumeIsolated { self?.cover(); self?.follow() } },
            scroll.observe(\.contentOffset) { [weak self] _, _ in MainActor.assumeIsolated { self?.follow() } }
        ]
    }
    func detach() {
        observations.removeAll(); measuring?.cancel()
        removeFromSuperview()
    }
    /// Covers a page shorter than the screen too.
    private func cover() {
        guard let scroll = webView?.scrollView else { return }
        let size = CGSize(width: max(scroll.contentSize.width, scroll.bounds.width), height: max(scroll.contentSize.height, scroll.bounds.height))
        if frame.size != size { frame = CGRect(origin: .zero, size: size) }
        scroll.bringSubviewToFront(self)
    }
    func outline(_ frame: CGRect?, chosen: Bool) {
        mark.isHidden = frame == nil
        guard let frame else { return }
        mark.frame = frame.insetBy(dx: -1, dy: -1)
        mark.layer.borderColor = tintColor.cgColor
        mark.layer.borderWidth = 3
        mark.backgroundColor = tintColor.withAlphaComponent(0.28)
    }
    /// An item that stays put while the page scrolls moves in the page's own space.
    private func follow() {
        guard measuring == nil, picker?.item != nil else { return }
        measuring = Task { @MainActor [weak self] in
            for delay in [30, 200] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled else { return }
                await self?.picker?.remeasure()
            }
            self?.measuring = nil
        }
    }
    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: self)
        Task { @MainActor [weak picker] in await picker?.choose(at: point) }
    }
    override func accessibilityPerformEscape() -> Bool { picker?.finish(); return true }
}
#endif
