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
    private let lock = NSLock()
    private var count = 0
    private var held: NWConnection?
    /// How many times the page itself was asked for.
    var requests: Int { lock.withLock { count } }
    var url: URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)/")! }
    init(holdFirstRequest: Bool = false) throws {
        listener = try NWListener(using: .tcp, on: .any)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, _, _ in
                if let self, data?.starts(with: Data("GET / ".utf8)) == true {
                    let wait = lock.withLock {
                        count += 1
                        guard holdFirstRequest, count == 1 else { return false }
                        held = connection
                        return true
                    }
                    if wait { return }
                }
                let body = "<!doctype html><title>Harbour</title><p style='height:3000px'>The ferry returns."
                let reply = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n" + body
                connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: .global())
        guard ready.wait(timeout: .now() + 5) == .success else { throw URLError(.cannotConnectToHost) }
    }
    func stop() { listener.cancel(); lock.withLock { held?.cancel() } }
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
    private func package(version: String = "1.0", permissions: String = "") -> Data {
        zip([("manifest.json", Data("""
            {"manifest_version":3,"name":"Marker","version":"\(version)","description":"-","permissions":["storage","scripting"\(permissions)],"host_permissions":["*://*/*"],
             "background":{"scripts":["b.js"],"persistent":false},"action":{"default_popup":"p.html"},"options_ui":{"page":"o.html"},
             "content_scripts":[{"matches":["*://*/*"],"js":["c.js"],"run_at":"document_start"}]}
            """.utf8), deflate: true),
            ("b.js", Data("""
            browser.runtime.onInstalled.addListener(async d => {
              if (d.reason !== 'install') return;
              await browser.storage.local.set({reason: d.reason});
              await browser.action.setBadgeText({text: (await browser.storage.local.get('reason')).reason});
            });
            chrome.runtime.onMessage.addListener(m => { if (m === 'welcome') { chrome.tabs.create({url: chrome.runtime.getURL('o.html')}); chrome.tabs.create({url: 'http://127.0.0.1:9/'}); chrome.tabs.create({url: 'obsidian://new'}); chrome.tabs.create({url: 'otpauth://totp/a'}); chrome.runtime.openOptionsPage(); chrome.tabs.update({url: 'http://127.0.0.1:9/moved'}); } });
            """.utf8), deflate: true),
            ("c.js", Data("document.documentElement.dataset.marker = '\(version)'; chrome.runtime.sendMessage('welcome');".utf8), deflate: false),
            ("p.html", Data("<!doctype html><p>Pop-up".utf8), deflate: false), ("o.html", Data("<!doctype html><p>Options".utf8), deflate: false)])
    }
    private func item(_ data: Data, id: String = "marker", version: String = "1.0", access: String = "-", apps: Set<String> = [], reach: ListedExtension.Reach = .everySite) -> ListedExtension {
        ListedExtension(id: id, name: "Marker", maker: "Example", summary: "-", access: access, apps: apps, reach: reach, version: version,
                        homepage: URL(string: "https://example.com/")!, download: URL(string: "https://example.com/\(version).zip")!,
                        size: data.count, sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
    }
    private func session(_ directory: URL, _ catalog: [ListedExtension], storageID: UUID? = nil, fetch: @escaping @Sendable (URL) async throws -> Data = { _ in throw URLError(.notConnectedToInternet) }) -> BrowserSession {
        let session = BrowserSession(dataStore: .default())
        session.use(BrowserExtensions(directory: directory, storageID: storageID, dataStore: session.regularWebsiteDataStore, catalog: catalog, fetch: fetch))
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
        XCTAssertEqual(ExtensionStore.present(in: directory), [], "Nothing is left behind")
        let folder = try ExtensionStore.install(data, listed, into: directory)
        XCTAssertEqual(ExtensionStore.record("marker", in: directory)?.asks, ["storage", "scripting", "*://*/*"])
        // Files changed on this Mac are put right before anything runs, and so are extra ones.
        let script = folder.appendingPathComponent("c.js"), tested = try Data(contentsOf: script)
        try Data("changed".utf8).write(to: script)
        XCTAssertEqual(try Data(contentsOf: ExtensionStore.open(listed, in: directory).appendingPathComponent("c.js")), tested)
        let extra = folder.appendingPathComponent("extra.js")
        try tested.write(to: extra)
        _ = try ExtensionStore.open(listed, in: directory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: extra.path))
        // A changed archive, or one Oriv no longer lists, isn't used at all.
        let newer = package(version: "1.1")
        XCTAssertThrowsError(try ExtensionStore.open(item(newer, version: "1.1"), in: directory))
        try changed.write(to: directory.appendingPathComponent("marker/extension.zip"))
        XCTAssertThrowsError(try ExtensionStore.open(listed, in: directory))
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
        let hidden = BrowserSession(externalPrivate: true); hidden.use(BrowserExtensions(directory: try folder(), storageID: nil, dataStore: .nonPersistent())); defer { hidden.shutdown() }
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
        let first = await mark(tab), view = tab.webView; XCTAssertEqual(first, "")
        let hidden = session.addTab(url: server.url, isPrivate: true, select: false)
        hidden.activate()

        extensions.add(listed); extensions.add(listed)
        XCTAssertEqual(extensions.states["marker"], .adding)
        try await eventually("it's on") { extensions.states["marker"] == .on }
        XCTAssertTrue(tab.webView === view, "The page in front isn't loaded again by itself")
        tab.reload()
        try await eventually("a reload brings it") { await mark(tab) == "1.0" }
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
        XCTAssertNil(extensions.states["marker"]); XCTAssertEqual(ExtensionStore.present(in: directory), [])
        tab.reload()
        try await eventually("the page is without it") { await mark(tab) == "" }
        XCTAssertNil(session.addTab(url: server.url).webView.configuration.webExtensionController, "Nothing is left running")
    }

    func testLosingTheInstallRecordDuringStartupDoesNotLeaveTheExtensionOn() async throws {
        let directory = try folder(), data = package(), listed = item(data)
        _ = try ExtensionStore.install(data, listed, into: directory)
        let session = self.session(directory, [listed])
        defer { session.shutdown() }
        let extensions = try XCTUnwrap(session.extensions)
        // Startup has read the record but hasn't yet checked the archive.
        try ExtensionStore.remove(listed.id, from: directory)
        try await eventually("missing files stop startup") { extensions.states[listed.id]?.isFailed == true }
        XCTAssertTrue(extensions.active.isEmpty)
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
        let server = try LocalPage(holdFirstRequest: true); defer { server.stop() }
        let directory = try folder(), old = package(), new = package(version: "1.1")
        _ = try ExtensionStore.install(old, item(old), into: directory)
        let listed = item(new, version: "1.1")
        let session = self.session(directory, [listed], fetch: { _ in new }); addTeardownBlock { @MainActor in session.shutdown() }
        let extensions = try XCTUnwrap(session.extensions)
        let tab = try XCTUnwrap(session.selectedTab)
        tab.navigate(to: server.url)
        try await eventually("the page starts loading") { server.requests == 1 }
        try await eventually("the new version is on") { extensions.states["marker"] == .on }
        tab.reload()
        try await eventually("the page has the new version") { await mark(tab) == "1.1" }
        XCTAssertEqual(ExtensionStore.record("marker", in: directory)?.version, "1.1")
    }

    func testReloadDuringTheFirstLoadPicksUpANewExtension() async throws {
        let server = try LocalPage(holdFirstRequest: true); defer { server.stop() }
        let data = package(), listed = item(data)
        let session = self.session(try folder(), [listed], fetch: { _ in data }); defer { session.shutdown() }
        let extensions = try XCTUnwrap(session.extensions), tab = try XCTUnwrap(session.selectedTab)
        extensions.settleTime = .zero
        tab.navigate(to: server.url)
        try await eventually("the page starts loading") { server.requests == 1 }
        extensions.add(listed)
        try await eventually("it's on") { extensions.states["marker"] == .on }
        tab.reloadFromOrigin()
        try await eventually("the page has it") { await mark(tab) == "1.0" }
    }

    private func mark(_ tab: BrowserTab) async -> String? {
        guard !tab.isLoading, tab.hasRenderedContent else { return nil }
        return try? await tab.webView.evaluateJavaScript("document.documentElement.dataset.marker ?? ''") as? String
    }

    /// A session whose page is open, with the extension on.
    private func running(_ listed: ListedExtension, _ data: Data, storageID: UUID? = nil, at url: URL? = nil) async throws -> (BrowserSession, BrowserExtensions, URL) {
        let directory = try folder()
        let session = self.session(directory, [listed], storageID: storageID, fetch: { _ in data }); addTeardownBlock { @MainActor in session.shutdown() }
        let extensions = try XCTUnwrap(session.extensions), tab = try XCTUnwrap(session.selectedTab)
        if storageID == nil { extensions.settleTime = .zero }
        if let url { tab.navigate(to: url); try await eventually("the page opens") { await mark(tab) == "" } }
        extensions.add(listed)
        try await eventually("it's on") { extensions.states["marker"] == .on }
        return (session, extensions, directory)
    }

    func testReloadingFollowsEveryChange() async throws {
        let server = try LocalPage(); defer { server.stop() }
        let data = package(), listed = item(data)
        let (session, extensions, _) = try await running(listed, data, at: server.url), tab = try XCTUnwrap(session.selectedTab)
        for round in 1...3 {
            tab.reload()
            try await eventually("added \(round)", timeout: 5) { await mark(tab) == "1.0" }
            await extensions.remove(listed)
            tab.reload()
            try await eventually("removed \(round)", timeout: 5) { await mark(tab) == "" }
            extensions.add(listed)
            try await eventually("on \(round)") { extensions.states["marker"] == .on }
        }
    }

    func testAPageThatWasQuickerThanTheExtensionAtLaunchLoadsAgain() async throws {
        let server = try LocalPage(); defer { server.stop() }
        let directory = try folder(), data = package(), listed = item(data)
        _ = try ExtensionStore.install(data, listed, into: directory)
        let session = self.session(directory, [listed]); addTeardownBlock { @MainActor in session.shutdown() }
        let tab = try XCTUnwrap(session.selectedTab)
        tab.navigate(to: server.url)
        try await eventually("the page has it") { await mark(tab) == "1.0" }
    }

    func testABackgroundPageGetsItWhenOpenedAndTypedTextIsKept() async throws {
        let server = try LocalPage(); defer { server.stop() }
        let data = package(), listed = item(data)
        let session = self.session(try folder(), [listed], fetch: { _ in data }); addTeardownBlock { @MainActor in session.shutdown() }
        let extensions = try XCTUnwrap(session.extensions), typed = try XCTUnwrap(session.selectedTab)
        extensions.settleTime = .zero
        let idle = session.addTab(url: server.url)
        typed.navigate(to: server.url)
        try await eventually("both open") { let a = await mark(typed), b = await mark(idle); return a == "" && b == "" }
        typed.recordFieldEdit()
        session.addTab()
        let view = typed.webView
        extensions.add(listed)
        try await eventually("the idle page sleeps") { !idle.isInstantiated }
        XCTAssertTrue(typed.webView === view, "Typed text isn't thrown away")
        session.selectTab(idle.id)
        try await eventually("it has the extension") { await mark(idle) == "1.0" }
    }

    func testItOpensThingsOnlyWhileItsUsedAndOnlyItsOwnApp() async throws {
        let server = try LocalPage(); defer { server.stop() }
        let data = package(), listed = item(data, apps: ["obsidian"])
        let (session, extensions, _) = try await running(listed, data, at: server.url)
        var opened: [URL] = [], pages = 0, outside: [URL] = []
        extensions.openApp = { opened.append($1) }
        extensions.openPage = { _, _, _ in pages += 1 }
        extensions.presentPopup = { _, _ in true }
        session.handleExternalURL = { url, _ in outside.append(url) }
        let tab = try XCTUnwrap(session.selectedTab)
        // Each page load makes it try everything.
        tab.reload()
        try await eventually("the page has it") { await mark(tab) == "1.0" }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(opened, []); XCTAssertEqual(pages, 0); XCTAssertEqual(session.tabs.count, 1); XCTAssertEqual(tab.url, server.url)
        extensions.perform(listed)
        tab.reload()
        try await eventually("used, it may") { opened.map(\.scheme) == ["obsidian"] && pages > 0 && session.tabs.count > 1 }
        XCTAssertEqual(outside, [], "Not through the path websites use")
    }

    func testAskingForMoreWaitsForTheNextYes() async throws {
        let old = package(), new = package(version: "1.1")
        for (listed, archive) in [(item(new, version: "1.1", access: "More"), new),
                                  { let more = package(version: "1.1", permissions: ",\"cookies\""); return (item(more, version: "1.1"), more) }()] {
            let directory = try folder()
            _ = try ExtensionStore.install(old, item(old), into: directory)
            let session = self.session(directory, [listed], fetch: { _ in archive }); addTeardownBlock { @MainActor in session.shutdown() }
            let extensions = try XCTUnwrap(session.extensions)
            extensions.settleTime = .zero
            try await eventually("it waits") { extensions.states["marker"] == .review }
            XCTAssertEqual(ExtensionStore.record("marker", in: directory)?.version, "1.0"); XCTAssertEqual(extensions.active, [])
            extensions.add(listed)
            try await eventually("agreed") { extensions.states["marker"] == .on }
            XCTAssertEqual(ExtensionStore.record("marker", in: directory)?.version, "1.1")
        }
    }

    func testTryingAgainIsntAgreeingToMore() async throws {
        let directory = try folder(), old = package(), more = package(version: "1.1", permissions: ",\"cookies\""), listed = item(more, version: "1.1")
        _ = try ExtensionStore.install(old, item(old), into: directory)
        let session = self.session(directory, [listed]); addTeardownBlock { @MainActor in session.shutdown() }
        let extensions = try XCTUnwrap(session.extensions)
        extensions.settleTime = .zero
        try await eventually("offline") { extensions.states["marker"]?.isFailed == true }
        extensions.fetch = { _ in more }
        extensions.add(listed)
        try await eventually("it asks") { extensions.states["marker"] == .review }
        extensions.add(listed)
        try await eventually("agreed") { extensions.states["marker"] == .on }
    }

    func testAPageThatMovesOnBeforeTheExtensionStartsLoadsOnce() async throws {
        let server = try LocalPage(), other = try LocalPage(); defer { server.stop(); other.stop() }
        let session = BrowserSession(dataStore: .default()); addTeardownBlock { @MainActor in session.shutdown() }
        let tab = try XCTUnwrap(session.selectedTab)
        tab.navigate(to: server.url)
        try await eventually("the page opens") { await mark(tab) == "" }
        tab.recordFieldEdit()
        tab.reloadIfEarly()
        tab.recordFieldEdit(false)
        session.selectTab(tab.id); tab.setProfileActive(true)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(server.requests, 1, "It isn't loaded again later")
        tab.reloadIfEarly()
        try await eventually("it's loaded again once") { server.requests == 2 && !tab.isLoading }
        tab.navigate(to: other.url)
        try await eventually("the next page opens") { tab.url == other.url && !tab.isLoading }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(other.requests, 1); XCTAssertEqual(server.requests, 2)
    }

    func testDeletingAProfileWaitsBrieflyForItsLastPageToClose() async throws {
        let server = try LocalPage(); defer { server.stop() }
        let profile = UUID()
        do {
            let session = BrowserSession(dataStore: WKWebsiteDataStore(forIdentifier: profile))
            let tab = try XCTUnwrap(session.selectedTab)
            tab.navigate(to: server.url)
            try await eventually("the page opens") { await mark(tab) == "" }
            do {
                try await SessionFactory.removeNamedWebsiteDataStore(profile)
                XCTFail("Deleted a store with a page still open")
            } catch let error as NSError {
                XCTAssertEqual(error.domain, "WKWebSiteDataStore")
                XCTAssertEqual(error.code, WKError.Code.unknown.rawValue)
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(100))
                session.shutdown()
            }
        }
        try await SessionFactory.removeNamedWebsiteDataStore(profile)
        let stores = await WKWebsiteDataStore.allDataStoreIdentifiers
        XCTAssertFalse(stores.contains(profile))
    }

    func testAProfileCanBeDeletedRightAfterUsingOne() async throws {
        let server = try LocalPage(); defer { server.stop() }
        let profile = UUID(), data = package(), listed = item(data), directory = try folder()
        try await {
            let session = BrowserSession(dataStore: WKWebsiteDataStore(forIdentifier: profile))
            let extensions = BrowserExtensions(directory: directory, storageID: profile, dataStore: session.regularWebsiteDataStore, catalog: [listed], fetch: { _ in data })
            session.use(extensions)
            extensions.settleTime = .zero
            extensions.add(listed)
            try await eventually("it's on") { extensions.states["marker"] == .on }
            let tab = try XCTUnwrap(session.selectedTab)
            tab.navigate(to: server.url)
            try await eventually("the page has it") { await mark(tab) == "1.0" }
            var options: WKWebView?
            extensions.openPage = { _, url, configuration in options = WKWebView(frame: .zero, configuration: configuration); options?.load(URLRequest(url: url)) }
            extensions.openOptions(listed)
            try await eventually("its options load") { options?.isLoading == false && options?.url != nil }
            _ = try await options?.evaluateJavaScript("localStorage.setItem('a', 'b'); 1")
            session.shutdown()
        }()
        try await SessionFactory.removeNamedWebsiteDataStore(profile)
        let stores = await WKWebsiteDataStore.allDataStoreIdentifiers; XCTAssertFalse(stores.contains(profile))
        await BrowserExtensions.removeData(storageID: profile)
    }

    func testAnOldVersionNeverRunsWhenTheNewOneCantBeDownloaded() async throws {
        let directory = try folder(), old = package(), new = package(version: "1.1")
        _ = try ExtensionStore.install(old, item(old), into: directory)
        let session = self.session(directory, [item(new, version: "1.1")]); addTeardownBlock { @MainActor in session.shutdown() }
        let extensions = try XCTUnwrap(session.extensions)
        try await eventually("it says so") { extensions.states["marker"]?.isFailed == true }
        await extensions.remove(item(new, version: "1.1"))
        XCTAssertEqual(ExtensionStore.present(in: directory), [])
    }

    func testEachProfileKeepsItsOwnDataAndRemovingDeletesIt() async throws {
        let profile = UUID(), store = WKWebsiteDataStore.nonPersistent()
        let own = BrowserExtensions(directory: try folder(), storageID: nil, dataStore: store)
        XCTAssertTrue(own.makeController().configuration.defaultWebsiteDataStore === store)
        XCTAssertTrue(own.makeController().configuration.webViewConfiguration.websiteDataStore === store)

        let data = package(), listed = item(data)
        // WebKit's note of the name and version outlasts the data, with nothing in it.
        let saved = {
            await WKWebExtensionController(configuration: .init(identifier: profile)).dataRecords(ofTypes: WKWebExtensionController.allExtensionDataTypes)
                .contains { $0.totalSizeInBytes > 0 }
        }
        let (_, extensions, directory) = try await running(listed, data, storageID: profile)
        // Querying sizes while WebKit creates the database can break the first write.
        // Wait for the extension to read back its install reason before checking the profile.
        func checkSave(_ time: Int) async throws {
            try await eventually("it saved its install reason, time \(time)") {
                extensions.action(for: listed)?.badgeText == "install"
            }
            let persisted = await saved()
            XCTAssertTrue(persisted, "The profile has data for install \(time)")
        }
        for time in 1...2 {
            try await checkSave(time)
            await extensions.remove(listed)
            let left = await saved(); XCTAssertFalse(left); XCTAssertEqual(ExtensionStore.present(in: directory), [])
            extensions.add(listed)
            try await eventually("it's on again") { extensions.states["marker"] == .on }
        }
        // Only a first install makes it save its reason, so an extension that's added again can make a new ID.
        try await checkSave(3)

        // A removal must find unloaded extensions without measuring every extension's database.
        extensions.shutdown()
        let records = await BrowserExtensions.recordsForRemoval(in: extensions.makeController())
        XCTAssertFalse(records.isEmpty)
        XCTAssertTrue(records.allSatisfy { $0.containedDataTypes.isDisjoint(with: [.local, .synchronized]) })

        // One that left the list goes with what it saved, though it never starts.
        let session = self.session(directory, [], storageID: profile); addTeardownBlock { @MainActor in session.shutdown() }
        try await eventually("it's gone") { ExtensionStore.present(in: directory).isEmpty }
        let left = await saved(); XCTAssertFalse(left)
        XCTAssertEqual(session.extensions?.states, [:]); XCTAssertNil(session.selectedTab?.webView.configuration.webExtensionController)
        await BrowserExtensions.removeData(storageID: profile)
    }

    func testRemovingWhileItsBeingAddedLeavesNothing() async throws {
        let directory = try folder(), data = package(), listed = item(data)
        let session = self.session(directory, [listed], fetch: { _ in try? await Task.sleep(for: .milliseconds(150)); return data }); addTeardownBlock { @MainActor in session.shutdown() }
        let extensions = try XCTUnwrap(session.extensions)
        extensions.add(listed)
        try await Task.sleep(for: .milliseconds(50))
        await extensions.remove(listed)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(extensions.states["marker"]); XCTAssertEqual(ExtensionStore.present(in: directory), [])
    }

    func testAddingAgainForgetsARemovalThatWasMissedAtLaunch() async throws {
        let directory = try folder(), data = package(), listed = item(data)
        try ExtensionStore.markRemoved("marker", in: directory)
        func allow(_ mode: Int) throws { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: directory.path) }
        defer { try? allow(0o755) }
        // Oriv can't see what is there this time, so the mark stays.
        try allow(0o333)
        let first = session(directory, [listed]); addTeardownBlock { @MainActor in first.shutdown() }
        try allow(0o755)
        XCTAssertEqual(ExtensionStore.removed(in: directory), ["marker"])
        let extensions = try XCTUnwrap(first.extensions)
        extensions.fetch = { _ in data }; extensions.settleTime = .zero
        extensions.add(listed)
        try await eventually("it's on") { extensions.states["marker"] == .on }
        XCTAssertEqual(ExtensionStore.removed(in: directory), [])
        let second = session(directory, [listed]); addTeardownBlock { @MainActor in second.shutdown() }
        XCTAssertEqual(second.extensions?.states["marker"], .on, "It was removed again at the next launch")
    }

    func testARemovedOneStaysAwayWhenItsFilesCantBeDeleted() async throws {
        let directory = try folder(), data = package(), listed = item(data), files = directory.appendingPathComponent("marker")
        _ = try ExtensionStore.install(data, listed, into: directory)
        func allow(_ allowed: Bool, _ url: URL) throws { try FileManager.default.setAttributes([.posixPermissions: allowed ? 0o755 : 0o555], ofItemAtPath: url.path) }
        defer { try? allow(true, directory); try? allow(true, files) }
        func launch() throws -> BrowserExtensions {
            let session = self.session(directory, [listed]); addTeardownBlock { @MainActor in session.shutdown() }
            return try XCTUnwrap(session.extensions)
        }
        func problem(_ extensions: BrowserExtensions) -> String? { if case .notRemoved(let text) = extensions.states["marker"] { text } else { nil } }

        let first = try launch()
        try await eventually("it's on") { first.states["marker"] == .on }
        try allow(false, files)
        await first.remove(listed)
        XCTAssertNotNil(ExtensionStore.record("marker", in: directory), "Its files are still here")
        XCTAssertTrue(problem(first)?.contains("try again") == true, "The person hears about it: \(String(describing: first.states["marker"]))")

        let second = try launch()
        XCTAssertNotEqual(second.states["marker"], .on, "A removed extension came back")
        try await eventually("it still can't be deleted") { problem(second) != nil }
        XCTAssertTrue(second.active.isEmpty)
        try allow(true, files)
        let third = try launch()
        try await eventually("the next launch finishes it") { third.states["marker"] == nil }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])

        // Added again, it stays through the next launch.
        third.fetch = { _ in data }; third.settleTime = .zero
        third.add(listed)
        try await eventually("it's on again") { third.states["marker"] == .on }
        let fourth = try launch()
        XCTAssertEqual(fourth.states["marker"], .on)

        // Not even the removal can be remembered, so it must not sound done.
        try allow(false, files); try allow(false, directory)
        await fourth.remove(listed)
        XCTAssertTrue(problem(fourth)?.contains("will be back") == true)
        try allow(true, files); try allow(true, directory)
        await fourth.remove(listed)
        XCTAssertNil(fourth.states["marker"]); XCTAssertEqual(ExtensionStore.present(in: directory), [])
    }
}
#endif
