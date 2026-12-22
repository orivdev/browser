import BrowserCore
@testable import BrowserEngine
import Foundation
import XCTest
import WebKit

@MainActor final class SiteIconAndSuggestionTests: XCTestCase {
    private func session(directory: URL? = nil) -> BrowserSession {
        BrowserSession(dataStore: .nonPersistent(), adBlocker: AdBlocker(defaults: nil),
                       settings: BrowserSettings(defaults: nil), faviconDirectory: directory)
    }
    private func load(_ tab: BrowserTab, run: String = "", crossSite: Bool = false) async throws {
        tab.navigate(to: URL(string: "http://127.0.0.1:18768/favicon-page?run=\(run)\(crossSite ? "&cross=1" : "")")!)
        try await waitForFixtureCondition("the favicon fixture", timeout: 7.5) {
            tab.webView.title == "Favicon fixture" && !tab.webView.isLoading
        }
    }
    func testIconOnALocalAddressIsNeverRequested() async throws {
        let requests = try await requestsForIconOnAnotherSite { _ in }
        XCTAssertTrue(requests.isEmpty, "Icon requests skip WebKit's blockers, so a page must not aim one at a local address: \(requests)")
        for address in ["http://cdn.example.com/i.png", "https://localhost/i.png", "https://printer.local/i.png", "https://nas/i.png",
                        "https://192.168.1.1/i.png", "https://[fe80::1]/i.png", "https://router.home/i.png"] {
            XCTAssertFalse(SiteIconStore.isPublicHTTPS(URL(string: address)!), address)
        }
        XCTAssertTrue(SiteIconStore.isPublicHTTPS(URL(string: "https://a.slack-edge.com/i.png")!))
    }
    func testIconOnAnotherSiteIsFetchedAnonymouslyOnceThePageLoadsIt() async throws {
        let requests = try await requestsForIconOnAnotherSite { $0.siteIcons.allowsOtherSite = { $0.host == "localhost" } }
        XCTAssertEqual(requests.compactMap { $0["path"] as? String }, ["/favicon-image.svg", "/favicon-image.svg"],
                       "The page loads it once, through WebKit, then Oriv fetches it")
        for request in requests {
            for header in ["Cookie", "Authorization", "Referer"] { XCTAssertTrue(request[header] is NSNull, "Unexpected \(header)") }
        }
    }
    func testIconOnAnotherSiteIsNotFetchedWhenThePageMayNotLoadIt() async throws {
        let rules = #"[{"trigger":{"url-filter":"favicon-image"},"action":{"type":"block"}}]"#
        let store = try XCTUnwrap(WKContentRuleListStore.default())
        let compiled = try await store.compileContentRuleList(forIdentifier: "OrivIconTest", encodedContentRuleList: rules)
        let list = try XCTUnwrap(compiled)
        let requests = try await requestsForIconOnAnotherSite {
            $0.siteIcons.allowsOtherSite = { $0.host == "localhost" }
            $0.selectedTab?.webView.configuration.userContentController.add(list)
        }
        try? await store.removeContentRuleList(forIdentifier: "OrivIconTest")
        XCTAssertTrue(requests.isEmpty, "An address the content blocker refuses must not be fetched another way: \(requests)")
    }
    /// WebKit pauses a page it keeps for the Back button. An icon lookup that was waiting for that
    /// page must end, or it holds the tab's web view and one of the few lookups allowed at a time.
    func testLeavingAPageWhileItsIconLoadsEndsTheLookup() async throws {
        let session = session(); defer { session.shutdown() }
        session.siteIcons.allowsOtherSite = { $0.host == "localhost" }
        let tab = session.addTab(load: false)
        let detachTab = try mountWebFixture(tab)
        let run = UUID().uuidString
        let url = URL(string: "http://127.0.0.1:18768/favicon-page?cross=1&slow=1&run=\(run)")!
        try await waitForWebFixture(tab, at: url) { tab.navigate(to: url) }
        var ended = false
        let lookup = Task { await session.siteIcons.load(url, isPrivate: false); ended = true }
        defer { lookup.cancel() }
        try await waitForFixtureCondition("the page to ask for the icon", timeout: 7.5) {
            let (data, _) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:18768/favicon-requests?run=\(run)")!)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [Any]).isEmpty == false
        }
        let next = URL(string: "http://127.0.0.1:18768/github-favicon")!
        try await waitForWebFixture(tab, at: next) { tab.navigate(to: next) }
        try await waitForFixtureCondition("the lookup to end", timeout: 8) { ended }
        weak var view: WKWebView? = tab.webView
        detachTab()
        session.closeTab(tab.id)
        try await waitForFixtureCondition("the closed tab's web view to be released", timeout: 8) { view == nil }
    }
    private func requestsForIconOnAnotherSite(_ prepare: (BrowserSession) -> Void) async throws -> [[String: Any]] {
        let session = session(); defer { session.shutdown() }
        prepare(session)
        let tab = try XCTUnwrap(session.selectedTab)
        let run = UUID().uuidString
        let detachTab = try mountWebFixture(tab)
        defer { detachTab() }
        try await load(tab, run: run, crossSite: true)
        await session.siteIcons.load(try XCTUnwrap(tab.url), isPrivate: false)
        let (data, _) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:18768/favicon-requests?run=\(run)")!)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }
    func testLargeEnoughIconIsPreferredToASmallOneListedFirst() async throws {
        let session = session(); defer { session.shutdown() }
        let tab = try XCTUnwrap(session.selectedTab)
        let detach = try mountWebFixture(tab); defer { detach() }
        let run = UUID().uuidString
        let url = URL(string: "http://127.0.0.1:18768/favicon-page?sizes=1&run=\(run)")!
        try await waitForWebFixture(tab, at: url) { tab.navigate(to: url) }
        await session.siteIcons.load(url, isPrivate: false)
        XCTAssertNotNil(session.siteIcons.icon(for: url, isPrivate: false))
        let (data, _) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:18768/favicon-requests?run=\(run)")!)
        let requests = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(requests.compactMap { $0["path"] as? String }, ["/favicon-image.svg"], "The 16-pixel icon is never needed")
    }
    func testSectionsOfOneSiteKeepTheirOwnIcons() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("OrivIconSections-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let session = session(directory: root); defer { session.shutdown() }
        let tab = try XCTUnwrap(session.selectedTab)
        let detach = try mountWebFixture(tab); defer { detach() }
        func visit(_ section: String) async throws -> URL {
            let url = URL(string: "http://127.0.0.1:18768/\(section)/page")!
            try await waitForWebFixture(tab, at: url) { tab.navigate(to: url) }
            await session.siteIcons.load(url, isPrivate: false)
            return url
        }
        let docs = try await visit("icon-docs"), sheets = try await visit("icon-sheets"), same = try await visit("icon-same")
        let icons = session.siteIcons
        let docsIcon = try XCTUnwrap(icons.icon(for: docs, isPrivate: false)), sheetsIcon = try XCTUnwrap(icons.icon(for: sheets, isPrivate: false))
        XCTAssertNotEqual(docsIcon.png, sheetsIcon.png)
        XCTAssertEqual(icons.icon(for: same, isPrivate: false)?.png, docsIcon.png)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).count, 2,
                       "Only a section with its own icon gets its own file")
        let restored = SiteIconStore(directory: root)
        await restored.loadCached(sheets)
        XCTAssertEqual(restored.icon(for: sheets, isPrivate: false)?.png, sheetsIcon.png)
        await restored.loadCached(docs)
        XCTAssertEqual(restored.icon(for: docs, isPrivate: false)?.png, docsIcon.png)
    }
    func testSavedIconOutlivesAWeekButNotMonthsOfDisuse() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("OrivIconAge-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let png = try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Apps/Shared/Resources/Assets.xcassets/OrivMark.imageset/OrivMark.png"))
        let disk = SiteIconDiskCache(directory: root)
        let decoded = await disk.decode(png)
        let icon = try XCTUnwrap(decoded)
        let key = "regular:https://saved.test", source = String(repeating: "a", count: 64)
        await disk.write(icon, key: key, source: source)
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first)
        func age(_ days: Double) throws {
            let date = Date().addingTimeInterval(-days * 86_400)
            try FileManager.default.setAttributes([.creationDate: date, .modificationDate: date], ofItemAtPath: file.path)
        }
        let fresh = await disk.entry(key)
        XCTAssertEqual(fresh?.provenance.covers(source), true)
        XCTAssertEqual(fresh?.provenance.covers("other"), false)
        try age(30)
        let old = await disk.entry(key)
        XCTAssertNotNil(old, "A sleeping tab keeps its icon")
        XCTAssertEqual(old?.provenance.covers(source), false, "The next visit fetches it again")
        let used = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date)
        XCTAssertLessThan(Date().timeIntervalSince(used), 60, "Showing it counts as use")
        try age(91)
        let unused = await disk.entry(key)
        XCTAssertNil(unused)
    }
    func testSiteOwnedSVGUsesAnonymousBrowserIdentityAndPersistsRegularOnly() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("OrivIcons-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let session = session(directory: root); defer { session.shutdown() }
        let tab = try XCTUnwrap(session.selectedTab)
        let run = UUID().uuidString
        tab.webView.customUserAgent = "Oriv-QA-Favicon-UA/1.0"
        let detachTab = try mountWebFixture(tab)
        defer { detachTab() }
        try await load(tab, run: run)
        let cookie = try await tab.webView.evaluateJavaScript("document.cookie") as? String
        XCTAssertTrue(cookie?.contains("oriv-icon=allowed") == true)
        let url = try XCTUnwrap(tab.url)
        async let one: Void = session.siteIcons.load(url, isPrivate: false)
        async let two: Void = session.siteIcons.load(url, isPrivate: false)
        _ = await (one, two)
        XCTAssertEqual(session.siteIcons.revision, 1, "Concurrent loads must publish only one decoded icon")
        let icon = try XCTUnwrap(session.siteIcons.icon(for: url, isPrivate: false))
        XCTAssertLessThanOrEqual(icon.image.width, 64); XCTAssertLessThanOrEqual(icon.image.height, 64)
        let requestsURL = URL(string: "http://127.0.0.1:18768/favicon-requests?run=\(run)")!
        let (data, _) = try await URLSession.shared.data(from: requestsURL)
        let requests = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(requests.compactMap { $0["path"] as? String }, ["/favicon-redirect", "/favicon-image.svg"])
        for request in requests {
            XCTAssertEqual(request["User-Agent"] as? String, tab.webView.customUserAgent)
            for header in ["Cookie", "Authorization", "Referer"] {
                XCTAssertTrue(request[header] is NSNull, "Unexpected \(header) on \(request)")
            }
        }
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(files[0].lastPathComponent.range(of: #"^[0-9a-f]{64}(-[0-9a-f]{64})?\.png$"#, options: .regularExpression)?.lowerBound,
                       files[0].lastPathComponent.startIndex)
        let restored = SiteIconStore(directory: root)
        await restored.load(url, isPrivate: false)
        XCTAssertNotNil(restored.icon(for: url, isPrivate: false), "Disk cache needs no speculative page load")
        let privateTab = session.addTab(isPrivate: true)
        let detachPrivate = try mountWebFixture(privateTab)
        defer { detachPrivate() }
        try await load(privateTab)
        await session.siteIcons.load(url, isPrivate: true)
        XCTAssertNotNil(session.siteIcons.icon(for: url, isPrivate: true))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil), files)
        session.closeTab(privateTab.id)
        XCTAssertNil(session.siteIcons.icon(for: url, isPrivate: true))
        XCTAssertNotNil(session.siteIcons.icon(for: url, isPrivate: false))
        session.clearHistory()
        let deadline = ContinuousClock.now + .seconds(5)
        while FileManager.default.fileExists(atPath: root.path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertNil(session.siteIcons.icon(for: url, isPrivate: false))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }
    func testGitHubStyleHeadUsesAlternatePNGWhenPrimarySVGHasNoPaint() async throws {
        let session = session(); defer { session.shutdown() }
        let tab = try XCTUnwrap(session.selectedTab)
        let detach = try mountWebFixture(tab); defer { detach() }
        let url = URL(string: "http://127.0.0.1:18768/github-favicon")!
        try await waitForWebFixture(tab, at: url) { tab.navigate(to: url) }
        try await waitForFixtureCondition("the GitHub-style alternate icon", timeout: 10) {
            await session.siteIcons.load(url, isPrivate: false)
            return session.siteIcons.icon(for: url, isPrivate: false) != nil
        }
        let icon = try XCTUnwrap(session.siteIcons.icon(for: url, isPrivate: false))
        let fallback = try XCTUnwrap(URL(string: "/github-favicon.png", relativeTo: url)?.absoluteURL)
        let (data, _) = try await URLSession.shared.data(from: fallback)
        let expected = await SiteIconDiskCache(directory: nil).decode(data)
        XCTAssertEqual(icon.png, try XCTUnwrap(expected).png)
    }

    func testIconMissCacheEvictsOldestInsertionAndRenewsExpiredMisses() {
        var misses = SiteIconMissCache()
        let start = Date(timeIntervalSinceReferenceDate: 1)
        misses.record("regular:z-oldest", now: start)
        for index in 1..<SiteIconStore.memoryLimit {
            misses.record("regular:a-\(index)", now: start)
        }
        misses.record("private:new", now: start)
        XCTAssertFalse(misses.contains("regular:z-oldest", now: start))
        XCTAssertTrue(misses.contains("regular:a-1", now: start))
        let expired = start.addingTimeInterval(30)
        XCTAssertFalse(misses.contains("regular:a-1", now: expired))
        misses.record("regular:a-1", now: expired)
        misses.record("regular:new", now: expired)
        XCTAssertTrue(misses.contains("regular:a-1", now: expired))
        XCTAssertFalse(misses.contains("regular:a-2", now: expired))
        XCTAssertFalse(misses.contains("regular:a-2", now: start))
        misses.remove(isPrivate: true)
        XCTAssertFalse(misses.contains("private:new", now: start))
        XCTAssertTrue(misses.contains("regular:new", now: expired))
        misses.remove(isPrivate: false)
        XCTAssertFalse(misses.contains("regular:new", now: expired))
    }

    #if os(macOS)
    func testClosingTabUnregistersAudioHandler() async throws {
        let session = session(); defer { session.shutdown() }
        let tab = try XCTUnwrap(session.selectedTab)
        let detachTab = try mountWebFixture(tab); defer { detachTab() }
        try await load(tab)
        let view = tab.webView
        func hasHandler() async throws -> Bool? {
            try await view.callAsyncJavaScript("return !!window.webkit?.messageHandlers?.tabAudio",
                arguments: [:], in: nil, contentWorld: .page) as? Bool
        }
        let before = try await hasHandler()
        XCTAssertEqual(before, true)
        tab.close()
        let after = try await hasHandler()
        XCTAssertEqual(after, false)
    }
    #endif

    func testRegularDiskAndMemoryCachesRemainBounded() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("OrivIconBounds-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let session = session(); defer { session.shutdown() }
        let tab = try XCTUnwrap(session.selectedTab)
        try await load(tab)
        await session.siteIcons.load(try XCTUnwrap(tab.url), isPrivate: false)
        let icon = try XCTUnwrap(session.siteIcons.icon(for: tab.url, isPrivate: false))
        let disk = SiteIconDiskCache(directory: root)
        for index in 0..<260 { await disk.write(icon, key: "regular:https://host\(index).test") }
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.fileSizeKey])
        XCTAssertLessThanOrEqual(files.count, SiteIconDiskCache.maximumEntries)
        let bytes = try files.reduce(0) { $0 + (try $1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
        XCTAssertLessThanOrEqual(bytes, SiteIconDiskCache.maximumBytes)
        let cache = SiteIconStore(directory: root)
        for index in 130..<260 { await cache.load(URL(string: "https://host\(index).test")!, isPrivate: false) }
        let retained = (130..<260).filter { cache.icon(for: URL(string: "https://host\($0).test")!, isPrivate: false) != nil }.count
        XCTAssertEqual(retained, SiteIconStore.memoryLimit)
        let forgotten = URL(string: "https://host259.test")!
        let retainedSite = URL(string: "https://host258.test")!
        try await cache.forget(XCTUnwrap(BrowserSite(url: forgotten)))
        XCTAssertNil(cache.icon(for: forgotten, isPrivate: false))
        let reopened = SiteIconStore(directory: root)
        await reopened.loadCached(forgotten)
        await reopened.loadCached(retainedSite)
        XCTAssertNil(reopened.icon(for: forgotten, isPrivate: false))
        XCTAssertNotNil(reopened.icon(for: retainedSite, isPrivate: false))
    }
    func testPrivateSessionLeavesNoIconDirectoryAndLazyLookupDoesNotWakeTabs() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("OrivPrivateIcons-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let session = session(directory: root); defer { session.shutdown() }
        let sleepingURL = URL(string: "https://never-loaded.invalid")!
        let sleeping = session.addTab(url: sleepingURL, select: false, load: false)
        await session.siteIcons.load(sleepingURL, isPrivate: false)
        XCTAssertFalse(sleeping.isInstantiated)
        let tab = session.addTab(isPrivate: true)
        let detachTab = try mountWebFixture(tab)
        defer { detachTab() }
        try await load(tab)
        await session.siteIcons.load(try XCTUnwrap(tab.url), isPrivate: true)
        XCTAssertNotNil(session.siteIcons.icon(for: tab.url, isPrivate: true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        XCTAssertTrue(session.history.isEmpty)
        session.closeTab(tab.id)
        XCTAssertNil(session.siteIcons.icon(for: tab.url, isPrivate: true))
    }
    func testIndexedSuggestionsUpdateAndPrivateQueriesSeeOnlyTheirTabs() async throws {
        let session = session(), other = self.session(); defer { session.shutdown(); other.shutdown() }
        let url = URL(string: "https://rank.test/regular")!
        try session.applyContinuity(bookmarks: [Bookmark(title: "Rank bookmark", url: url)],
            history: [HistoryEntry(title: "Rank history", url: URL(string: "https://rank.test/history")!, visitCount: 30)])
        let privateTab = session.addTab(url: URL(string: "https://rank.test/private")!, isPrivate: true, load: false)
        let regular = await session.indexedSuggestions(for: "rank", isPrivate: false)
        XCTAssertEqual(regular.count, 2); XCTAssertFalse(regular.contains { $0.tabID == privateTab.id })
        let privateResults = await session.indexedSuggestions(for: "rank", isPrivate: true)
        XCTAssertEqual(privateResults.map(\.tabID), [privateTab.id])
        let otherResults = await other.indexedSuggestions(for: "rank", isPrivate: false)
        XCTAssertTrue(otherResults.isEmpty)
        session.clearHistory(); session.removeBookmark(session.bookmarks[0].id)
        let erased = await session.indexedSuggestions(for: "rank", isPrivate: false)
        XCTAssertTrue(erased.isEmpty)
    }
    func testIconDiscoveryWaitsForRestorationAndDestinationCoverWithoutCachingAMiss() async throws {
        let session = session(); defer { session.shutdown() }
        let tab = try XCTUnwrap(session.selectedTab)
        tab.webView.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        let presentation = NSObject()
        tab.switchPresentation = presentation
        do {
            let detach = try mountWebFixture(tab)
            defer { detach() }
            try await load(tab)
        }
        let url = try XCTUnwrap(tab.url)
        XCTAssertNil(session.siteIcons.document?(url, false))
        await session.siteIcons.load(url, isPrivate: false)
        XCTAssertNil(session.siteIcons.icon(for: url, isPrivate: false))
        session.addTab(load: false)
        let discarded = await withCheckedContinuation { reply in
            tab.discardBackgroundWebView { reply.resume(returning: $0) }
        }
        XCTAssertTrue(discarded)
        XCTAssertNil(session.siteIcons.document?(url, false))
        session.selectTab(tab.id)
        let detachRestored = try mountWebFixture(tab)
        defer { detachRestored() }
        XCTAssertTrue(tab.isRestoringWebView)
        XCTAssertNil(session.siteIcons.document?(url, false))
        await session.siteIcons.load(url, isPrivate: false)
        XCTAssertNil(session.siteIcons.icon(for: url, isPrivate: false))
        try await waitForFixtureCondition("favicon document restoration", timeout: 7.5) {
            !tab.isRestoringWebView && !tab.isLoading && tab.hasRenderedContent
        }
        XCTAssertNil(session.siteIcons.icon(for: url, isPrivate: false), "Restoration finishing must not discover under the destination cover")
        tab.switchPresentation = nil
        try await waitForFixtureCondition("favicon discovery after the handoff", timeout: 5) {
            session.siteIcons.icon(for: url, isPrivate: false) != nil
        }
    }
}
