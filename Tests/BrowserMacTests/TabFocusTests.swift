import AppKit
import BrowserCore
@testable import BrowserEngine
import WebKit
import XCTest
@testable import PersonalBrowser

/// Returning to a tab gives its page keyboard focus when the page had it before the switch (#27).
@MainActor final class TabFocusTests: BackgroundUITestCase {
    private func makeHost() -> (BrowserSession, BrowserTab, BrowserTab, WebViewHost, NSWindow) {
        let session = BrowserSession(dataStore: .nonPersistent(), adBlocker: AdBlocker(defaults: nil), settings: BrowserSettings(defaults: nil))
        let first = session.addTab(load: false)
        let second = session.addTab(load: false)
        let window = BackgroundUIMode.Window(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = WebViewHost(webView: first.webView, tab: first)
        let container = NSView(frame: window.contentLayoutRect)
        host.frame = container.bounds
        container.addSubview(host)
        window.contentView = container
        BackgroundUIMode.show(window, key: false)
        return (session, first, second, host, window)
    }

    func testSwitchingFromAFocusedPageFocusesTheNextPage() {
        let (session, first, second, host, window) = makeHost()
        defer { window.contentView = nil; window.close(); session.shutdown() }
        XCTAssertTrue(window.makeFirstResponder(first.webView))
        host.setTab(second)
        XCTAssertTrue(window.firstResponder === second.webView)
        host.setTab(first)
        XCTAssertTrue(window.firstResponder === first.webView)
    }

    func testSwitchingWithNothingFocusedFocusesThePage() {
        let (session, _, second, host, window) = makeHost()
        defer { window.contentView = nil; window.close(); session.shutdown() }
        window.makeFirstResponder(nil)
        host.setTab(second)
        XCTAssertTrue(window.firstResponder === second.webView)
    }

    func testSwitchingKeepsFocusInAnotherControl() {
        let (session, _, second, host, window) = makeHost()
        defer { window.contentView = nil; window.close(); session.shutdown() }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 22))
        window.contentView?.addSubview(field)
        XCTAssertTrue(window.makeFirstResponder(field))
        host.setTab(second)
        XCTAssertFalse(window.firstResponder === second.webView)
        XCTAssertFalse(host.pageHasKeyboardFocus)
    }
}
