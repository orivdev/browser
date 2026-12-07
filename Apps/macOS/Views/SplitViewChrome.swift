import AppKit
import BrowserCore
import SwiftUI
import WebKit

/// The line between two split panes. It drags to resize, double-clicks back to equal widths,
/// and is a VoiceOver splitter that steps in 5% increments.
struct SplitDivider: View {
    let fraction: Double
    let width: CGFloat
    let topInset: CGFloat
    let increasedContrast: Bool
    let resize: (Double) -> Void
    @Environment(\.v3AppearanceMode) private var mode
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.browserReduceMotion) private var reduceMotion
    @State private var hovering = false
    @State private var dragging = false

    var body: some View {
        let lineWidth = OrivMacV3.SplitView.dividerWidth(increasedContrast: increasedContrast)
        ZStack {
            Rectangle()
                .fill(OrivMacV3.SplitView.divider(mode, hovering: hovering, dragging: dragging, increasedContrast: increasedContrast))
                .frame(width: lineWidth)
                .padding(.top, topInset)
            Capsule()
                .fill(OrivMacV3.SplitView.dividerHandle(mode, dragging: dragging, increasedContrast: increasedContrast))
                .frame(width: OrivMacV3.SplitView.dividerHandleWidth,
                       height: dragging ? OrivMacV3.SplitView.dividerHandleDragHeight : OrivMacV3.SplitView.dividerHandleHeight)
                .padding(.top, topInset)
                .opacity(hovering || dragging ? 1 : 0)
        }
        .allowsHitTesting(false)
        .animation(OrivMacV3.Motion.quick(reduceMotion: reduceMotion), value: hovering)
        .animation(OrivMacV3.Motion.quick(reduceMotion: reduceMotion), value: dragging)
        .frame(width: OrivMacV3.SplitView.dividerHitWidth)
        .background {
            SplitDividerHandle(fraction: fraction, width: width, topInset: topInset,
                               sign: layoutDirection == .rightToLeft ? -1 : 1,
                               resize: resize, hover: { hovering = $0 }, drag: { dragging = $0 })
        }
    }
}

struct SplitDividerHandle: NSViewRepresentable {
    let fraction: Double
    let width: CGFloat
    let topInset: CGFloat
    let sign: CGFloat
    let resize: (Double) -> Void
    let hover: (Bool) -> Void
    let drag: (Bool) -> Void

    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) {
        view.fraction = fraction; view.width = width; view.sign = sign
        view.resize = resize; view.hover = hover; view.drag = drag
        if view.topInset != topInset { view.topInset = topInset; view.window?.invalidateCursorRects(for: view); view.updateTrackingAreas() }
    }

    final class Handle: NSView {
        var fraction = TabSplit.defaultFraction
        var width: CGFloat = 1
        var topInset: CGFloat = 0
        var sign: CGFloat = 1
        var resize: ((Double) -> Void)?
        var hover: ((Bool) -> Void)?
        var drag: ((Bool) -> Void)?
        private var start: (x: CGFloat, fraction: Double)?
        private var tracking: NSTrackingArea?

        override var isFlipped: Bool { true }
        /// Only the part below the toolbar band resizes, so toolbar buttons above it keep their clicks.
        private var activeRect: NSRect { NSRect(x: 0, y: topInset, width: bounds.width, height: max(0, bounds.height - topInset)) }
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let superview else { return nil }
            return activeRect.contains(convert(point, from: superview)) ? self : nil
        }
        override func resetCursorRects() { addCursorRect(activeRect, cursor: .resizeLeftRight) }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: activeRect, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self)
            addTrackingArea(area); tracking = area
        }
        override func mouseEntered(with event: NSEvent) { hover?(true) }
        override func mouseExited(with event: NSEvent) { if start == nil { hover?(false) } }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { resize?(TabSplit.defaultFraction); return }
            start = (event.locationInWindow.x, fraction)
            drag?(true)
        }
        override func mouseDragged(with event: NSEvent) {
            guard let start, width > 0 else { return }
            var target = start.fraction + Double(sign * (event.locationInWindow.x - start.x) / width)
            // A gentle detent at equal widths; Option drags straight through it.
            let tolerance = Double(OrivMacV3.SplitView.snapTolerance / width)
            if !event.modifierFlags.contains(.option), abs(target - TabSplit.defaultFraction) < tolerance {
                if abs(fraction - TabSplit.defaultFraction) >= tolerance {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                }
                target = TabSplit.defaultFraction
            }
            resize?(target)
        }
        override func mouseUp(with event: NSEvent) {
            start = nil
            drag?(false)
            let inside = activeRect.contains(convert(event.locationInWindow, from: nil))
            if !inside { hover?(false) }
        }

        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityFrame() -> NSRect {
            guard let window else { return super.accessibilityFrame() }
            return window.convertToScreen(convert(activeRect, to: nil))
        }
        override func accessibilityRole() -> NSAccessibility.Role? { .splitter }
        override func accessibilityLabel() -> String? { "Split View divider" }
        override func accessibilityValue() -> Any? { "\(Int((fraction * 100).rounded())) percent" }
        override func accessibilityOrientation() -> NSAccessibilityOrientation { .vertical }
        override func accessibilityPerformIncrement() -> Bool { step(OrivMacV3.SplitView.keyboardStep) }
        override func accessibilityPerformDecrement() -> Bool { step(-OrivMacV3.SplitView.keyboardStep) }
        override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
            [NSAccessibilityCustomAction(name: "Reset to equal width") { [weak self] in
                self?.resize?(TabSplit.defaultFraction); return true
            }]
        }
        private func step(_ amount: Double) -> Bool {
            guard let resize else { return false }
            resize(fraction + amount)
            return true
        }
    }
}

/// A click anywhere in a split pane below the toolbar moves the toolbar to that pane before the
/// page or start page handles the click, so the click lands in the tab it was aimed at.
struct SplitPaneClickFocus: NSViewRepresentable {
    let isActive: Bool
    let topInset: CGFloat
    let focus: () -> Void

    func makeNSView(context: Context) -> Monitor { Monitor() }
    func updateNSView(_ view: Monitor, context: Context) {
        view.topInset = topInset
        view.focus = isActive ? focus : nil
    }
    static func dismantleNSView(_ view: Monitor, coordinator: ()) { view.focus = nil }

    final class Monitor: NSView {
        var topInset: CGFloat = 0
        var focus: (() -> Void)? { didSet { update() } }
        private var monitor: Any?

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); update() }

        private func update() {
            let wanted = focus != nil && window != nil
            if wanted, monitor == nil {
                monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
                    MainActor.assumeIsolated { self?.handle(event) }
                    return event
                }
            } else if !wanted, let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        private func handle(_ event: NSEvent) {
            guard let focus, let window, event.window === window, !isHiddenOrHasHiddenAncestor else { return }
            let point = convert(event.locationInWindow, from: nil)
            let content = NSRect(x: 0, y: topInset, width: bounds.width, height: max(0, bounds.height - topInset))
            guard content.contains(point) else { return }
            // The divider and web pages handle their own clicks; a web page reports its own focus.
            if let hit = window.contentView?.superview?.hitTest(event.locationInWindow),
               sequence(first: hit, next: \.superview).contains(where: { $0 is WKWebView || $0 is SplitDividerHandle.Handle }) {
                return
            }
            focus()
        }
    }
}
