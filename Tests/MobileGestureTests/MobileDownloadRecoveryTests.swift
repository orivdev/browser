import XCTest
import BrowserCore
import BrowserEngine
import WebKit
@testable import OrivMobile

/// Puts a blank page on screen, as the page a download comes from would be. Without one, WebKit's networking gets
/// next to no time on a busy machine. Returns what takes it away again.
@MainActor func keepWebKitAwake() throws -> () -> Void {
    let host = UIViewController(), page = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
    host.view.addSubview(page)
    page.loadHTMLString("", baseURL: nil)
    return try mountFixtureController(host)
}

/// Resume, retry and automatic resume of iPhone downloads, against the local fixture server.
@MainActor final class MobileDownloadRecoveryTests: XCTestCase {
    private let base = URL(string: "http://127.0.0.1:8768")!
    private var staging: URL!
    private var letSleep: (() -> Void)?
    override func setUp() async throws {
        staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        letSleep = try keepWebKitAwake()
    }
    override func tearDown() async throws { letSleep?(); letSleep = nil; try? FileManager.default.removeItem(at: staging) }
    private func dropping(resumable: Bool, slow: Bool = false) -> URL {
        base.appendingPathComponent(resumable ? "drop-resumable-download" : "drop-download")
            .appending(queryItems: [URLQueryItem(name: "id", value: UUID().uuidString)] + (slow ? [URLQueryItem(name: "slow", value: "1")] : []))
    }
    private func manager() -> MobileDownloads {
        let downloads = MobileDownloads(stagingDirectory: staging)
        downloads.makeHostWebView = { store in
            let configuration = WKWebViewConfiguration(); configuration.websiteDataStore = store
            return WKWebView(frame: .zero, configuration: configuration)
        }
        return downloads
    }
    private func start(_ url: URL, in downloads: MobileDownloads, from view: WKWebView) async throws -> UUID {
        view.startDownload(using: URLRequest(url: url)) { downloads.begin($0) }
        try await waitForFixtureCondition("Download started", timeout: 20) { !downloads.entries.isEmpty }
        return downloads.entries[0].id
    }
    private func entry(_ downloads: MobileDownloads, _ id: UUID) -> MobileDownloads.Entry? { downloads.entries.first { $0.id == id } }
    private let ready = "Ready to save to Files or share"
    /// Waits for an entry state, reporting the statuses it went through if it never arrives.
    private func wait(_ description: String, _ downloads: MobileDownloads, _ id: UUID,
                      file: StaticString = #filePath, line: UInt = #line,
                      until predicate: @escaping (MobileDownloads.Entry) -> Bool) async throws {
        var trail: [String] = []
        do {
            try await waitForFixtureCondition(description, timeout: 20, file: file, line: line) {
                guard let entry = self.entry(downloads, id) else { return false }
                let step = "\(entry.status) (\(entry.bytesReceived) B)"
                if trail.last != step { trail.append(step) }
                return predicate(entry)
            }
        } catch {
            XCTFail("\(description): \(trail.joined(separator: " → "))", file: file, line: line); throw error
        }
    }

