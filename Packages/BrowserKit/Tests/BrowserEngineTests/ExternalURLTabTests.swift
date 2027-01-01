import Foundation
import WebKit
import XCTest
@testable import BrowserEngine

@MainActor final class ExternalURLTabTests: XCTestCase {
    func testPrivateLinksAlwaysStartIsolatedAndOnlyPopupsInheritTheirStore() throws {
        let session = BrowserSession(dataStore: .nonPersistent(), adBlocker: AdBlocker(rules: [:]))
        defer { session.shutdown() }
        session.settings.privateTabIsolation.isEnabled = false
        let start = try XCTUnwrap(session.selectedTab)
        let url = URL(string: "https://example.test/private")!, profile = UUID()
        let first = session.openPrivateLink(url, in: profile, sourceName: "Mail", load: false)
        XCTAssertTrue(session.selectedTab === first)
        XCTAssertNil(start.url)
        let shared = session.addTab(isPrivate: true, load: false)
        let second = session.openPrivateLink(url, in: profile, sourceName: "Chat", load: false)
        let store = try XCTUnwrap(second.websiteDataStore)
        XCTAssertFalse(store.isPersistent)
        XCTAssertFalse(store === shared.websiteDataStore)
        XCTAssertFalse(store === first.websiteDataStore)
        XCTAssertEqual(first.privateLink?.sourceName, "Mail")
        first.privateLink = nil
        XCTAssertEqual(second.privateLink?.sourceName, "Chat")
        XCTAssertEqual(second.privateLink?.destination, profile)
        let popup = try XCTUnwrap(session.openPopup(from: second, url: nil, configuration: WKWebViewConfiguration()))
        XCTAssertTrue(popup.configuration.websiteDataStore === store)
        XCTAssertNil(session.selectedTab?.privateLink)
        session.duplicateTab(second.id)
        XCTAssertTrue(session.selectedTab?.websiteDataStore === shared.websiteDataStore)
        XCTAssertNil(session.selectedTab?.privateLink)
        XCTAssertTrue(session.addTab(isPrivate: true, load: false, from: second).websiteDataStore === shared.websiteDataStore)
        XCTAssertEqual(session.snapshot().tabs.map(\.id), [start.id])
        session.closeTab(second.id)
        XCTAssertTrue(session.recentlyClosedTabs.isEmpty)
    }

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

    /// A page's blank `window.open('')` popup already has a web view its opener can script;
    /// an external link must not load into it.
    func testOpenExternalURLNeverReusesAnInstantiatedBlankTab() throws {
        let session = BrowserSession(dataStore: .nonPersistent(), adBlocker: AdBlocker(rules: [:]))
        defer { session.shutdown() }
        let blank = try XCTUnwrap(session.selectedTab)
        _ = blank.webView  // what a popup has from the start
        XCTAssertTrue(blank.isInstantiated)
        XCTAssertNil(blank.url)

        let opened = session.openExternalURL(URL(string: "https://example.test/mail-link")!)
        XCTAssertNotEqual(opened?.id, blank.id)
        XCTAssertEqual(session.tabs.count, 2)
        XCTAssertNil(blank.url)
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
