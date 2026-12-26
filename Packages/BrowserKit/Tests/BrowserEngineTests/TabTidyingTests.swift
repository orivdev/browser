import XCTest
import BrowserCore
@testable import BrowserEngine
import WebKit
#if os(macOS)
import AppKit
#endif

@MainActor final class TabTidyingTests: XCTestCase {
    private var folder: URL!
    override func setUp() async throws {
        #if os(macOS)
        _ = NSApplication.shared
        #endif
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("tab-tidying-\(UUID())")
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func session(_ pages: String..., saved: Bool = false) -> BrowserSession {
        let s = BrowserSession(store: saved ? SessionFileStore(fileURL: folder.appendingPathComponent("session.json")) : nil,
                               dataStore: .nonPersistent(), adBlocker: AdBlocker(defaults: nil), settings: BrowserSettings(defaults: nil))
        addTeardownBlock { @MainActor in s.shutdown() }
        guard !pages.isEmpty else { return s }
        let start = s.selectedTabID!
        for page in pages { s.addTab(url: url(page), load: false) }
        s.closeTab(start)
        // Used in the order they're listed.
        for (index, tab) in s.tabs.enumerated() { tab.lastActiveAt = Date(timeIntervalSince1970: Double(index)) }
        return s
    }
    private func url(_ page: String) -> URL { URL(string: "https://\(page)")! }
    /// "a*" is pinned and "(b)" is selected.
    private func list(_ s: BrowserSession, isPrivate: Bool = false) -> String {
        s.orderedTabs.filter { $0.isPrivate == isPrivate }.map { tab in
            let name = (tab.url.map { $0.absoluteString.replacingOccurrences(of: "https://", with: "") } ?? "_") + (tab.isPinned ? "*" : "")
            return tab.id == s.selectedTabID ? "(\(name))" : name
        }.joined(separator: " ")
    }

    // MARK: Duplicates

    func testTheTabUsedLastStaysAndUndoBringsTheOthersBack() throws {
        let s = session("a.test/1", "a.test/1", "a.test/2", "a.test/1#", "b.test")
        XCTAssertEqual(s.duplicateTabIDs(isPrivate: false).count, 2)
        let change = try XCTUnwrap(s.recordingChange("Close 2 Tabs") { s.closeDuplicateTabs(isPrivate: false) })
        XCTAssertEqual(list(s), "a.test/2 a.test/1# (b.test)")
        XCTAssertTrue(s.duplicateTabIDs(isPrivate: false).isEmpty)
        s.revert(change)
        XCTAssertEqual(list(s), "a.test/1 a.test/1 a.test/2 a.test/1# (b.test)")
    }

    func testPinnedSelectedAndSplitTabsAreNeverClosed() {
        let s = session("a.test", "a.test", "b.test", "b.test", "c.test", "c.test", "d.test")
        let tabs = s.tabs
        s.togglePinned(tabs[0].id)
        s.selectTab(tabs[2].id)
        XCTAssertNotNil(s.splitTab(tabs[4].id, with: tabs[6].id, focus: tabs[2].id))
        s.selectTab(tabs[2].id)
        XCTAssertEqual(Set(s.duplicateTabIDs(isPrivate: false)), [tabs[1].id, tabs[3].id, tabs[5].id])
        // Two pins for one page are the person's choice.
        s.togglePinned(tabs[1].id)
        XCTAssertFalse(s.duplicateTabIDs(isPrivate: false).contains(tabs[1].id))
    }

    func testDifferentPagesAndPrivateTabsAreKeptApart() {
        let s = session("a.test/#/inbox", "a.test/#/sent", "a.test/?q=1", "a.test/?q=2")
        s.addTab(url: url("a.test/#/inbox"), isPrivate: true, select: false, load: false)
        XCTAssertTrue(s.duplicateTabIDs(isPrivate: false).isEmpty)
        XCTAssertTrue(s.duplicateTabIDs(isPrivate: true).isEmpty)
        s.addTab(url: url("a.test/#/inbox"), isPrivate: true, select: false, load: false)
        XCTAssertTrue(s.duplicateTabIDs(isPrivate: false).isEmpty)
        XCTAssertTrue(s.duplicateTabIDs(isPrivate: true).isEmpty, "Each private tab has its own sign-ins")
        s.settings.privateTabIsolation.isEnabled = false
        for _ in 0..<2 { s.addTab(url: url("b.test"), isPrivate: true, select: false, load: false) }
        XCTAssertEqual(s.duplicateTabIDs(isPrivate: true).count, 1, "These two share theirs")
    }

    // MARK: Sorting

    func testSortingKeepsPinsSplitsAndTheSelection() throws {
        let s = session("c.test/2", "b.test", "www.c.test/1", "a.test", "p.test")
        let tabs = s.tabs
        s.togglePinned(tabs[4].id)
        XCTAssertNotNil(s.splitTab(tabs[0].id, with: tabs[1].id))
        s.selectTab(tabs[3].id)
        XCTAssertEqual(list(s), "p.test* c.test/2 b.test www.c.test/1 (a.test)")
        let change = try XCTUnwrap(s.recordingChange("Sort Tabs") { s.sortTabs(by: .site, isPrivate: false) })
        XCTAssertEqual(list(s), "p.test* (a.test) c.test/2 b.test www.c.test/1", "One site stays together, and so does a split")
        XCTAssertNil(s.recordingChange("Sort Tabs") { s.sortTabs(by: .site, isPrivate: false) })
        s.revert(change)
        XCTAssertEqual(list(s), "p.test* c.test/2 b.test www.c.test/1 (a.test)")
    }

    func testSortingByTitleAndLastUsed() {
        let s = session("one.test", "two.test", "three.test")
        let times = [30.0, 10, 20]
        for (tab, time) in zip(s.tabs, times) { tab.lastActiveAt = Date(timeIntervalSince1970: time) }
        s.addTab(url: nil, select: false, load: false)
        s.selectTab(s.tabs[1].id)
        for (tab, time) in zip(s.tabs, times) { tab.lastActiveAt = Date(timeIntervalSince1970: time) }
        s.sortTabs(by: .recent, isPrivate: false)
        XCTAssertEqual(list(s), "(two.test) one.test three.test _", "The tab on screen is the one used last")
        s.sortTabs(by: .title, isPrivate: false)
        XCTAssertEqual(list(s), "one.test three.test (two.test) _")
    }

    // MARK: Earlier tabs

    /// Saves `pages` as the session of `days` ago.
    private func save(_ pages: [String], daysAgo days: Int) throws {
        let file = folder.appendingPathComponent("session.json")
        try SessionFileStore(fileURL: file).save(BrowserSnapshot(tabs: pages.map { TabRecord(title: $0, url: url($0)) }))
        let date = Calendar.current.date(byAdding: .day, value: -days, to: .now)!
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
    }
    private func earlier(_ s: BrowserSession) async -> [[String]] { await s.earlierTabs().map { $0.tabs.compactMap(\.url?.host) } }

    func testTheFirstLaunchOfADayKeepsTheTabsOfTheLast() async throws {
        try save(["a.test", "b.test"], daysAgo: 1)
        let s = session(saved: true)
        var kept = await earlier(s)
        XCTAssertEqual(kept, [["a.test", "b.test"]])
        s.closeTab(s.tabs[1].id); s.saveNow(); s.flushPersistence()
        kept = await earlier(s)
        XCTAssertEqual(kept, [["a.test", "b.test"]], "Later changes today don't touch it")
        let again = session(saved: true)
        kept = await earlier(again)
        XCTAssertEqual(kept.count, 1, "The same day's second launch keeps nothing more")
    }

    func testADayThatEndsWhileOrivIsOpenIsKeptAtTheNextSave() async throws {
        try save(["a.test"], daysAgo: 0)
        let s = session(saved: true)
        s.addTab(url: url("b.test"), select: false, load: false)
        s.addTab(url: url("private.test"), isPrivate: true, select: false, load: false)
        s.saveNow(); s.flushPersistence()
        var kept = await earlier(s)
        XCTAssertEqual(kept, [])
        s.now = { Calendar.current.date(byAdding: .day, value: 1, to: .now)! }
        s.closeTab(s.tabs[0].id); s.saveNow(); s.flushPersistence()
        kept = await earlier(s)
        XCTAssertEqual(kept, [["a.test", "b.test"]], "Private tabs are never kept")
    }

    func testReopeningSkipsOpenPagesLoadsNothingAndCanBeUndone() async throws {
        try save(["a.test", "b.test", "c.test"], daysAgo: 1)
        let s = session(saved: true)
        s.selectTab(s.tabs[0].id); s.closeTab(s.tabs[2].id); s.closeTab(s.tabs[1].id)
        let backup = await s.earlierTabs()[0]
        // WebKit adds the slash once the page starts to load, which can take a moment.
        let end = Date.now.addingTimeInterval(10)
        while list(s) != "(a.test/)", Date.now < end { try await Task.sleep(for: .milliseconds(10)) }
        let change = try XCTUnwrap(s.recordingChange("Open 2 Tabs") { s.reopenEarlierTabs(backup.tabs) })
        XCTAssertEqual(list(s), "(a.test/) b.test c.test", "The open page has the slash WebKit adds")
        XCTAssertFalse(s.tabs[1].isInstantiated)
        XCTAssertNil(s.recordingChange("Open Tabs") { s.reopenEarlierTabs(backup.tabs) }, "They're all open now")
        s.revert(change)
        XCTAssertEqual(list(s), "(a.test/)")
    }

    func testForgettingAnArchivedSiteErasesTheSessionAndBackupBeforeReturning() async throws {
        let store = SessionFileStore(fileURL: folder.appendingPathComponent("session.json"))
        var snapshot = BrowserSnapshot(tabs: [TabRecord()])
        snapshot.archivedTabs = [ArchivedTab(record: TabRecord(url: url("example.test")), archivedAt: .now)]
        try store.save(snapshot)
        snapshot.legacyBookmarksImported = true
        try store.save(snapshot)
        let s = session(saved: true)
        try await s.forgetSite(XCTUnwrap(BrowserSite(host: "example.test")))
        let restored = try XCTUnwrap(store.load().snapshot)
        XCTAssertTrue(restored.archivedTabs?.isEmpty ?? true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.backupURL.path))
    }