    func testDroppedDownloadResumesAutomatically() async throws {
        let downloads = manager(), view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        var attempts: [Int] = []
        downloads.autoResumeDelay = { attempts.append($0); return .milliseconds(50) }
        let id = try await start(dropping(resumable: true), in: downloads, from: view)
        try await wait("Completed without any action", downloads, id) { $0.status == self.ready }
        XCTAssertEqual(attempts, [1])
        let file = try XCTUnwrap(entry(downloads, id)?.url)
        XCTAssertEqual(try Data(contentsOf: file), Data(repeating: 68, count: 1024 * 1024))
    }
    func testInterruptedDownloadResumesInTheForegroundAndAfterItsTabCloses() async throws {
        let downloads = manager()
        var view: WKWebView? = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        downloads.autoResumeDelay = { _ in .seconds(600) }
        let id = try await start(dropping(resumable: true), in: downloads, from: try XCTUnwrap(view))
        try await wait("Download dropped", downloads, id) { $0.canResume == true }
        XCTAssertEqual(downloads.activeCount, 0)
        view = nil  // The tab that started it has closed.
        downloads.resumeInterrupted()
        try await wait("Resumed on returning to the foreground", downloads, id) { $0.status == self.ready }
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(entry(downloads, id)?.url)), Data(repeating: 68, count: 1024 * 1024))
    }
    func testAPrivateDownloadGoesOnAfterItsTabClosesUntilPrivateBrowsingEnds() async throws {
        let c = MobileController(forceEphemeral: true); defer { c.shutdown() }
        let s = c.session
        c.downloads.autoResumeDelay = { _ in .seconds(600) }
        let other = s.addTab(isPrivate: true, load: false)
        func drop() async throws -> UUID {
            let tab = s.addTab(isPrivate: true, load: false), count = c.downloads.entries.count
            tab.webView.startDownload(using: URLRequest(url: dropping(resumable: true))) { [weak tab] in tab?.onDownload?($0) }
            try await waitForFixtureCondition("Download started", timeout: 20) { c.downloads.entries.count > count }
            let id = c.downloads.entries[0].id
            try await wait("Download dropped", c.downloads, id) { $0.canResume }
            weak let view = tab.webView
            s.closeTab(tab.id)
            try await waitForFixtureCondition("Its page is gone", timeout: 10) { view == nil }
            XCTAssertTrue(FileManager.default.fileExists(atPath: partial(id).path))
            return id
        }
        let first = try await drop()
        c.downloads.resume(first)
        try await wait("Resumed without its tab", c.downloads, first) { $0.status == self.ready }
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(entry(c.downloads, first)?.url)), Data(repeating: 68, count: 1024 * 1024))

        let second = try await drop()
        s.closeTab(other.id)
        c.downloads.resume(second)
        XCTAssertEqual(entry(c.downloads, second)?.status, "Can’t resume after its private tabs closed")
        XCTAssertEqual(entry(c.downloads, second)?.canResume, false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial(second).path))
    }
    /// A private download cut off in a tab that has closed since. `store` tells what still holds its storage.
    private func orphan(in c: MobileController) async throws -> (id: UUID, store: () -> WKWebsiteDataStore?) {
        let tab = c.session.addTab(isPrivate: true, load: false), count = c.downloads.entries.count
        weak let view = tab.webView
        weak let store = tab.webView.configuration.websiteDataStore
        tab.webView.startDownload(using: URLRequest(url: dropping(resumable: true, slow: true))) { [weak tab] in tab?.onDownload?($0) }
        try await waitForFixtureCondition("Download started", timeout: 20) { c.downloads.entries.count > count }
        let id = c.downloads.entries[0].id
        try await wait("Download dropped", c.downloads, id) { $0.canResume }
        c.session.closeTab(tab.id)
        try await waitForFixtureCondition("Its page is gone", timeout: 10) { view == nil }
        XCTAssertNotNil(store, "Kept to resume")
        XCTAssertTrue(FileManager.default.fileExists(atPath: partial(id).path))
        return (id, { store })
    }
    private func partial(_ id: UUID) -> URL { SessionFactory.downloadStagingDirectory(for: BrowserProfile.personalID).appendingPathComponent(id.uuidString) }
    private func expectGone(_ id: UUID, in c: MobileController, store: () -> WKWebsiteDataStore?) async throws {
        XCTAssertEqual(entry(c.downloads, id)?.status, "Cancelled"); XCTAssertEqual(c.downloads.activeCount, 0)
        XCTAssertEqual(entry(c.downloads, id)?.canResume, false); XCTAssertEqual(entry(c.downloads, id)?.canRetry, false)
        try await eventually("its storage is let go") { store() == nil }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(entry(c.downloads, id)?.status, "Cancelled", "Nothing late brings it back")
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial(id).path))
    }

    func testClosingTheLastPrivateTabStopsADownloadGoingOnWithoutItsTab() async throws {
        let c = MobileController(forceEphemeral: true); defer { c.shutdown() }
        c.downloads.autoResumeDelay = { _ in .seconds(600) }
        let whole = UUID()
        c.downloads.entries = [.init(id: whole, name: "whole.bin", url: partial(whole), status: ready, isActive: false)]
        for isRunning in [true, false] {
            let other = c.session.addTab(isPrivate: true, load: false)
            let (id, store) = try await orphan(in: c)
            let received = try XCTUnwrap(entry(c.downloads, id)).bytesReceived
            c.downloads.resume(id)
            if isRunning { try await wait("Going on without its tab", c.downloads, id) { $0.status == "Downloading" && $0.bytesReceived > received } }
            else { XCTAssertEqual(entry(c.downloads, id)?.status, "Resuming…") }
            c.session.closeTab(other.id)
            try await expectGone(id, in: c, store: store)
        }
        XCTAssertEqual(entry(c.downloads, whole)?.status, ready, "A whole file stays, to be saved")
        XCTAssertNotNil(entry(c.downloads, whole)?.url)
    }

    func testClosingTheLastPrivateTabAsksAboutADownloadGoingOnWithoutItsTab() async throws {
        let c = MobileController(forceEphemeral: true); defer { c.shutdown() }
        c.downloads.autoResumeDelay = { _ in .seconds(600) }
        let other = c.session.addTab(isPrivate: true, load: false)
        let (id, store) = try await orphan(in: c)
        c.downloads.resume(id)
        try await wait("Going on without its tab", c.downloads, id) { $0.status == "Downloading" }
        for isConfirmed in [false, true] {
            try await waitForFixtureCondition("no question is open", timeout: 5) { !(MobileWebDelegate.presenter is UIAlertController) }
            c.close([other.id])
            let question = try XCTUnwrap(c.closeConfirmation)
            XCTAssertEqual(question.title, "Close your last private tab?")
            XCTAssertEqual(question.message, "Private downloads that haven’t finished will stop.")
            XCTAssertEqual(c.downloads.activeCount, 1)
            c.resolveTabClose(confirm: isConfirmed)
            question.dismiss(animated: false)
        }
        try await expectGone(id, in: c, store: store)
        c.close([c.session.addTab(isPrivate: true, load: false).id])
        XCTAssertNil(c.closeConfirmation, "Nothing is left to stop")
    }

    /// Two cards swiped away at once: while the first still flies, the second is already the last private tab.
    func testClosingBothPrivateTabsAtOnceStillAsks() async throws {
        let c = MobileController(forceEphemeral: true); defer { c.shutdown() }
        c.downloads.autoResumeDelay = { _ in .seconds(600) }
        let first = c.session.addTab(isPrivate: true, load: false), second = c.session.addTab(isPrivate: true, load: false)
        let (id, _) = try await orphan(in: c)
        c.downloads.resume(id)
        try await wait("Going on without its tab", c.downloads, id) { $0.status == "Downloading" }
        var land: (() -> Void)?
        c.close([first.id], animation: { land = $0 })
        XCTAssertNil(c.closeConfirmation, "Another private tab stays")
        XCTAssertTrue(c.closeNeedsConfirmation([second.id]))
        var isCancelled = false
        c.close([second.id], animation: { $0() }, cancelled: { isCancelled = true })
        let question = try XCTUnwrap(c.closeConfirmation)
        land?()
        c.resolveTabClose(confirm: false)
        question.dismiss(animated: false)
        XCTAssertTrue(isCancelled)
        XCTAssertEqual(c.session.tabs.filter(\.isPrivate).map(\.id), [second.id])
        XCTAssertEqual(c.downloads.activeCount, 1)
        XCTAssertTrue(c.leavingTabs.isEmpty)
    }

    /// Download Linked File hands its download over by itself, and that can be late.
    func testALinkedFileReportedAfterPrivateBrowsingEndedDoesNotStart() async throws {
        let c = MobileController(forceEphemeral: true); defer { c.shutdown() }
        let tab = c.session.addTab(isPrivate: true, load: false), view = tab.webView
        var reported: WKDownload?
        view.startDownload(using: URLRequest(url: dropping(resumable: true))) { reported = $0 }
        c.session.closeTab(tab.id)
        try await waitForFixtureCondition("WebKit reports it", timeout: 20) { reported != nil }
        c.begin(try XCTUnwrap(reported), from: tab)
        XCTAssertTrue(c.downloads.entries.isEmpty)
        XCTAssertFalse(c.downloads.hasPrivateDownloads)
    }

    func testCancellingWhileAResumeStartsLetsItsStorageGo() async throws {
        let c = MobileController(forceEphemeral: true); defer { c.shutdown() }
        c.downloads.autoResumeDelay = { _ in .seconds(600) }
        c.session.addTab(isPrivate: true, load: false)
        for ending in [c.downloads.cancel, { _ in c.shutdown() }] {
            let (id, store) = try await orphan(in: c)
            c.downloads.resume(id)
            XCTAssertEqual(entry(c.downloads, id)?.status, "Resuming…")
            ending(id)
            try await expectGone(id, in: c, store: store)
        }
    }
    func testDownloadWithoutResumeSupportRetries() async throws {
        let downloads = manager(), view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        let id = try await start(dropping(resumable: false), in: downloads, from: view)
        try await wait("Download failed", downloads, id) { $0.canRetry == true }
        XCTAssertFalse(entry(downloads, id)?.canResume ?? true)
        downloads.retry(id)
        try await wait("Retried download completed", downloads, id) { $0.status == self.ready }
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(entry(downloads, id)?.url)), Data(repeating: 68, count: 1024 * 1024))
    }
    func testCancellingAPausedDownloadRemovesItsPartialFile() async throws {
        let downloads = manager(), view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        downloads.autoResumeDelay = { _ in .seconds(600) }
        let id = try await start(dropping(resumable: true), in: downloads, from: view)
        try await wait("Download dropped", downloads, id) { $0.canResume == true }
        XCTAssertTrue(FileManager.default.fileExists(atPath: staging.appendingPathComponent(id.uuidString).path))
        downloads.cancel(id)
        XCTAssertEqual(entry(downloads, id)?.status, "Cancelled"); XCTAssertFalse(entry(downloads, id)?.canResume ?? true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.appendingPathComponent(id.uuidString).path))
    }
}

