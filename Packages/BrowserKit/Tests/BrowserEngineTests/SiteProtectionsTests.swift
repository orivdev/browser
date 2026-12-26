import BrowserCore
import Foundation
import WebKit
import XCTest
@testable import BrowserEngine

/// Whether a reload would change anything: the page is compared with what it was loaded with,
/// however long ago that was and whoever asks.
@MainActor final class SiteProtectionsTests: XCTestCase {
    private var session: BrowserSession!
    private var tab: BrowserTab!
    private var privacy: BrowserPrivacy { session.settings.privacy }

    override func setUp() async throws {
        session = BrowserSession(dataStore: .nonPersistent(), adBlocker: AdBlocker(defaults: nil), settings: BrowserSettings(defaults: nil))
        tab = session.addTab(select: true, load: false)
    }
    override func tearDown() async throws { session.shutdown(); session = nil; tab = nil }

    private func open(_ address: String) async throws -> URL {
        let url = try XCTUnwrap(URL(string: address)), title = UUID().uuidString
        tab.webView.loadHTMLString("<title>\(title)</title>One", baseURL: url)
        try await wait("\(address) loads") { self.tab.title == title && !self.tab.isLoading && self.tab.url == url }
        return url
    }
    private func wait(_ what: String, _ done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(15)
        while Date() < end { if done() { return }; try await Task.sleep(for: .milliseconds(20)) }
        XCTFail("Timed out: \(what)")
    }

    func testTheReminderStaysUntilAnotherDocumentArrives() async throws {
        XCTAssertFalse(tab.needsReloadToApply, "Nothing is loaded")
        let url = try await open("https://one.example/")
        XCTAssertFalse(tab.needsReloadToApply)
        privacy.setException(true, .linkCleaning, for: url, isPrivate: false)
        XCTAssertTrue(tab.needsReloadToApply)
        _ = try await tab.webView.callAsyncJavaScript("history.pushState({}, '', '/two')", arguments: [:], in: nil, contentWorld: .page)
        try await wait("the address changes") { self.tab.url?.path == "/two" }
        XCTAssertTrue(tab.needsReloadToApply, "The same document is still there")
        _ = try await open("https://one.example/")
        XCTAssertFalse(tab.needsReloadToApply, "The new one has the change")
        privacy.setException(false, .linkCleaning, for: url, isPrivate: false)
        XCTAssertTrue(tab.needsReloadToApply)
        privacy.setException(true, .linkCleaning, for: url, isPrivate: false)
        XCTAssertFalse(tab.needsReloadToApply, "Changing it back needs no reload")
    }

    func testEverySettingAPageLoadsWithCountsAndOtherSitesDoNot() async throws {
        let url = try await open("https://one.example/"), other = try XCTUnwrap(URL(string: "https://two.example/"))
        privacy.setException(true, .linkCleaning, for: other, isPrivate: false)
        privacy.setException(true, .linkCleaning, for: url, isPrivate: true)
        XCTAssertFalse(tab.needsReloadToApply)
        var rule = SiteRule(); rule.allowsAutomaticPopups = true
        session.settings.setRule(rule, for: url, isPrivate: false)
        XCTAssertTrue(tab.needsReloadToApply)
        session.settings.setRule(SiteRule(), for: url, isPrivate: false)
        XCTAssertFalse(tab.needsReloadToApply)
        session.adBlocker.setException(true, for: url, isPrivate: false)
        XCTAssertTrue(tab.needsReloadToApply)
        _ = try await open("https://two.example/")
        XCTAssertFalse(tab.needsReloadToApply, "It was loaded with its own exception")
    }
}
