#if os(macOS)
import BrowserCore
import Compression
import CryptoKit
import Foundation
import Network
import WebKit
import XCTest
@testable import BrowserEngine

private struct Bytes {
    var data = Data()
    mutating func u16(_ values: Int...) { for value in values { data.append(contentsOf: [UInt8(value & 0xff), UInt8(value >> 8 & 0xff)]) } }
    mutating func u32(_ values: Int...) { for value in values { for shift in stride(from: 0, to: 32, by: 8) { data.append(UInt8(value >> shift & 0xff)) } } }
    mutating func raw(_ bytes: Data) { data.append(bytes) }
}

/// Writes ZIP archives with stored and DEFLATE entries.
private func zip(_ files: [(String, Data, deflate: Bool)]) -> Data {
    var body = Bytes(), directory = Bytes()
    for (name, contents, deflate) in files {
        var stored = contents
        if deflate {
            var output = Data(count: contents.count + 1_024)
            let size = output.withUnsafeMutableBytes { destination in
                contents.withUnsafeBytes { source in
                    compression_encode_buffer(destination.bindMemory(to: UInt8.self).baseAddress!, contents.count + 1_024,
                                              source.bindMemory(to: UInt8.self).baseAddress!, contents.count, nil, COMPRESSION_ZLIB)
                }
            }
            stored = output.prefix(size)
        }
        let nameData = Data(name.utf8)
        let offset = body.data.count
        let method = deflate ? 8 : 0
        body.u32(0x0403_4b50); body.u16(20, 0, method, 0, 0); body.u32(0, stored.count, contents.count)
        body.u16(nameData.count, 0); body.raw(nameData); body.raw(stored)
        directory.u32(0x0201_4b50); directory.u16(20, 20, 0, method, 0, 0); directory.u32(0, stored.count, contents.count)
        directory.u16(nameData.count, 0, 0, 0, 0); directory.u32(0, offset); directory.raw(nameData)
    }
    var end = Bytes()
    end.u32(0x0605_4b50); end.u16(0, 0, files.count, files.count); end.u32(directory.data.count, body.data.count); end.u16(0)
    var archive = body.data
    archive.append(directory.data)
    archive.append(end.data)
    return archive
}

/// Serves one page on this Mac, since extensions run only on web addresses.
private final class LocalPage: @unchecked Sendable {
    private let listener: NWListener
    var url: URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)/")! }
    init() throws {
        listener = try NWListener(using: .tcp, on: .any)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, _, _ in
                let body = "<!doctype html><title>Harbour</title><p style='height:3000px'>The ferry returns."
                let reply = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n" + body
                connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: .global())
        guard ready.wait(timeout: .now() + 5) == .success else { throw URLError(.cannotConnectToHost) }
    }
    func stop() { listener.cancel() }
}

