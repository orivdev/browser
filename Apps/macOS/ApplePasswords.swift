import AppKit
import BrowserEngine
import WebKit

/// Tests can observe the handoff without interacting with macOS Passwords.
@MainActor protocol PasswordPickerRequesting {
    func requestPicker(in webView: WKWebView) async -> Bool
}

@MainActor struct AppKitPasswordPicker: PasswordPickerRequesting {
    func requestPicker(in webView: WKWebView) async -> Bool {
        guard !BackgroundUIMode.isEnabled, NSApp.isActive,
              let view = webView as? PasswordContextWebView,
              let window = view.window, window === NSApp.keyWindow,
              ApplePasswords.webViewHasResponder(view, in: window) else { return false }
        return await view.requestFocusedFieldMenu()
    }
}

@MainActor final class PasswordContextWebView: WKWebView {
    private struct MenuRequest {
        let id = UUID()
        let result: CheckedContinuation<Bool, Never>
    }

    private var pendingMenu: MenuRequest?
    private weak var openedMenu: NSMenu?
    /// Split view moves the toolbar to this page before the page handles a click in it.
    var willReceiveClick: (() -> Void)?
    /// Called before the page gets a click or a key press, which only a person makes.
    var personActed: (() -> Void)?
    override func mouseDown(with event: NSEvent) { willReceiveClick?(); personActed?(); super.mouseDown(with: event) }
    override func rightMouseDown(with event: NSEvent) { willReceiveClick?(); personActed?(); super.rightMouseDown(with: event) }
    override func otherMouseDown(with event: NSEvent) { willReceiveClick?(); personActed?(); super.otherMouseDown(with: event) }
    override func keyDown(with event: NSEvent) { personActed?(); super.keyDown(with: event) }
    /// While the command bar is open, a page that focuses itself, such as a chat page focusing its
    /// prompt as it loads, must not take the keyboard from the bar.
    var refusesKeyboardFocus: (() -> Bool)?
    override func becomeFirstResponder() -> Bool {
        if refusesKeyboardFocus?() == true { return false }
        return super.becomeFirstResponder()
    }
    private var openedMenuID: UUID?

    func requestFocusedFieldMenu() async -> Bool {
        guard pendingMenu == nil else { return false }
        return await withCheckedContinuation { result in
            let request = MenuRequest(result: result)
            pendingMenu = request
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, self.pendingMenu?.id == request.id else { return }
                self.pendingMenu = nil
                request.result.resume(returning: false)
            }
            // WebKit locates the focused element in its own frame, accounting
            // for scroll and zoom. The native menu retains the field context.
            showContextMenuForSelection(nil)
        }
    }

    /// Adds "Hide Part of Page…" to the page's own menu, before Inspect Element.
    var hidePart: ((CGPoint) -> Void)?
    private var hidePoint = CGPoint.zero
    private func offerHiding(in menu: NSMenu, at point: CGPoint) {
        guard hidePart != nil else { return }
        hidePoint = point
        let item = NSMenuItem(title: OrivStrings.hidePart, action: #selector(hideThisPart), keyEquivalent: "")
        item.target = self
        let inspect = menu.items.firstIndex { $0.identifier?.rawValue == "WKMenuItemIdentifierInspectElement" }
        menu.insertItem(item, at: inspect ?? menu.numberOfItems)
        if menu.index(of: item) > 0, inspect == nil { menu.insertItem(.separator(), at: menu.index(of: item)) }
    }
    @objc private func hideThisPart() { hidePart?(hidePoint) }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        guard let request = pendingMenu else { offerHiding(in: menu, at: convert(event.locationInWindow, from: nil)); return }
        pendingMenu = nil
        guard let window, window === NSApp.keyWindow,
              ApplePasswords.webViewHasResponder(self, in: window) else {
            request.result.resume(returning: false)
            return
        }
        openedMenu = menu
        openedMenuID = request.id
        request.result.resume(returning: true)

        // AppKit can supply AutoFill as a contextual addition that is absent
        // from WebKit's NSMenu. Keep tracking the native menu in that case.
        let id = request.id
        RunLoop.main.perform(inModes: [.eventTracking]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.openedMenuID == id, let menu = self.openedMenu,
                      let window = self.window, window === NSApp.keyWindow, NSApp.isActive,
                      ApplePasswords.webViewHasResponder(self, in: window),
                      let item = ApplePasswords.passwordsItem(in: menu), let submenu = item.menu else { return }
                let index = submenu.index(of: item)
                guard index >= 0 else { return }
                menu.cancelTrackingWithoutAnimation()
                submenu.performActionForItem(at: index)
            }
        }
    }

    override func didCloseMenu(_ menu: NSMenu, with event: NSEvent?) {
        if openedMenu === menu {
            openedMenu = nil
            openedMenuID = nil
        }
        super.didCloseMenu(menu, with: event)
    }
}

/// Native handoff only. Oriv never reads the vault, clipboard credentials or password fields.
@MainActor enum ApplePasswords {
    /// AppKit's own title for a menu item, in the language it builds menus in for this app.
    private static func appKitTitle(_ key: String) -> String {
        Bundle(for: NSApplication.self).localizedString(forKey: key, value: key, table: "InputManager")
    }
    static func passwordsItem(in contextMenu: NSMenu) -> NSMenuItem? {
        let autoFillTitles: Set = ["AutoFill", appKitTitle("AutoFill")]
        let passwordsTitles: Set = ["Passwords…", "Passwords...", appKitTitle("Passwords…")]
        let autoFill = contextMenu.items.first {
            !$0.isHidden && $0.isEnabled && $0.submenu != nil &&
                ($0.identifier?.rawValue == "_NSMenuItemAutoFillIdentifier" || autoFillTitles.contains($0.title))
        }
        return autoFill?.submenu?.items.first {
            !$0.isHidden && $0.isEnabled && $0.action != nil && $0.submenu == nil && passwordsTitles.contains($0.title)
        }
    }

    static func requestFill(in tab: BrowserTab, window: NSWindow, picker: any PasswordPickerRequesting,
                            stillSelected: () -> Bool) async -> Bool {
        guard tab.isInstantiated else { return false }
        let webView = tab.webView
        guard webView.window === window else { return false }
        if !webViewHasResponder(webView, in: window), !window.makeFirstResponder(webView) { return false }
        guard await tab.passwordFields.canRequestPicker(in: webView),
              stillSelected(), webView.window === window,
              webViewHasResponder(webView, in: window) else { return false }
        return await picker.requestPicker(in: webView)
    }

    fileprivate static func webViewHasResponder(_ webView: WKWebView, in window: NSWindow) -> Bool {
        guard let responder = window.firstResponder as? NSView else { return false }
        return responder === webView || responder.isDescendant(of: webView)
    }

    static func open() {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Passwords") else { return }
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
    }
}
