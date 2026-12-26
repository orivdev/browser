import AppKit
import SwiftUI

/// Shared geometry for the content header and the real AppKit window controls.
enum MacBrowserLayout {
    static let windowInset = OrivMacV3.Frame.windowInset
    static let sidebarCardGap = OrivMacV3.Frame.sidebarCardGap
    static let sidebarWidth = OrivMacV3.SidebarLayout.width
    static let sidebarWidthRange = OrivMacV3.SidebarLayout.widthRange
    static let railWidth = OrivMacV3.SidebarLayout.railWidth
    static let railReservation = OrivMacV3.Frame.railReservation
    static func expandedReservation(sidebarWidth: CGFloat = sidebarWidth) -> CGFloat {
        OrivMacV3.Frame.expandedReservation(sidebarWidth: sidebarWidth)
    }
    static let headerHeight = OrivMacV3.ToolbarLayout.overlayHeight
    static let pageMenuTarget = CGSize(width: OrivMacV3.ToolbarLayout.buttonSize, height: OrivMacV3.ToolbarLayout.buttonSize)
    static let sidebarResizeGripWidth = OrivMacV3.Frame.sidebarCardGap
    static let sidebarInset = OrivMacV3.SidebarLayout.innerPaddingHorizontal
    static let sidebarRowInset = OrivSpacing.small
    static let sidebarTitlebarHeight = OrivMacV3.SidebarLayout.titlebarHeight
    static let sidebarToggleSize = OrivMacV3.SidebarLayout.toggleSize
    static let sidebarToggleTopInset = (sidebarTitlebarHeight - sidebarToggleSize) / 2
    static let fullscreenProfileTrailingInset = sidebarToggleSize + sidebarInset
    static let sidebarFooterGap = OrivSpacing.xs
    static let railItemWidth = OrivMacV3.SidebarLayout.railItemSize.width
    static let railItemHeight = OrivMacV3.SidebarLayout.railItemSize.height
    static let railInset = (railWidth - railItemWidth) / 2
    static let railFullscreenTopInset = OrivSpacing.small
    static let lightsWidth: CGFloat = 54
    static let railLightsInset = OrivMacV3.SidebarLayout.lightsRailLeading
    static let lightsInset = OrivMacV3.SidebarLayout.lightsLeading
    static let lightsCenterY = OrivMacV3.SidebarLayout.lightsCenterY
    static let lightsSpacing = OrivMacV3.SidebarLayout.lightsSpacing
}

/// Window blending stays in one view across the titlebar and the body.
struct WindowBackdropMaterial: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    var opacity: CGFloat = 1

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.alphaValue = opacity
    }
}

/// Weak window ownership lets the toggle inspect focus before SwiftUI removes
/// sidebar controls. A post-layout bridge runs too late to recover that focus.
@MainActor final class MacBrowserWindowContext {
    weak var window: NSWindow?
    var layoutDirection: LayoutDirection = .leftToRight
    var sidebarWidth = MacBrowserLayout.sidebarWidth
    var sidebarContainsFocus: Bool {
        guard let window, let content = window.contentView else { return false }
        var candidates: [NSRect] = []
        if let focused = content.accessibilityFocusedUIElement as? NSAccessibilityElementProtocol {
            candidates.append(window.convertFromScreen(focused.accessibilityFrame()))
        }
        if let responder = window.firstResponder as? NSView {
            candidates.append(responder.convert(responder.bounds, to: nil))
            if let editor = responder as? NSTextView, let field = editor.delegate as? NSView {
                candidates.append(field.convert(field.bounds, to: nil))
            }
        }
        let width = content.bounds.width
        let inset = MacBrowserLayout.windowInset
        return candidates.contains { rect in
            let leading = layoutDirection == .rightToLeft ? width - rect.maxX : rect.minX
            return rect.width > 0 && leading >= inset - 1 && leading + rect.width <= inset + sidebarWidth + 1
        }
    }
}

