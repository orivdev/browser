#if os(macOS)
import BrowserCore
@testable import BrowserEngine
import WebKit
import XCTest

@MainActor final class CrashDraftTests: XCTestCase {
    func testReviewedDraftAndSignInRedirectStayOutOfSavedTabsHistoryAndHandoff() throws {
        let fixture = """
        {"bug_type":"309","bundleID":"local.example"}
        {"faultingThread":0,"threads":[{"frames":[{"imageIndex":0,"imageOffset":42}]}],
        "usedImages":[{"name":"Oriv","path":"/Oriv.app/Contents/MacOS/Oriv","size":64,
        "uuid":"01234567-89AB-4CDE-8FAB-0123456789AB","arch":"arm64"}]}
        """
        let draft = try CrashReport(data: Data(fixture.utf8), bundleID: "local.example").issueURL
        var login = try XCTUnwrap(URLComponents(string: "https://github.com/login"))
        login.queryItems = [URLQueryItem(name: "return_to", value: draft.absoluteString)]
        let session = BrowserSession(dataStore: .nonPersistent(), adBlocker: AdBlocker(defaults: nil),
                                     settings: BrowserSettings(defaults: nil))
        defer { session.shutdown() }
        for url in [draft, try XCTUnwrap(login.url)] {
            let tab = session.addTab(url: url, isPrivate: false, load: false)
            XCTAssertFalse(tab.isPrivate)
            XCTAssertEqual(tab.url, url)
            XCTAssertFalse(tab.isInstantiated)
            tab.recordHistoryVisit?(HistoryEntry(title: "Issue", url: url), true)
            XCTAssertNil(tab.record.url)
            XCTAssertNil(ContinuityPage(url: url, title: "Draft", profile: .personal, isPrivate: false))
        }
        XCTAssertTrue(session.history.isEmpty)
        XCTAssertTrue(session.continuitySnapshot().tabs.allSatisfy { $0.url == nil })
        let ordinary = try XCTUnwrap(URL(string: "https://github.com/orivdev/browser/issues/new?title=Oriv"))
        let tab = session.addTab(url: ordinary, load: false)
        tab.recordHistoryVisit?(HistoryEntry(title: "GitHub", url: ordinary), true)
        XCTAssertEqual(tab.record.url, ordinary)
        XCTAssertEqual(session.history.first?.url, ordinary)
        XCTAssertNotNil(ContinuityPage(url: ordinary, title: "GitHub", profile: .personal, isPrivate: false))
    }
}
#endif
