import XCTest
import BrowserCore
import BrowserEngine
import WebKit
@testable import OrivMobile

/// Closing tabs on iPhone: what asks first, and what wakes up.
@MainActor final class MobileCloseTests: XCTestCase {
    private let page = URL(string: "http://127.0.0.1:8768/quality")!

    /// The selected tab on screen, holding text that hasn't been sent.
    private func edit(_ tab: BrowserTab) async throws {
        try await waitForWebFixture(tab, at: page) { tab.navigate(to: page) }
        _ = try await tab.webView.callAsyncJavaScript("window.webkit.messageHandlers.editedField.postMessage(true)", arguments: [:], in: nil, contentWorld: .world(name: "OrivTabState"))
        try await waitForFixtureCondition("unsent text", timeout: 10) { tab.hasEditedFields }
    }
    private func answer(_ controller: MobileController, close: Bool) throws {
        let alert = try XCTUnwrap(controller.closeConfirmation)
        XCTAssertEqual(alert.title, "Close a page with unsent text?")
        controller.resolveTabClose(confirm: close)
        alert.dismiss(animated: false)
    }

    func testClosingOthersAsksAboutTheEditedRegularTab() async throws {
        let c = MobileController(forceEphemeral: true); defer { c.shutdown() }
        let tab = try XCTUnwrap(c.session.selectedTab)
        let detach = try mountWebFixture(tab); defer { detach() }
        try await edit(tab)
        let other = c.session.addTab(url: URL(string: "https://example.test/other"), select: false, load: false)
        c.closeOtherTabs(other)
        XCTAssertEqual(c.session.tabs.count, 2)
        try answer(c, close: true)
        XCTAssertEqual(c.session.tabs.map(\.id), [other.id])
    }

    func testClosingOthersClosesNothingOnceTheTabThatStaysHasGone() async throws {
        let c = MobileController(forceEphemeral: true); defer { c.shutdown() }
        let s = c.session, edited = try XCTUnwrap(s.selectedTab)
        let detach = try mountWebFixture(edited); defer { detach() }
        try await edit(edited)
        let stays = s.addTab(url: URL(string: "https://example.test/stays"), select: false, load: false)
        let pinned = s.addTab(url: URL(string: "https://example.test/pinned"), select: false, load: false)
        let other = s.addTab(url: URL(string: "https://example.test/other"), select: false, load: false)
        c.closeOtherTabs(stays)
        c.closeByPage(stays)
        try answer(c, close: true)
        XCTAssertEqual(s.tabs.map(\.id), [edited.id, pinned.id, other.id], "Nothing was left to keep, so nothing closes")

        try await waitForFixtureCondition("the question is gone", timeout: 5) { MobileWebDelegate.presenter?.presentingViewController == nil }
        c.closeOtherTabs(other)
        s.togglePinned(pinned.id)
        try answer(c, close: true)
        XCTAssertEqual(Set(s.tabs.map(\.id)), [pinned.id, other.id], "A tab pinned meanwhile stays too")
    }

    func testMovingAnEditedRegularTabToAProfileAsksFirst() async throws {
        let profiles = MobileProfiles(forceEphemeral: true)
        defer { profiles.openControllers.forEach { $0.shutdown() }; profiles.continuity.shutdown() }
        let work = BrowserProfile(name: "Work")
        profiles.select(work); profiles.select(.personal)
        let source = profiles.current, tab = try XCTUnwrap(source.session.selectedTab)
        let detach = try mountWebFixture(tab); defer { detach() }
        try await edit(tab)
        source.move(tab, to: work)
        XCTAssertTrue(profiles.current === source, "Nothing moves before the answer")
        XCTAssertTrue(source.session.tabs.contains { $0 === tab })
        try answer(source, close: false)
        XCTAssertTrue(source.session.selectedTab === tab); XCTAssertTrue(tab.hasEditedFields)

        try await waitForFixtureCondition("the question is gone", timeout: 5) { MobileWebDelegate.presenter?.presentingViewController == nil }
        source.move(tab, to: work)
        try answer(source, close: true)
        XCTAssertEqual(profiles.current.profileID, work.id)
        XCTAssertEqual(profiles.current.session.selectedTab?.url, page)
        XCTAssertFalse(source.session.tabs.contains { $0 === tab })

        // Without unsent text it moves at once.
        let plain = profiles.current.session.addTab(url: URL(string: "https://example.test/plain"), load: false)
        profiles.current.move(plain, to: .personal)
        XCTAssertTrue(profiles.current === source)
        XCTAssertEqual(source.session.selectedTab?.url, plain.url)
    }

