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

/// Where a sidebar tab dragged over the page would land: the left or right half.
struct SplitDropHover: Equatable {
    let tab: UUID
    let leading: Bool
}

/// Accepts a tab dragged from this window's sidebar onto the page, reporting which half the
/// pointer is over and opening the tab there on drop. Mounted only while a sidebar drag is under
/// way, so it never takes ordinary clicks from the page.
struct SplitDropZone: NSViewRepresentable {
    let owner: UUID
    let topInset: CGFloat
    /// Where the left half ends, as a fraction of the width.
    let boundary: Double
    let allows: (SplitDropHover) -> Bool
    let hover: (SplitDropHover?) -> Void
    let drop: (SplitDropHover) -> Void

    func makeNSView(context: Context) -> Zone { Zone() }
    func updateNSView(_ zone: Zone, context: Context) {
        zone.owner = owner; zone.topInset = topInset; zone.boundary = boundary
        zone.allows = allows; zone.hover = hover; zone.drop = drop
    }
    /// Never reports from here: SwiftUI may be tearing down the window, and the window clears
    /// its preview itself when the sidebar drag ends.
    static func dismantleNSView(_ zone: Zone, coordinator: ()) {
        zone.allows = nil; zone.hover = nil; zone.drop = nil
    }

    /// The tab a sidebar drag from the window with `owner` carries.
    static func draggedTab(on pasteboard: NSPasteboard, owner: UUID) -> UUID? {
        guard let data = pasteboard.data(forType: SidebarCollectionData.pasteboardType),
              let transfer = try? JSONDecoder().decode(SidebarTabTransfer.self, from: data),
              transfer.owner == owner else { return nil }
        return transfer.id
    }

    final class Zone: NSView {
        var owner = UUID()
        var topInset: CGFloat = 0
        var boundary = TabSplit.defaultFraction
        var allows: ((SplitDropHover) -> Bool)?
        var hover: ((SplitDropHover?) -> Void)?
        var drop: ((SplitDropHover) -> Void)?
        private var current: SplitDropHover?

        override init(frame: NSRect) {
            super.init(frame: frame)
            registerForDraggedTypes([SidebarCollectionData.pasteboardType])
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let superview else { return nil }
            return target(at: convert(point, from: superview)) ? self : nil
        }

        private func target(at point: NSPoint) -> Bool {
            bounds.contains(point) && point.y >= topInset
        }

        /// The drop the pointer is over, whether or not it's allowed.
        func hover(for pasteboard: NSPasteboard, at point: NSPoint) -> SplitDropHover? {
            guard target(at: point), let tab = SplitDropZone.draggedTab(on: pasteboard, owner: owner) else { return nil }
            return SplitDropHover(tab: tab, leading: point.x < bounds.width * boundary)
        }

        private func update(_ info: NSDraggingInfo) -> NSDragOperation {
            // Only a drag from a sidebar in this app, never a file or text from elsewhere.
            guard info.draggingSource is NSCollectionView else { set(nil); return [] }
            let next = hover(for: info.draggingPasteboard, at: convert(info.draggingLocation, from: nil))
            set(next)
            guard let next, allows?(next) == true else { return [] }
            return .move
        }

        private func set(_ next: SplitDropHover?) {
            guard next != current else { return }
            if let next, let current, next.tab == current.tab, next.leading != current.leading {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
            current = next
            hover?(next)
        }

        override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation { update(info) }
        override func draggingUpdated(_ info: NSDraggingInfo) -> NSDragOperation { update(info) }
        override func draggingExited(_ info: NSDraggingInfo?) { set(nil) }
        override func draggingEnded(_ info: NSDraggingInfo) { set(nil) }
        override func prepareForDragOperation(_ info: NSDraggingInfo) -> Bool { update(info) == .move }
        override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
            guard update(info) == .move, let target = current else { return false }
            set(nil)
            // Let the sidebar finish its drag before the tabs move under it.
            DispatchQueue.main.async { [drop] in drop?(target) }
            return true
        }
    }
}

/// What a sidebar tab dragged over the page would do.
enum SplitDropOutcome: Equatable {
    /// Opens on the given half: a tinted outline of that half with a label.
    case open(leading: Bool, label: String)
    /// Can't open: only a muted label, and the drop is refused.
    case blocked(String)
}

/// Drawn over the page while a sidebar tab is dragged across it.
struct SplitDropPreview: View {
    let outcome: SplitDropOutcome
    /// Where the left half ends, as a fraction of the width.
    let boundary: Double
    let topInset: CGFloat
    let mode: OrivMacV3.AppearanceMode
    let solid: Bool
    let increasedContrast: Bool

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = max(0, proxy.size.height - topInset)
            let line = (width * boundary).rounded()
            switch outcome {
            case .open(let leading, let label):
                let outer = OrivMacV3.SplitView.dropPreviewOuterInset
                let inner = OrivMacV3.SplitView.dropPreviewDividerInset
                let x = leading ? outer : line + inner
                let paneWidth = max(0, (leading ? line - inner : width - outer) - x)
                let shape = RoundedRectangle(cornerRadius: OrivMacV3.SplitView.dropPreviewCornerRadius, style: .continuous)
                shape.fill(OrivMacV3.SplitView.dropPreviewFill(mode, solid: solid))
                    .overlay {
                        shape.strokeBorder(OrivMacV3.SplitView.dropPreviewBorder(mode, increasedContrast: increasedContrast),
                                           lineWidth: OrivMacV3.SplitView.dropPreviewBorderWidth(increasedContrast: increasedContrast))
                    }
                    .overlay { pill(symbol: leading ? "rectangle.lefthalf.filled" : "rectangle.righthalf.filled", text: label, allowed: true) }
                    .frame(width: paneWidth, height: max(0, height - outer * 2))
                    .offset(x: x, y: topInset + outer)
            case .blocked(let message):
                pill(symbol: "nosign", text: message, allowed: false)
                    .frame(width: width, height: height)
                    .offset(y: topInset)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func pill(symbol: String, text: String, allowed: Bool) -> some View {
        let shape = Capsule()
        return HStack(spacing: OrivMacV3.SplitView.dropPreviewPillGap) {
            Image(systemName: symbol)
                .font(OrivMacV3.SplitView.paneSymbolFont)
                .foregroundStyle(allowed ? OrivMacV3.SplitView.focusBar(mode, increasedContrast: increasedContrast)
                                 : OrivMacV3.Ink.secondary(mode, increasedContrast: increasedContrast))
            Text(text)
                .font(allowed ? OrivMacV3.Typography.detailSemibold : OrivMacV3.Typography.detail)
                .foregroundStyle(allowed ? OrivMacV3.Ink.primary(mode) : OrivMacV3.Ink.secondary(mode, increasedContrast: increasedContrast))
                .lineLimit(1)
        }
        .padding(.horizontal, OrivMacV3.SplitView.dropPreviewPillPaddingHorizontal)
        .padding(.vertical, OrivMacV3.SplitView.dropPreviewPillPaddingVertical)
        .orivV3Glass(OrivMacV3.Popover.glassFill(mode), in: shape, forceSolid: solid)
        .orivV3Shadow(OrivMacV3.Toolbar.groupShadow(mode))
        .padding(OrivSpacing.medium)
        // The label reads in the window's language direction; the halves stay left and right.
        .environment(\.layoutDirection, labelDirection)
    }

    @Environment(\.layoutDirection) private var labelDirection
}
