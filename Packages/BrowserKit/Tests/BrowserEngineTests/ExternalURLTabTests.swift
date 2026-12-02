import Foundation
import XCTest
@testable import BrowserEngine

@MainActor final class ExternalURLTabTests: XCTestCase {
    func testOpenExternalURLReusesUntouchedInitialEmptyTab() throws {
        let session = BrowserSession(dataStore: .nonPersistent(), adBlocker: AdBlocker(rules: [:]))
        defer { session.shutdown() }
        let initialID = try XCTUnwrap(session.selectedTabID)
        XCTAssertEqual(session.tabs.count, 1)
        XCTAssertNil(session.selectedTab?.url)

        let first = URL(string: "https://example.test/one")!
        let opened = session.openExternalURL(first)
        XCTAssertEqual(opened?.id, initialID, "External URL should reuse the initial empty regular tab")
        XCTAssertEqual(session.tabs.count, 1, "No empty tab should remain next to the opened URL")
        XCTAssertEqual(session.selectedTab?.url, first)
        XCTAssertTrue(session.selectedTab?.hasLoaded == true)

        let second = URL(string: "https://example.test/two")!
        let secondOpened = session.openExternalURL(second)
        XCTAssertNotEqual(secondOpened?.id, initialID, "Subsequent external URLs should open a new tab without replacing a loaded page")
        XCTAssertEqual(session.tabs.count, 2)
        XCTAssertEqual(session.selectedTab?.url, second)
    }

    func testOpenExternalURLNeverReplacesPrivateTabOrNonWebScheme() throws {
        let session = BrowserSession(dataStore: .nonPersistent(), adBlocker: AdBlocker(rules: [:]))
        defer { session.shutdown() }
        let privateTab = session.addTab(isPrivate: true)
        XCTAssertEqual(session.selectedTabID, privateTab.id)

        XCTAssertNil(session.openExternalURL(URL(string: "file:///tmp/example")!))
        XCTAssertEqual(session.selectedTabID, privateTab.id)

        let web = URL(string: "https://example.test/from-app")!
        let opened = try XCTUnwrap(session.openExternalURL(web))
        XCTAssertNotEqual(opened.id, privateTab.id)
        XCTAssertFalse(opened.isPrivate)
        XCTAssertEqual(session.selectedTab?.url, web)
    }
}