/// Extensions run from a list of exact files, per profile, and never in private tabs.
@MainActor final class BrowserExtensionsTests: XCTestCase {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
    /// A small extension that marks pages, remembers why it started and tries to overreach.
    private func package(version: String = "1.0", manifest extra: String = "") -> Data {
        zip([("manifest.json", Data("""
            {"manifest_version":3,"name":"Marker","version":"\(version)","description":"-","permissions":["storage","scripting"],"host_permissions":["*://*/*"],
             "background":{"scripts":["b.js"],"persistent":false},"action":{"default_popup":"p.html"},"options_ui":{"page":"o.html"},
             "content_scripts":[{"matches":["*://*/*"],"js":["c.js"],"run_at":"document_start"}]\(extra)}
            """.utf8), deflate: true),
            ("b.js", Data("""
            chrome.runtime.onInstalled.addListener(d => chrome.storage.local.set({reason: d.reason}));
            chrome.runtime.onMessage.addListener(m => { if (m === 'welcome') { chrome.tabs.create({url: chrome.runtime.getURL('o.html')}); chrome.tabs.create({url: 'http://127.0.0.1:9/'}); } });
            """.utf8), deflate: true),
            ("c.js", Data("document.documentElement.dataset.marker = '\(version)'; chrome.runtime.sendMessage('welcome');".utf8), deflate: false),
            ("p.html", Data("<!doctype html><p>Pop-up".utf8), deflate: false), ("o.html", Data("<!doctype html><p>Options".utf8), deflate: false)])
    }
    private func item(_ data: Data, id: String = "marker", version: String = "1.0", reach: ListedExtension.Reach = .everySite) -> ListedExtension {
        ListedExtension(id: id, name: "Marker", maker: "Example", summary: "-", access: "-", reach: reach, version: version,
                        homepage: URL(string: "https://example.com/")!, download: URL(string: "https://example.com/\(version).zip")!,
                        size: data.count, sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
    }
    private func session(_ directory: URL, _ catalog: [ListedExtension], fetch: @escaping @Sendable (URL) async throws -> Data = { _ in throw URLError(.notConnectedToInternet) }) -> BrowserSession {
        let session = BrowserSession(dataStore: .default())
        session.use(BrowserExtensions(directory: directory, storageID: nil, catalog: catalog, fetch: fetch))
        return session
    }
    private func eventually(_ what: String, timeout: TimeInterval = 15, _ check: () async throws -> Bool) async throws {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if try await check() { return }; try await Task.sleep(for: .milliseconds(50)) }
        XCTFail("Timed out: \(what)")
    }

    func testZipReadsBothKindsOfEntryAndRejectsUnsafePaths() throws {
        let text = Data(String(repeating: "harbour ", count: 400).utf8)
        XCTAssertEqual(try ZipArchive.entries(zip([("a/b.txt", text, deflate: true), ("c.txt", text, deflate: false)])).map(\.data), [text, text])
        for path in ["../x", "/etc/x", "a/../../x", "a\\\\b", "a//b"] {
            XCTAssertThrowsError(try ZipArchive.entries(zip([(path, text, deflate: false)])), path)
        }
        XCTAssertThrowsError(try ZipArchive.entries(Data(text.prefix(100))))
    }

