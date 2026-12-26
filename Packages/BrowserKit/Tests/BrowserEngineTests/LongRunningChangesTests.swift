#if os(macOS)
import AppKit
@testable import BrowserCore
@testable import BrowserEngine
import WebKit
import XCTest

/// Changes that never pause, such as a page renaming itself every second, and what they cost.
@MainActor final class LongRunningChangesTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LongRunningChangesTests-\(UUID().uuidString)")
    private let clock = ManualClock()
    override func setUp() { _ = NSApplication.shared }
    override func tearDown() { try? FileManager.default.removeItem(at: directory) }

    private func url(_ name: String) -> URL { URL(string: "https://example.test/\(name)")! }
    private func file(_ folder: URL? = nil) -> SessionFileStore {
        SessionFileStore(fileURL: (folder ?? directory).appendingPathComponent("session.json"))
    }
    private func session(_ store: (any BrowserSessionStore)? = nil) -> BrowserSession {
        let session = BrowserSession(store: store, dataStore: .nonPersistent(), adBlocker: AdBlocker(defaults: nil), settings: BrowserSettings(defaults: nil))
        session.saveDelay.timer = clock.timer; session.titleDelay.timer = clock.timer
        return session
    }
    private func sync(_ session: BrowserSession, _ cloud: EchoingTransport, store: (any ContinuityReplicaStore)? = nil) -> BrowserContinuity {
        let sync = BrowserContinuity(root: nil, deviceName: "Test device", transportFactory: { cloud }, replicaStore: store)
        sync.syncDelay.timer = clock.timer; sync.persistenceDelay.timer = clock.timer; sync.retryTimer = clock.timer
        sync.configure(profiles: { [.personal] }, source: { _ in ContinuitySource(session: session, preferences: { [:] }, applyPreferences: { _ in }) }, importProfiles: { _ in })
        return sync
    }
    private func wait(for what: String, _ condition: () -> Bool) async throws {
        let start = ContinuousClock.now
        while !condition() {
            guard start.duration(to: .now) < .seconds(10) else { return XCTFail("Timed out waiting for \(what)") }
            try await Task.sleep(for: .milliseconds(2))
        }
    }
    /// A tab showing a page whose title the test changes.
    private func page(_ session: BrowserSession, _ name: String) -> (tab: BrowserTab, view: TitledWebView) {
        let tab = session.addTab(url: url(name), load: false)
        tab.createWebView = { TitledWebView(frame: .zero, configuration: $0) }
        let view = tab.webView as! TitledWebView
        open(name, in: tab, view)
        return (tab, view)
    }
    private func open(_ name: String, in tab: BrowserTab, _ view: TitledWebView) {
        view.pageURL = url(name); view.pageTitle = nil
        tab.webView(view, didStartProvisionalNavigation: nil)
        tab.webView(view, didCommit: nil)
    }
    private func rename(_ title: String, _ tab: BrowserTab, _ view: TitledWebView) {
        view.pageTitle = title
        tab.refresh(from: view)
    }

    // MARK: Upper limits

    func testChangesThatNeverPauseAreStillSaved() throws {
        let session = session(file()); var saves = 0
        session.onContinuityChange = { saves += 1 }
        defer { session.shutdown() }
        for _ in 0..<2 { session.addTab(url: url("page"), load: false) }
        session.saveNow(); session.flushPersistence()
        saves = 0
        for step in 0..<100 {
            session.selectTab(session.tabs[step % 2].id)
            clock.advance(by: .milliseconds(100))
            session.flushPersistence()
        }
        // Every two seconds in ten.
        XCTAssertGreaterThanOrEqual(saves, 4)
        XCTAssertLessThanOrEqual(saves, 6)
    }

    func testChangesThatNeverPauseStillSync() async throws {
        let session = session(), cloud = EchoingTransport(), sync = sync(session, cloud)
        defer { sync.shutdown(); session.shutdown() }
        sync.setEnabled(true); await sync.syncNow()
        try await wait(for: "the first sync") { !sync.isSyncing && !sync.syncDelay.isWaiting }
        let before = cloud.pushes
        for second in 1...30 {
            session.importBookmarks([Bookmark(title: "Page", url: url("bookmark-\(second)"))])
            clock.advance(by: .seconds(1))
            if second.isMultiple(of: 10) {
                try await wait(for: "sync \(second / 10)") { cloud.pushes == before + second / 10 && !sync.isSyncing }
            }
        }
        XCTAssertEqual(cloud.pushes - before, 3)
    }

    func testChangesThatNeverPauseAreStillJournaledWhileSyncIsOff() async throws {
        let store = BlockingReplicaStore(), session = session(), sync = sync(session, EchoingTransport(), store: store)
        defer { sync.shutdown(); session.shutdown() }
        sync.setEnabled(true); await sync.syncNow(); sync.setEnabled(false)
        let before = store.saves
        for second in 1...30 {
            session.importBookmarks([Bookmark(title: "Page", url: url("bookmark-\(second)"))])
            clock.advance(by: .seconds(1))
        }
        try sync.waitForWrites()
        XCTAssertEqual(store.saves - before, 3)
    }

    // MARK: Titles

    func testATickingTitleIsWrittenInGroups() throws {
        let session = session(file())
        defer { session.shutdown() }
        let (tab, view) = page(session, "ticking")
        session.saveNow(); session.flushPersistence()
        var notices = 0, saves = 0
        session.onContinuitySnapshotChange = { notices += 1 }
        session.onContinuityChange = { saves += 1 }
        let revision = session.historyRevision
        for tick in 1...100 {
            rename("Tick \(tick)", tab, view)
            XCTAssertEqual(tab.title, "Tick \(tick)", "The tab always shows the title at once")
            clock.advance(by: .seconds(1))
            session.flushPersistence()
        }
        print("TITLE_COST changes=100 history=\(session.historyRevision - revision) saves=\(saves) sync_captures=\(notices)")
        XCTAssertLessThanOrEqual(session.historyRevision - revision, 12)
        XCTAssertLessThanOrEqual(saves, 12)
        XCTAssertLessThanOrEqual(notices, 14)
        clock.advance(by: .seconds(10)); session.flushPersistence()
        XCTAssertEqual(try VisitHistoryStore(fileURL: directory.appendingPathComponent("history.sqlite")).page().map(\.title), ["Tick 100"])
        XCTAssertEqual(try file().load().snapshot?.tabs.first { $0.id == tab.id }?.title, "Tick 100")
    }

    func testTheFirstTitleOfAPageIsWrittenAtOnce() throws {
        let session = session(file())
        defer { session.shutdown() }
        let (tab, view) = page(session, "article")
        for name in ["article", "next"] {
            if name == "next" { open(name, in: tab, view) }
            let revision = session.historyRevision
            rename("Title of \(name)", tab, view)
            XCTAssertEqual(session.historyRevision, revision + 1)
            XCTAssertTrue(session.saveDelay.isWaiting)
            XCTAssertFalse(session.titleDelay.isWaiting)
        }
    }

    func testTheLastTitleReachesHistoryHoweverThePageIsLeft() throws {
        let leaving: [(String, (BrowserSession, BrowserTab, TitledWebView) -> Void)] = [
            ("navigation", { session, tab, view in self.open("elsewhere", in: tab, view) }),
            ("close", { session, tab, _ in session.closeTab(tab.id); self.clock.advance(by: .milliseconds(350)) }),
            ("profile switch", { session, _, _ in session.setProfileActive(false) }),
            ("quit", { session, _, _ in session.shutdown() }),
            ("waiting", { _, _, _ in self.clock.advance(by: .seconds(5)) }),
        ]
        for (name, leave) in leaving {
            let folder = directory.appendingPathComponent(name)
            let session = session(file(folder))
            let (tab, view) = page(session, "page")
            for title in ["First", "Second", "Last"] { rename(title, tab, view) }
            let reader = try VisitHistoryStore(fileURL: folder.appendingPathComponent("history.sqlite"))
            XCTAssertEqual(try reader.page(search: "example.test/page").map(\.title), ["First"], name)
            leave(session, tab, view)
            XCTAssertEqual(try reader.page(search: "example.test/page").map(\.title), ["Last"], name)
            session.shutdown()
        }
    }

    func testReadingHistoryShowsTheLastTitleWithoutAnnouncingAChange() async throws {
        let session = session(file())
        defer { session.shutdown() }
        let (tab, view) = page(session, "page")
        for title in ["First", "Second", "Last"] { rename(title, tab, view) }
        let revision = session.historyRevision
        XCTAssertEqual(session.historyPage(search: "last").map(\.title), ["Last"])
        XCTAssertEqual(session.recentHistory(excluding: []).map(\.title), ["Last"])
        XCTAssertEqual(session.historyRevision, revision, "Lists read history while drawing, which must not redraw them")
        rename("Newest", tab, view)
        let frequent = await session.frequentHistory(excluding: [], isPrivate: false)
        XCTAssertEqual(frequent.map(\.title), ["Newest"])
        rename("Suggested", tab, view)
        let suggested = await session.indexedSuggestions(for: "suggested", isPrivate: false)
        XCTAssertEqual(suggested.first?.title, "Suggested")
        XCTAssertEqual(session.historyRevision, revision)
        clock.advance(by: .seconds(5))
        XCTAssertEqual(session.historyRevision, revision + 1, "Everything else hears once the titles settle")
    }

    func testAWaitingTitleSurvivesASyncAndNeverReturnsADeletedVisit() async throws {
        let session = session(), cloud = EchoingTransport(), sync = sync(session, cloud)
        defer { sync.shutdown(); session.shutdown() }
        let (tab, view) = page(session, "page")
        rename("First", tab, view)
        sync.setEnabled(true); await sync.syncNow()
        let visit = try XCTUnwrap(session.history.first)
        rename("Second", tab, view)
        XCTAssertEqual(session.history.first?.title, "Second")
        // Another device's visit arrives while sync still knows the older title.
        let other = HistoryEntry(title: "Other", url: url("other"), visitedAt: .now.addingTimeInterval(-60))
        let key = ContinuityRecord.historyKey(BrowserProfile.personalID, other.id)
        cloud.receive(ContinuityRecord(id: key, counter: 5_000, writer: UUID(), payload: .history(BrowserProfile.personalID, other)))
        await sync.syncNow()
        XCTAssertEqual(session.history.count, 2)
        session.saveNow(); await sync.syncNow()
        XCTAssertEqual(session.history.first { $0.id == visit.id }?.title, "Second")
        XCTAssertEqual(sync.state.history(for: BrowserProfile.personalID).first { $0.id == visit.id }?.title, "Second")

        rename("Third", tab, view)
        session.removeHistory(visit.id)
        clock.advance(by: .seconds(10)); await sync.syncNow()
        XCTAssertEqual(session.history.map(\.id), [other.id])
        XCTAssertNil(sync.state.records[ContinuityRecord.historyKey(BrowserProfile.personalID, visit.id)]?.payload)
    }

    /// Random use of several tabs, checked after every step against what history should hold.
    func testRandomBrowsingKeepsHistoryAndTitlesRight() throws {
        let seed = UInt64(20_261_226)
        var random = SeededNumbers(state: seed)
        let session = session(file())
        defer { session.shutdown() }
        var expected: [UUID: String] = [:], current: [UUID: (visit: UUID, url: URL)] = [:]
        for step in 0..<700 {
            let tab = session.tabs.randomElement(using: &random)!
            switch Int.random(in: 0..<100, using: &random) {
            case 0..<12 where session.tabs.count < 12: session.addTab(url: url("new"), select: Bool.random(using: &random), load: false)
            case 12..<20 where session.tabs.count > 1: session.closeTab(tab.id); current[tab.id] = nil
            case 20..<28: session.selectTab(tab.id)
            case 28..<45:
                let entry = HistoryEntry(title: "Loading", url: url("\(Int.random(in: 0..<40, using: &random))"))
                tab.recordHistoryVisit?(entry, Bool.random(using: &random))
                expected[entry.id] = entry.title; current[tab.id] = (entry.id, entry.url)
            case 45..<80:
                guard let page = current[tab.id] else { break }
                tab.correctHistoryTitle?(page.visit, page.url, "Title \(step)")
                if expected[page.visit] != nil { expected[page.visit] = "Title \(step)" }
            case 80..<84: if let id = expected.keys.sorted(by: { $0.uuidString < $1.uuidString }).randomElement(using: &random) { session.removeHistory(id); expected[id] = nil }
            case 84: session.clearHistory(); expected = [:]
            case 85..<88: session.setProfileActive(!session.isProfileActive)
            default: clock.advance(by: .milliseconds(Int.random(in: 100...4_000, using: &random)))
            }
            let history = Dictionary(session.history.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
            XCTAssertEqual(history, expected, "seed \(seed), step \(step)")
            XCTAssertTrue(session.tabs.contains { $0.id == session.selectedTabID }, "seed \(seed), step \(step)")
            if history != expected { return }
        }
        clock.advance(by: .seconds(10)); session.flushPersistence()
        let saved = try VisitHistoryStore(fileURL: directory.appendingPathComponent("history.sqlite")).page(limit: 1_000)
        XCTAssertEqual(Dictionary(saved.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first }), expected)
        XCTAssertEqual(try file().load().snapshot?.tabs.map(\.id), session.tabs.map(\.id))
    }

    // MARK: Sync writes

    func testSendingChangesWaitsForTheDiskWithoutHoldingUpTheApp() async throws {
        let store = BlockingReplicaStore(), session = session(), cloud = EchoingTransport(), sync = sync(session, cloud, store: store)
        defer { store.release(); sync.shutdown(); session.shutdown() }
        sync.setEnabled(true); await sync.syncNow()
        for number in 0..<2 {
            session.importBookmarks([Bookmark(title: "Page", url: url("first-\(number)"))]); await sync.syncNow()
        }
        try sync.waitForWrites()
        let pushes = cloud.pushes, saves = store.saves
        // If the main actor does wait, this fails instead of hanging.
        store.whenHeld = { [store] in Thread.sleep(forTimeInterval: 5); store.release() }
        store.block()
        session.importBookmarks([Bookmark(title: "Page", url: url("sent"))])
        let cycle = Task { await sync.syncNow() }
        try await wait(for: "the write to begin") { store.isHeld }
        // The main actor is here, so it isn't waiting, and iCloud has nothing the disk hasn't.
        XCTAssertTrue(sync.isSyncing)
        XCTAssertEqual(cloud.pushes, pushes)
        session.importBookmarks([Bookmark(title: "Page", url: url("meanwhile"))])
        store.release()
        await cycle.value
        XCTAssertEqual(cloud.pushes, pushes + 1)
        XCTAssertTrue(sync.accountVerified)
        try sync.waitForWrites()
        XCTAssertEqual(store.saves - saves, 1)
        XCTAssertTrue(try XCTUnwrap(store.load()).bookmarks(for: BrowserProfile.personalID).contains { $0.url == url("sent") })
        await sync.syncNow()
        XCTAssertTrue(sync.state.dirtyKeys.isEmpty)
    }

    func testReceivedChangesAreOnDiskBeforeAndMarkedDoneAfterTheyReachTheSession() async throws {
        let store = BlockingReplicaStore(), session = session(), cloud = EchoingTransport(), sync = sync(session, cloud, store: store)
        defer { store.release(); sync.shutdown(); session.shutdown() }
        sync.setEnabled(true); await sync.syncNow(); await sync.syncNow()
        try sync.waitForWrites()
        let received = Bookmark(title: "Received", url: url("received"))
        cloud.receive(ContinuityRecord(id: ContinuityRecord.bookmarkKey(BrowserProfile.personalID, received.id), counter: 5_000, writer: UUID(),
                                       payload: .bookmark(BrowserProfile.personalID, received)))
        let saves = store.saves
        store.block()
        let main = MainTurn()
        // While the write is held up, nothing else may run on the main actor.
        store.whenHeld = { [store] in
            DispatchQueue.main.async { main.ran() }
            Thread.sleep(forTimeInterval: 0.2)
            XCTAssertFalse(main.hasRun, "The main actor went on before the received changes were on disk")
            store.release()
        }
        await sync.syncNow()
        XCTAssertEqual(session.bookmarks, [received])
        let written = store.log.dropFirst(saves).prefix(2)
        XCTAssertEqual(written.map(\.pendingApplication), [true, false])
        XCTAssertEqual(written.map { $0.bookmarks(for: BrowserProfile.personalID) }, [[received], [received]])
        XCTAssertFalse(try XCTUnwrap(store.load()).pendingApplication)
    }

    func testAnotherDevicesTabsDoNotHoldUpTheApp() async throws {
        let store = BlockingReplicaStore(), session = session(), cloud = EchoingTransport(), sync = sync(session, cloud, store: store)
        defer { store.release(); sync.shutdown(); session.shutdown() }
        sync.setEnabled(true); await sync.syncNow(); await sync.syncNow()
        try sync.waitForWrites()
        let device = UUID(), tab = TabRecord(title: "Elsewhere", url: url("elsewhere"))
        cloud.receive(ContinuityRecord(id: ContinuityRecord.tabKey(BrowserProfile.personalID, device, tab.id), counter: 5_000, writer: device,
                                       payload: .tab(BrowserProfile.personalID, device: device, tab: tab, position: 0)))
        store.whenHeld = { [store] in Thread.sleep(forTimeInterval: 5); store.release() }
        store.block()
        let cycle = Task { await sync.syncNow() }
        try await wait(for: "the write to begin") { store.isHeld }
        store.release()
        await cycle.value
        XCTAssertEqual(sync.state.tabs(for: BrowserProfile.personalID, device: device).map(\.id), [tab.id])
        XCTAssertEqual(try XCTUnwrap(store.load()).tabs(for: BrowserProfile.personalID, device: device).map(\.id), [tab.id])
    }

    func testACrashThatLosesASentWriteLosesNoChanges() async throws {
        for uploaded in [true, false] {
            let folder = directory.appendingPathComponent("uploaded-\(uploaded)")
            let store = BlockingReplicaStore(), cloud = EchoingTransport()
            let session = session(file(folder)), first = sync(session, cloud, store: store)
            let kept = Bookmark(title: "Kept", url: url("kept")), deleted = Bookmark(title: "Deleted", url: url("deleted")), added = Bookmark(title: "Added", url: url("added"))
            session.importBookmarks([kept, deleted])
            first.setEnabled(true)
            for _ in 0..<3 { await first.syncNow() }
            first.flushPersistence()
            let old = try XCTUnwrap(store.load())
            XCTAssertFalse(old.pendingApplication)
            cloud.failPush = !uploaded
            session.importBookmarks([added]); session.removeBookmark(deleted.id)
            await first.syncNow(); session.flushPersistence()
            // Relaunch with the session as saved and the replica from before the last write.
            let relaunched = self.session(file(folder)), stale = BlockingReplicaStore()
            try stale.save(old)
            let second = sync(relaunched, cloud.relaunched(), store: stale)
            await second.syncNow(); await second.syncNow()
            XCTAssertEqual(Set(relaunched.bookmarks.map(\.url)), [kept.url, added.url], "uploaded: \(uploaded)")
            XCTAssertEqual(Set(second.state.bookmarks(for: BrowserProfile.personalID).map(\.url)), [kept.url, added.url], "uploaded: \(uploaded)")
            second.shutdown(); relaunched.shutdown(); first.shutdown(); session.shutdown()
        }
    }

    func testAFailedWriteOfSentChangesIsReported() async throws {
        let store = BlockingReplicaStore(), session = session(), cloud = EchoingTransport(), sync = sync(session, cloud, store: store)
        defer { store.fails = false; sync.shutdown(); session.shutdown() }
        sync.setEnabled(true); await sync.syncNow()
        for number in 0..<2 { session.importBookmarks([Bookmark(title: "Page", url: url("\(number)"))]); await sync.syncNow() }
        try sync.waitForWrites()
        store.fails = true
        session.importBookmarks([Bookmark(title: "Page", url: url("sent"))]); await sync.syncNow()
        try await wait(for: "the error") { !sync.accountVerified }
        XCTAssertEqual(sync.status, CocoaError(.fileWriteOutOfSpace).localizedDescription)
    }

    func testARefusedUploadIsNotRetriedEveryTwoSeconds() async throws {
        let session = session(), cloud = EchoingTransport(), sync = sync(session, cloud)
        defer { sync.shutdown(); session.shutdown() }
        sync.setEnabled(true); await sync.syncNow(); await sync.syncNow()
        cloud.failPush = true
        session.importBookmarks([Bookmark(title: "Page", url: url("refused"))]); await sync.syncNow()
        let before = cloud.pushes
        // Ten minutes, two seconds at a time, with nothing else happening.
        for _ in 0..<300 {
            clock.advance(by: .seconds(2))
            for _ in 0..<20 { await Task.yield() }
            try await wait(for: "the sync") { !sync.isSyncing }
        }
        print("REFUSED_UPLOAD retries_in_ten_minutes=\(cloud.pushes - before)")
        XCTAssertLessThanOrEqual(cloud.pushes - before, 9)
        XCTAssertGreaterThanOrEqual(cloud.pushes - before, 6)
        cloud.failPush = false
        clock.advance(by: .seconds(300))
        try await wait(for: "the upload") { sync.state.dirtyKeys.isEmpty }
    }

    // MARK: Restored tabs

    #if DEBUG
    func testRestoredTabsSetUpTheirPagesWhenFirstNeeded() throws {
        let store = SessionFileStore(fileURL: directory.appendingPathComponent("session.json"))
        let records = (0..<100).map { TabRecord(title: "Tab \($0)", url: url("\($0)")) }
        try store.save(BrowserSnapshot(tabs: records, selectedTabID: records[0].id))
        let before = BrowserTab.configurationCount
        let session = session(store)
        defer { session.shutdown() }
        XCTAssertEqual(session.tabs.count, 100)
        let restored = BrowserTab.configurationCount - before
        for tab in session.tabs { XCTAssertTrue(tab.websiteDataStore === session.regularWebsiteDataStore) }
        _ = session.tabs[0].webView
        print("RESTORED_CONFIGURATIONS launch=\(restored) after_first_page=\(BrowserTab.configurationCount - before)")
        XCTAssertEqual(restored, 0)
        XCTAssertEqual(BrowserTab.configurationCount - before, 1)
        session.closeTab(session.tabs[50].id)
        XCTAssertEqual(BrowserTab.configurationCount - before, 1, "Closing a tab that never loaded sets nothing up")
    }
    #endif

    func testAPageSetUpLateHasTheSamePolicies() throws {
        for isPrivate in [false, true] {
            let dataStore = WKWebsiteDataStore.default()
            // The other way in: WebKit's own configuration for a page's new window is set up at once.
            let supplied = BrowserTab(isPrivate: isPrivate, configuration: WKWebViewConfiguration(), dataStore: dataStore)
            let late = BrowserTab(record: TabRecord(title: "Page", url: url("page")), isPrivate: isPrivate, dataStore: dataStore)
            defer { supplied.close(); late.close() }
            let store = try XCTUnwrap(late.websiteDataStore)
            XCTAssertEqual(store.isPersistent, !isPrivate, "A private tab never gets a persistent store")
            let expected = supplied.webView.configuration, actual = late.webView.configuration
            XCTAssertTrue(late.websiteDataStore === store)
            XCTAssertEqual(actual.websiteDataStore.isPersistent, !isPrivate)
            func scripts(_ configuration: WKWebViewConfiguration) -> [String] {
                // Every tab has a random audio channel of its own.
                configuration.userContentController.userScripts.map {
                    "\($0.injectionTime.rawValue) \($0.isForMainFrameOnly) \($0.source.replacing(/[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}/, with: "ID"))"
                }
            }
            XCTAssertFalse(scripts(actual).isEmpty)
            XCTAssertEqual(scripts(actual), scripts(expected))
            XCTAssertEqual(actual.preferences.isFraudulentWebsiteWarningEnabled, true)
            XCTAssertEqual(actual.preferences.javaScriptCanOpenWindowsAutomatically, false)
            XCTAssertEqual(actual.preferences.inactiveSchedulingPolicy, expected.preferences.inactiveSchedulingPolicy)
            XCTAssertEqual(actual.applicationNameForUserAgent, expected.applicationNameForUserAgent)
            XCTAssertEqual(actual.mediaTypesRequiringUserActionForPlayback, expected.mediaTypesRequiringUserActionForPlayback)
        }
        let closed = BrowserTab(record: TabRecord(title: "Page", url: url("page")), dataStore: .nonPersistent())
        #if DEBUG
        let before = BrowserTab.configurationCount
        #endif
        closed.close(); _ = closed.webView
        XCTAssertNil(closed.websiteDataStore)
        #if DEBUG
        XCTAssertEqual(BrowserTab.configurationCount, before, "A closed tab can't be set up again")
        #endif
    }
}

