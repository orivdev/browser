#if os(macOS)
import AppKit
import XCTest
import BrowserCore
@testable import BrowserEngine
import WebKit

/// Pages in small windows: live, but not tabs until someone moves them.
@MainActor final class WindowPageTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("WindowPageTests-\(UUID().uuidString)")
    override func tearDown() { try? FileManager.default.removeItem(at: directory) }
    private func session() -> BrowserSession {
        _ = NSApplication.shared
        return BrowserSession(store: SessionFileStore(fileURL: directory.appendingPathComponent("session.json")),
                              dataStore: .nonPersistent(), adBlocker: AdBlocker(defaults: nil), settings: BrowserSettings(defaults: nil))
    }
    private func url(_ name: String) -> URL { URL(string: "https://example.test/\(name)")! }

    func testAWindowPageIsNotATabAndCountsAsAVisit() throws {
        let s = session(); defer { s.shutdown() }
        let tabs = s.tabs.map(\.id), selected = s.selectedTabID
        let page = try XCTUnwrap(s.openWindowPage(url("mail-link")))
        XCTAssertEqual(s.tabs.map(\.id), tabs); XCTAssertEqual(s.selectedTabID, selected)
        XCTAssertTrue(s.isInFront(page)); XCTAssertTrue(s.livePages.contains { $0 === page })
        XCTAssertFalse(s.frontTab === page, "Commands in the main window act on its own page")
        page.recordHistoryVisit?(HistoryEntry(title: "Mail link", url: url("mail-link")), true)
        XCTAssertEqual(s.history.count, 1)
        s.saveNow(); s.flushPersistence()
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: directory.appendingPathComponent("session.json"))) as? [String: Any])
        XCTAssertFalse("\(saved["tabs"] ?? "")".contains("mail-link"))
        s.closeWindowPage(page)
        XCTAssertFalse(page.isInstantiated); XCTAssertTrue(s.windowPages.isEmpty); XCTAssertFalse(s.canReopenTab)
        XCTAssertNil(s.openWindowPage(URL(string: "file:///etc/hosts")!))
    }

    func testMovingAPageKeepsItLiveAndReplacesAnUnusedTab() throws {
        let s = session(); defer { s.shutdown() }
        let empty = try XCTUnwrap(s.selectedTabID)
        let page = try XCTUnwrap(s.openWindowPage(url("a"))), view = page.webView
        XCTAssertTrue(s.attachWindowPage(page))
        XCTAssertEqual(s.tabs.map(\.id), [page.id]); XCTAssertFalse(s.tabs.contains { $0.id == empty })
        XCTAssertEqual(s.selectedTabID, page.id); XCTAssertTrue(page.webView === view)
        let second = try XCTUnwrap(s.openWindowPage(url("b")))
        XCTAssertTrue(s.attachWindowPage(second)); XCTAssertFalse(s.attachWindowPage(second), "It's a tab now")
        XCTAssertEqual(s.tabs.map(\.id), [page.id, second.id])
    }

    func testAWindowPageKeepsRunningWhenItsProfileLeavesTheMainWindow() throws {
        let s = session(); defer { s.shutdown() }
        let page = try XCTUnwrap(s.openWindowPage(url("a"))), tab = s.addTab(url: url("tab"), load: false)
        _ = s.deactivateForProfileSwitch()
        XCTAssertTrue(page.isProfileActive); XCTAssertTrue(s.isRunning(page))
        XCTAssertFalse(tab.isProfileActive); XCTAssertFalse(s.isRunning(tab))
        s.attachWindowPage(page)
        XCTAssertFalse(page.isProfileActive, "As a tab it follows its profile")
    }

    func testLinksAndPopupsFromAWindowPage() throws {
        let s = session(); defer { s.shutdown() }
        let page = try XCTUnwrap(s.openWindowPage(url("a")))
        var opened: [(URL, Bool)] = []
        s.openFromWindowPage = { url, _, select, _ in opened.append((url, select)) }
        page.onOpenLink?(url("behind"), false)
        XCTAssertEqual(opened.map(\.0), [url("behind")]); XCTAssertEqual(opened.map(\.1), [false])
        XCTAssertTrue(page.staysInPlace?() == true)
        XCTAssertNil(s.openPopup(from: page, url: url("popup"), configuration: WKWebViewConfiguration()), "Nothing took the page, so there's nowhere to open")
        s.bringWindowPageForward = { [weak s] in s?.attachWindowPage($0) }
        XCTAssertNotNil(s.openPopup(from: page, url: url("popup"), configuration: WKWebViewConfiguration()))
        XCTAssertEqual(s.tabs.suffix(2).map(\.url), [url("a"), url("popup")])
    }
}
#endif