/// Configures only its containing window. Standard buttons remain in AppKit's
/// hierarchy, preserving native actions, inactive appearance and tiling popovers.
struct BrowserWindowChrome: NSViewRepresentable {
    let windowContext: MacBrowserWindowContext
    var compact = false
    var sidebarWidth = MacBrowserLayout.sidebarWidth
    var backdrop: Color? = nil
    var usesWindowMaterial = false
    /// Private windows are always Amethyst Dusk, so their traffic lights use the
    /// dark rendering even when the app appearance is Light.
    var darkWindowControls = false
    var initialContentFocus: NSView? = nil
    var shouldApplyProfileSwitchFocus: (() -> Bool)? = nil
    var profileEpoch: UUID? = nil
    var externalPresentationRequest: Int? = nil
    var stateChanged: (Bool, Bool) -> Void
    var contentWidthChanged: (CGFloat) -> Void = { _ in }

    func makeNSView(context: Context) -> WindowChromeView { WindowChromeView() }
    func updateNSView(_ view: WindowChromeView, context: Context) {
        view.initialContentFocus = initialContentFocus
        view.shouldApplyProfileSwitchFocus = shouldApplyProfileSwitchFocus
        view.compact = compact
        view.backdrop = backdrop.map { NSColor($0) }
        view.usesWindowMaterial = usesWindowMaterial
        view.darkWindowControls = darkWindowControls
        view.stateChanged = stateChanged
        view.contentWidthChanged = contentWidthChanged
        windowContext.layoutDirection = context.environment.layoutDirection
        windowContext.sidebarWidth = sidebarWidth
        view.windowContext = windowContext
        view.profileEpoch = profileEpoch
        view.externalPresentationRequest = externalPresentationRequest
        view.configure()
    }
    static func dismantleNSView(_ view: WindowChromeView, coordinator: ()) { view.detach() }

