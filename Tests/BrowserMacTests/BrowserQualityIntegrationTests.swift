import AppKit
import BrowserCore
import BrowserEngine
import WebKit
import XCTest
@testable import PersonalBrowser

@MainActor final class BrowserQualityIntegrationTests: BackgroundUITestCase {
    private let base = URL(string: "http://127.0.0.1:8768")!
    private func wait(_ message: String, until condition: @MainActor () -> Bool) async throws {
        try await eventually(message, timeout: 20, condition)
    }
    func testSiteRulesPersistByExactOriginAndPrivateRulesNeverPersist() throws {
        let name = "OrivQuality-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = BrowserSettings(defaults: defaults)
        let site = URL(string: "https://example.test:8443/page")!
        var normal = SiteRule(); normal.camera = .block
        settings.setRule(normal, for: site, isPrivate: false)
        var privateRule = SiteRule(); privateRule.microphone = .block
        settings.setRule(privateRule, for: site, isPrivate: true)
        let restored = BrowserSettings(defaults: defaults)
        XCTAssertEqual(restored.rule(for: site, isPrivate: false).camera, .block)
        XCTAssertEqual(restored.rule(for: site, isPrivate: true), SiteRule())
        XCTAssertEqual(restored.rule(for: URL(string: "https://example.test")!, isPrivate: false), SiteRule())
        settings.endPrivateSession()
        XCTAssertEqual(settings.rule(for: site, isPrivate: true), SiteRule())
        defaults.removeObject(forKey: "browser.siteRules")
    }
    func testClosingLastPrivateTabClearsOnlyPrivateSiteRules() {
        let settings = BrowserSettings(defaults: nil)
        let session = BrowserSession(dataStore: .nonPersistent(), settings: settings)
        defer { session.tabs.forEach { $0.close() } }
        let site = URL(string: "https://example.test")!
        var rule = SiteRule(); rule.camera = .block
        settings.setRule(rule, for: site, isPrivate: false)
        let tab = session.addTab(isPrivate: true)
        settings.setRule(rule, for: site, isPrivate: true)
        session.closeTab(tab.id)
        XCTAssertEqual(settings.rule(for: site, isPrivate: true), SiteRule())
        XCTAssertEqual(settings.rule(for: site, isPrivate: false).camera, .block)
    }
    func testPinnedTabsOrderMovementAndBulkCloseProtectPrivacyGroups() throws {
        let session = BrowserSession(dataStore: .nonPersistent(), settings: BrowserSettings(defaults: nil))
        defer { session.tabs.forEach { $0.close() } }
        let a = try XCTUnwrap(session.selectedTab)
        let pinned = session.addTab(); session.togglePinned(pinned.id)
        let b = session.addTab(), c = session.addTab(), privateTab = session.addTab(isPrivate: true)
        session.moveTab(c.id, offset: -1)
        XCTAssertEqual(session.orderedTabs.map(\.id), [pinned.id, a.id, c.id, b.id, privateTab.id])
        session.selectNumberedTab(1); XCTAssertEqual(session.selectedTabID, pinned.id)
        session.selectRelativeTab(1); XCTAssertEqual(session.selectedTabID, a.id)
        session.closeOtherTabs(c.id)
        XCTAssertEqual(Set(session.tabs.map(\.id)), Set([pinned.id, c.id, privateTab.id]))
        XCTAssertFalse(session.snapshot().tabs.contains { $0.id == privateTab.id })
        XCTAssertTrue(session.snapshot().tabs.first { $0.id == pinned.id }?.isPinned == true)
        // A later-created pinned tab is displayed before ordinary tabs. Closing to
        // its right follows that visible order, not its original storage position.
        let lastPinned = session.addTab(); session.togglePinned(lastPinned.id)
        session.closeOtherTabs(lastPinned.id, toRight: true)
        XCTAssertEqual(Set(session.tabs.map(\.id)), Set([pinned.id, lastPinned.id, privateTab.id]))
    }
    func testFreshStartRetainsPinnedTabsAndHistory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SessionFileStore(fileURL: dir.appendingPathComponent("session.json"))
        let pinned = TabRecord(title: "Pinned", url: URL(string: "https://example.test/pinned"), isPinned: true)
        let ordinary = TabRecord(title: "Ordinary", url: URL(string: "https://example.test"))
        try store.save(BrowserSnapshot(tabs: [ordinary, pinned], selectedTabID: ordinary.id, history: [HistoryEntry(title: "History", url: ordinary.url!)]))
        let settings = BrowserSettings(defaults: nil); settings.restoreTabs = false
        let session = BrowserSession(store: store, dataStore: .nonPersistent(), settings: settings)
        defer { session.tabs.forEach { $0.close() } }
        XCTAssertEqual(session.tabs.map(\.id), [pinned.id]); XCTAssertEqual(session.selectedTabID, pinned.id)
        XCTAssertEqual(session.history.count, 1); XCTAssertFalse(session.tabs[0].isInstantiated)
    }
    func testHistoryRangeRemovalDiscardsBackupAndReopenHistory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SessionFileStore(fileURL: dir.appendingPathComponent("session.json"))
        let url = URL(string: "https://example.test")!, now = Date()
        try store.save(BrowserSnapshot(tabs: [TabRecord()], history: [HistoryEntry(title: "New", url: url, visitedAt: now), HistoryEntry(title: "Old", url: url, visitedAt: now.addingTimeInterval(-7200))]))
        let session = BrowserSession(store: store, dataStore: .nonPersistent(), settings: BrowserSettings(defaults: nil))
        defer { session.tabs.forEach { $0.close() } }
        let tab = session.addTab(); session.closeTab(tab.id); XCTAssertTrue(session.canReopenTab)
        session.clearHistory(since: now.addingTimeInterval(-3600))
        XCTAssertEqual(session.history.map(\.title), ["Old"]); XCTAssertFalse(session.canReopenTab)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.backupURL.path))
    }
    func testFindReaderPDFAndArchiveUseActualWebKitPage() async throws {
        let tab = BrowserTab(dataStore: .nonPersistent(), settings: BrowserSettings(defaults: nil))
        defer { tab.close() }
        tab.navigate(to: base.appendingPathComponent("quality"))
        try await wait("Page loaded") { tab.title == "Browser quality fixture" && !tab.isLoading }
        tab.find("Alpha", caseSensitive: true)
        try await wait("Find matched") { tab.findResult != nil }
        XCTAssertEqual(tab.findResult, true)
        tab.clearFind(); tab.find("missing-unique-string", backwards: true)
        try await wait("No match reported") { tab.findResult != nil }
        XCTAssertEqual(tab.findResult, false)
        let capture = try await PageCaptureService.readerText(tab)
        XCTAssertTrue(capture.text.contains("Alpha beta Alpha"))
        let pdf = try await tab.webView.pdf(configuration: WKPDFConfiguration())
        XCTAssertTrue(pdf.starts(with: Data("%PDF".utf8)))
        let archive: Data = try await withCheckedThrowingContinuation { continuation in tab.webView.createWebArchiveData { continuation.resume(with: $0) } }
        let plist = try PropertyListSerialization.propertyList(from: archive, format: nil) as? [String: Any]
        XCTAssertNotNil(plist?["WebMainResource"])
    }
    func testReaderOnPrivatePageDoesNotPersistBrowsingData() async throws {
        let tab = BrowserTab(isPrivate: true, dataStore: .nonPersistent())
        defer { tab.close() }
        tab.navigate(to: base.appendingPathComponent("quality"))
        try await wait("Private fixture loaded") { tab.title == "Browser quality fixture" && !tab.isLoading }
        let local = try await PageCaptureService.readerText(tab)
        XCTAssertTrue(local.text.contains("No personal information"))
        XCTAssertTrue(tab.isPrivate)
        XCTAssertFalse(tab.record.url == nil)
    }
    func testBasicAuthenticationChallengeCompletesWithoutChangingTrustHandling() async throws {
        let tab = BrowserTab(dataStore: .nonPersistent())
        defer { tab.close() }
        var challenged = false
        tab.onAuthentication = { challenge, completion in
            challenged = true
            XCTAssertEqual(challenge.protectionSpace.authenticationMethod, NSURLAuthenticationMethodHTTPBasic)
            completion(.useCredential, URLCredential(user: "test", password: "pass", persistence: .none))
        }
        tab.navigate(to: base.appendingPathComponent("basic-auth"))
        try await wait("Authenticated page loaded") { tab.title == "Authenticated fixture" && !tab.isLoading }
        XCTAssertTrue(challenged); XCTAssertFalse(tab.isSecure)
    }
    func testClearingWebsiteDataUsesOnlyTheChosenDataStore() async throws {
        let first = WKWebsiteDataStore.nonPersistent(), other = WKWebsiteDataStore.nonPersistent()
        let cookie = try XCTUnwrap(HTTPCookie(properties: [.domain: "example.test", .path: "/", .name: "synthetic", .value: "1"]))
        await first.httpCookieStore.setCookie(cookie); await other.httpCookieStore.setCookie(cookie)
        let manager = WebsiteDataManager(store: first)
        await manager.clear(since: .distantPast, cacheOnly: false)
        let cleared = await first.httpCookieStore.allCookies(), retained = await other.httpCookieStore.allCookies()
        XCTAssertTrue(cleared.isEmpty); XCTAssertEqual(retained.count, 1)
    }
    func testDownloadProgressIsPassedOnInStepsAndAlwaysEndsOnTheLastValue() async throws {
        var seen: [DownloadProgressRelay.Progress] = []
        let relay = DownloadProgressRelay(interval: .milliseconds(20)) { seen.append($0) }
        // WebKit reports from its own threads.
        await Task.detached { for received in 1...1_000 { relay.send(.init(received: Int64(received), total: 1_000)) } }.value
        try await eventually("The last progress arrives") { seen.last?.received == 1_000 }
        XCTAssertLessThan(seen.count, 100)
        XCTAssertEqual(seen.map(\.received), seen.map(\.received).sorted())

        // One that comes after the relay went quiet is delivered as well.
        relay.send(.init(received: 1_001, total: 1_001))
        try await eventually("Later progress arrives") { seen.last == .init(received: 1_001, total: 1_001) }
    }

    func testDownloadsCompleteWithQuarantineAndCancelPreservesExistingDestination() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("download.bin")
        let manager = DownloadManager(), view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        manager.chooseDestination = { _ in destination }
        var started: [String] = []
        manager.started = { started.append("\($0.status) \($0.destination?.lastPathComponent ?? "nowhere")") }
        view.startDownload(using: URLRequest(url: base.appendingPathComponent("download"))) { manager.begin($0) }
        try await wait("Download completed") { manager.items.first?.isFinished == true }
        XCTAssertEqual(manager.items.first?.status, "Completed")
        XCTAssertEqual(started, ["Downloading download.bin"], "Said once, when it had a place to go")
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "Personal Browser download verification.\n")
        XCTAssertNotNil(try (destination as NSURL).resourceValues(forKeys: [.quarantinePropertiesKey])[.quarantinePropertiesKey])
        let original = try Data(contentsOf: destination)
        view.startDownload(using: URLRequest(url: base.appendingPathComponent("large-download"))) { manager.begin($0) }
        try await wait("Second download progresses") { manager.items.count == 2 && manager.items.first!.bytesReceived > 65536 }
        let item = try XCTUnwrap(manager.items.first)
        XCTAssertFalse(item.isFinished); manager.cancel(item)
        try await wait("Cancelled") { item.isFinished }
        XCTAssertEqual(try Data(contentsOf: destination), original)
        XCTAssertNil(item.temporaryURL)
    }
    /// Hands over the download `view` starts, once the web view itself has gone.
    private func downloadOutlivingItsView(_ view: () -> WKWebView, close: () -> Void, received: @escaping (WKDownload) -> Void) async throws {
        var arrived = false
        weak var gone: WKWebView?
        autoreleasepool {
            let view = view()
            gone = view
            view.startDownload(using: URLRequest(url: base.appendingPathComponent("download"))) { download in
                XCTAssertNil(download.webView, "The web view had gone before WebKit reported the download")
                received(download)
                arrived = true
            }
            close()
        }
        try await wait("WebKit reports the download") { arrived }
        XCTAssertNil(gone)
    }

    func testAPrivateDownloadStaysPrivateWhenItsTabClosesBeforeItIsReported() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        controller.downloads.chooseDestination = { _ in directory.appendingPathComponent("download.bin") }
        // Another private tab keeps private browsing going. Without one, the download never starts.
        let other = controller.session.addTab(isPrivate: true, load: false)
        let tab = controller.session.addTab(isPrivate: true, load: false)
        try await downloadOutlivingItsView({ tab.webView }, close: { controller.session.closeTab(tab.id) }) { tab.onDownload?($0) }
        let item = try XCTUnwrap(controller.downloads.items.first)
        XCTAssertTrue(item.isPrivate)
        try await wait("The notice appears") { controller.pageNotice != nil }
        XCTAssertEqual(item.name, "browser-test.txt")
        for page in [nil, controller.session.selectedTabID, tab.id] {
            XCTAssertEqual(controller.pageNotice?.message(over: page), OrivStrings.downloadingAFile)
        }
        try await wait("The download ends") { item.isFinished }
        try await downloadOutlivingItsView({ other.webView }, close: { controller.session.closeTab(other.id) }) { other.onDownload?($0) }
        XCTAssertEqual(controller.downloads.items.count, 1, "Private browsing had ended")
    }

    func testADownloadFromAnUnknownPageIsNotNamed() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        controller.downloads.chooseDestination = { _ in directory.appendingPathComponent("download.bin") }
        try await downloadOutlivingItsView({ WKWebView(frame: .zero, configuration: WKWebViewConfiguration()) }, close: {}) {
            controller.downloads.begin($0)
        }
        try await wait("The notice appears") { controller.pageNotice != nil }
        XCTAssertEqual(controller.downloads.items.first?.name, "browser-test.txt")
        XCTAssertEqual(controller.pageNotice?.message(over: nil), OrivStrings.downloadingAFile)
        XCTAssertEqual(controller.pageNotice?.message(over: controller.session.selectedTabID), OrivStrings.downloadingAFile)
    }

    /// The same way in, with everything known: an ordinary download is still named.
    func testAnOrdinaryDownloadIsNamed() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        controller.downloads.chooseDestination = { _ in directory.appendingPathComponent("download.bin") }
        let tab = try XCTUnwrap(controller.session.selectedTab)
        tab.webView.startDownload(using: URLRequest(url: base.appendingPathComponent("download"))) { tab.onDownload?($0) }
        try await wait("The notice appears") { controller.pageNotice != nil }
        XCTAssertEqual(controller.downloads.items.first?.isPrivate, false)
        XCTAssertEqual(controller.pageNotice?.message(over: nil), "Downloading browser-test.txt…")
        XCTAssertNil(controller.session.downloadOrigin, "Known only while the download is handed over")
    }

    func testDownloadPauseAndResumeWithRangeServer() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("resumed.bin")
        let manager = DownloadManager(), view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        manager.chooseDestination = { _ in destination }
        view.startDownload(using: URLRequest(url: base.appendingPathComponent("large-download"))) { manager.begin($0) }
        try await wait("Download progresses") { manager.items.first?.bytesReceived ?? 0 > 65536 }
        manager.autoResumeDelay = { _ in .zero }
        let item = try XCTUnwrap(manager.items.first); manager.pause(item)
        try await wait("Paused") { item.isFinished }
        XCTAssertTrue(item.canResume, item.status)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(item.isPaused, "A download the user paused must stay paused"); XCTAssertNil(item.autoResume)
        manager.resume(item)
        try await wait("Resumed download completed") { item.isFinished && !item.isPaused }
        XCTAssertEqual(item.status, "Completed")
        XCTAssertEqual(try Data(contentsOf: destination), Data(repeating: 81, count: 8 * 1024 * 1024))
    }
    func testDownloadIndicatorFillsThenBrieflyConfirmsOnlySavedFiles() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = DownloadManager(), view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        manager.completionHold = .milliseconds(400)
        manager.chooseDestination = { _ in directory.appendingPathComponent("\(UUID().uuidString).bin") }
        XCTAssertEqual(manager.indicator, .idle)
        var seen = Set<Int>()
        view.startDownload(using: URLRequest(url: base.appendingPathComponent("large-download"))) { manager.begin($0) }
        try await wait("Download saved") {
            if case .downloading(let percent?) = manager.indicator { seen.insert(percent) }
            return manager.items.first?.isFinished == true
        }
        XCTAssertEqual(manager.items.first?.status, "Completed")
        XCTAssertTrue(seen.contains { $0 > 0 && $0 < 100 }, "Progress was reported in between: \(seen.sorted())")
        XCTAssertTrue(seen.allSatisfy { (0...100).contains($0) })
        XCTAssertEqual(manager.indicator, .completed)
        XCTAssertEqual(manager.indicator.accessibilityLabel, "Download complete")
        try await wait("Confirmation ends") { manager.indicator == .idle }

        view.startDownload(using: URLRequest(url: base.appendingPathComponent("large-download"))) { manager.begin($0) }
        try await wait("Second download progresses") { manager.items.count == 2 && manager.items.first!.bytesReceived > 65536 }
        let item = try XCTUnwrap(manager.items.first); manager.cancel(item)
        try await wait("Cancelled") { item.isFinished }
        XCTAssertEqual(manager.indicator, .idle, "A cancelled download shows no checkmark")
        XCTAssertNil(manager.progressPercent)
    }
    func testFailedDownloadResumesThroughAHostAfterItsTabCloses() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("dropped.bin")
        let store = WKWebsiteDataStore.nonPersistent(), configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        let manager = DownloadManager(monitorsNetwork: false), view = WKWebView(frame: .zero, configuration: configuration)
        var hosts: [WKWebsiteDataStore] = []
        manager.chooseDestination = { _ in destination }
        manager.autoResumeDelay = { _ in .seconds(600) }  // Resumed by hand below.
        manager.makeHostWebView = { store in
            hosts.append(store)
            let configuration = WKWebViewConfiguration(); configuration.websiteDataStore = store
            return WKWebView(frame: .zero, configuration: configuration)
        }
        let url = base.appendingPathComponent("drop-resumable-download").appending(queryItems: [URLQueryItem(name: "id", value: UUID().uuidString)])
        view.startDownload(using: URLRequest(url: url)) { manager.begin($0) }
        try await wait("Download started") { !manager.items.isEmpty }
        let item = try XCTUnwrap(manager.items.first)
        try await wait("Download dropped") { item.isFinished }
        XCTAssertTrue(item.isFailed); XCTAssertTrue(item.canResume, item.status); XCTAssertFalse(item.canRetry)
        XCTAssertNotNil(item.autoResume, "A dropped connection schedules an automatic resume")
        item.sourceView = nil  // The tab that started it has closed.
        manager.resume(item)
        try await wait("Resumed download completed") { item.isFinished && !item.isPaused }
        XCTAssertEqual(item.status, "Completed"); XCTAssertFalse(item.isFailed)
        XCTAssertEqual(hosts.count, 1); XCTAssertTrue(hosts.first === store)
        XCTAssertNil(item.host); XCTAssertNil(item.autoResume)
        XCTAssertEqual(try Data(contentsOf: destination), Data(repeating: 68, count: 1024 * 1024))
    }
    func testDroppedDownloadResumesAutomatically() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("auto.bin")
        let manager = DownloadManager(monitorsNetwork: false), view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        var delays: [Int] = []
        manager.chooseDestination = { _ in destination }
        manager.autoResumeDelay = { delays.append($0); return .milliseconds(50) }
        let url = base.appendingPathComponent("drop-resumable-download").appending(queryItems: [URLQueryItem(name: "id", value: UUID().uuidString)])
        view.startDownload(using: URLRequest(url: url)) { manager.begin($0) }
        try await wait("Download started") { !manager.items.isEmpty }
        let item = try XCTUnwrap(manager.items.first)
        try await wait("Completed without any action") { item.status == "Completed" }
        XCTAssertEqual(delays, [1]); XCTAssertFalse(item.isFailed)
        XCTAssertEqual(try Data(contentsOf: destination), Data(repeating: 68, count: 1024 * 1024))
    }
    func testOfflineDownloadWaitsForTheNetworkBeforeResuming() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("offline.bin")
        let manager = DownloadManager(monitorsNetwork: false), view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        manager.chooseDestination = { _ in destination }
        manager.autoResumeDelay = { _ in .zero }
        manager.networkChanged(false)
        let url = base.appendingPathComponent("drop-resumable-download").appending(queryItems: [URLQueryItem(name: "id", value: UUID().uuidString)])
        view.startDownload(using: URLRequest(url: url)) { manager.begin($0) }
        try await wait("Download started") { !manager.items.isEmpty }
        let item = try XCTUnwrap(manager.items.first)
        try await wait("Waiting for the network") { item.isWaitingForNetwork }
        XCTAssertEqual(item.status, "Waiting for a network connection…")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(item.isPaused, "Nothing resumes while offline")
        manager.networkChanged(true)
        try await wait("Resumed once online") { item.status == "Completed" }
        XCTAssertFalse(item.isWaitingForNetwork)
        XCTAssertEqual(try Data(contentsOf: destination), Data(repeating: 68, count: 1024 * 1024))
    }
    func testFailedDownloadWithoutResumeSupportRetriesToTheSameDestination() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("retried.bin")
        let manager = DownloadManager(), view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        var prompts = 0
        manager.chooseDestination = { _ in prompts += 1; return destination }
        manager.makeHostWebView = { store in
            let configuration = WKWebViewConfiguration(); configuration.websiteDataStore = store
            return WKWebView(frame: .zero, configuration: configuration)
        }
        let url = base.appendingPathComponent("drop-download").appending(queryItems: [URLQueryItem(name: "id", value: UUID().uuidString)])
        view.startDownload(using: URLRequest(url: url)) { manager.begin($0) }
        try await wait("Download started") { !manager.items.isEmpty }
        let item = try XCTUnwrap(manager.items.first)
        try await wait("Download dropped") { item.isFinished }
        XCTAssertTrue(item.isFailed); XCTAssertFalse(item.canResume); XCTAssertTrue(item.canRetry, item.status)
        XCTAssertNil(item.temporaryURL)
        item.sourceView = nil
        manager.retry(item)
        try await wait("Retried download completed") { item.isFinished && item.status != "Retrying…" }
        XCTAssertEqual(item.status, "Completed"); XCTAssertFalse(item.isFailed); XCTAssertFalse(item.canRetry)
        XCTAssertEqual(prompts, 1)
        XCTAssertEqual(try Data(contentsOf: destination), Data(repeating: 68, count: 1024 * 1024))
    }
    func testDownloadHostsNeverOutliveAPrivateSession() {
        let regularStore = WKWebsiteDataStore.nonPersistent()
        let session = BrowserSession(dataStore: regularStore, settings: BrowserSettings(defaults: nil))
        defer { session.tabs.forEach { $0.close() } }
        XCTAssertNotNil(session.makeDownloadHost(for: regularStore))
        XCTAssertNil(session.makeDownloadHost(for: .nonPersistent()))
        let privateTab = session.addTab(isPrivate: true)
        let privateStore = privateTab.webView.configuration.websiteDataStore
        XCTAssertTrue(session.makeDownloadHost(for: privateStore)?.configuration.websiteDataStore === privateStore)
        session.closeTab(privateTab.id)
        XCTAssertNil(session.makeDownloadHost(for: privateStore))
    }
    func testAnUnfinishedDownloadKeepsItsPrivateStoreUntilThePrivateSessionEnds() {
        let session = BrowserSession(dataStore: .nonPersistent(), settings: BrowserSettings(defaults: nil))
        defer { session.shutdown() }
        var needed: WKWebsiteDataStore?
        session.downloadNeedsStore = { $0 === needed }
        let source = session.addTab(isPrivate: true), other = session.addTab(isPrivate: true)
        let store = source.webView.configuration.websiteDataStore
        XCTAssertFalse(store === other.webView.configuration.websiteDataStore, "Private tabs don't share storage")
        needed = store
        session.closeTab(source.id)
        XCTAssertTrue(session.makeDownloadHost(for: store)?.configuration.websiteDataStore === store)
        session.releaseDownloadStores()
        XCTAssertNotNil(session.makeDownloadHost(for: store), "Another download ended, not this one")
        session.closeTab(other.id)
        XCTAssertNil(session.makeDownloadHost(for: store), "Its private session is over")

        let second = session.addTab(isPrivate: true), last = session.addTab(isPrivate: true)
        let released = second.webView.configuration.websiteDataStore
        needed = released
        session.closeTab(second.id)
        XCTAssertNotNil(session.makeDownloadHost(for: released))
        needed = nil
        session.releaseDownloadStores()
        XCTAssertNil(session.makeDownloadHost(for: released))
        session.closeTab(last.id)
    }
    private func downloadDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
    func testDownloadRunningAtQuitContinuesAfterRelaunch() async throws {
        let directory = try downloadDirectory(), storage = directory.appendingPathComponent("Downloads")
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("relaunched.bin")
        let store = WKWebsiteDataStore.default(), configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        let first = DownloadManager(monitorsNetwork: false, storageDirectory: storage)
        let view = WKWebView(frame: .zero, configuration: configuration)
        first.chooseDestination = { _ in destination }
        view.startDownload(using: URLRequest(url: base.appendingPathComponent("large-download"))) { first.begin($0) }
        try await wait("Download progresses") { first.items.first?.bytesReceived ?? 0 > 65536 }
        let running = try XCTUnwrap(first.items.first)
        XCTAssertTrue(running.temporaryURL?.path.hasPrefix(storage.path) == true, "Partial files live in the profile")
        await first.suspendForQuit()
        XCTAssertTrue(running.isPaused, running.status); XCTAssertTrue(running.resumeOnLaunch)
        first.shutdown()
        let partial = try XCTUnwrap(running.temporaryURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: partial.path), "Quitting keeps the partial file")
        XCTAssertTrue(FileManager.default.fileExists(atPath: storage.appendingPathComponent("downloads.plist").path))

        let second = DownloadManager(monitorsNetwork: false, storageDirectory: storage)
        second.launchResumeDelay = .milliseconds(50)
        second.makeHostWebView = { store in
            let configuration = WKWebViewConfiguration(); configuration.websiteDataStore = store
            return WKWebView(frame: .zero, configuration: configuration)
        }
        second.restore(dataStore: store)
        let restored = try XCTUnwrap(second.items.first)
        XCTAssertEqual(restored.id, running.id); XCTAssertEqual(restored.name, "quality-download.bin")
        try await wait("Continued by itself") { restored.status == "Completed" }
        XCTAssertEqual(try Data(contentsOf: destination), Data(repeating: 81, count: 8 * 1024 * 1024))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: storage.path), [], "Nothing is left behind")
    }
    func testRestoredDownloadAsksWhereToSaveWhenItsLocationIsGone() async throws {
        let directory = try downloadDirectory(), storage = directory.appendingPathComponent("Downloads")
        defer { try? FileManager.default.removeItem(at: directory) }
        // A destination Oriv can no longer write to, as after the sandbox forgets a chosen location.
        let unavailable = directory.appendingPathComponent("missing/folder/file.bin")
        let chosen = directory.appendingPathComponent("chosen.bin")
        let first = DownloadManager(monitorsNetwork: false, storageDirectory: storage)
        let view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        first.chooseDestination = { _ in unavailable }
        first.autoResumeDelay = { _ in .seconds(600) }
        let url = base.appendingPathComponent("drop-resumable-download").appending(queryItems: [URLQueryItem(name: "id", value: UUID().uuidString)])
        view.startDownload(using: URLRequest(url: url)) { first.begin($0) }
        try await wait("Download dropped") { first.items.first?.isPaused == true }
        first.shutdown()

        let second = DownloadManager(monitorsNetwork: false, storageDirectory: storage)
        second.makeHostWebView = { store in
            let configuration = WKWebViewConfiguration(); configuration.websiteDataStore = store
            return WKWebView(frame: .zero, configuration: configuration)
        }
        second.restore(dataStore: .default())
        let item = try XCTUnwrap(second.items.first)
        XCTAssertTrue(item.canResume, item.status)
        second.resume(item)
        try await wait("Finished but unsaved") { item.needsSaveLocation }
        XCTAssertEqual(item.status, "Downloaded. Choose where to save it.")
        second.removeFinished()
        XCTAssertTrue(second.items.contains { $0 === item }, "Clear Finished keeps a file that still needs saving")
        second.shutdown()

        let third = DownloadManager(monitorsNetwork: false, storageDirectory: storage)
        third.restore(dataStore: .default())
        let waiting = try XCTUnwrap(third.items.first)
        XCTAssertTrue(waiting.needsSaveLocation, "The finished file is still kept after another relaunch")
        third.chooseDestination = { _ in chosen }
        third.chooseSaveLocation(waiting)
        try await wait("Saved") { waiting.status == "Completed" }
        XCTAssertEqual(try Data(contentsOf: chosen), Data(repeating: 68, count: 1024 * 1024))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: storage.path), [])
    }
    func testDownloadThatCannotBeSavedKeepsTheFileAndAsksWithQuarantine() async throws {
        let directory = try downloadDirectory(), storage = directory.appendingPathComponent("Downloads")
        defer { try? FileManager.default.removeItem(at: directory) }
        let unavailable = directory.appendingPathComponent("missing/folder/file.bin")
        let chosen = directory.appendingPathComponent("chosen.bin")
        try Data("older file".utf8).write(to: chosen)  // Saving replaces an existing file.
        let manager = DownloadManager(monitorsNetwork: false, storageDirectory: storage)
        let view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        manager.chooseDestination = { _ in unavailable }
        manager.autoResumeDelay = { _ in .milliseconds(50) }
        let url = base.appendingPathComponent("drop-resumable-download").appending(queryItems: [URLQueryItem(name: "id", value: UUID().uuidString)])
        view.startDownload(using: URLRequest(url: url)) { manager.begin($0) }
        try await wait("Download started") { !manager.items.isEmpty }
        let item = try XCTUnwrap(manager.items.first)
        try await wait("Finished but unsaved") { item.needsSaveLocation }
        XCTAssertEqual(item.status, "Couldn’t save to that folder. Choose where to save it.")
        XCTAssertFalse(item.isFailed)
        manager.chooseDestination = { _ in chosen }
        manager.chooseSaveLocation(item)
        try await wait("Saved") { item.status == "Completed" }
        XCTAssertEqual(try Data(contentsOf: chosen), Data(repeating: 68, count: 1024 * 1024))
        XCTAssertNotNil(try (chosen as NSURL).resourceValues(forKeys: [.quarantinePropertiesKey])[.quarantinePropertiesKey])
        manager.shutdown()
    }
    func testPrivateDownloadsStopAtQuitAndLeftoverPartialFilesAreRemoved() async throws {
        let directory = try downloadDirectory(), storage = directory.appendingPathComponent("Downloads")
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = DownloadManager(monitorsNetwork: false, storageDirectory: storage)
        let configuration = WKWebViewConfiguration(); configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        manager.chooseDestination = { _ in directory.appendingPathComponent("private.bin") }
        view.startDownload(using: URLRequest(url: base.appendingPathComponent("large-download"))) { manager.begin($0) }
        try await wait("Download progresses") { manager.items.first?.bytesReceived ?? 0 > 65536 }
        let item = try XCTUnwrap(manager.items.first)
        XCTAssertTrue(item.isPrivate)
        XCTAssertFalse(item.temporaryURL?.path.hasPrefix(storage.path) == true, "Private partial files stay temporary")
        await manager.suspendForQuit()
        XCTAssertEqual(item.status, "Stopped"); XCTAssertFalse(item.isPaused); XCTAssertNil(item.temporaryURL)
        manager.shutdown()
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.appendingPathComponent("downloads.plist").path))

        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        try Data("orphan".utf8).write(to: storage.appendingPathComponent("oriv-download-orphan"))
        let relaunched = DownloadManager(monitorsNetwork: false, storageDirectory: storage)
        relaunched.restore(dataStore: .default())
        XCTAssertTrue(relaunched.items.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: storage.path), [])
    }
    func testExtremeReportedDownloadSizesDoNotOverflowCombinedProgress() async throws {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        let manager = DownloadManager(monitorsNetwork: false)
        var waiting: [CheckedContinuation<URL?, Never>] = []
        manager.chooseDestination = { _ in await withCheckedContinuation { waiting.append($0) } }
        defer {
            manager.shutdown()
            for reply in waiting { reply.resume(returning: nil) }
        }
        for _ in 0..<2 {
            view.startDownload(using: URLRequest(url: base.appendingPathComponent("download"))) { manager.begin($0) }
        }
        try await wait("Both sizes available") { waiting.count == 2 }
        for item in manager.items {
            item.totalBytes = .max
            item.bytesReceived = .max / 2
        }
        manager.refreshProgress()
        XCTAssertEqual(manager.progressPercent, 50)
    }

    func testTruncatedDownloadListPreservesFilesEvenAtShutdown() throws {
        let directory = try downloadDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let index = directory.appendingPathComponent("downloads.plist")
        let savedDamage = directory.appendingPathComponent("downloads.damaged.plist")
        let partial = directory.appendingPathComponent("oriv-download-partial")
        let damaged = Data("bplist00".utf8)
        try damaged.write(to: index)
        try Data("older".utf8).write(to: savedDamage)
        try Data("keep".utf8).write(to: partial)
        let manager = DownloadManager(monitorsNetwork: false, storageDirectory: directory)
        manager.restore(dataStore: .nonPersistent())
        XCTAssertFalse(FileManager.default.fileExists(atPath: index.path))
        XCTAssertEqual(try Data(contentsOf: savedDamage), damaged)
        let newPartial = directory.appendingPathComponent("oriv-download-new")
        try Data("new".utf8).write(to: newPartial)
        let paused = DownloadItem()
        paused.temporaryURL = newPartial
        paused.isFinished = true
        paused.isPaused = true
        paused.resumeData = Data("resume".utf8)
        manager.items.append(paused)
        manager.shutdown()
        XCTAssertEqual(try Data(contentsOf: partial), Data("keep".utf8))
        let next = DownloadManager(monitorsNetwork: false, storageDirectory: directory)
        next.restore(dataStore: .nonPersistent())
        XCTAssertEqual(next.items.map(\.id), [paused.id])
        XCTAssertEqual(next.items.first?.resumeData, paused.resumeData)
        XCTAssertEqual(try Data(contentsOf: newPartial), Data("new".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
        next.shutdown()
        XCTAssertEqual(try Data(contentsOf: savedDamage), damaged)
    }

    func testFailedMoveOfTruncatedDownloadListKeepsOriginalAndPartials() throws {
        let directory = try downloadDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let index = directory.appendingPathComponent("downloads.plist")
        let partial = directory.appendingPathComponent("oriv-download-partial")
        let damaged = Data("bplist00".utf8)
        try damaged.write(to: index)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("downloads.damaged.plist"), withIntermediateDirectories: false)
        try Data("keep".utf8).write(to: partial)
        let manager = DownloadManager(monitorsNetwork: false, storageDirectory: directory)
        manager.restore(dataStore: .nonPersistent())
        let waiting = DownloadItem()
        waiting.temporaryURL = partial
        waiting.isFinished = true
        waiting.needsSaveLocation = true
        manager.items.append(waiting)
        manager.shutdown()
        XCTAssertTrue(waiting.status.contains("quit"))
        XCTAssertEqual(try Data(contentsOf: index), damaged)
        XCTAssertEqual(try Data(contentsOf: partial), Data("keep".utf8))
    }

    func testDownloadListReadFailureDoesNotMoveOrDeleteIt() throws {
        let directory = try downloadDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let index = directory.appendingPathComponent("downloads.plist")
        try FileManager.default.createDirectory(at: index, withIntermediateDirectories: false)
        let partial = directory.appendingPathComponent("oriv-download-partial")
        try Data("keep".utf8).write(to: partial)
        let manager = DownloadManager(monitorsNetwork: false, storageDirectory: directory)
        manager.restore(dataStore: .nonPersistent())
        manager.shutdown()
        XCTAssertTrue(FileManager.default.fileExists(atPath: index.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("downloads.damaged.plist").path))
        XCTAssertEqual(try Data(contentsOf: partial), Data("keep".utf8))
    }

    func testRepeatedDownloadRestoreKeepsPartialAndUnrelatedFiles() throws {
        let directory = try downloadDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let index = directory.appendingPathComponent("downloads.plist")
        let partial = directory.appendingPathComponent("oriv-download-partial")
        let other = directory.appendingPathComponent("other.txt")
        try Data("keep".utf8).write(to: partial)
        try Data("other".utf8).write(to: other)
        let record = SavedDownload(id: UUID(), name: "example", partial: partial, bytesReceived: 4,
                                   totalBytes: 4, resumeOnLaunch: false)
        try PropertyListEncoder().encode([record]).write(to: index)
        let manager = DownloadManager(monitorsNetwork: false, storageDirectory: directory)
        manager.restore(dataStore: .nonPersistent())
        manager.restore(dataStore: .nonPersistent())
        XCTAssertEqual(manager.items.map(\.id), [record.id])
        XCTAssertEqual(try Data(contentsOf: partial), Data("keep".utf8))
        XCTAssertEqual(try Data(contentsOf: other), Data("other".utf8))
    }

    func testShutdownWhileChoosingDownloadDestinationIgnoresLateAnswer() async throws {
        let directory = try downloadDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = DownloadManager(monitorsNetwork: false)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        var picker: CheckedContinuation<URL?, Never>?
        manager.chooseDestination = { _ in await withCheckedContinuation { picker = $0 } }
        view.startDownload(using: URLRequest(url: base.appendingPathComponent("download"))) { manager.begin($0) }
        try await wait("Choosing a location") { picker != nil }
        let item = try XCTUnwrap(manager.items.first)
        manager.shutdown()
        XCTAssertTrue(item.isFinished)
        XCTAssertNil(item.download)
        picker?.resume(returning: directory.appendingPathComponent("late.bin"))
        await Task.yield()
        XCTAssertNil(item.temporaryURL)
        XCTAssertNil(item.destination)
    }

    func testDownloadFilenameIsBoundedAndCannotEscapeDestination() {
        XCTAssertEqual(DownloadManager.safeFilename("../../test.txt"), "test.txt")
        XCTAssertEqual(DownloadManager.safeFilename("..\\..\\test.txt"), "test.txt")
        XCTAssertEqual(DownloadManager.safeFilename(".."), "Download")
        XCTAssertEqual(DownloadManager.safeFilename("/"), "Download")
        XCTAssertLessThanOrEqual(DownloadManager.safeFilename(String(repeating: "a\u{301}", count: 200)).utf16.count, 255)
        XCTAssertFalse(DownloadManager.safeFilename("bad\nfile.txt").contains("\n"))
        XCTAssertEqual(DownloadManager.safeFilename(String(repeating: "a", count: 500)).count, 200)
    }
}
