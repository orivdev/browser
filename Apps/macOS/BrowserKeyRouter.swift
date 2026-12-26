import AppKit
import BrowserEngine
import SwiftUI

/// Window-local routing precedes WebKit and the shared field editor. No global
/// event tap, activation, or system keyboard permission is involved.
struct BrowserKeyRouter: NSViewRepresentable {
    let session: BrowserSession
    var fillPassword: (() -> Void)? = nil
    /// Recently-used ⌃Tab switching. Without it, ⌃Tab steps through tabs in sidebar order.
    var controller: BrowserController? = nil
    var controlTabOrder: ControlTabOrder = .recent
    func makeNSView(context: Context) -> RoutingView { RoutingView() }
    func updateNSView(_ view: RoutingView, context: Context) {
        view.session = session
        view.fillPassword = fillPassword
        view.controller = controller
        view.controlTabOrder = controlTabOrder
    }
    static func dismantleNSView(_ view: RoutingView, coordinator: ()) { view.detach() }

    final class RoutingView: NSView {
        weak var session: BrowserSession?
        var fillPassword: (() -> Void)?
        weak var controller: BrowserController?
        var controlTabOrder: ControlTabOrder = .recent
        private var monitor: Any?
        private var resignObserver: NSObjectProtocol?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow(); detach()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
                let handled = MainActor.assumeIsolated { self?.route(event) == true }
                return handled ? nil : event
            }
            // Leaving the window while Control is held abandons the switch rather than guessing.
            resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
                                                                    object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.controller?.tabSwitcher.cancel() }
            }
        }
        func detach() {
            if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil
            if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }; resignObserver = nil
            controller?.tabSwitcher.cancel()
        }
        func route(_ event: NSEvent) -> Bool {
            guard let window, let session, session.isProfileActive,
                  event.window === window, window.attachedSheet == nil else { return false }
            let flags = event.modifierFlags.intersection([.control, .shift, .command, .option])
            if let switcher = controller?.tabSwitcher, switcher.isActive {
                return routeSwitch(event, flags: flags, switcher: switcher, session: session)
            }
            guard event.type == .keyDown else { return false }
            // Handled shortcuts can bypass the sidebar's window monitor.
            if !flags.intersection([.command, .control, .option]).isEmpty {
                (window.firstResponder as? SidebarTabCollection)?.updateFocusInput(for: event)
            }
            if flags == [.command, .shift, .option], event.charactersIgnoringModifiers?.lowercased() == "p",
               let fillPassword {
                if !event.isARepeat { fillPassword() }
                return true
            }
            if event.keyCode == 48 && (flags == .control || flags == [.control, .shift]) {
                let backward = flags.contains(.shift)
                if controlTabOrder == .recent, let controller {
                    controller.beginTabSwitch(backward: backward)
                } else {
                    session.selectRelativeTab(backward ? -1 : 1)
                }
                return true
            }
            // ⇧⌘R is in the menu. ⌥⌘R, which other browsers use, stays as a second way.
            if flags == [.command, .shift] || flags == [.command, .option], event.charactersIgnoringModifiers?.lowercased() == "r", session.frontTab?.url != nil {
                session.frontTab?.reloadFromOrigin(); return true
            }
            if event.keyCode == 53, flags.isEmpty, controller?.commandBarPresented == false,
               controller?.stopAssistant() == true { return true }
            if event.keyCode == 53, flags.isEmpty, controller?.commandBarPresented == false,
               let preview = session.visiblePreview, escapeCloses(preview, in: window) {
                controller?.requestClosePreview()
                return true
            }
            return false
        }

        /// Escape in the preview's own page goes to the page first. In a text field it belongs to the field.
        private func escapeCloses(_ preview: BrowserTab, in window: NSWindow) -> Bool {
            guard let view = window.firstResponder as? NSView else { return true }
            if view is NSText { return false }
            return preview.webViewIfLoaded.map { !view.isDescendant(of: $0) } ?? true
        }

        /// While Control is held: Tab and the arrows move, Return or releasing Control switches,
        /// Esc cancels. Any other key cancels and goes on as usual.
        private func routeSwitch(_ event: NSEvent, flags: NSEvent.ModifierFlags, switcher: TabSwitcherModel,
                                 session: BrowserSession) -> Bool {
            if event.type == .flagsChanged {
                if !flags.contains(.control) { switcher.commit(in: session) }
                return false
            }
            switch event.keyCode {
            case 48: switcher.move(flags.contains(.shift) ? -1 : 1)
            case 125, 124: switcher.move(1)
            case 126, 123: switcher.move(-1)
            case 36, 76: switcher.commit(in: session)
            case 53: switcher.cancel()
            default:
                switcher.cancel()
                return false
            }
            return true
        }
    }
}
