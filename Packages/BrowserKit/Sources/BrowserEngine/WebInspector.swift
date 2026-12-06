#if os(macOS)
import AppKit
import WebKit

/// Web Inspector inside Oriv, on Mac only (Develop → Show Web Inspector).
///
/// WebKit has no public API for an in-app inspector; `isInspectable` only lets Safari attach.
/// This uses WebKit's private inspector instead. Every call is looked up before Oriv uses it:
/// when a macOS update removes one, `isAvailable` is false, the Develop items are hidden and
/// nothing is called. It is never used for private tabs, and the iPhone app doesn't include it.
@MainActor public enum WebInspector {
    private static let setDeveloperExtras = NSSelectorFromString("_setDeveloperExtrasEnabled:")
    private static let developerExtras = NSSelectorFromString("_developerExtrasEnabled")
    private static let inspectorProperty = NSSelectorFromString("_inspector")
    private static let inspectorCalls = ["show", "showConsole", "close", "detach", "toggleElementSelection",
                                         "isConnected", "isVisible", "isElementSelectionActive"]

    /// The private calls this version of macOS lacks. Empty when the inspector can be used.
    public static let missingCalls: [String] = {
        var missing: [String] = []
        if !WKPreferences.instancesRespond(to: setDeveloperExtras) { missing.append("WKPreferences._setDeveloperExtrasEnabled:") }
        if !WKPreferences.instancesRespond(to: developerExtras) { missing.append("WKPreferences._developerExtrasEnabled") }
        if !WKWebView.instancesRespond(to: inspectorProperty) { missing.append("WKWebView._inspector") }
        guard let inspector = NSClassFromString("_WKInspector") else { return missing + ["_WKInspector"] }
        return missing + inspectorCalls.filter { !inspector.instancesRespond(to: NSSelectorFromString($0)) }
            .map { "_WKInspector.\($0)" }
    }()
    public static var isAvailable: Bool { missingCalls.isEmpty }

    /// Developer extras turn on the inspector and WebKit's Inspect Element context menu item for one tab's page.
    static func setEnabled(_ enabled: Bool, for view: WKWebView) {
        guard isAvailable else { return }
        let preferences = view.configuration.preferences
        typealias Getter = @convention(c) (AnyObject, Selector) -> ObjCBool
        typealias Setter = @convention(c) (AnyObject, Selector, ObjCBool) -> Void
        let current = unsafeBitCast(preferences.method(for: developerExtras), to: Getter.self)(preferences, developerExtras).boolValue
        guard current != enabled else { return }
        if !enabled { close(in: view) }
        unsafeBitCast(preferences.method(for: setDeveloperExtras), to: Setter.self)(preferences, setDeveloperExtras, ObjCBool(enabled))
    }

    static func isEnabled(for view: WKWebView) -> Bool {
        guard isAvailable else { return false }
        let preferences = view.configuration.preferences
        typealias Getter = @convention(c) (AnyObject, Selector) -> ObjCBool
        return unsafeBitCast(preferences.method(for: developerExtras), to: Getter.self)(preferences, developerExtras).boolValue
    }

    static func show(in view: WKWebView) { send("show", in: view) }
    static func showConsole(in view: WKWebView) { send("show", in: view); send("showConsole", in: view) }
    static func toggleElementSelection(in view: WKWebView) { send("toggleElementSelection", in: view) }
    static func close(in view: WKWebView) { if isConnected(view) { send("close", in: view) } }

    public static func isConnected(_ view: WKWebView) -> Bool { flag("isConnected", in: view) }
    public static func isVisible(_ view: WKWebView) -> Bool { flag("isVisible", in: view) }
    static func isSelectingElement(_ view: WKWebView) -> Bool { flag("isElementSelectionActive", in: view) }

    /// Oriv lays out each page view itself and moves it between tabs, so the inspector stays in
    /// its own window. The Mac UI delegate calls this when WebKit docks it.
    public static func keepInOwnWindow(_ inspector: NSObject) {
        guard isAvailable else { return }
        DispatchQueue.main.async { call("detach", on: inspector) }
    }

    /// The inspector's own page, for tests.
    public static func inspectorWebView(of view: WKWebView) -> WKWebView? {
        guard let inspector = inspector(of: view) else { return nil }
        let selector = NSSelectorFromString("inspectorWebView")
        guard inspector.responds(to: selector) else { return nil }
        return inspector.perform(selector)?.takeUnretainedValue() as? WKWebView
    }

    private static func inspector(of view: WKWebView) -> NSObject? {
        guard isAvailable, isEnabled(for: view) else { return nil }
        return view.perform(inspectorProperty)?.takeUnretainedValue() as? NSObject
    }
    private static func send(_ name: String, in view: WKWebView) {
        if let inspector = inspector(of: view) { call(name, on: inspector) }
    }
    private static func call(_ name: String, on inspector: NSObject) {
        let selector = NSSelectorFromString(name)
        guard inspector.responds(to: selector) else { return }
        typealias Action = @convention(c) (AnyObject, Selector) -> Void
        unsafeBitCast(inspector.method(for: selector), to: Action.self)(inspector, selector)
    }
    private static func flag(_ name: String, in view: WKWebView) -> Bool {
        let selector = NSSelectorFromString(name)
        guard let inspector = inspector(of: view), inspector.responds(to: selector) else { return false }
        typealias Getter = @convention(c) (AnyObject, Selector) -> ObjCBool
        return unsafeBitCast(inspector.method(for: selector), to: Getter.self)(inspector, selector).boolValue
    }
}

extension BrowserTab {
    /// Whether Develop's Web Inspector items work for this tab: Allow Web Inspector is on,
    /// the tab isn't private, and this version of macOS still has the inspector.
    public var canUseWebInspector: Bool {
        WebInspector.isAvailable && developerTools.allowsInspection(isPrivate: isPrivate) && webViewIfLoaded != nil
    }
    public func showWebInspector() { if canUseWebInspector { WebInspector.show(in: webView) } }
    public func showJavaScriptConsole() { if canUseWebInspector { WebInspector.showConsole(in: webView) } }
    /// Starts choosing an element on the page to inspect, or stops if already choosing.
    public func toggleElementSelection() { if canUseWebInspector { WebInspector.toggleElementSelection(in: webView) } }
    public var isSelectingElement: Bool { webViewIfLoaded.map(WebInspector.isSelectingElement) ?? false }
    public var isWebInspectorOpen: Bool { webViewIfLoaded.map(WebInspector.isConnected) ?? false }

    /// Matches the page's inspector to Allow Web Inspector, closing an open one when it's turned off.
    func applyWebInspectorAccess(to view: WKWebView) {
        WebInspector.setEnabled(developerTools.allowsInspection(isPrivate: isPrivate), for: view)
    }
}
#endif
