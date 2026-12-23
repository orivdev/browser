import AppKit
import BrowserCore
import BrowserEngine
import SwiftUI
import WebKit
import XCTest
@testable import PersonalBrowser

/// The link address at the foot of the page, the full-screen notice and the message under the
/// address field.
@MainActor final class PageNoticeTests: BackgroundUITestCase {
    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    private func marker(_ name: String, in window: NSWindow) -> NSView? {
        window.contentView.flatMap { descendants($0).first { $0.identifier?.rawValue == name } }
    }
    /// WebKit follows the pointer only in the active window. These windows stay off screen, so
    /// this one says it's active.
    private final class ActiveWindow: BackgroundUIMode.Window {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
    }
    private func makeWindow(_ controller: BrowserController) -> NSWindow {
        let host = NSHostingController(rootView: BrowserWindow(controller: controller).browserAppearance(.t3Code))
        let window = ActiveWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 650),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = host
        window.setContentSize(NSSize(width: 1000, height: 650))
        BackgroundUIMode.show(window, key: true)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        return window
    }
    private func openPage(_ html: String, in controller: BrowserController) async throws -> BrowserTab {
        let tab = try XCTUnwrap(controller.session.selectedTab)
        let title = UUID().uuidString
        tab.webView.loadHTMLString("<title>\(title)</title>" + html, baseURL: URL(string: "https://example.test/"))
        try await eventually("page loads", timeout: 15) { tab.title == title && !tab.isLoading && tab.hasRenderedContent }
        return tab
    }
    private func movePointer(to point: NSPoint, in view: WKWebView) throws {
        let window = try XCTUnwrap(view.window)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved, location: view.convert(point, to: nil), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
        // WebKit gives its tracking areas to an object of its own, so send the event where AppKit would.
        let selector = #selector(NSResponder.mouseMoved(with:))
        for case let owner as NSObject in view.trackingAreas.filter({ $0.options.contains(.mouseMoved) }).map({ $0.owner as AnyObject })
        where owner.responds(to: selector) { owner.perform(selector, with: event) }
    }

    func testPointingAtALinkShowsWhereItGoes() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let window = makeWindow(controller); defer { window.close() }
        let tab = try await openPage("""
            <body style="margin:0"><div style="height:200px"></div>
            <a href="https://www.destination.test/path?x=1" style="display:block;height:100px">A link</a>
            <div style="height:100px">Plain text</div>
            """, in: controller)
        let view = tab.webView
        let top = view.obscuredContentInsets.top
        XCTAssertNil(marker("pageLinkAddressGeometry", in: window))
        try await eventually("WebKit reports the link", timeout: 15) {
            try? self.movePointer(to: NSPoint(x: 60, y: top + 250), in: view)
            return tab.hoveredLink?.text.full == "destination.test/path?x=1"
        }
        try await eventually("the address appears", timeout: 5) { self.marker("pageLinkAddressGeometry", in: window) != nil }
        let pill = try XCTUnwrap(marker("pageLinkAddressGeometry", in: window))
        let frame = pill.convert(pill.bounds, to: view)
        XCTAssertLessThan(frame.minX, 40, "It sits in the leading corner")
        XCTAssertGreaterThan(view.isFlipped ? frame.maxY : view.bounds.height - frame.minY, view.bounds.height - 40, "It sits at the bottom")
        // Leaving the page for the sidebar or toolbar ends it too, even when WebKit stays silent.
        let host = try XCTUnwrap(sequence(first: view as NSView, next: \.superview).first { $0 is WebViewHost })
        let exit = try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseExited, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        XCTAssertTrue(host.trackingAreas.contains { $0.owner === host && $0.options.contains(.mouseEnteredAndExited) })
        host.mouseExited(with: exit)
        XCTAssertNil(tab.hoveredLink)
        try await eventually("WebKit reports the link again", timeout: 15) {
            try? self.movePointer(to: NSPoint(x: 70, y: top + 260), in: view)
            return tab.hoveredLink != nil
        }
        try await eventually("WebKit reports plain text", timeout: 15) {
            try? self.movePointer(to: NSPoint(x: 60, y: top + 350), in: view)
            return tab.hoveredLink == nil
        }
        try await eventually("the address goes away", timeout: 5) { self.marker("pageLinkAddressGeometry", in: window) == nil }
    }

    func testLinkAddressLeavesThePointersCornerAndEndsWithThePage() async throws {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        XCTAssertEqual(MacWebUIDelegate.occupiedCorner(NSPoint(x: 100, y: 20), in: view), .left)
        XCTAssertEqual(MacWebUIDelegate.occupiedCorner(NSPoint(x: 800, y: 20), in: view), .right)
        XCTAssertNil(MacWebUIDelegate.occupiedCorner(NSPoint(x: 100, y: 300), in: view))

        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let window = makeWindow(controller); defer { window.close() }
        let tab = try await openPage("<p>One", in: controller)
        tab.hoverLink(URL(string: "https://destination.test/"), occupied: .left)
        try await eventually("the address appears", timeout: 5) { self.marker("pageLinkAddressGeometry", in: window) != nil }
        let pill = try XCTUnwrap(marker("pageLinkAddressGeometry", in: window))
        XCTAssertGreaterThan(pill.convert(pill.bounds, to: tab.webView).maxX, tab.webView.bounds.width - 40)
        _ = try await openPage("<p>Two", in: controller)
        XCTAssertNil(tab.hoveredLink, "A new page has no link under the pointer yet")
    }

    func testFullscreenNoticeNamesTheSiteAndLeavesByItself() async throws {
        let page = WKWebView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
        let notice = FullscreenNotice()
        notice.show(site: "video.example", in: page, for: .milliseconds(300))
        let view = try XCTUnwrap(notice.view)
        XCTAssertTrue(view.isDescendant(of: page))
        XCTAssertEqual(view.frame.midX, 600, accuracy: 1)
        XCTAssertLessThan(page.isFlipped ? view.frame.minY : page.bounds.height - view.frame.maxY, 80)
        XCTAssertGreaterThan(view.frame.width, 150)
        XCTAssertNil(view.hitTest(NSPoint(x: view.frame.midX, y: view.frame.midY)), "Clicks belong to the page")
        XCTAssertEqual(FullscreenNoticeView.spoken(site: "video.example"), "video.example is full screen. Press Escape to exit.")
        try await eventually("the notice leaves", timeout: 5) { notice.view == nil && view.superview == nil }
        notice.show(site: nil, in: page)
        notice.remove()
        XCTAssertTrue(page.subviews.allSatisfy { !($0 is NSHostingView<FullscreenNoticeView>) })
    }

    func testAnAddressThatCannotOpenIsExplainedUnderTheField() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let window = makeWindow(controller); defer { window.close() }
        let tab = try await openPage("<p>One", in: controller)
        controller.navigate("ftp://files.example.test/a")
        XCTAssertEqual(controller.addressProblem?.message, "Oriv can’t open this kind of address.")
        XCTAssertEqual(tab.url?.host, "example.test", "The page stays")
        try await eventually("the message appears", timeout: 5) { self.marker("browserAddressProblemGeometry", in: window) != nil }
        XCTAssertNil(window.attachedSheet, "No alert interrupts typing")
        let problem = try XCTUnwrap(marker("browserAddressProblemGeometry", in: window))
        let field = try XCTUnwrap(marker("browserAddressGeometry", in: window))
        let problemFrame = problem.convert(problem.bounds, to: nil), fieldFrame = field.convert(field.bounds, to: nil)
        XCTAssertLessThanOrEqual(problemFrame.maxY, fieldFrame.minY)
        XCTAssertEqual(problemFrame.midX, fieldFrame.midX, accuracy: 1)
        controller.session.addTab()
        try await eventually("another tab clears it", timeout: 5) { controller.addressProblem == nil }
    }

    func testAddressProblemOffersASearchOnlyWhenItMakesSense() {
        XCTAssertTrue(AddressProblem(input: "http://two words", message: "").canSearch)
        XCTAssertFalse(AddressProblem(input: "  ", message: "").canSearch)
        XCTAssertFalse(AddressProblem(input: "data:broken", message: "").canSearch)
        XCTAssertFalse(AddressProblem(input: String(repeating: "a", count: 300), message: "").canSearch)
    }
}
