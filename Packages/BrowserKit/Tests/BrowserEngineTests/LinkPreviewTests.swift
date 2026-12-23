#if os(macOS)
import AppKit
import XCTest
import BrowserCore
@testable import BrowserEngine
import WebKit

@MainActor final class LinkPreviewTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LinkPreviewTests-\(UUID().uuidString)")
    override func tearDown() { try? FileManager.default.removeItem(at: directory) }

    private func session() -> BrowserSession {
        _ = NSApplication.shared
        let s = BrowserSession(store: SessionFileStore(fileURL: directory.appendingPathComponent("session.json")),
                               dataStore: .nonPersistent(), adBlocker: AdBlocker(defaults: nil), settings: BrowserSettings(defaults: nil))
        s.previewsLinks = true
        return s
    }
    private func url(_ name: String) -> URL { URL(string: "https://example.test/\(name)")! }

    func testPreviewStaysOutOfTheTabListAndLeavesNothingBehind() throws {
        let s = session(); defer { s.shutdown() }
        let page = s.addTab(url: url("page"), load: false)
        let before = s.tabs.map(\.id)
        XCTAssertTrue(page.onPreviewLink?(url("linked")) == true)
        let preview = try XCTUnwrap(s.visiblePreview)
        XCTAssertEqual(preview.url, url("linked"))
        XCTAssertEqual(s.tabs.map(\.id), before); XCTAssertEqual(s.selectedTabID, page.id)
        XCTAssertTrue(s.frontTab === preview); XCTAssertTrue(s.isInFront(preview)); XCTAssertTrue(s.isInFront(page))

        preview.recordHistoryVisit?(HistoryEntry(title: "Linked", url: url("linked")), true)
        XCTAssertTrue(s.history.isEmpty, "A preview isn't a visit until it's kept")
        s.saveNow(); s.flushPersistence()
        XCTAssertFalse(try String(contentsOf: directory.appendingPathComponent("session.json"), encoding: .utf8).contains("linked"))

        s.closePreview()
        XCTAssertNil(s.linkPreview); XCTAssertFalse(preview.isInstantiated)
        XCTAssertTrue(s.history.isEmpty); XCTAssertFalse(s.canReopenTab)
        XCTAssertTrue(s.frontTab === page)
    }

    func testKeepingAPreviewMovesItsLivePageAndItsVisits() throws {
        let s = session(); defer { s.shutdown() }
        let page = s.addTab(url: url("page"), load: false), after = s.addTab(url: url("after"), load: false)
        s.selectTab(page.id)
        let preview = try XCTUnwrap(s.openPreview(url("linked"), from: page)), view = preview.webView
        let first = HistoryEntry(title: "Linked", url: url("linked")), failed = HistoryEntry(title: "Gone", url: url("gone"))
        preview.recordHistoryVisit?(first, true); preview.recordHistoryVisit?(failed, true)
        preview.correctHistoryTitle?(first.id, first.url, "Linked page"); preview.discardHistoryVisit?(failed.id)

        XCTAssertTrue(s.keepPreview() === preview)
        XCTAssertNil(s.linkPreview); XCTAssertTrue(preview.webView === view, "The page isn't loaded again")
        XCTAssertEqual(s.tabs.suffix(3).map(\.id), [page.id, preview.id, after.id]); XCTAssertEqual(s.selectedTabID, preview.id)
        XCTAssertEqual(s.history.map(\.title), ["Linked page"])
        preview.recordHistoryVisit?(HistoryEntry(title: "Next", url: url("next")), true)
        XCTAssertEqual(s.history.count, 2, "From now on it's a tab like any other")
        s.closeTab(preview.id)
        XCTAssertEqual(s.selectedTabID, page.id, "Closing it goes back to the page it came from")
    }

    func testPreviewBelongsToItsTab() throws {
        let s = session(); defer { s.shutdown() }
        let page = s.addTab(url: url("page"), load: false), other = s.addTab(url: url("other"), load: false)
        s.selectTab(page.id)
        let preview = try XCTUnwrap(s.openPreview(url("linked"), from: page))
        s.selectTab(other.id)
        XCTAssertNil(s.visiblePreview); XCTAssertTrue(s.frontTab === other); XCTAssertFalse(s.isInFront(preview))
        XCTAssertTrue(s.livePages.contains { $0 === preview })
        s.selectTab(page.id)
        XCTAssertTrue(s.visiblePreview === preview)
        s.closeTab(page.id)
        XCTAssertNil(s.linkPreview); XCTAssertFalse(preview.isInstantiated)
    }

    func testLinksFromAPreview() throws {
        let s = session(); defer { s.shutdown() }
        let page = s.addTab(url: url("page"), load: false), after = s.addTab(url: url("after"), load: false)
        s.selectTab(page.id)
        let preview = try XCTUnwrap(s.openPreview(url("linked"), from: page))
        XCTAssertTrue(preview.staysInPlace?() == true); XCTAssertTrue(page.staysInPlace?() == false)
        // Shift-clicking inside it doesn't stack a second one.
        XCTAssertTrue(preview.onPreviewLink?(url("deeper")) == true)
        XCTAssertTrue(s.visiblePreview === preview)
        // Command-clicking opens a tab beside the page.
        preview.onOpenLink?(url("background"), false)
        let background = try XCTUnwrap(s.tabs.first { $0.url == url("background") })
        XCTAssertEqual(s.tabs.suffix(3).map(\.id), [page.id, background.id, after.id])
        XCTAssertTrue(s.visiblePreview === preview)
        // A page that opens a window needs a tab to come back to.
        XCTAssertNotNil(s.openPopup(from: preview, url: url("popup"), configuration: WKWebViewConfiguration()))
        XCTAssertNil(s.linkPreview); XCTAssertTrue(s.tabs.contains { $0 === preview })
        XCTAssertEqual(s.selectedTab?.url, url("popup"))
    }

    func testAnotherPreviewReplacesTheFirstAndPrivacyFollowsThePage() throws {
        let s = session(); defer { s.shutdown() }
        let page = s.addTab(url: url("page"), isPrivate: true, load: false)
        let first = try XCTUnwrap(s.openPreview(url("1"), from: page)), second = try XCTUnwrap(s.openPreview(url("2"), from: page))
        XCTAssertFalse(first.isInstantiated); XCTAssertTrue(s.visiblePreview === second)
        XCTAssertTrue(second.isPrivate); XCTAssertFalse(second.websiteDataStore === s.regularWebsiteDataStore)
        s.keepPreview()
        XCTAssertTrue(s.history.isEmpty)
        XCTAssertNil(s.openPreview(URL(string: "mailto:a@example.com")!, from: page))
        s.previewsLinks = false
        XCTAssertTrue(page.onPreviewLink?(url("3")) == false)
    }

    func testSplittingAPreviewShowsBothPages() throws {
        let s = session(); defer { s.shutdown() }
        let page = s.addTab(url: url("page"), load: false)
        let preview = try XCTUnwrap(s.openPreview(url("linked"), from: page))
        XCTAssertEqual(s.splitPreview()?.tabIDs, [page.id, preview.id])
        XCTAssertNil(s.linkPreview); XCTAssertEqual(s.selectedTabID, preview.id)
        XCTAssertNil(s.splitPreview(), "There's no preview left to split")
    }

    func testANewAddressReplacesThePageUnderneathAndThePreviewGoes() throws {
        let s = session(); defer { s.shutdown() }
        let page = s.addTab(url: url("page"), load: false)
        let preview = try XCTUnwrap(s.openPreview(url("linked"), from: page))
        XCTAssertThrowsError(try s.navigate("https://"))
        XCTAssertTrue(s.visiblePreview === preview, "An address that can't open changes nothing")
        try s.navigate("https://example.test/typed")
        XCTAssertNil(s.linkPreview); XCTAssertFalse(preview.isInstantiated)
        XCTAssertTrue(s.selectedTab === page)
    }

    func testATabWithAPreviewIsNotArchived() throws {
        let s = session(); defer { s.shutdown() }
        let page = s.addTab(url: url("page"), load: false), other = s.addTab(url: url("other"), load: false)
        s.selectTab(page.id); s.openPreview(url("linked"), from: page); s.selectTab(other.id)
        page.lastActiveAt = Date().addingTimeInterval(-9 * 24 * 3600)
        XCTAssertFalse(s.canArchive(page))
        XCTAssertTrue(s.archiveIdleTabs(unusedFor: 3600).isEmpty)
    }

    func testClearingHistoryAlsoForgetsThePreviewsVisits() throws {
        let s = session(); defer { s.shutdown() }
        let page = s.addTab(url: url("page"), load: false)
        let preview = try XCTUnwrap(s.openPreview(url("linked"), from: page))
        preview.recordHistoryVisit?(HistoryEntry(title: "Linked", url: url("linked")), true)
        s.clearHistory(); s.keepPreview()
        XCTAssertTrue(s.history.isEmpty)
    }
}
#endif