    func testOnlyTheExactTestedFileIsUnpacked() throws {
        let directory = try folder(), data = package(), listed = item(data)
        var changed = data; changed[changed.count / 2] ^= 1
        for bad in [changed, data + Data([0]), Data()] {
            XCTAssertThrowsError(try ExtensionStore.install(bad, listed, into: directory)) { XCTAssertEqual($0 as? ExtensionArchiveError, .changed) }
        }
        XCTAssertNil(ExtensionStore.installed(listed, in: directory))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("marker").path), "Nothing is left behind")
        _ = try ExtensionStore.install(data, listed, into: directory)
        XCTAssertEqual(ExtensionStore.installed(listed, in: directory)?.version, "1.0")
        let newer = package(version: "1.1")
        _ = try ExtensionStore.install(newer, item(newer, version: "1.1"), into: directory)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("marker").path), ["1.1"], "One version is kept")
    }

    func testTheListIsPinnedAndSaysWhatEachOneSees() {
        XCTAssertEqual(Set(ListedExtension.all.map(\.id)).count, ListedExtension.all.count)
        for item in ListedExtension.all {
            XCTAssertEqual(item.download.scheme, "https"); XCTAssertEqual(item.download.host(), "github.com"); XCTAssertEqual(item.sha256.count, 64)
            XCTAssertTrue(item.download.path().contains(item.version), "\(item.name)'s address names its version")
            XCTAssertFalse(item.access.isEmpty)
        }
        let video = ListedExtension.all.first { $0.id == "sponsorblock" }!
        XCTAssertTrue(video.reaches(URL(string: "https://www.youtube.com/watch")!))
        XCTAssertFalse(video.reaches(URL(string: "https://notyoutube.com/")!)); XCTAssertFalse(video.reaches(URL(string: "https://youtube.com.example.com/")!))
    }

    func testAProfileWithoutExtensionsCreatesNothing() throws {
        let session = self.session(try folder(), ListedExtension.all); addTeardownBlock { @MainActor in session.shutdown() }
        XCTAssertNil(session.selectedTab?.webView.configuration.webExtensionController)
        XCTAssertEqual(session.extensions?.active, [])
        let hidden = BrowserSession(externalPrivate: true); hidden.use(BrowserExtensions(directory: try folder(), storageID: nil)); defer { hidden.shutdown() }
        XCTAssertNil(hidden.extensions, "A private window has none")
    }

    func testAddingUsingAndRemovingOne() async throws {
        let server = try LocalPage(); defer { server.stop() }
        let directory = try folder(), data = package(), listed = item(data)
        let session = self.session(directory, [listed]); addTeardownBlock { @MainActor in session.shutdown() }
        let extensions = try XCTUnwrap(session.extensions), tab = try XCTUnwrap(session.selectedTab)
        var pages: [URL] = []
        extensions.fetch = { _ in data }
        extensions.openPage = { _, url, _ in pages.append(url) }
        tab.navigate(to: server.url)
        try await eventually("the page opens") { tab.title == "Harbour" && !tab.isLoading }
        let first = await mark(tab); XCTAssertEqual(first, "")
        let hidden = session.addTab(url: server.url, isPrivate: true, select: false)
        hidden.activate()

        extensions.add(listed); extensions.add(listed)
        XCTAssertEqual(extensions.states["marker"], .adding)
        try await eventually("it's on") { extensions.states["marker"] == .on }
        try await eventually("the open page has it") { await mark(tab) == "1.0" }
        try await eventually("the private page opens") { hidden.title == "Harbour" && !hidden.isLoading }
        let secret = await mark(hidden); XCTAssertEqual(secret, "", "Private tabs never get it")
        XCTAssertNil(hidden.webView.configuration.webExtensionController)

        // It was told it's new, so it can make its own identity.
        var shown: WKWebExtension.Action?
        extensions.presentPopup = { id, action in XCTAssertEqual(id, "marker"); shown = action; return true }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(pages.isEmpty, "Its welcome page doesn't interrupt"); XCTAssertEqual(session.tabs.count, 2)
        extensions.perform(listed)
        try await eventually("its pop-up opens") { shown?.popupWebView?.isLoading == false }
        let popup = try XCTUnwrap(shown?.popupWebView)
        try await eventually("it heard it was installed") {
            try await popup.callAsyncJavaScript("return (await chrome.storage.local.get('reason')).reason ?? ''", contentWorld: .page) as? String == "install"
        }
        extensions.openOptions(listed)
        XCTAssertEqual(pages.last?.lastPathComponent, "o.html")

        await extensions.remove(listed)
        XCTAssertNil(extensions.states["marker"]); XCTAssertNil(ExtensionStore.installed(listed, in: directory))
        try await eventually("the page is without it") { await mark(tab) == "" }
        XCTAssertNil(tab.webView.configuration.webExtensionController, "Nothing is left running")
    }

    func testAChangedDownloadIsRefusedAndCanBeTriedAgain() async throws {
        let data = package(), listed = item(data)
        let session = self.session(try folder(), [listed]); addTeardownBlock { @MainActor in session.shutdown() }
        let extensions = try XCTUnwrap(session.extensions)
        extensions.settleTime = .zero
        extensions.fetch = { _ in data + Data([1]) }
        extensions.add(listed)
        try await eventually("it's refused") { extensions.states["marker"]?.isFailed == true }
        extensions.fetch = { _ in throw URLError(.notConnectedToInternet) }
        extensions.add(listed)
        XCTAssertEqual(extensions.states["marker"], .adding)
        try await eventually("offline") { extensions.states["marker"] == .failed("Marker couldn’t be downloaded. Check your connection and try again.") }
        extensions.fetch = { _ in data }
        extensions.add(listed)
        try await eventually("it's on") { extensions.states["marker"] == .on }
    }

    func testARelaunchLoadsItAndANewTestedVersionReplacesTheOld() async throws {
        let server = try LocalPage(); defer { server.stop() }
        let directory = try folder(), old = package(), new = package(version: "1.1")
        _ = try ExtensionStore.install(old, item(old), into: directory)
        let listed = item(new, version: "1.1")
        let session = self.session(directory, [listed], fetch: { _ in new }); addTeardownBlock { @MainActor in session.shutdown() }
        let tab = try XCTUnwrap(session.selectedTab)
        tab.navigate(to: server.url)
        try await eventually("the page has the new version") {
            await mark(tab) == "1.1"
        }
        XCTAssertEqual(ExtensionStore.installed(listed, in: directory)?.version, "1.1")
    }

    private func mark(_ tab: BrowserTab) async -> String? {
        guard !tab.isLoading, tab.hasRenderedContent else { return nil }
        return try? await tab.webView.evaluateJavaScript("document.documentElement.dataset.marker ?? ''") as? String
    }

    func testQuickChangesAllReachTheOpenPage() async throws {
        let server = try LocalPage(); defer { server.stop() }
        let data = package(), listed = item(data)
        let session = self.session(try folder(), [listed], fetch: { _ in data }); addTeardownBlock { @MainActor in session.shutdown() }
        let extensions = try XCTUnwrap(session.extensions), tab = try XCTUnwrap(session.selectedTab)
        extensions.settleTime = .zero
        tab.navigate(to: server.url)
        try await eventually("the page opens") { await mark(tab) == "" }
        // Each change comes while the page is still settling from the one before.
        for round in 1...4 {
            extensions.add(listed)
            try await eventually("added \(round)", timeout: 5) { (try? await tab.webView.evaluateJavaScript("document.documentElement.dataset.marker") as? String) == "1.0" }
            await extensions.remove(listed)
            try await eventually("removed \(round)", timeout: 5) { await mark(tab) == "" }
        }
    }

    func testAPageWithTypedTextWaitsForAReload() async throws {
        let server = try LocalPage(); defer { server.stop() }
        let data = package(), listed = item(data)
        let session = self.session(try folder(), [listed], fetch: { _ in data }); addTeardownBlock { @MainActor in session.shutdown() }
        let extensions = try XCTUnwrap(session.extensions), tab = try XCTUnwrap(session.selectedTab)
        extensions.settleTime = .zero
        tab.navigate(to: server.url)
        try await eventually("the page opens") { await mark(tab) == "" }
        let view = tab.webView
        tab.recordFieldEdit()
        extensions.add(listed)
        try await eventually("it's on") { extensions.states["marker"] == .on }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(tab.webView === view, "Typed text isn't thrown away")
        tab.reload()
        try await eventually("a reload brings it") { await mark(tab) == "1.0" }
    }

    func testAPageElsewhereGetsItOnReachingItsSite() async throws {
        let server = try LocalPage(); defer { server.stop() }
        let data = package(), listed = item(data, reach: .sites(["127.0.0.1"]))
        let session = self.session(try folder(), [listed], fetch: { _ in data }); addTeardownBlock { @MainActor in session.shutdown() }
        let extensions = try XCTUnwrap(session.extensions), tab = try XCTUnwrap(session.selectedTab)
        extensions.settleTime = .zero
        tab.navigate(to: URL(string: "http://localhost:\(server.url.port!)/")!)
        try await eventually("the page opens") { await mark(tab) == "" }
        let view = tab.webView
        extensions.add(listed)
        try await eventually("it's on") { extensions.states["marker"] == .on }
        XCTAssertTrue(tab.webView === view, "Other sites aren't loaded again")
        tab.navigate(to: server.url)
        try await eventually("its site has it") { await mark(tab) == "1.0" }
    }

    func testAnUnlistedExtensionNeverLoads() throws {
        let directory = try folder(), data = package()
        _ = try ExtensionStore.install(data, item(data, id: "dropped"), into: directory)
        let session = self.session(directory, [item(data)]); addTeardownBlock { @MainActor in session.shutdown() }
        XCTAssertEqual(session.extensions?.states, [:])
        XCTAssertNil(session.selectedTab?.webView.configuration.webExtensionController)
    }
}
#endif
