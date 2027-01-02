#if os(macOS)
import AppKit
import BrowserCore
import Network
import SQLite3
import XCTest
@testable import BrowserEngine

/// A history file that can't be read, and a visit that never finished, take nothing else with them.
@MainActor final class HistoryRecoveryTests: XCTestCase {
    private var folder: URL!
    private var history: URL { folder.appendingPathComponent("history.sqlite") }
    private var store: SessionFileStore { SessionFileStore(fileURL: folder.appendingPathComponent("session.json")) }

    override func setUp() async throws {
        _ = NSApplication.shared
        folder = URL.temporaryDirectory.appendingPathComponent("HistoryRecoveryTests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func session() -> BrowserSession {
        let session = BrowserSession(store: store, dataStore: .nonPersistent(), adBlocker: AdBlocker(defaults: nil), settings: BrowserSettings(defaults: nil))
        session.setProfileActive(false)
        addTeardownBlock { @MainActor in session.shutdown() }
        return session
    }
    private func url(_ page: String) -> URL { URL(string: "https://example.test/\(page)")! }
    private func visit(_ page: String, in session: BrowserSession, shared: Bool = true) throws -> HistoryEntry {
        let entry = HistoryEntry(title: page, url: url(page))
        try XCTUnwrap(session.selectedTab?.recordHistoryVisit)(entry, shared)
        return entry
    }
    private func close(_ session: BrowserSession) { session.saveNow(); session.flushPersistence(); session.shutdown() }
    private func copies() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("history-damaged-") }.sorted()
    }
    /// A session with a saved tab, a bookmark and some history, closed again.
    private func prepare(visits: Int = 3) throws {
        let first = session()
        first.addTab(url: url("saved"), load: false)
        first.importBookmarks([Bookmark(title: "Saved", url: url("saved"))])
        for number in 0..<visits { _ = try visit("old-\(number)", in: first) }
        close(first)
    }

    func testADamagedHistoryFileIsSetAsideAndEverythingIsSavedAgain() throws {
        try prepare()
        let damaged = Data("damaged history".utf8)
        try damaged.write(to: history)
        let second = session()
        XCTAssertTrue(second.canPersist)
        XCTAssertEqual(second.tabs.compactMap(\.url), [url("saved")])
        XCTAssertEqual(second.bookmarks.map(\.url), [url("saved")])
        XCTAssertNotNil(second.persistenceNotice, "The person is told that history starts again")
        second.addTab(url: url("new"), load: false)
        second.importBookmarks([Bookmark(title: "New", url: url("new"))])
        let entry = try visit("after", in: second)
        close(second)

        let third = session()
        XCTAssertEqual(third.tabs.compactMap(\.url), [url("saved"), url("new")])
        XCTAssertEqual(third.bookmarks.map(\.url), [url("saved"), url("new")])
        XCTAssertEqual(third.history.map(\.id), [entry.id])
        XCTAssertNil(third.persistenceNotice, "Told once")
        let copy = try XCTUnwrap(copies().first)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(copy)), damaged, "Nothing is thrown away")
    }

    /// The file still opens, and only what a session reads next is damaged.
    func testDamageInsideTheFileIsFoundToo() throws {
        try prepare(visits: 300)
        var data = try Data(contentsOf: history)
        let page = Int(data[16]) << 8 | Int(data[17])
        XCTAssertGreaterThan(data.count, page * 8)
        data.replaceSubrange(page..<data.count, with: Data(repeating: 0xA5, count: data.count - page))
        try data.write(to: history)
        let second = session()
        second.addTab(url: url("new"), load: false)
        close(second)
        XCTAssertEqual(session().tabs.compactMap(\.url), [url("saved"), url("new")])
        XCTAssertEqual(try copies().count, 1)
    }

    func testAHistoryFileInUseIsLeftAloneWhileTabsAndBookmarksAreSaved() throws {
        try prepare()
        var other: OpaquePointer?
        XCTAssertEqual(sqlite3_open(history.path, &other), SQLITE_OK)
        defer { sqlite3_close(other) }
        XCTAssertEqual(sqlite3_exec(other, "BEGIN EXCLUSIVE", nil, nil, nil), SQLITE_OK)
        let before = try Data(contentsOf: history)
        let second = session()
        XCTAssertNotNil(second.persistenceNotice)
        second.addTab(url: url("new"), load: false)
        second.importBookmarks([Bookmark(title: "New", url: url("new"))])
        close(second)
        XCTAssertEqual(try Data(contentsOf: history), before)
        XCTAssertEqual(try copies(), [])
        XCTAssertEqual(sqlite3_exec(other, "ROLLBACK", nil, nil, nil), SQLITE_OK)

        let third = session()
        XCTAssertEqual(third.tabs.compactMap(\.url), [url("saved"), url("new")])
        XCTAssertEqual(third.bookmarks.count, 2)
        XCTAssertEqual(third.history.count, 3, "History is back")
        XCTAssertNil(third.persistenceNotice)
    }

    /// Saving over what a newer app left could lose what only that app knows.
    func testANewerHistoryFileStillPausesSaving() throws {
        try prepare()
        var other: OpaquePointer?
        XCTAssertEqual(sqlite3_open(history.path, &other), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(other, "PRAGMA user_version = 99", nil, nil, nil), SQLITE_OK)
        sqlite3_close(other)
        let before = try Data(contentsOf: history), saved = try Data(contentsOf: store.fileURL)
        let second = session()
        XCTAssertFalse(second.canPersist)
        second.addTab(url: url("new"), load: false)
        close(second)
        XCTAssertEqual(try Data(contentsOf: history), before)
        XCTAssertEqual(try Data(contentsOf: store.fileURL), saved)
        XCTAssertEqual(try copies(), [])
    }

    /// An older app kept history in the session file. Until the database has it, saving would lose it.
    func testHistoryStillInTheSessionFileKeepsSavingPaused() throws {
        try store.save(BrowserSnapshot(tabs: [TabRecord(title: "Saved", url: url("saved"))], history: [HistoryEntry(title: "Old", url: url("old"))]))
        try FileManager.default.createDirectory(at: history, withIntermediateDirectories: false)
        let second = session()
        XCTAssertFalse(second.canPersist)
        second.addTab(url: url("new"), load: false)
        close(second)
        XCTAssertEqual(try store.load().snapshot?.history.map(\.title), ["Old"])
    }

    func testErasingHistoryThatCannotBeOpenedSaysSo() throws {
        try prepare()
        try FileManager.default.removeItem(at: history)
        try FileManager.default.createDirectory(at: history, withIntermediateDirectories: false)
        let second = session()
        second.dismissNotice()
        XCTAssertNil(second.persistenceNotice)
        second.clearHistory()
        XCTAssertNotNil(second.persistenceNotice)
    }

    func testErasingHistoryAlsoErasesTheDamagedCopies() async throws {
        for clears in [true, false] {
            try prepare()
            try Data("damaged".utf8).write(to: history)
            let second = session()
            XCTAssertEqual(try copies().count, 1)
            if clears { second.clearHistory() } else { try await second.forgetSite(XCTUnwrap(BrowserSite(host: "example.test"))) }
            XCTAssertEqual(try copies(), [])
            close(second)
        }
    }

    // MARK: Unfinished visits

    /// Sends the start of a page and then closes the connection, as when Wi-Fi drops.
    private func droppingServer() async throws -> (listener: NWListener, url: URL) {
        let listener = try NWListener(using: .tcp, on: .any)
        let drops = Drops()
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
                let isWhole = data.map { String(decoding: $0, as: UTF8.self).contains("GET /whole") } ?? false
                let body = "<!doctype html><title>Daily</title><p>" + String(repeating: "word ", count: 2_000)
                let length = isWhole ? body.utf8.count : 1_000_000
                let head = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(length)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in
                    guard !isWhole else { return connection.cancel() }
                    drops.hold(connection)
                })
            }
        }
        listener.start(queue: .global())
        for _ in 0..<500 where listener.port == nil || listener.port == 0 { try await Task.sleep(for: .milliseconds(10)) }
        drop = { drops.drop() }
        return (listener, try XCTUnwrap(URL(string: "http://127.0.0.1:\(XCTUnwrap(listener.port).rawValue)/daily")))
    }
    private var drop: () -> Void = {}
    private final class Drops: @unchecked Sendable {
        private let lock = NSLock()
        private var held: [NWConnection] = []
        func hold(_ connection: NWConnection) { lock.withLock { held.append(connection) } }
        func drop() { for connection in lock.withLock({ held }) { connection.forceCancel() } }
    }
    private func eventually(_ what: String, _ done: () -> Bool) async throws {
        for _ in 0..<1_500 { if done() { return }; try await Task.sleep(for: .milliseconds(10)) }
        XCTFail("Timed out: \(what)")
    }

    func testADroppedConnectionRemovesOnlyItsOwnVisit() async throws {
        let server = try await droppingServer(); defer { server.listener.cancel() }
        // Yesterday ended with this page open, which also makes it one of the earlier tabs.
        try store.save(BrowserSnapshot(tabs: [TabRecord(title: "Daily", url: server.url)]))
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: .now)!
        try FileManager.default.setAttributes([.modificationDate: yesterday], ofItemAtPath: store.fileURL.path)
        let s = session()
        s.setProfileActive(true)
        let old = HistoryEntry(title: "Daily", url: server.url, visitedAt: yesterday)
        try XCTUnwrap(s.selectedTab?.recordHistoryVisit)(old, true)
        // Makes the session's spare copy.
        s.importBookmarks([Bookmark(title: "Saved", url: url("saved"))]); s.flushPersistence()
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.backupURL.path))

        let tab = try XCTUnwrap(s.selectedTab)
        tab.navigate(to: server.url)
        try await eventually("the visit is recorded") { s.history.count == 2 }
        drop()
        try await eventually("the page fails") { s.history.count == 1 }
        XCTAssertEqual(s.history.map(\.id), [old.id], "The earlier visit stays")
        s.flushPersistence()
        let days = await s.earlierTabs()
        XCTAssertEqual(days.map { $0.tabs.compactMap(\.url) }, [[server.url]], "Nobody asked to erase it from Earlier Tabs")
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.backupURL.path), "The spare copy stays")

        // A person's own deletion still erases it everywhere.
        s.removeHistory(old.id)
        let left = await s.earlierTabs()
        XCTAssertEqual(left, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.backupURL.path))
    }
}
#endif
