import BrowserCore
import Foundation
import WebKit
import XCTest
@testable import BrowserEngine

@MainActor final class SiteZoomTests: XCTestCase {
    private let suite = "SiteZoomTests-\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: suite)!
    override func tearDown() { defaults.removePersistentDomain(forName: suite); super.tearDown() }

    private func url(_ text: String) -> URL { URL(string: text)! }

    func testAZoomedSiteOpensAtItsZoomAfterRelaunch() {
        let settings = BrowserSettings(defaults: defaults)
        let tab = BrowserTab(record: TabRecord(url: url("https://www.example.test/a")), settings: settings)
        tab.zoomIn(); tab.zoomIn()
        XCTAssertEqual(tab.pageZoom, 1.2)
        XCTAssertEqual(tab.zoomPercent, 120)
        XCTAssertFalse(tab.usesDefaultZoom)

        let relaunched = BrowserSettings(defaults: defaults)
        XCTAssertEqual(BrowserTab(record: TabRecord(url: url("https://example.test/other")), settings: relaunched).pageZoom, 1.2)
        XCTAssertEqual(BrowserTab(record: TabRecord(url: url("https://another.test/")), settings: relaunched).pageZoom, 1)
    }

    func testResettingForgetsTheSiteAndFollowsTheDefault() {
        let settings = BrowserSettings(defaults: defaults)
        settings.defaultZoom = 1.25
        let tab = BrowserTab(record: TabRecord(url: url("https://example.test/")), settings: settings)
        XCTAssertEqual(tab.pageZoom, 1.25)
        tab.resetZoom()
        XCTAssertEqual(tab.pageZoom, 1, "Actual Size is 100% even when the default isn't")
        XCTAssertEqual(settings.siteZooms.count, 1)
        tab.resetToDefaultZoom()
        XCTAssertEqual(tab.pageZoom, 1.25)
        XCTAssertTrue(tab.usesDefaultZoom)
        XCTAssertTrue(settings.siteZooms.isEmpty)
        XCTAssertNil(defaults.object(forKey: "browser.siteZooms"), "Nothing should be left naming the site")
    }

    func testPrivateZoomIsSeparateAndNeverSaved() {
        let settings = BrowserSettings(defaults: defaults)
        let page = TabRecord(url: url("https://example.test/"))
        let hidden = BrowserTab(record: page, isPrivate: true, settings: settings)
        hidden.zoomIn()
        XCTAssertEqual(BrowserTab(record: page, isPrivate: true, settings: settings).pageZoom, 1.1)
        XCTAssertEqual(BrowserTab(record: page, settings: settings).pageZoom, 1)
        XCTAssertNil(defaults.object(forKey: "browser.siteZooms"))
        settings.endPrivateSession()
        XCTAssertEqual(BrowserTab(record: page, isPrivate: true, settings: settings).pageZoom, 1)
    }

    func testEveryTabOnTheSiteFollowsAndOthersDoNot() {
        let session = BrowserSession(dataStore: .nonPersistent(), adBlocker: AdBlocker(rules: [:]), settings: BrowserSettings(defaults: nil))
        defer { session.shutdown() }
        let first = session.addTab(url: url("https://example.test/one"), load: false)
        let second = session.addTab(url: url("https://example.test/two"), load: false)
        let other = session.addTab(url: url("https://another.test/"), load: false)
        first.zoomIn()
        XCTAssertEqual([first, second, other].map(\.pageZoom), [1.1, 1.1, 1])
        session.settings.defaultZoom = 1.5
        XCTAssertEqual([first, second, other].map(\.pageZoom), [1.1, 1.1, 1.5])
        session.settings.clearRules()
        XCTAssertEqual([first, second, other].map(\.pageZoom), [1.5, 1.5, 1.5])
    }

    func testMovingBetweenSitesInOneTabUsesEachSitesZoom() async throws {
        let tab = BrowserTab(dataStore: .nonPersistent(), settings: BrowserSettings(defaults: nil))
        defer { tab.close() }
        func open(_ address: String) async throws {
            // The address changes before the page does, so wait for the new document itself.
            tab.webView.loadHTMLString("<title>\(address)</title><p>page", baseURL: url(address))
            for _ in 0..<200 where tab.title != address || tab.isLoading { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertEqual(tab.title, address)
            XCTAssertEqual(tab.url, url(address))
        }
        try await open("https://example.test/")
        tab.zoomIn()
        XCTAssertEqual(tab.webView.pageZoom, 1.1)
        try await open("https://another.test/")
        XCTAssertEqual(tab.webView.pageZoom, 1)
        try await open("https://example.test/again")
        XCTAssertEqual(tab.webView.pageZoom, 1.1)
    }

    func testAPageWithoutASiteKeepsItsZoomOnlyWhileOpen() {
        let settings = BrowserSettings(defaults: defaults)
        let tab = BrowserTab(settings: settings)
        tab.zoomIn()
        XCTAssertEqual(tab.pageZoom, 1.1)
        tab.applyZoom()
        XCTAssertEqual(tab.pageZoom, 1.1)
        XCTAssertTrue(settings.siteZooms.isEmpty)
    }

    func testForgettingASiteForgetsItsZoomAndTheOldestGoesFirstWhenFull() {
        let settings = BrowserSettings(defaults: defaults)
        settings.setZoom(1.5, for: url("https://sub.example.test/"), isPrivate: false)
        settings.setZoom(1.5, for: url("https://another.test/"), isPrivate: false)
        settings.forgetZooms(of: BrowserSite(host: "example.test")!)
        XCTAssertEqual(Array(settings.siteZooms.keys), ["another.test"])
        for index in 0..<BrowserSettings.siteZoomLimit { settings.setZoom(1.5, for: url("https://s\(index).test/"), isPrivate: false) }
        XCTAssertEqual(settings.siteZooms.count, BrowserSettings.siteZoomLimit)
        XCTAssertNil(settings.siteZooms["another.test"])
    }

    func testDamagedSavedZoomIsIgnored() throws {
        let saved = ["good.test": SiteZoom(zoom: 1.5), "bad.test": SiteZoom(zoom: 90)]
        defaults.set(try JSONEncoder().encode(saved), forKey: "browser.siteZooms")
        XCTAssertEqual(Array(BrowserSettings(defaults: defaults).siteZooms.keys), ["good.test"])
    }
}