    final class WindowChromeView: NSView {
        weak var initialContentFocus: NSView?
        var shouldApplyProfileSwitchFocus: (() -> Bool)?
        private var didSetInitialFocus = false
        var profileEpoch: UUID? {
            didSet {
                guard oldValue != profileEpoch else { return }
                didSetInitialFocus = false
                lastContentWidth = nil
            }
        }
        var compact = false
        var backdrop: NSColor?
        var usesWindowMaterial = false
        var darkWindowControls = false
        var stateChanged: ((Bool, Bool) -> Void)?
        var contentWidthChanged: ((CGFloat) -> Void)?
        private var widthTask: Task<Void, Never>?
        private var lastContentWidth: CGFloat?
        var windowContext: MacBrowserWindowContext?
        var externalPresentationRequest: Int?
        private let externalPresenter = ExternalPrivateWindowPresenter()
        private var observers: [NSObjectProtocol] = []
        private var lastState: [Bool] = []
        private var configuring = false
        private var enteringFullscreen = false
        private var fullscreenEntry: Task<Void, Never>?
        private var ordersAccessibility = false
        /// How long entering full screen may take. macOS tells only the window's delegate when it fails.
        var fullscreenEntryLimit: Duration = .seconds(2)
        /// Tests post window and screen events here, because AppKit acts on the ones in the default center.
        var notificationCenter = NotificationCenter.default
        #if DEBUG
        var simulatesFullscreenLayout = false
        private(set) var accessibilityOrderWrites = 0
        #endif
        private weak var observedWindow: NSWindow?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            detach()
            guard let window else { return }
            observedWindow = window
            let center = notificationCenter
            for name in [NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification,
                         NSWindow.didChangeBackingPropertiesNotification, NSWindow.didBecomeKeyNotification,
                         NSWindow.didResignKeyNotification, NSWindow.willEnterFullScreenNotification,
                         NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification,
                         NSWindow.willBeginSheetNotification, NSWindow.didEndSheetNotification,
                         NSWindow.didChangeScreenNotification, NSWindow.didDeminiaturizeNotification] {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] note in
                    let entering = note.name == NSWindow.willEnterFullScreenNotification
                    let finished = note.name == NSWindow.didEnterFullScreenNotification || note.name == NSWindow.didExitFullScreenNotification
                    MainActor.assumeIsolated {
                        if entering { self?.beginFullscreenEntry() }
                        if finished { self?.endFullscreenEntry() }
                        self?.configure()
                    }
                })
            }
            // Display changes come from the app, not the window.
            observers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                                queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.configure() }
            })
            // Never mutate window properties inside SwiftUI's own subview insertion.
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window else { return }
                self.configure()
            }
        }
        override func layout() { super.layout(); configure() }
        private func beginFullscreenEntry() {
            enteringFullscreen = true
            fullscreenEntry?.cancel()
            fullscreenEntry = Task { [weak self, fullscreenEntryLimit] in
                do { try await Task.sleep(for: fullscreenEntryLimit) } catch { return }
                // Once the window is full screen its style says so, and the flag no longer matters.
                self?.endFullscreenEntry()
                self?.configure()
            }
        }
        private func endFullscreenEntry() {
            enteringFullscreen = false
            fullscreenEntry?.cancel(); fullscreenEntry = nil
        }
        func detach() {
            widthTask?.cancel(); widthTask = nil; lastContentWidth = nil
            externalPresenter.cancel()
            observers.forEach(notificationCenter.removeObserver)
            observers.removeAll()
            observedWindow?.setAccessibilityChildrenInNavigationOrder(nil)
            ordersAccessibility = false
            if windowContext?.window === observedWindow { windowContext?.window = nil }
            observedWindow = nil
            lastState = []
            endFullscreenEntry()
        }
        func configure() {
            guard let window, !configuring else { return }
            windowContext?.window = window
            let target = initialContentFocus
            if !didSetInitialFocus, target?.window === window || (target == nil && shouldApplyProfileSwitchFocus != nil) {
                didSetInitialFocus = true
                if shouldApplyProfileSwitchFocus == nil { window.initialFirstResponder = target }
                let epoch = profileEpoch
                DispatchQueue.main.async { [weak self, weak window, weak target] in
                    guard let self, let window, self.window === window, self.profileEpoch == epoch,
                          self.initialContentFocus === target, target == nil || target?.window === window else { return }
                    if let shouldApplyProfileSwitchFocus = self.shouldApplyProfileSwitchFocus {
                        // A profile switch replaces the previous responder, unless
                        // a typing command has already arrived for the new profile.
                        guard shouldApplyProfileSwitchFocus() else { return }
                        window.initialFirstResponder = target
                    } else {
                        guard target != nil, !(window.firstResponder is NSTextView), !(window.firstResponder is NSTextField),
                              !(window.firstResponder is SidebarTabCollection) else { return }
                    }
                    window.makeFirstResponder(target)
                }
            }
            if let externalPresentationRequest { externalPresenter.request(externalPresentationRequest, in: window) }
            configuring = true
            defer { configuring = false }
            // Each setter posts KVO that NSHostingView handles synchronously. Writing
            // unchanged values while SwiftUI is adding this view crashed the
            // AttributeGraph during a profile rebuild, so only write real changes.
            if !window.styleMask.contains(.fullSizeContentView) { window.styleMask.insert(.fullSizeContentView) }
            if window.titleVisibility != .hidden { window.titleVisibility = .hidden }
            if window.toolbarStyle != .unified { window.toolbarStyle = .unified }
            if window.titlebarSeparatorStyle != .none { window.titlebarSeparatorStyle = .none }
            if window.isMovableByWindowBackground { window.isMovableByWindowBackground = false }
            // There is no NSToolbar to migrate into a separate fullscreen host.
            // The page-colour band and its glass controls stay in the content view
            // through menu reveal and auto-hide, so they share one backing surface.
            if window.toolbar != nil { window.toolbar = nil }
            #if DEBUG
            let fullscreen = window.styleMask.contains(.fullScreen) || enteringFullscreen || simulatesFullscreenLayout
            #else
            let fullscreen = window.styleMask.contains(.fullScreen) || enteringFullscreen
            #endif
            // Fullscreen's native reveal host paints its own titlebar over the
            // fixed content. An opaque titlebar prevents the compact profile and
            // toggle showing through the revealed lights. Never derive content
            // spacing from their visibility: revealing them must not move it.
            if let backdrop {
                let opaque = fullscreen || !usesWindowMaterial
                let backgroundColor: NSColor = opaque ? backdrop : .clear
                if window.isOpaque != opaque { window.isOpaque = opaque }
                if window.backgroundColor != backgroundColor { window.backgroundColor = backgroundColor }
            }
            if window.titlebarAppearsTransparent == fullscreen { window.titlebarAppearsTransparent = !fullscreen }
            if !fullscreen {
                if let close = window.standardWindowButton(.closeButton),
                   close.window === window,
                   let titlebar = close.superview,
                   let container = titlebar.superview,
                   let themeFrame = window.contentView?.superview,
                   container !== window.contentView,
                   container.superview === themeFrame {
                    let requiredHeight = MacBrowserLayout.windowInset + MacBrowserLayout.sidebarTitlebarHeight
                    let containerFrame = NSRect(x: 0, y: themeFrame.bounds.height - requiredHeight,
                                                width: themeFrame.bounds.width, height: requiredHeight)
                    if container.frame != containerFrame { container.frame = containerFrame }
                    let titlebarFrame = NSRect(x: 0, y: 0, width: container.bounds.width, height: requiredHeight)
                    if titlebar.frame != titlebarFrame { titlebar.frame = titlebarFrame }
                }
                for (index, type) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
                    guard let button = window.standardWindowButton(type), let parent = button.superview else { continue }
                    // Only position controls in this window. During fullscreen
                    // AppKit moves them to its auto-revealing titlebar host.
                    guard button.window === window else { continue }
                    let controlsAppearance = darkWindowControls ? NSAppearance(named: .darkAqua) : nil
                    if button.appearance?.name != controlsAppearance?.name { button.appearance = controlsAppearance }
                    let inset = (compact ? MacBrowserLayout.railLightsInset : MacBrowserLayout.lightsInset) + CGFloat(index) * MacBrowserLayout.lightsSpacing
                    let rtl = windowContext?.layoutDirection == .rightToLeft
                    let x = rtl ? window.frame.width - inset - button.frame.width : inset
                    let target = parent.convert(NSPoint(x: x,
                        y: window.frame.height - MacBrowserLayout.lightsCenterY), from: nil)
                    button.setFrameOrigin(NSPoint(x: target.x, y: target.y - button.frame.height / 2))
                }
            }
            // Native NSWindow's default linear order puts content before its
            // buttons. Keep the same children, but lead with close/minimize/zoom.
            let children = window.accessibilityChildren() ?? []
            let elements = children.compactMap { $0 as? NSAccessibilityElementProtocol }
            let lights = [window.accessibilityCloseButton(), window.accessibilityMinimizeButton(), window.accessibilityZoomButton()]
                .compactMap { $0 as? NSAccessibilityElementProtocol }
            if !fullscreen, elements.count == children.count, lights.count == 3 {
                let rest = elements.filter { child in !lights.contains { ($0 as AnyObject) === (child as AnyObject) } }
                if rest.count + lights.count == elements.count { setAccessibilityOrder(lights + rest, in: window) }
            } else { setAccessibilityOrder(nil, in: window) }
            if let width = window.contentView?.bounds.width, width > 0, width != lastContentWidth {
                lastContentWidth = width; widthTask?.cancel()
                // Coalesce initial hosting/layout sizes; only the actual window's
                // settled content width participates in adaptive hysteresis.
                widthTask = Task { @MainActor [weak self, weak window] in
                    await Task.yield()
                    guard !Task.isCancelled, let self, let window, self.window === window,
                          let actualWidth = window.contentView?.bounds.width, actualWidth > 0 else { return }
                    self.contentWidthChanged?(actualWidth)
                    self.widthTask = nil
                }
            }
            let state = [fullscreen, window.isKeyWindow]
            if state != lastState {
                lastState = state
                DispatchQueue.main.async { [weak self] in self?.stateChanged?(state[0], state[1]) }
            }
        }
        /// Layout runs this often, and nearly always with the same elements.
        private func setAccessibilityOrder(_ order: [any NSAccessibilityElementProtocol]?, in window: NSWindow) {
            if let order, ordersAccessibility, let current = window.accessibilityChildrenInNavigationOrder(),
               order.count == current.count,
               zip(order, current).allSatisfy({ ($0 as AnyObject) === ($1 as AnyObject) }) { return }
            if order == nil, !ordersAccessibility { return }
            ordersAccessibility = order != nil
            #if DEBUG
            accessibilityOrderWrites += 1
            #endif
            window.setAccessibilityChildrenInNavigationOrder(order)
        }
    }
}

