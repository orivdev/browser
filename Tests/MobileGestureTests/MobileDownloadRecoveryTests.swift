import XCTest
import BrowserEngine
import WebKit
@testable import OrivMobile

/// Resume, retry and automatic resume of iPhone downloads, against the local fixture server.
@MainActor final class MobileDownloadRecoveryTests: XCTestCase {
    private let base = URL(string: "http://127.0.0.1:8768")!
    private var staging: URL!
    override func setUp() async throws {
        staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: staging) }
    private func dropping(resumable: Bool) -> URL {
        base.appendingPathComponent(resumable ? "drop-resumable-download" : "drop-download")
            .appending(queryItems: [URLQueryItem(name: "id", value: UUID().uuidString)])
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
        try await eventually("Download started", timeout: 20) { !downloads.entries.isEmpty }
        return downloads.entries[0].id
    }
    private func entry(_ downloads: MobileDownloads, _ id: UUID) -> MobileDownloads.Entry? { downloads.entries.first { $0.id == id } }
    private let ready = "Ready to save to Files or share"

    func testDroppedDownloadResumesAutomatically() async throws {
        let downloads = manager(), view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        var attempts: [Int] = []
        downloads.autoResumeDelay = { attempts.append($0); return .milliseconds(50) }
        let id = try await start(dropping(resumable: true), in: downloads, from: view)
        try await eventually("Completed without any action", timeout: 20) { self.entry(downloads, id)?.status == self.ready }
        XCTAssertEqual(attempts, [1])
        let file = try XCTUnwrap(entry(downloads, id)?.url)
        XCTAssertEqual(try Data(contentsOf: file), Data(repeating: 68, count: 1024 * 1024))
    }
    func testInterruptedDownloadResumesInTheForegroundAndAfterItsTabCloses() async throws {
        let downloads = manager()
        var view: WKWebView? = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        downloads.autoResumeDelay = { _ in .seconds(600) }
        let id = try await start(dropping(resumable: true), in: downloads, from: try XCTUnwrap(view))
        try await eventually("Download dropped", timeout: 20) { self.entry(downloads, id)?.canResume == true }
        XCTAssertEqual(downloads.activeCount, 0)
        view = nil  // The tab that started it has closed.
        downloads.resumeInterrupted()
        try await eventually("Resumed on returning to the foreground", timeout: 20) { self.entry(downloads, id)?.status == self.ready }
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(entry(downloads, id)?.url)), Data(repeating: 68, count: 1024 * 1024))
    }
    func testDownloadWithoutResumeSupportRetries() async throws {
        let downloads = manager(), view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        let id = try await start(dropping(resumable: false), in: downloads, from: view)
        try await eventually("Download failed", timeout: 20) { self.entry(downloads, id)?.canRetry == true }
        XCTAssertFalse(entry(downloads, id)?.canResume ?? true)
        downloads.retry(id)
        try await eventually("Retried download completed", timeout: 20) { self.entry(downloads, id)?.status == self.ready }
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(entry(downloads, id)?.url)), Data(repeating: 68, count: 1024 * 1024))
    }
    func testCancellingAPausedDownloadRemovesItsPartialFile() async throws {
        let downloads = manager(), view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        downloads.autoResumeDelay = { _ in .seconds(600) }
        let id = try await start(dropping(resumable: true), in: downloads, from: view)
        try await eventually("Download dropped", timeout: 20) { self.entry(downloads, id)?.canResume == true }
        XCTAssertTrue(FileManager.default.fileExists(atPath: staging.appendingPathComponent(id.uuidString).path))
        downloads.cancel(id)
        XCTAssertEqual(entry(downloads, id)?.status, "Cancelled"); XCTAssertFalse(entry(downloads, id)?.canResume ?? true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.appendingPathComponent(id.uuidString).path))
    }
}