    func testClearingHistoryOrForgettingASiteErasesEarlierTabs() async throws {
        try save(["a.test", "www.b.test"], daysAgo: 1)
        let s = session(saved: true)
        s.closeTab(s.tabs[1].id)
        try await s.forgetSite(XCTUnwrap(BrowserSite(host: "b.test")))
        var kept = await earlier(s)
        XCTAssertEqual(kept, [["a.test"]])
        s.clearHistory()
        kept = await earlier(s)
        XCTAssertEqual(kept, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Earlier Tabs").path))
    }

    // MARK: Archive

    func testTheArchiveNeverClosesATabItCannotKeep() throws {
        let s = session(), count = ArchivedTab.limit + 50, start = Date(timeIntervalSince1970: 1_000_000)
        for number in 0..<count {
            s.addTab(url: url("a.test/\(number)"), select: false, load: false).lastActiveAt = start.addingTimeInterval(Double(number))
        }
        let everything = Set(s.tabs.compactMap(\.url))
        func kept() -> Set<URL> { Set(s.tabs.compactMap(\.url)).union(s.archivedTabs.compactMap(\.record.url)) }
        let later = start.addingTimeInterval(100_000)
        XCTAssertEqual(s.archiveIdleTabs(unusedFor: 3600, now: later).count, ArchivedTab.limit)
        XCTAssertTrue(kept() == everything, "Every page is open or archived")
        XCTAssertEqual(s.tabs.filter { $0.url != nil }.count, 50, "The oldest stay open")
        // The next look, five minutes on, must not push out what this one put away.
        XCTAssertEqual(s.archiveIdleTabs(unusedFor: 3600, now: later.addingTimeInterval(300)), [])
        XCTAssertTrue(kept() == everything, "Every page is still open or archived")
        XCTAssertEqual(s.snapshot().sanitized().archivedTabs?.count, ArchivedTab.limit)

        // A tab used since then takes the place of the oldest entry, as the archive keeps the newest.
        let recent = s.addTab(url: url("recent.test"), select: false, load: false)
        recent.lastActiveAt = later.addingTimeInterval(60)
        XCTAssertEqual(s.archiveIdleTabs(unusedFor: 3600, now: later.addingTimeInterval(7200)), [recent.id])
        XCTAssertEqual(s.archivedTabs.first?.id, recent.id)
        XCTAssertEqual(s.archivedTabs.count, ArchivedTab.limit)
    }

    func testAPageWithoutAnAddressToReopenIsNeverArchived() throws {
        let s = session("web.test"), old = Date(timeIntervalSince1970: 0)
        for address in ["data:text/html,<p>Notes", "https://user:secret@example.com/"] {
            s.addTab(url: try XCTUnwrap(URL(string: address)), select: false, load: false).lastActiveAt = old
        }
        let web = s.addTab(url: url("c.test"), select: false, load: false)
        web.lastActiveAt = old
        XCTAssertEqual(s.archiveIdleTabs(unusedFor: 3600), [web.id])
        XCTAssertEqual(s.tabs.count, 3)
        XCTAssertEqual(s.snapshot().sanitized().archivedTabs?.map(\.id), [web.id])
    }

    func testAPageThatCannotBeAskedForAgainIsNeverArchived() throws {
        let s = session("web.test"), old = Date(timeIntervalSince1970: 0)
        func open(_ page: String, method: String = "GET", body: Data? = nil) -> BrowserTab {
            let tab = s.addTab(url: url(page), select: false, load: false)
            tab.createWebView = { OpenPage(url: self.url(page), configuration: $0) }
            var request = URLRequest(url: url(page)); request.httpMethod = method; request.httpBody = body
            let view = tab.webView
            tab.recordAllowedMainFrameNavigation(request)
            tab.webView(view, didStartProvisionalNavigation: nil); tab.webView(view, didCommit: nil)
            tab.lastActiveAt = old
            return tab
        }
        let results = open("shop.test/results", method: "POST")
        let body = open("shop.test/search", body: Data("q=1".utf8))
        let article = open("news.test/article")
        let draft = s.addTab(url: try XCTUnwrap(URL(string: "https://github.com/orivdev/browser/issues/new?title=Oriv%20closed%20unexpectedly%20on%20Mac&body=Oriv%20for%20Mac")), select: false, load: false)
        draft.lastActiveAt = old
        XCTAssertNil(draft.record.url, "Its record leaves the report out")
        XCTAssertEqual(s.archiveIdleTabs(unusedFor: 3600), [article.id])
        for tab in [results, body, draft] { XCTAssertTrue(s.tabs.contains { $0 === tab }) }
    }
}

@MainActor private final class OpenPage: WKWebView {
    private let page: URL
    init(url: URL, configuration: WKWebViewConfiguration) { page = url; super.init(frame: .zero, configuration: configuration) }
    required init?(coder: NSCoder) { nil }
    override var url: URL? { page }
    override var isLoading: Bool { false }
}
