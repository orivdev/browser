#if os(macOS)
import WebKit
import XCTest
@testable import BrowserEngine

@MainActor final class WebKitPrewarmTests: XCTestCase {
    func testPrewarmDoesNotInstantiateBlankTabsAndReleasesOnFirstRealWebView() {
        let session = BrowserSession(dataStore: .nonPersistent(), adBlocker: AdBlocker(rules: [:]))
        defer { session.shutdown() }
        XCTAssertTrue(session.tabs.allSatisfy { !$0.isInstantiated })

        session.prewarmWebKit(releaseAfter: .seconds(10))
        XCTAssertTrue(session.hasActivePrewarmWebView)
        XCTAssertTrue(session.tabs.allSatisfy { !$0.isInstantiated }, "Prewarming must keep blank tabs lazy")

        // Instantiating a real tab's WKWebView immediately releases the temporary prewarm view.
        _ = session.selectedTab?.webView
        XCTAssertFalse(session.hasActivePrewarmWebView)
    }

    func testPrewarmReleasesAfterTimeoutWithoutLeavingPersistentView() async throws {
        let session = BrowserSession(dataStore: .nonPersistent(), adBlocker: AdBlocker(rules: [:]))
        defer { session.shutdown() }

        session.prewarmWebKit(releaseAfter: .milliseconds(40))
        XCTAssertTrue(session.hasActivePrewarmWebView)
        for _ in 0..<40 where session.hasActivePrewarmWebView {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertFalse(session.hasActivePrewarmWebView, "Prewarm view must release after its bounded window")
        XCTAssertTrue(session.tabs.allSatisfy { !$0.isInstantiated })
    }

    func testPrewarmSkipsExternalPrivateSession() {
        let session = BrowserSession(dataStore: .nonPersistent(), adBlocker: AdBlocker(rules: [:]), externalPrivate: true)
        defer { session.shutdown() }

        session.prewarmWebKit(releaseAfter: .seconds(10))
        XCTAssertFalse(session.hasActivePrewarmWebView, "Private sessions must not prewarm with a shared store")
    }
}
#endif