    func testMovingAPrivateTabRechecksThePageAndProfileAfterAsking() async throws {
        let profiles = MobileProfiles(forceEphemeral: true)
        defer { profiles.openControllers.forEach { $0.shutdown() }; profiles.continuity.shutdown() }
        let work = BrowserProfile(name: "Work")
        profiles.select(work)
        let target = profiles.current
        profiles.select(.personal)
        let source = profiles.current
        let tab = source.session.openPrivateLink(page, in: BrowserProfile.personalID, load: false)
        let detach = try mountWebFixture(tab); defer { detach() }
        try await edit(tab)
        source.move(tab, to: .personal)
        try answer(source, close: false)
        XCTAssertTrue(source.session.selectedTab === tab)
        XCTAssertNotNil(tab.privateLink)
        XCTAssertTrue(tab.hasEditedFields)
        try await waitForFixtureCondition("the question is gone", timeout: 5) { MobileWebDelegate.presenter?.presentingViewController == nil }
        source.move(tab, to: work)
        try profiles.archive(work.id)
        try answer(source, close: true)
        XCTAssertTrue(profiles.current === source && source.session.selectedTab === tab)
        XCTAssertTrue(tab.hasEditedFields)
        XCTAssertFalse(target.session.tabs.contains { $0.url == self.page })
        try await waitForFixtureCondition("the question is gone", timeout: 5) { MobileWebDelegate.presenter?.presentingViewController == nil }
        source.move(tab, to: .personal)
        try answer(source, close: true)
        XCTAssertEqual(source.session.tabs.count, 2)
        XCTAssertEqual(source.session.selectedTab?.isPrivate, false)
        XCTAssertEqual(source.session.selectedTab?.url, page)
        XCTAssertTrue(source.session.recentlyClosedTabs.isEmpty)
    }

    func testMoveWaitsForPrivateDownloadConfirmationAndRejectsAChangedAddress() async throws {
        let profiles = MobileProfiles(forceEphemeral: true)
        defer { profiles.current.shutdown(); profiles.continuity.shutdown() }
        let source = profiles.current, session = source.session
        let tab = session.openPrivateLink(page, in: source.profileID, load: false)
        var ended = 0
        session.hasPrivateDownloads = { true }
        session.privateBrowsingEnded = { ended += 1 }
        for attempt in 0..<3 {
            try await waitForFixtureCondition("no question is open", timeout: 5) { !(MobileWebDelegate.presenter is UIAlertController) }
            source.move(tab, to: .personal)
            let alert = try XCTUnwrap(source.closeConfirmation)
            XCTAssertEqual(alert.title, "Close your last private tab?")
            XCTAssertEqual(session.tabs.count, 2)
            XCTAssertTrue(session.selectedTab === tab)
            XCTAssertEqual(ended, 0)
            if attempt == 1 { tab.navigate(to: URL(string: "http://127.0.0.1:8768/two")!) }
            source.resolveTabClose(confirm: attempt != 0)
            alert.dismiss(animated: false)
        }
        XCTAssertEqual(ended, 1)
        XCTAssertEqual(session.tabs.count, 2)
        XCTAssertEqual(session.selectedTab?.url?.path, "/two")
        XCTAssertEqual(session.selectedTab?.isPrivate, false)
        XCTAssertTrue(session.recentlyClosedTabs.isEmpty)
    }

    func testAPageThatClosesItselfIsNotQuestioned() async throws {
        let c = MobileController(forceEphemeral: true); defer { c.shutdown() }
        let tab = try XCTUnwrap(c.session.selectedTab)
        let detach = try mountWebFixture(tab); defer { detach() }
        try await edit(tab)
        let view = tab.webView
        view.uiDelegate?.webViewDidClose?(view)
        XCTAssertNil(c.closeConfirmation)
        XCTAssertFalse(c.session.tabs.contains { $0 === tab })
        XCTAssertTrue(c.session.recentlyClosedTabs.contains { $0.id == tab.id })
    }

    func testClosingManyTabsWakesNothingInBetween() async throws {
        let c = MobileController(forceEphemeral: true); defer { c.shutdown() }
        let s = c.session, first = try XCTUnwrap(s.selectedTab)
        let detach = try mountWebFixture(first); defer { detach() }
        for number in 0..<15 { s.addTab(url: URL(string: "https://example.test/\(number)"), select: false, load: false) }
        let stays = s.tabs[9]
        var selected: [UUID] = []
        let previous = s.didSelectTab
        s.didSelectTab = { previous?($0); selected.append($0.id) }
        c.closeOtherTabs(stays)
        XCTAssertNil(c.closeConfirmation, "Recently Closed has room for them all")
        XCTAssertEqual(s.tabs.map(\.id), [stays.id])
        XCTAssertEqual(selected, [stays.id])

        // Close All leaves the private tab, and selects it before anything goes.
        for number in 0..<15 { s.addTab(url: URL(string: "https://example.test/more/\(number)"), select: false, load: false) }
        let kept = s.addTab(url: URL(string: "https://example.test/private"), isPrivate: true, select: false, load: false)
        selected = []
        c.closeAllTabs()
        let alert = try XCTUnwrap(c.closeConfirmation)
        XCTAssertEqual(alert.message, "This closes 16 tabs. You can reopen them from Recently Closed Tabs.")
        c.resolveTabClose(confirm: true); alert.dismiss(animated: false)
        XCTAssertEqual(s.tabs.map(\.id), [kept.id])
        XCTAssertEqual(selected, [kept.id])

        // With nothing else open, only the new empty tab comes up.
        s.closeTab(kept.id)
        for number in 0..<25 { s.addTab(url: URL(string: "https://example.test/last/\(number)"), select: false, load: false) }
        selected = []
        try await waitForFixtureCondition("the question is gone", timeout: 5) { MobileWebDelegate.presenter?.presentingViewController == nil }
        c.closeAllTabs()
        let last = try XCTUnwrap(c.closeConfirmation)
        XCTAssertEqual(last.message, "Recently Closed keeps the last 20 tabs, so some of these can’t be reopened.")
        c.resolveTabClose(confirm: true); last.dismiss(animated: false)
        XCTAssertEqual(s.tabs.count, 1); XCTAssertNil(s.selectedTab?.url)
        XCTAssertEqual(selected, [s.selectedTabID])
    }
}
