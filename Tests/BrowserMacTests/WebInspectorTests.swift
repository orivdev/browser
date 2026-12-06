import AppKit
import BrowserEngine
import WebKit
import XCTest
@testable import PersonalBrowser

/// Develop → Show Web Inspector inside the sandboxed app. WebKit opens the inspector in a window
/// of its own, which background test runs can't show, so this runs only in an approved foreground run.
@MainActor final class WebInspectorTests: BackgroundUITestCase {
    func testInspectorOpensInItsOwnWindowAndClosesWithItsTab() async throws {
        try XCTSkipUnless(BackgroundUIMode.foregroundAllowed, BackgroundUIMode.foregroundOnlyReason)
        try XCTSkipUnless(WebInspector.isAvailable, "This macOS lacks \(WebInspector.missingCalls)")
        let tools = DeveloperTools.shared
        let original = tools.allowsWebInspector
        defer { tools.allowsWebInspector = original }
        tools.allowsWebInspector = true

        let controller = BrowserController(testing: true)
        defer { controller.shutdown() }
        let tab = controller.session.addTab(url: nil, load: false)
        let host = WebViewHost(webView: tab.webView, tab: tab)
        let window = BackgroundUIMode.Window(contentRect: NSRect(x: 100, y: 100, width: 900, height: 600),
                                             styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        BackgroundUIMode.show(window)
        defer { window.close() }
        tab.webView.loadHTMLString("<h1 id=x>Inspect me</h1>", baseURL: URL(string: "https://fixture.invalid/inspect"))
        try await eventually("fixture", timeout: 15, poll: .milliseconds(50)) { !tab.webView.isLoading }
        host.layoutSubtreeIfNeeded()
        let pageFrame = tab.webView.frame

        XCTAssertTrue(tab.canUseWebInspector)
        tab.showWebInspector()
        try await eventually("inspector open", timeout: 20, poll: .milliseconds(100)) {
            tab.isWebInspectorOpen && WebInspector.isVisible(tab.webView)
        }
        // WebKit docks the first time; Oriv moves it to its own window and the page keeps its size.
        try await eventually("inspector in its own window", timeout: 10, poll: .milliseconds(100)) {
            guard let inspectorWindow = WebInspector.inspectorWebView(of: tab.webView)?.window else { return false }
            return inspectorWindow !== window
        }
        host.needsLayout = true; host.layoutSubtreeIfNeeded()
        XCTAssertEqual(tab.webView.frame, pageFrame)

        tab.toggleElementSelection()
        try await eventually("element selection", timeout: 10, poll: .milliseconds(100)) { tab.isSelectingElement }
        tab.toggleElementSelection()
        try await eventually("element selection stopped", timeout: 10, poll: .milliseconds(100)) { !tab.isSelectingElement }

        let view = tab.webView
        controller.session.closeTab(tab.id)
        try await eventually("inspector closed with its tab", timeout: 10, poll: .milliseconds(100)) {
            !WebInspector.isConnected(view)
        }
    }

    func testPrivateTabsCantOpenTheInspector() throws {
        try XCTSkipUnless(WebInspector.isAvailable, "This macOS lacks \(WebInspector.missingCalls)")
        let tools = DeveloperTools.shared
        let original = tools.allowsWebInspector
        defer { tools.allowsWebInspector = original }
        tools.allowsWebInspector = true
        let controller = BrowserController(testing: true)
        defer { controller.shutdown() }
        let incognito = controller.session.addTab(url: nil, isPrivate: true, load: false)
        _ = incognito.webView
        XCTAssertFalse(incognito.canUseWebInspector)
        incognito.showWebInspector()
        XCTAssertFalse(incognito.isWebInspectorOpen)
        let regular = controller.session.addTab(url: nil, load: false)
        _ = regular.webView
        XCTAssertTrue(regular.canUseWebInspector)
        tools.allowsWebInspector = false
        XCTAssertFalse(regular.canUseWebInspector)
    }
}