/// Runs delayed work when the test moves time on.
@MainActor final class ManualClock {
    private var now = ContinuousClock.now
    private var waiting: [(id: Int, due: ContinuousClock.Instant, action: @MainActor () -> Void)] = []
    private var lastID = 0
    var timer: DelayTimer {
        DelayTimer(now: { self.now }, after: { duration, action in
            self.lastID += 1
            let id = self.lastID
            self.waiting.append((id, self.now.advanced(by: duration), action))
            return { self.waiting.removeAll { $0.id == id } }
        })
    }
    func advance(by duration: Duration) {
        let end = now.advanced(by: duration)
        while let next = waiting.filter({ $0.due <= end }).min(by: { $0.due < $1.due }) {
            waiting.removeAll { $0.id == next.id }
            now = max(now, next.due)
            next.action()
        }
        now = end
    }
}

struct SeededNumbers: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

@MainActor private final class TitledWebView: WKWebView {
    var pageURL: URL?, pageTitle: String?
    override var url: URL? { pageURL }
    override var title: String? { pageTitle }
    override var isLoading: Bool { false }
    override func load(_ request: URLRequest) -> WKNavigation? { nil }
}

/// Like iCloud, returns everything changed since the last fetch, including this device's own uploads.
@MainActor private final class EchoingTransport: ContinuityTransport {
    private var records: [String: ContinuityRecord] = [:], unread: Set<String> = []
    private(set) var pushes = 0
    var failPush = false
    func receive(_ record: ContinuityRecord) { records[record.id] = record; unread.insert(record.id) }
    /// The same iCloud data seen by a new process, which starts without a change token.
    func relaunched() -> EchoingTransport {
        let next = EchoingTransport()
        next.records = records; next.unread = Set(records.keys)
        return next
    }
    func watchAccountChanges(_ handler: @escaping @MainActor () -> Void) {}
    func accountIdentifier() async throws -> String { "synthetic-account" }
    func fetch(allowZoneCreation: Bool) async throws -> [ContinuityRecord] {
        defer { unread = [] }
        return unread.compactMap { records[$0] }
    }
    func push(_ values: [ContinuityRecord]) async throws -> [ContinuityRecord] {
        pushes += 1
        if failPush { throw URLError(.networkConnectionLost) }
        for value in values { receive(value) }
        return []
    }
}

