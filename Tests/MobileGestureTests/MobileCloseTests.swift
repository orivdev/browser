import XCTest
import BrowserCore
import BrowserEngine
import WebKit
@testable import OrivMobile

/// Closing tabs on iPhone: what asks first.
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
}
