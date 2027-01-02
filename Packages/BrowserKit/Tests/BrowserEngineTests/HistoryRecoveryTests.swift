#if os(macOS)
import AppKit
import BrowserCore
import SQLite3
import XCTest
@testable import BrowserEngine

/// A history file that can't be read takes nothing else with it.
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
}
#endif
