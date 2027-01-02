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

    /// Turning a protection off used to put an alert over the page.
    func testChangingAProtectionOffersAReloadInThePanelWithoutAnAlert() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let window = makeWindow(controller); defer { window.close() }
        let tab = try await openPage("<p>One", in: controller)
        let panel = ActiveWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false; defer { panel.close() }
        panel.contentViewController = NSHostingController(rootView: AdBlockingPopover(session: controller.session).browserAppearance(.light))
        BackgroundUIMode.show(panel, key: true)
        try await eventually("the panel is drawn") { self.marker("sitePrivacyPanelGeometry", in: panel) != nil }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(marker("reloadToApplyRow", in: panel), "Nothing has changed yet")
        let privacy = controller.session.settings.privacy
        let layer = try XCTUnwrap(PrivacyLayer.allCases.first { privacy.isEnabled($0, for: tab.url, isPrivate: false) })
        privacy.setException(true, layer, for: tab.url, isPrivate: false)
        try await eventually("the row offers a reload") { self.marker("reloadToApplyRow", in: panel) != nil }
        XCTAssertNil(panel.attachedSheet); XCTAssertNil(window.attachedSheet)
        privacy.setException(false, layer, for: tab.url, isPrivate: false)
        try await eventually("changing it back needs no reload") { self.marker("reloadToApplyRow", in: panel) == nil }
    }

    /// The panel closes with a click anywhere else, long before the person gets around to reloading.
    func testTheReloadOfferIsThereAgainWhenThePanelReopens() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let window = makeWindow(controller); defer { window.close() }
        let tab = try await openPage("<p>One", in: controller)
        func showPanel() -> NSWindow {
            let panel = ActiveWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.contentViewController = NSHostingController(rootView: AdBlockingPopover(session: controller.session).browserAppearance(.light))
            BackgroundUIMode.show(panel, key: true)
            return panel
        }
        let first = showPanel()
        try await eventually("the panel is drawn") { self.marker("sitePrivacyPanelGeometry", in: first) != nil }
        controller.session.settings.privacy.setException(true, .linkCleaning, for: tab.url, isPrivate: false)
        try await eventually("the row offers a reload") { self.marker("reloadToApplyRow", in: first) != nil }
        first.close()
        let second = showPanel(); defer { second.close() }
        try await eventually("the page still needs one") { self.marker("reloadToApplyRow", in: second) != nil }
        _ = try await openPage("<p>Two", in: controller)
        try await eventually("the new page has the change") { self.marker("reloadToApplyRow", in: second) == nil }
    }

    func testRemovingABookmarkInTheLibraryOffersUndoThereAndCommandFFindsTheSearchField() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let page = Bookmark(title: "Atlas", url: URL(string: "https://example.test/atlas")!)
        controller.session.importBookmarks([page])
        let window = ActiveWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 540), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; defer { window.close() }
        window.contentViewController = NSHostingController(rootView: LibraryView(controller: controller, section: .bookmarks).browserAppearance(.light))
        BackgroundUIMode.show(window, key: true)
        try await Task.sleep(for: .milliseconds(300))
        window.makeFirstResponder(nil)
        XCTAssertFalse(window.firstResponder is NSText)
        XCTAssertTrue(window.performKeyEquivalent(with: try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))))
        try await eventually("⌘F puts the cursor in the search field") { window.firstResponder is NSText }

        controller.session.removeBookmark(page.id)
        try await eventually("Undo is offered") { self.marker("bookmarkUndoBanner", in: window) != nil }
        controller.session.undoBookmarkRemoval()
        try await eventually("the offer ends") { self.marker("bookmarkUndoBanner", in: window) == nil }
        XCTAssertEqual(controller.session.bookmarks, [page])
        controller.session.removeBookmark(page.id)
        try await eventually("a new offer leaves by itself", timeout: 12) {
            controller.session.bookmarkUndoOffer == nil && self.marker("bookmarkUndoBanner", in: window) == nil
        }
        XCTAssertTrue(controller.session.canUndoBookmarkRemoval)
    }

    func testTheImportNoticeHasUndoOnlyWhileItCanBeUndone() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let window = makeWindow(controller); defer { window.close() }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).html")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("<A HREF=\"https://example.test/atlas\">Atlas</A>".utf8).write(to: file)
        /// The notice's own dismiss button isn't an AppKit one, so Undo is the only one there can be.
        func undoButton() -> NSButton? {
            guard let banner = marker("browserNoticeBanner", in: window), let root = window.contentView else { return nil }
            let frame = banner.convert(banner.bounds, to: nil)
            return descendants(root).compactMap { $0 as? NSButton }.first {
                let button = $0.convert($0.bounds, to: nil)
                return !button.isEmpty && frame.contains(NSPoint(x: button.midX, y: button.midY))
            }
        }
        await controller.importBookmarks(from: file) { _ in true }
        try await eventually("Undo is offered") { undoButton() != nil }
        controller.browserNotice = "Something else"
        try await eventually("another notice has no Undo") { self.marker("browserNoticeBanner", in: window) != nil && undoButton() == nil }

        controller.undoBookmarkImport()
        await controller.importBookmarks(from: file) { _ in true }
        try await eventually("Undo is offered again") { undoButton() != nil }
        try XCTUnwrap(undoButton()).performClick(nil)
        XCTAssertEqual(controller.session.bookmarks, [])
        try await eventually("the notice goes") { self.marker("browserNoticeBanner", in: window) == nil }
    }

    /// The banner on screen can still be the old one just after a second bookmark is removed.
    func testAnOldBookmarkOfferNeitherUndoesNorEndsANewerOne() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let session = controller.session
        let first = Bookmark(title: "Atlas", url: URL(string: "https://example.test/atlas")!)
        let second = Bookmark(title: "Garden", url: URL(string: "https://example.test/garden")!)
        session.importBookmarks([first, second])
        let window = ActiveWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 540), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; defer { window.close() }
        window.contentViewController = NSHostingController(rootView: LibraryView(controller: controller, section: .bookmarks).browserAppearance(.light))
        BackgroundUIMode.show(window, key: true)
        func undoButton() -> NSButton? {
            guard let banner = marker("bookmarkUndoBanner", in: window), let root = window.contentView else { return nil }
            let frame = banner.convert(banner.bounds, to: nil)
            return descendants(root).compactMap { $0 as? NSButton }.first {
                let button = $0.convert($0.bounds, to: nil)
                return !button.isEmpty && frame.contains(NSPoint(x: button.midX, y: button.midY))
            }
        }

        session.removeBookmark(first.id)
        try await eventually("Undo is offered") { undoButton() != nil }
        let old = try XCTUnwrap(undoButton()), started = ContinuousClock.now
        try await Task.sleep(for: .seconds(2))
        session.removeBookmark(second.id)
        let offer = try XCTUnwrap(session.bookmarkUndoOffer)
        old.performClick(nil)
        XCTAssertTrue(session.bookmarks.isEmpty, "The old Undo was for the other bookmark")
        XCTAssertEqual(session.bookmarkUndoOffer, offer)

        // The first offer's time runs out here. The second still has its own.
        try await Task.sleep(until: started + OrivNoticeLifetime.undo + .milliseconds(700), clock: .continuous)
        XCTAssertEqual(session.bookmarkUndoOffer, offer)
        try XCTUnwrap(undoButton()).performClick(nil)
        XCTAssertEqual(session.bookmarks.map(\.id), [second.id])
        XCTAssertNil(session.bookmarkUndoOffer)
    }

    func testAPrivateDownloadIsNamedOnlyOverItsOwnPageAndGoesWithItsTab() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let session = controller.session
        let window = makeWindow(controller); defer { window.close() }
        let regular = try XCTUnwrap(session.selectedTab)
        let secret = session.addTab(isPrivate: true, load: false)
        _ = try await openPage("<p>Private", in: controller)
        XCTAssertEqual(session.selectedTab?.id, secret.id)
        /// The pill hugs its text, so its button tells how long the text is.
        func openButton() -> CGFloat? {
            guard let root = window.contentView, let card = marker("browserPageCardGeometry", in: window) else { return nil }
            var foot = card.convert(card.bounds, to: nil)
            foot.size.height = 60
            return descendants(root).compactMap { $0 as? NSButton }.map { $0.convert($0.bounds, to: nil) }
                .first { !$0.isEmpty && foot.contains(NSPoint(x: $0.midX, y: $0.midY)) }?.midX
        }
        let item = DownloadItem()
        item.name = "a private report with a long name.pdf"
        item.isPrivate = true
        item.sourceView = secret.webView
        controller.downloads.started?(item)
        let notice = try XCTUnwrap(controller.pageNotice)
        XCTAssertEqual(notice.page, .init(id: secret.id, isPrivate: true))
        XCTAssertTrue(notice.message(over: secret.id).contains(item.name))
        XCTAssertEqual(notice.message(over: regular.id), OrivStrings.downloadingAFile)
        try await eventually("the notice is drawn") { openButton() != nil }
        try await Task.sleep(for: .milliseconds(500))
        let named = try XCTUnwrap(openButton())
        session.selectTab(regular.id)
        try await eventually("over another tab the pill has only the short text", timeout: 2) { (openButton() ?? named) < named - 10 }
        session.closeTab(secret.id)
        XCTAssertNil(controller.pageNotice, "The notice goes with its tab")

        // Its page has gone before the file had a name.
        let late = DownloadItem()
        late.name = item.name; late.isPrivate = true
        controller.downloads.started?(late)
        XCTAssertEqual(controller.pageNotice?.message(over: regular.id), OrivStrings.downloadingAFile)
        XCTAssertEqual(controller.pageNotice?.message(over: nil), OrivStrings.downloadingAFile)

        let ordinary = DownloadItem()
        ordinary.name = "example.pdf"
        controller.downloads.started?(ordinary)
        XCTAssertEqual(controller.pageNotice?.message(over: nil), "Downloading example.pdf…")
    }

    /// Pop-ups are a choice a page takes over only when it loads, and this panel is where it's made.
    func testChangingPopupsInSiteInformationOffersAReload() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let window = makeWindow(controller); defer { window.close() }
        let tab = try await openPage("<p>One", in: controller)
        let panel = ActiveWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 560), styleMask: [.titled], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false; defer { panel.close() }
        panel.contentViewController = NSHostingController(rootView: SiteInformationView(session: controller.session, tab: tab).browserAppearance(.light))
        BackgroundUIMode.show(panel, key: true)
        try await eventually("the panel is drawn") { self.marker("siteInformationPanelGeometry", in: panel) != nil }
        XCTAssertNil(marker("reloadToApplyRow", in: panel))
        let url = try XCTUnwrap(tab.url)
        var rule = controller.session.settings.rule(for: url, isPrivate: false)
        rule.allowsAutomaticPopups.toggle()
        controller.session.settings.setRule(rule, for: url, isPrivate: false)
        try await eventually("the row offers a reload") { self.marker("reloadToApplyRow", in: panel) != nil }
        rule.allowsAutomaticPopups.toggle()
        controller.session.settings.setRule(rule, for: url, isPrivate: false)
        try await eventually("changing it back needs no reload") { self.marker("reloadToApplyRow", in: panel) == nil }
    }

    func testClearingAndResettingSiteSettingsSaysWhatElseGoes() {
        let everywhere = OrivStrings.clearsSiteSettingsEverywhere
        XCTAssertTrue(ClearBrowsingDataView.question(history: false, siteSettings: true).contains(everywhere))
        XCTAssertFalse(ClearBrowsingDataView.question(history: true, siteSettings: false).contains(everywhere))
        XCTAssertEqual(ClearBrowsingDataView.question(history: true, siteSettings: false),
                       "This can’t be undone. \(ClearBrowsingDataView.historyNote) Close website tabs first to prevent them from recreating data.")
        for question in [AppearanceSettings.zoomResetQuestion(sites: 2), AppearanceSettings.showHiddenQuestion(sites: 2)] {
            XCTAssertTrue(question.contains("2 sites"), question)
            XCTAssertTrue(question.contains("private tabs"), question)
        }
    }

    func testANoticeShowsOverThePageAndLeaves() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let window = makeWindow(controller); defer { window.close() }
        let tab = try await openPage("<p>One", in: controller)
        controller.confirm(OrivNotice(message: "Link copied"), on: tab)
        XCTAssertEqual(controller.pageNotice?.message, "Link copied")
        try await eventually("it leaves after two seconds") { controller.pageNotice == nil }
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
