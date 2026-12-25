import AppKit
import BrowserCore
import BrowserEngine
import SwiftUI
import WebKit
import XCTest
@testable import PersonalBrowser

/// A link opened over its page, in a real window kept off screen.
@MainActor final class LinkPreviewWindowTests: BackgroundUITestCase {
    /// WebKit follows the pointer only in the active window, so this one says it's active.
    private final class ActiveWindow: BackgroundUIMode.Window {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
    }
    private let target = URL(string: "http://127.0.0.1:8768/tab-switch")!

    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    private func marker(_ name: String, in window: NSWindow) -> NSView? {
        window.contentView.flatMap { descendants($0).first { $0.identifier?.rawValue == name } }
    }
    private func makeWindow(_ controller: BrowserController) -> NSWindow {
        controller.session.previewsLinks = true
        let host = NSHostingController(rootView: BrowserWindow(controller: controller)
            .environment(\.chromeReduceTransparencyOverride, true).browserAppearance(.light))
        host.sizingOptions = []
        let window = ActiveWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 760),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = host
        window.setContentSize(NSSize(width: 1200, height: 760))
        BackgroundUIMode.show(window, key: true)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        return window
    }
    private func fill(_ tab: BrowserTab, _ body: String, title: String = "A page") async throws {
        let mark = UUID().uuidString
        tab.webView.loadHTMLString("<title>\(title)</title><meta name=x content=\(mark)>" + body, baseURL: URL(string: "https://example.test/article"))
        try await eventually("page loads", timeout: 15) {
            tab.title == title && !tab.isLoading && tab.hasRenderedContent && tab.switchPresentation == nil
        }
    }
    /// A new window starts in the address bar. This moves to the page, as clicking it would.
    private func openPage(_ controller: BrowserController, _ body: String, in window: NSWindow) async throws -> BrowserTab {
        let page = try XCTUnwrap(controller.session.selectedTab)
        try await fill(page, body)
        controller.dismissAddressFocus()
        try await eventually("the address bar is left") { !controller.profileUI.editingAddress }
        window.makeFirstResponder(page.webView)
        return page
    }
    private func mouse(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
    }
    private func click(_ point: NSPoint, in window: NSWindow) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] { window.sendEvent(try mouse(type, at: point, in: window)) }
    }
    private func escape(in window: NSWindow) throws {
        NSApp.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)))
    }
    private func point(_ x: CGFloat, _ y: CGFloat, in view: NSView) -> NSPoint {
        view.convert(NSPoint(x: x, y: view.isFlipped ? y : view.bounds.height - y), to: nil)
    }
    private func openPreview(_ controller: BrowserController, _ body: String = "<h1>Linked</h1>") async throws -> BrowserTab {
        let page = try XCTUnwrap(controller.session.selectedTab)
        let preview = try XCTUnwrap(controller.session.openPreview(target, from: page))
        try await eventually("the linked page loads", timeout: 15) { !preview.isLoading && preview.hasRenderedContent }
        try await fill(preview, body, title: "Linked page")
        return preview
    }

    func testShiftClickingALinkShowsItOverThePageAndEscapeGoesBack() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let session = controller.session, window = makeWindow(controller); defer { window.close() }
        let page = try await openPage(controller, "<body style='margin:0'><a href='\(target)' style='display:block;height:700px;font-size:40px'>A link</a>", in: window)
        let tabs = session.tabs.map(\.id)
        // Straight to the page: AppKit holds back a click in an app that isn't active.
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try mouse(type, at: point(200, 300, in: page.webView), in: window, modifiers: .shift)
            if type == .leftMouseDown { page.webView.mouseDown(with: event) } else { page.webView.mouseUp(with: event) }
        }
        try await eventually("the preview opens", timeout: 10) { session.visiblePreview != nil }
        let preview = try XCTUnwrap(session.visiblePreview)
        try await eventually("its page paints", timeout: 15) { preview.hasRenderedContent && !preview.isLoading && preview.webView.window === window }
        XCTAssertEqual(preview.url, target); XCTAssertEqual(session.tabs.map(\.id), tabs)
        XCTAssertEqual(page.url?.path, "/article", "The page underneath stays where it was")

        let card = try XCTUnwrap(marker("linkPreviewGeometry", in: window)), frame = card.convert(card.bounds, to: page.webView)
        XCTAssertTrue(page.webView.bounds.contains(frame)); XCTAssertGreaterThan(frame.width, page.webView.bounds.width * 0.8)
        try await eventually("keys go to the preview") { window.firstResponder === preview.webView }
        XCTAssertEqual(page.webView.value(forKey: "_ignoresMouseMoveEvents") as? Bool, true, "Links underneath don't follow the pointer")

        try escape(in: window)
        try await eventually("Escape the page didn't use closes it") { session.linkPreview == nil }
        try await eventually("keys go back to the page") { window.firstResponder === page.webView }
        // It fades out, so it can still be there as the keys move.
        try await eventually("the card goes") { self.marker("linkPreviewGeometry", in: window) == nil }
        XCTAssertFalse(preview.isInstantiated)
        XCTAssertEqual(page.webView.value(forKey: "_ignoresMouseMoveEvents") as? Bool, false)
    }

    func testClickingBesideTheCardClosesItAndClickingTheHeaderDoesNot() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let window = makeWindow(controller); defer { window.close() }
        let page = try await openPage(controller, "<body style='margin:0' onclick='document.title=\"clicked\"'><div style='height:900px'>Text</div>", in: window)
        let preview = try await openPreview(controller)
        try await eventually("the card is up") { self.marker("linkPreviewGeometry", in: window) != nil }
        let card = try XCTUnwrap(marker("linkPreviewGeometry", in: window))
        try click(point(card.bounds.width / 2, 20, in: card), in: window)
        XCTAssertTrue(controller.session.visiblePreview === preview, "The header is part of the card")
        try click(point(-14, card.bounds.height / 2, in: card), in: window)
        try await eventually("a click beside it closes it") { controller.session.linkPreview == nil }
        XCTAssertEqual(page.title, "A page", "The page doesn't get that click")
    }

    func testKeepingAPreviewShowsTheSamePageWithNothingOverIt() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let session = controller.session, window = makeWindow(controller); defer { window.close() }
        let page = try await openPage(controller, "<p>Text", in: window)
        let preview = try await openPreview(controller, "<input id=a autofocus>"), view = preview.webView
        _ = try await view.evaluateJavaScript("document.getElementById('a').value='typed'; window.kept = true")
        controller.keepPreview()
        XCTAssertEqual(session.selectedTabID, preview.id)
        try await eventually("the page takes the whole card") {
            view.window === window && self.marker("linkPreviewGeometry", in: window) == nil && view.bounds.width > 850
        }
        let host = try XCTUnwrap(view.superview as? WebViewHost)
        XCTAssertTrue(host.switchCover.isHidden, "A page already on screen isn't covered while it moves")
        XCTAssertFalse(preview.arrivesPainted)
        let state = try await view.evaluateJavaScript("document.getElementById('a').value + window.kept") as? String
        XCTAssertEqual(state, "typedtrue"); XCTAssertTrue(preview.webView === view)
        XCTAssertEqual(view.value(forKey: "_ignoresMouseMoveEvents") as? Bool, false)
        // Later switches to it are covered as usual.
        session.selectTab(page.id)
        try await eventually("the first page is back") { page.webView.window === window }
        session.selectTab(preview.id)
        try await eventually("a switch is covered") { preview.webView.window === window && (preview.switchPresentation != nil || host.switchCover.isHidden) }
    }

    func testKeepingAPreviewInSplitViewShowsBothPages() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let window = makeWindow(controller); defer { window.close() }
        let page = try await openPage(controller, "<p>Text", in: window)
        let preview = try await openPreview(controller)
        controller.splitPreview()
        XCTAssertEqual(controller.session.visibleSplit?.tabIDs, [page.id, preview.id])
        try await eventually("both pages are on screen") {
            page.webView.window === window && preview.webView.window === window
                && preview.webView.convert(preview.webView.bounds, to: nil).minX >= page.webView.convert(page.webView.bounds, to: nil).maxX
        }
        try await eventually("the card goes") { self.marker("linkPreviewGeometry", in: window) == nil }
        for tab in [page, preview] {
            XCTAssertEqual(tab.webView.value(forKey: "_ignoresMouseMoveEvents") as? Bool, false, "Both pages follow the pointer again")
        }
    }

    func testCloseConfirmationDoesNotDiscardAReplacementPreview() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let window = makeWindow(controller); defer { window.close() }
        let page = try await openPage(controller, "<p>Page", in: window)
        let preview = try await openPreview(controller, "<textarea></textarea>")
        _ = try await preview.webView.evaluateJavaScript("document.querySelector('textarea').focus(); document.execCommand('insertText', false, 'draft')")
        try await eventually("preview draft detected") { preview.hasEditedFields }
        var replacement: BrowserTab?
        controller.askBeforeClosing = { _ in
            replacement = controller.session.openPreview(self.target, from: page)
            return .alertSecondButtonReturn
        }
        controller.requestClosePreview()
        XCTAssertNotNil(replacement)
        XCTAssertTrue(controller.session.visiblePreview === replacement)
    }

    func testCloseCommandAndFindActOnThePreview() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let session = controller.session, window = makeWindow(controller); defer { window.close() }
        let page = try await openPage(controller, "<p>Text", in: window)
        let preview = try await openPreview(controller, "<p>needle and needle")
        controller.profileUI.findText = "needle"
        controller.findRequest += 1
        try await eventually("the find bar opens in the card") {
            guard let bar = self.marker("browserFindBarGeometry", in: window), let card = self.marker("linkPreviewGeometry", in: window) else { return false }
            return card.convert(card.bounds, to: nil).contains(bar.convert(bar.bounds, to: nil))
        }
        try await eventually("it counts the preview's matches", timeout: 10) { preview.findMatchCount == 2 }
        XCTAssertNil(page.findMatchCount)
        let count = session.tabs.count
        controller.requestClosePreview()
        try await eventually("the bar goes with the preview") { self.marker("browserFindBarGeometry", in: window) == nil }
        XCTAssertNil(session.linkPreview); XCTAssertEqual(session.tabs.count, count)
    }

    func testAPageUnderneathCannotTakeTheKeyboard() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let window = makeWindow(controller); defer { window.close() }
        let page = try await openPage(controller, "<input id=a>", in: window)
        let preview = try await openPreview(controller)
        try await eventually("keys go to the preview") { window.firstResponder === preview.webView }
        XCTAssertFalse(window.makeFirstResponder(page.webView) && window.firstResponder === page.webView)
        controller.requestClosePreview()
        try await eventually("they go back") { window.firstResponder === page.webView }
    }
}