/// Background only: controls above it receive their normal input. Blank header
/// regions drag the window and honor the user's titlebar double-click preference.
struct BrowserDragRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {}
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            if event.clickCount == 2 {
                switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
                case "Minimize": window.performMiniaturize(nil)
                case "None": break
                default: window.performZoom(nil)
                }
            } else { window.performDrag(with: event) }
        }
    }
}

extension View {
    /// Debug-only geometry anchors for native tests and owned captures.
    func browserGeometryMarker(_ name: @autoclosure () -> String,
                               when visible: @autoclosure () -> Bool = true) -> some View {
        #if DEBUG
        let marker = visible() ? name() : nil
        return background { if let marker { BrowserGeometryMarker(name: marker) } }
        #else
        self
        #endif
    }
}

#if DEBUG
/// Non-interactive geometry anchors for native regression tests and owned captures.
struct BrowserGeometryMarker: NSViewRepresentable {
    let name: String
    func makeNSView(context: Context) -> Marker {
        let view = Marker(); view.identifier = NSUserInterfaceItemIdentifier(name); return view
    }
    func updateNSView(_ view: Marker, context: Context) { view.identifier = NSUserInterfaceItemIdentifier(name) }
    final class Marker: NSView { override func hitTest(_ point: NSPoint) -> NSView? { nil } }
}
#endif