extension MobileDownloadRecoveryTests {
    @MainActor private final class Changes {
        private(set) var count = 0
        func watch(_ read: @escaping @MainActor () -> Void) {
            withObservationTracking { read() } onChange: {
                Task { @MainActor in self.count += 1; self.watch(read) }
            }
        }
    }
    /// WebKit reports progress hundreds of times a second, and each change redrew the whole browser.
    func testProgressRedrawsTheListAFewTimesASecondAndEndsOnTheLastValue() async throws {
        let downloads = manager(), id = UUID(), total: Int64 = 1_000
        downloads.entries = [.init(id: id, name: "Example", status: "Downloading")]
        let list = Changes(), browser = Changes()
        list.watch { _ = downloads.entries }
        browser.watch { _ = downloads.hasActivity }
        let started = ContinuousClock.now
        let attempt = downloads.beginAttempt(id)
        await Task.detached {
            for received in 1...total {
                downloads.progressed(id, attempt: attempt, received: received, total: total)
                try? await Task.sleep(for: .milliseconds(1))
            }
        }.value
        try await eventually("the last value arrives") { downloads.entries.first?.bytesReceived == total }
        let seconds = Double((ContinuousClock.now - started) / .milliseconds(1)) / 1_000
        print("DOWNLOAD_PROGRESS \(total) values in \(seconds) s: list \(list.count), browser \(browser.count)")
        XCTAssertEqual(downloads.entries.first?.totalBytes, total)
        XCTAssertLessThanOrEqual(list.count, Int(seconds * 8) + 3)
        XCTAssertGreaterThan(list.count, 1, "Progress still moves while the file arrives")
        XCTAssertEqual(browser.count, 0, "Only the first and last entry matter to the browser view")
        downloads.entries = []
        try await eventually("the browser view hears that nothing is left") { browser.count == 1 }
        XCTAssertFalse(downloads.hasActivity)
    }
    /// WebKit reports from any thread, so a value can still be on its way when its download has failed.
    func testLateProgressFromAnEndedAttemptDoesNotReachTheRetry() async throws {
        let downloads = manager(), id = UUID()
        downloads.entries = [.init(id: id, name: "Example", status: "Downloading")]
        let first = downloads.beginAttempt(id)
        downloads.progressed(id, attempt: first, received: 900, total: 1_000)
        try await eventually("the first attempt shows") { downloads.entries.first?.bytesReceived == 900 }
        let second = downloads.beginAttempt(id)
        downloads.progressed(id, attempt: second, received: 10, total: 1_000)
        downloads.progressed(id, attempt: first, received: 950, total: 1_000)
        try await eventually("a value for the retry shows") { downloads.entries.first?.bytesReceived != 900 }
        XCTAssertEqual(downloads.entries.first?.bytesReceived, 10)
        downloads.progressed(id, attempt: first, received: 960, total: 1_000)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(downloads.entries.first?.bytesReceived, 10)
        downloads.progressed(id, attempt: second, received: 20, total: 1_000)
        try await eventually("the retry goes on") { downloads.entries.first?.bytesReceived == 20 }
    }
    func testCompletedDownloadShowsItsWholeSize() async throws {
        let downloads = manager(), view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        downloads.autoResumeDelay = { _ in .milliseconds(50) }
        let id = try await start(dropping(resumable: true), in: downloads, from: view)
        try await wait("Download finished", downloads, id) { $0.status == self.ready }
        let entry = try XCTUnwrap(entry(downloads, id))
        XCTAssertEqual(entry.bytesReceived, entry.totalBytes)
        XCTAssertGreaterThan(entry.bytesReceived, 0)
    }
    func testLateCancelCannotDeleteACompletedDownload() async throws {
        let downloads = manager(), view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        downloads.autoResumeDelay = { _ in .milliseconds(50) }
        let id = try await start(dropping(resumable: true), in: downloads, from: view)
        try await wait("Download finished", downloads, id) { $0.status == self.ready }
        let file = try XCTUnwrap(entry(downloads, id)?.url)
        // An action from the last rendered progress row may arrive after WebKit's finish callback.
        downloads.cancel(id)
        XCTAssertEqual(entry(downloads, id)?.status, ready)
        XCTAssertEqual(try Data(contentsOf: file), Data(repeating: 68, count: 1024 * 1024))
    }
}
