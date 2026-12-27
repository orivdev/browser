import AppKit
import BrowserCore
import BrowserEngine
import SwiftUI
import WebKit
import XCTest
@testable import PersonalBrowser

/// Links from other apps in a window with only the page, kept off screen.
@MainActor final class SmallWindowTests: BackgroundUITestCase {
    private let link = URL(string: "http://127.0.0.1:8768/tab-switch")!

    private func makeProfiles(privately: Bool = false) -> BrowserProfiles {
        let profiles = BrowserProfiles(testing: true)
        profiles.openExternalLinksPrivately = privately
        profiles.opensLinksInSmallWindow = true
        return profiles
    }
    private func open(_ profiles: BrowserProfiles, _ body: String = "<h1>Linked</h1>", title: String = "Linked page") async throws -> SmallWindow {
        profiles.handleIncomingURL(link, sourceName: "Example App")
        let item = try XCTUnwrap(profiles.smallWindows.open.last)
        try await eventually("the link loads", timeout: 15) { !item.tab.isLoading && item.tab.hasRenderedContent && item.tab.webView.window === item.window }
        item.tab.webView.loadHTMLString("<title>\(title)</title>" + body, baseURL: URL(string: "https://example.test/article"))
        try await eventually("the page loads", timeout: 15) { item.tab.title == title && !item.tab.isLoading && item.tab.hasRenderedContent }
        return item
    }
    private func escape(in window: NSWindow) throws {
        window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)))
    }
    private func type(_ text: String, in item: SmallWindow) async throws {
        _ = try await item.tab.webView.evaluateJavaScript("document.querySelector('textarea').focus(); document.execCommand('insertText', false, '\(text)')")
        try await eventually("typed text is noticed") { item.tab.hasEditedFields }
    }

    func testLateKeepCannotReopenAClosedPrivateSession() async throws {
        let profiles = makeProfiles(privately: true); defer { profiles.shutdown() }
        let item = try await open(profiles)
        item.requestClose()
        XCTAssertTrue(profiles.smallWindows.open.isEmpty)
        item.keep()
        XCTAssertTrue(profiles.privateWindows.isEmpty)
    }

    func testTheSettingIsOffUntilChosen() {
        let profiles = BrowserProfiles(testing: true); defer { profiles.shutdown() }
        XCTAssertFalse(profiles.opensLinksInSmallWindow)
        profiles.openExternalLinksPrivately = false
        profiles.handleIncomingURL(link)
        XCTAssertTrue(profiles.smallWindows.open.isEmpty)
        XCTAssertEqual(profiles.controller.session.selectedTab?.url, link)
    }

    func testALinkOpensAloneAndEscapeClosesIt() async throws {
        let profiles = makeProfiles(); defer { profiles.shutdown() }
        let session = profiles.controller.session, tabs = session.tabs.map(\.id)
        let item = try await open(profiles), window = try XCTUnwrap(item.window), page = item.tab.webView
        XCTAssertEqual(session.tabs.map(\.id), tabs, "It isn't a tab")
        XCTAssertFalse(item.tab.isPrivate); XCTAssertNil(profiles.externalPrivate)
        try await eventually("the Window menu names it") { window.title == "Linked page" }
        // The page fills the window below its header.
        let frame = page.convert(page.bounds, to: nil), content = try XCTUnwrap(window.contentView)
        XCTAssertEqual(frame.width, content.bounds.width, accuracy: 1); XCTAssertEqual(frame.minY, 0, accuracy: 1)
        XCTAssertLessThanOrEqual(frame.maxY, window.contentLayoutRect.maxY)
        XCTAssertGreaterThan(frame.maxY, window.contentLayoutRect.maxY - 4)
        try await eventually("keys go to the page") { window.firstResponder === page }
        try escape(in: window)
        try await eventually("Escape the page didn't use closes it") { profiles.smallWindows.open.isEmpty }
        XCTAssertFalse(window.isVisible); XCTAssertFalse(item.tab.isInstantiated); XCTAssertTrue(session.windowPages.isEmpty)
        XCTAssertFalse(session.tabs.isEmpty, "The profile carries on")
    }

    func testASetupLinkBelongsToThePageInTheSmallWindow() async throws {
        let profiles = makeProfiles(); defer { profiles.shutdown() }
        let item = try await open(profiles), setup = PasswordsCodeSetup.shared, passwords = OrivPasswords.shared
        let (present, isEnabled) = (setup.present, passwords.isEnabled)
        setup.present = {}
        passwords.isEnabled = true
        defer { setup.present = present; _ = setup.take(); passwords.isEnabled = isEnabled }
        profiles.controller.session.handleExternalURL?(try XCTUnwrap(URL(string: "otpauth://totp/Example?secret=JBSWY3DPEHPK3PXP")), item.tab)
        XCTAssertEqual(setup.take()?.page, URL(string: "https://example.test/article"))
    }

    func testANoticeShowsInTheWindowItIsAboutAndLeavesWithIt() async throws {
        let profiles = makeProfiles(); defer { profiles.shutdown() }
        let controller = profiles.controller, item = try await open(profiles)
        controller.confirm(OrivNotice(message: "Link copied"), on: item.tab)
        XCTAssertNil(controller.pageNotice)
        XCTAssertEqual(controller.smallWindowNotices[item.tab.id]?.message, "Link copied")
        try await eventually("it leaves by itself") { controller.smallWindowNotices[item.tab.id] == nil }
        controller.confirm(OrivNotice(message: "Link copied"), on: controller.session.selectedTab)
        XCTAssertEqual(controller.pageNotice?.message, "Link copied")
    }

    func testOptionCommandRReloadsASmallWindowWithoutTheCache() async throws {
        let profiles = makeProfiles(); defer { profiles.shutdown() }
        let item = try await open(profiles), window = try XCTUnwrap(item.window)
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .option],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "®", charactersIgnoringModifiers: "r", isARepeat: false, keyCode: 15))
        XCTAssertTrue(window.performKeyEquivalent(with: key))
        XCTAssertTrue(profiles.smallWindows.open.first === item)
    }

    func testOpeningAsATabKeepsTheLivePage() async throws {
        let profiles = makeProfiles(); defer { profiles.shutdown() }
        var shown = 0; profiles.showRegularWindow = { shown += 1 }
        let session = profiles.controller.session
        let item = try await open(profiles, "<textarea></textarea>"), window = try XCTUnwrap(item.window), page = item.tab.webView
        try await type("typed", in: item)
        item.keep()
        XCTAssertEqual(session.selectedTabID, item.tab.id); XCTAssertEqual(shown, 1)
        XCTAssertTrue(profiles.smallWindows.open.isEmpty); XCTAssertFalse(window.isVisible)
        XCTAssertTrue(item.tab.webView === page)
        let text = try await page.evaluateJavaScript("document.querySelector('textarea').value") as? String
        XCTAssertEqual(text, "typed")
        XCTAssertEqual(session.tabs.count, 1, "The unused empty tab makes way")
    }

    func testOpeningAsATabComesBackToItsProfile() async throws {
        let profiles = makeProfiles(); defer { profiles.shutdown() }
        let home = profiles.active.id, work = try profiles.create(name: "Work", color: .ocean, symbol: .work)
        try profiles.select(home)
        let item = try await open(profiles)
        try profiles.select(work.id)
        XCTAssertTrue(item.tab.isInstantiated); XCTAssertTrue(item.controller.session.isRunning(item.tab), "It stays live in its own window")
        item.keep()
        XCTAssertEqual(profiles.active.id, home); XCTAssertEqual(profiles.controller.session.selectedTabID, item.tab.id)
    }

    func testOpeningInAnotherProfileLoadsItThere() async throws {
        let profiles = makeProfiles(); defer { profiles.shutdown() }
        let home = profiles.active.id, work = try profiles.create(name: "Work", color: .ocean, symbol: .work)
        try profiles.select(home)
        let item = try await open(profiles), address = item.tab.url
        profiles.smallWindows.open(item, in: work)
        XCTAssertEqual(profiles.active.id, work.id); XCTAssertEqual(profiles.controller.session.selectedTab?.url, address)
        XCTAssertFalse(profiles.controller.session.selectedTab === item.tab, "Another profile's sign-ins never come along")
        XCTAssertTrue(profiles.smallWindows.open.isEmpty); XCTAssertFalse(item.tab.isInstantiated)
    }

    func testAPrivateLinkKeepsItsOwnSession() async throws {
        let profiles = makeProfiles(privately: true); defer { profiles.shutdown() }
        var shown: [UUID] = []; profiles.showPrivateWindow = { shown.append($0) }
        let item = try await open(profiles), session = item.controller.session
        XCTAssertTrue(item.tab.isPrivate); XCTAssertFalse(item.controller === profiles.controller)
        XCTAssertTrue(profiles.allControllers.contains { $0 === item.controller })
        // Its links share the session, in small windows of their own.
        session.openFromWindowPage?(link, item.tab, true, true)
        let second = try XCTUnwrap(profiles.smallWindows.open.last)
        XCTAssertFalse(second === item); XCTAssertTrue(second.controller === item.controller)
        item.requestClose()
        XCTAssertFalse(session.tabs.isEmpty, "Another window still uses it")
        second.keep()
        let id = try XCTUnwrap(shown.first), full = try XCTUnwrap(profiles.privateWindows[id])
        XCTAssertTrue(full === second.controller); XCTAssertEqual(session.tabs.map(\.id), [second.tab.id])
        XCTAssertEqual(profiles.allControllers.filter { $0 === full }.count, 1)
        XCTAssertTrue(profiles.controller.session.history.isEmpty)
        profiles.endPrivateWindow(id)
        XCTAssertTrue(session.tabs.isEmpty)

        let last = try await open(profiles)
        XCTAssertFalse(last.controller === item.controller, "The next link starts clean")
        last.requestClose()
        XCTAssertTrue(last.controller.session.tabs.isEmpty); XCTAssertTrue(profiles.smallWindows.privateControllers.isEmpty)
    }

    func testClosingAsksOnlyWhenTypedTextWouldBeLost() async throws {
        let profiles = makeProfiles(); defer { profiles.shutdown() }
        var asked = 0, answer = NSApplication.ModalResponse.alertFirstButtonReturn
        profiles.controller.askBeforeClosing = { _ in asked += 1; return answer }
        let item = try await open(profiles, "<textarea></textarea>")
        try await type("a reply", in: item)
        item.requestClose()
        XCTAssertEqual(asked, 1); XCTAssertEqual(profiles.smallWindows.open.count, 1); XCTAssertTrue(item.tab.isInstantiated)
        answer = .alertSecondButtonReturn
        item.requestClose()
        XCTAssertEqual(asked, 2); XCTAssertTrue(profiles.smallWindows.open.isEmpty)
        let plain = try await open(profiles)
        plain.requestClose()
        XCTAssertEqual(asked, 2); XCTAssertTrue(profiles.smallWindows.open.isEmpty)
    }

    func testLateSelectionPreservesTypedFindText() async throws {
        let profiles = makeProfiles(); defer { profiles.shutdown() }
        let item = try await open(profiles, "<p>Selected words</p>")
        _ = try await item.tab.webView.evaluateJavaScript("getSelection().selectAllChildren(document.querySelector('p'))")
        let pending = item.useSelectionForFind()
        item.findText = "New query"
        await pending.value
        XCTAssertEqual(item.findText, "New query")
        await item.useSelectionForFind().value
        XCTAssertEqual(item.findText, "Selected words")
    }

    func testFindActsOnTheSmallWindow() async throws {
        let profiles = makeProfiles(); defer { profiles.shutdown() }
        let item = try await open(profiles, "<p>needle and needle"), window = try XCTUnwrap(item.window)
        item.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        XCTAssertTrue(profiles.smallWindows.key === item)
        item.findText = "needle"; item.find()
        try await eventually("it counts the page's matches", timeout: 10) { item.tab.findMatchCount == 2 }
        XCTAssertTrue(item.escape()); XCTAssertFalse(item.showsFind, "Escape closes the find bar first")
        XCTAssertTrue(window.isVisible)
        item.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        XCTAssertNil(profiles.smallWindows.key)
        // A page that closes itself takes its window with it.
        item.controller.session.closeWindowPage(item.tab)
        try await eventually("the window goes") { profiles.smallWindows.open.isEmpty }
        XCTAssertFalse(window.isVisible)
    }
}
