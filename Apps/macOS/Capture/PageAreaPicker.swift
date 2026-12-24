import AppKit
import SwiftUI
import WebKit

/// Drawing a box around part of a page to capture it. Escape, or leaving the page, lets go.
final class PageAreaPicker: NSView {
    private weak var webView: WKWebView?
    private let finished: (CGRect?) -> Void
    private var start: CGPoint?
    private(set) var area: CGRect? { didSet { needsDisplay = true } }
    private var observation: NSKeyValueObservation?
    private var isDone = false

    /// `finished` gets the area in the page's visible part, or nil when nothing was chosen.
    @discardableResult static func begin(on webView: WKWebView, finished: @escaping (CGRect?) -> Void) -> PageAreaPicker {
        webView.subviews.compactMap { $0 as? PageAreaPicker }.forEach { $0.finish(nil) }
        let picker = PageAreaPicker(webView: webView, finished: finished)
        webView.addSubview(picker)
        webView.window?.makeFirstResponder(picker)
        AccessibilityNotification.Announcement("Drag to choose the area to capture. Press Return for everything showing, or Escape to cancel.").post()
        return picker
    }

    private init(webView: WKWebView, finished: @escaping (CGRect?) -> Void) {
        self.webView = webView; self.finished = finished
        super.init(frame: webView.bounds)
        autoresizingMask = [.width, .height]
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self))
        observation = webView.observe(\.url) { [weak self] _, _ in
            Task { @MainActor in self?.finish(nil) }
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier("pageAreaPicker")
        setAccessibilityLabel("Page. Drag to choose the area to capture. Press Return for everything showing, or Escape to cancel.")
    }
    required init?(coder: NSCoder) { nil }

    func finish(_ area: CGRect?) {
        guard !isDone else { return }
        isDone = true; observation = nil
        if let window, window.firstResponder === self { window.makeFirstResponder(webView) }
        removeFromSuperview()
        finished(area)
    }

    /// The part of the view the page shows in, below the toolbar.
    private var page: CGRect {
        let insets = webView?.obscuredContentInsets ?? .init()
        return CGRect(x: insets.left, y: insets.top, width: bounds.width - insets.left - insets.right, height: bounds.height - insets.top - insets.bottom)
    }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }
    override func mouseMoved(with event: NSEvent) { NSCursor.crosshair.set() }

    private func point(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil), page = page
        return CGPoint(x: min(max(point.x, page.minX), page.maxX), y: min(max(point.y, page.minY), page.maxY))
    }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self); start = point(event); area = nil }
    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let end = point(event)
        area = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
    }
    override func mouseUp(with event: NSEvent) {
        guard start != nil else { return }
        start = nil
        // A click, or a slip of the hand, isn't an area.
        guard let area, area.width >= 8, area.height >= 8 else { self.area = nil; return }
        finish(area.offsetBy(dx: -page.minX, dy: -page.minY))
    }
    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { super.keyDown(with: event); return }
        switch event.keyCode {
        case 53: cancelOperation(nil)
        case 36, 76: finish(CGRect(origin: .zero, size: page.size))
        default: break
        }
    }
    override func cancelOperation(_ sender: Any?) { finish(nil) }

    override func draw(_ dirtyRect: NSRect) {
        OrivPageMark.shade.setFill()
        let shade = NSBezierPath(rect: bounds)
        if let area { shade.append(NSBezierPath(rect: area)); shade.windingRule = .evenOdd }
        shade.fill()
        if let area {
            // A dark line outside the white one shows on any page.
            let outside = NSBezierPath(rect: area.insetBy(dx: -1.5, dy: -1.5))
            OrivPageMark.lineEdge.setStroke(); outside.lineWidth = 1; outside.stroke()
            let edge = NSBezierPath(rect: area.insetBy(dx: -0.5, dy: -0.5))
            OrivPageMark.line.setStroke(); edge.lineWidth = 1; edge.stroke()
            label("\(Int(area.width)) × \(Int(area.height))", centered: CGPoint(x: area.midX, y: area.maxY + 18 < page.maxY - 14 ? area.maxY + 18 : max(page.minY + 18, area.minY - 18)))
        } else {
            label("Drag over an area. Return captures everything showing, Esc cancels.", centered: CGPoint(x: page.midX, y: page.minY + 36))
        }
    }
    private func label(_ text: String, centered center: CGPoint) {
        let string = NSAttributedString(string: text, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium), .foregroundColor: OrivPageMark.labelText])
        let size = string.size()
        let box = CGRect(x: min(max(center.x - size.width / 2 - 10, 6), max(6, bounds.width - size.width - 26)), y: center.y - size.height / 2 - 5, width: size.width + 20, height: size.height + 10)
        OrivPageMark.label.setFill()
        let pill = NSBezierPath(roundedRect: box, xRadius: box.height / 2, yRadius: box.height / 2)
        pill.fill()
        OrivPageMark.labelEdge.setStroke(); pill.lineWidth = 1; pill.stroke()
        string.draw(at: CGPoint(x: box.minX + 10, y: box.minY + 5))
    }
}