/// Uses window-space coordinates so changing the divider frame during the
/// gesture cannot feed the new origin back into the drag.
struct SidebarResizeGrip: NSViewRepresentable {
    let width: CGFloat
    let direction: LayoutDirection
    var label = "Sidebar width"
    var resetWidth = MacBrowserLayout.sidebarWidth
    let resize: (CGFloat, Bool) -> Void

    func makeNSView(context: Context) -> Grip { Grip() }

    func updateNSView(_ view: Grip, context: Context) {
        view.width = width
        view.label = label
        view.resetWidth = resetWidth
        view.sign = direction == .rightToLeft ? -1 : 1
        view.resize = resize
    }

    final class Grip: NSView {
        var label = "Sidebar width"
        var resetWidth = MacBrowserLayout.sidebarWidth
        var width = MacBrowserLayout.sidebarWidth
        var sign: CGFloat = 1
        var resize: ((CGFloat, Bool) -> Void)?
        private var start: (x: CGFloat, width: CGFloat)?

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                resize?(resetWidth, false)
            } else {
                start = (event.locationInWindow.x, width)
            }
        }

        override func mouseDragged(with event: NSEvent) { updateWidth(event, dragging: true) }
        override func mouseUp(with event: NSEvent) {
            updateWidth(event, dragging: false)
            start = nil
        }

        private func updateWidth(_ event: NSEvent, dragging: Bool) {
            guard let start else { return }
            resize?(start.width + sign * (event.locationInWindow.x - start.x), dragging)
        }

        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .slider }
        override func accessibilityLabel() -> String? { label }
        override func accessibilityValue() -> Any? { Int(width) }
        override func accessibilityPerformIncrement() -> Bool { adjust(OrivSpacing.large) }
        override func accessibilityPerformDecrement() -> Bool { adjust(-OrivSpacing.large) }

        private func adjust(_ offset: CGFloat) -> Bool {
            guard let resize else { return false }
            resize(width + offset, false)
            return true
        }
    }
}