/// Keeps the replica in memory and can hold a write up, as a slow disk would.
private final class BlockingReplicaStore: ContinuityReplicaStore, @unchecked Sendable {
    private let condition = NSCondition()
    private var state: ContinuityReplica?
    private var written: [ContinuityReplica] = [], blocked = false, held = false, failing = false
    private var action: (@Sendable () -> Void)?
    var saves: Int { condition.withLock { written.count } }
    var log: [ContinuityReplica] { condition.withLock { written } }
    var isHeld: Bool { condition.withLock { held } }
    var fails: Bool { get { condition.withLock { failing } } set { condition.withLock { failing = newValue } } }
    /// Runs away from the main thread once a write is held up.
    var whenHeld: (@Sendable () -> Void)? { get { condition.withLock { action } } set { condition.withLock { action = newValue } } }
    func block() { condition.withLock { blocked = true } }
    func release() { condition.withLock { blocked = false; condition.broadcast() } }
    func load() throws -> ContinuityReplica? { condition.withLock { state } }
    func save(_ value: ContinuityReplica) throws {
        condition.lock(); defer { condition.unlock() }
        if failing { throw CocoaError(.fileWriteOutOfSpace) }
        held = blocked
        if blocked, let action { DispatchQueue.global(qos: .userInitiated).async(execute: action) }
        while blocked { condition.wait() }
        held = false; state = value; written.append(value)
    }
}

private final class MainTurn: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var hasRun: Bool { lock.withLock { value } }
    func ran() { lock.withLock { value = true } }
}
#endif
