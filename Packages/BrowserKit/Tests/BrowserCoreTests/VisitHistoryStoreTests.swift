@testable import BrowserCore
import Foundation
import Testing
import SQLite3

@Suite struct VisitHistoryStoreTests {
    private func withDatabase(_ test: (VisitHistoryStore, URL, OpaquePointer) throws -> Void) throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("history.sqlite")
        let store = try VisitHistoryStore(fileURL: url)
        var connection: OpaquePointer?
        defer { sqlite3_close(connection) }
        try #require(sqlite3_open(url.path, &connection) == SQLITE_OK)
        try test(store, url, #require(connection))
    }

    @Test func lockedOrNewerDatabaseIsPreserved() throws {
        try withDatabase { store, url, db in
            let entry = HistoryEntry(title: "Keep", url: URL(string: "https://example.test/")!)
            try store.record(entry, shared: true)
            try #require(sqlite3_exec(db, "BEGIN EXCLUSIVE", nil, nil, nil) == SQLITE_OK)
            #expect(throws: (any Error).self) { try store.clear(since: .distantPast) }
            try #require(sqlite3_exec(db, "ROLLBACK; PRAGMA user_version = 99", nil, nil, nil) == SQLITE_OK)
            #expect(throws: (any Error).self) { try VisitHistoryStore(fileURL: url) }
            #expect(try store.page() == [entry])
        }
    }

    @Test func onlyADamagedDatabaseIsReportedAsDamaged() throws {
        try withDatabase { _, url, db in
            func isDamaged() -> Bool {
                do { _ = try VisitHistoryStore(fileURL: url); return false }
                catch VisitHistoryError.damaged { return true }
                catch { return false }
            }
            #expect(!isDamaged())
            try #require(sqlite3_exec(db, "BEGIN EXCLUSIVE", nil, nil, nil) == SQLITE_OK)
            #expect(throws: VisitHistoryError.unavailable) { try VisitHistoryStore(fileURL: url) }
            try #require(sqlite3_exec(db, "ROLLBACK", nil, nil, nil) == SQLITE_OK)
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
            #expect(throws: VisitHistoryError.unavailable) { try VisitHistoryStore(fileURL: url) }
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            try #require(sqlite3_exec(db, "PRAGMA user_version = 99", nil, nil, nil) == SQLITE_OK)
            #expect(throws: VisitHistoryError.newerVersion) { try VisitHistoryStore(fileURL: url) }
            try Data(repeating: 0, count: 8_192).write(to: url)
            #expect(isDamaged())
        }
    }

    @Test func damagedDatabasesMoveWithTheirJournalsAndTheNewestTwoStay() throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("history.sqlite")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let other = root.appendingPathComponent("history-damaged-notes.txt")
        try Data("mine".utf8).write(to: other)
        #expect(try VisitHistoryStore(fileURL: url).lostHistoryThrough == nil)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        // The last two happen in the same second.
        for (number, time) in [date, date + 60, date + 60].enumerated() {
            for suffix in ["", "-journal", "-wal", "-shm"] { try Data("\(number)\(suffix)".utf8).write(to: root.appendingPathComponent("history.sqlite" + suffix)) }
            try VisitHistoryStore.setAside(url, at: time)
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
        #expect(names == ["00", "01"].flatMap { second in
            ["", "-journal", "-shm", "-wal"].map { "history-damaged-2027-01-15T0801\(second)Z.sqlite\($0)" }
        } + ["history-damaged-notes.txt"])
        #expect(try String(contentsOf: root.appendingPathComponent(names[1]), encoding: .utf8) == "1-journal")

        let start = Date.now, store = try VisitHistoryStore(fileURL: url)
        #expect(store.replacesDamagedFile)
        let lost = try #require(store.lostHistoryThrough)
        #expect(lost >= start - 1 && lost <= .now)
        let reopened = try VisitHistoryStore(fileURL: url)
        #expect(!reopened.replacesDamagedFile)
        #expect(reopened.lostHistoryThrough == lost)
        try reopened.eraseDamagedCopies()
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == ["history-damaged-notes.txt", "history.sqlite"])
    }

    @Test func conflictingDeletionIDsDoNotSilentlyDropACutoff() throws {
        try withDatabase { store, _, db in
            let id = UUID().uuidString
            let sql = "INSERT INTO site_history_deletions VALUES ('example.test','\(id)',1), ('example.com','\(id)',2)"
            try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
            #expect(throws: (any Error).self) { try store.siteHistoryDeletions() }
        }
    }

    @Test func equivalentVisitIDsRollBackTheMerge() throws {
        try withDatabase { store, _, db in
            let id = UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!
            try store.record(HistoryEntry(id: id, title: "Example", url: URL(string: "https://example.test")!), shared: true)
            let sql = "INSERT INTO visits SELECT lower(id), url, title, date, visits, typed, local, shared, search FROM visits"
            try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
            #expect(throws: (any Error).self) {
                try store.applyShared([], removedIDs: [], clearRanges: []) { Issue.record("Invalid merge committed") }
            }
            #expect(try store.sharedHistory().count == 2)
        }
    }

    @Test func damagedVisitCountsCannotOverflowSuggestionTotals() throws {
        try withDatabase { store, _, db in
            let url = URL(string: "https://example.test")!
            for _ in 0..<2 { try store.record(HistoryEntry(title: "Example", url: url), shared: false) }
            try #require(sqlite3_exec(db, "UPDATE visits SET visits = 9223372036854775807, typed = -1", nil, nil, nil) == SQLITE_OK)
            let entry = try #require(store.suggestionDelta().entries.first)
            #expect(entry.visitCount == 1_000_000)
            #expect(entry.typedCount == 0)
        }
    }

    @Test func registrableSitesMatchAtLabelBoundaries() throws {
        let site = try #require(BrowserSite(host: "WWW.News.Example.CO.UK."))
        #expect(site.domain == "example.co.uk")
        #expect(site.contains(host: ".other.example.co.uk"))
        #expect(!site.contains(host: "notexample.co.uk"))
        #expect(!site.contains(host: "example.co.uk.attacker.test"))
        #expect(BrowserSite(host: "a.foo.github.io")?.domain == "foo.github.io")
        #expect(BrowserSite(host: "foo.github.io") != BrowserSite(host: "bar.github.io"))
        #expect(BrowserSite(host: "a.b.ck")?.domain == "a.b.ck")
        #expect(BrowserSite(host: "a.www.ck")?.domain == "www.ck")
        #expect(BrowserSite(host: "a.食狮.公司.cn")?.domain == "xn--85x722f.xn--55qx5d.cn")
        #expect(BrowserSite(host: "127.1")?.domain == "127.0.0.1")
        #expect(BrowserSite(host: "128.0.0.1") != BrowserSite(host: "127.0.0.1"))
        #expect(BrowserSite(host: "[0:0::1]")?.domain == "::1")
        #expect(BrowserSite(host: "LOCALHOST.")?.domain == "localhost")
    }

    @Test func forgettingOneSitePersistsSyncMarkerAndInvalidatesHistoryDerivatives() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = root.appendingPathComponent("history.sqlite")
        let store = try VisitHistoryStore(fileURL: database)
        let old = HistoryEntry(title: "Old", url: URL(string: "https://a.example.co.uk/one")!, visitedAt: .distantPast)
        let remote = HistoryEntry(title: "Remote", url: URL(string: "http://b.example.co.uk:8080/two")!, visitedAt: .distantPast)
        let other = HistoryEntry(title: "Keep", url: URL(string: "https://notexample.co.uk")!)
        let site = try #require(BrowserSite(url: old.url))
        try store.migrate([old, other])
        try store.applyShared([old, remote, other], removedIDs: [], clearRanges: []) {}
        _ = try store.suggestionDelta()
        let markers = try store.forget(site)
        #expect(try store.page() == [other])
        #expect(try store.frequentDestinations(limit: 5) == [other])
        #expect(try store.suggestionDelta().changed == [old.url, remote.url])

        let reopened = try VisitHistoryStore(fileURL: database)
        #expect(try reopened.siteHistoryDeletions() == markers)
        try reopened.applyShared([other, old, remote], removedIDs: [], clearRanges: []) {}
        #expect(try reopened.page() == [other])
        let new = HistoryEntry(title: "New visit", url: old.url, visitedAt: .distantFuture)
        try reopened.applyShared([other, new], removedIDs: [], clearRanges: [], siteDeletions: Set(markers.values)) {}
        #expect(Set(try reopened.page().map(\.id)) == [new.id, other.id])

        let receivingDevice = try VisitHistoryStore()
        try receivingDevice.record(old, shared: false)
        try receivingDevice.applyShared([new, other], removedIDs: [], clearRanges: [], siteDeletions: Set(markers.values)) {}
        #expect(Set(try receivingDevice.page().map(\.id)) == [new.id, other.id])
    }
    @Test func retentionPagingAndIncrementalAggregates() throws {
        let store = try VisitHistoryStore(limit: 3)
        let repeated = URL(string: "https://docs.example.test/guide")!
        let other = URL(string: "https://other.example.test")!
        let now = Date()
        let first = HistoryEntry(title: "First", url: repeated, visitedAt: now.addingTimeInterval(-3))
        let typed = HistoryEntry(title: "Café Guide", url: repeated, visitedAt: now.addingTimeInterval(-2), typedCount: 1)
        let third = HistoryEntry(title: "Notes", url: other, visitedAt: now.addingTimeInterval(-1))
        let fourth = HistoryEntry(title: "Current", url: repeated, visitedAt: now)
        try store.migrate([first])
        try store.record(typed, shared: true)
        let seed = try store.suggestionDelta()
        #expect(seed.replacesHistory)
        let initial = try #require(seed.entries.first)
        #expect(initial.id == typed.id)
        #expect(initial.visitCount == 2)
        #expect(initial.typedCount == 1)
        try store.record(third, shared: false)
        try store.record(fourth, shared: false)
        #expect(try store.count == 3)
        #expect(try store.page(limit: 2) == [fourth, third])
        #expect(try store.page(offset: 2, limit: 2) == [typed])
        #expect(try store.page(search: "cafe") == [typed])
        let update = try store.suggestionDelta()
        #expect(!update.replacesHistory)
        #expect(update.changed == [repeated, other])
        #expect(update.entries.first { $0.address == repeated.absoluteString }?.visitCount == 2)
        #expect(try store.sharedHistory() == [typed])
        try store.clear(since: now.addingTimeInterval(-1))
        #expect(try store.page() == [typed])
        let afterPartialClear = try store.suggestionDelta()
        #expect(afterPartialClear.replacesHistory)
        #expect(afterPartialClear.entries.map(\.id) == [typed.id])
        try store.clear(since: .distantPast)
        #expect(try store.page().isEmpty)
        #expect(try store.suggestionDelta().entries.isEmpty)
    }

    @Test func frequentDestinationsAggregateLocalVisitsAndUseNewestTitle() throws {
        let store = try VisitHistoryStore()
        let now = Date(timeIntervalSinceReferenceDate: 500)
        let frequent = URL(string: "https://often.example/guide")!
        let recent = HistoryEntry(title: "Recent", url: URL(string: "https://recent.example")!, visitedAt: now)
        let remote = HistoryEntry(title: "Remote", url: URL(string: "https://remote.example")!, visitedAt: now, visitCount: 50)
        try store.migrate([
            HistoryEntry(title: "Old title", url: frequent, visitedAt: now.addingTimeInterval(-10), visitCount: 3),
            HistoryEntry(title: "New title", url: frequent, visitedAt: now.addingTimeInterval(-5)),
            recent
        ])
        try store.applyShared([recent, remote], removedIDs: [], clearRanges: [], saveSession: {})
        let ranked = try store.frequentDestinations(limit: 2)
        #expect(ranked.map(\.url) == [frequent, recent.url])
        #expect(ranked.first?.visitCount == 4)
        #expect(ranked.first?.title == "New title")
        #expect(try store.frequentDestinations(limit: 1).map(\.url) == [frequent])
        try store.clear(since: .distantPast)
        #expect(try store.frequentDestinations(limit: 6).isEmpty)
    }

    @Test func bulkReplacementDropsErasedVisitsAndRetainsBookmarks() throws {
        let store = try VisitHistoryStore()
        let visits = (0...256).map { number in
            HistoryEntry(title: "Visit \(number)", url: URL(string: "https://example.test/\(number)")!)
        }
        try store.migrate(visits)
        var index = LocalSuggestionIndex()
        index.updateBookmarks([Bookmark(title: "Saved destination", url: visits[0].url)])
        index.replaceVisits(try store.suggestionDelta().entries)
        #expect(index.matches("visit").count == 7)
        for visit in visits { try store.remove(visit.id) }
        let replacement = try store.suggestionDelta()
        #expect(replacement.replacesHistory)
        index.replaceVisits(replacement.entries)
        #expect(index.matches("visit").isEmpty)
        #expect(index.matches("saved").map(\.url) == [visits[0].url])
    }

    @Test func continuityEvictionPreservesLocalVisitsAndClearErasesThem() throws {
        let store = try VisitHistoryStore()
        let local = HistoryEntry(title: "Local", url: URL(string: "https://local.example.test")!)
        let remote = HistoryEntry(title: "Remote", url: URL(string: "https://remote.example.test")!)
        try store.record(local, shared: true)
        try store.applyShared([remote], removedIDs: [], clearRanges: [], saveSession: {})
        #expect(Set(try store.page().map(\.id)) == [remote.id, local.id])
        #expect(try store.sharedHistory() == [remote])
        try store.applyShared([], removedIDs: [remote.id],
                              clearRanges: [.distantPast...Date()], saveSession: {})
        #expect(try store.page().isEmpty)
    }

    @Test(arguments: [(seed: UInt64(1), limit: 600), (2, 600), (3, 2_000), (4, 50_000)])
    func sharedHistoryKeptInMemoryMatchesTheDatabase(seed: UInt64, limit: Int) throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("history.sqlite")
        let store = try VisitHistoryStore(fileURL: file, limit: limit)
        var random = SeededGenerator(seed: seed), clock = 0.0, entries: [HistoryEntry] = []
        func visit() -> HistoryEntry {
            clock += Double(Int.random(in: 0..<3, using: &random))
            // Clocks change, so a visit can also be older than the last.
            let date = Int.random(in: 0..<20, using: &random) == 0 ? clock - 40 : clock
            return HistoryEntry(id: random.uuid(), title: "Page", url: URL(string: "https://site\(Int.random(in: 0..<9, using: &random)).test/\(Int.random(in: 0..<70, using: &random))")!,
                                visitedAt: Date(timeIntervalSinceReferenceDate: date), typedCount: Int.random(in: 0...1, using: &random))
        }
        for step in 0..<1_600 {
            switch Int.random(in: 0..<200, using: &random) {
            case 0..<8:
                // The same visit recorded again: kept as it was, or shared, hidden or dated differently.
                guard var again = entries.randomElement(using: &random) else { break }
                if Bool.random(using: &random) { again.visitedAt += 7; again.visitCount += 1 }
                if Bool.random(using: &random) { again.url = visit().url }
                again.title = "Again \(step)"
                try store.record(again, shared: Bool.random(using: &random))
            case 8..<150:
                entries.append(visit()); try store.record(entries.last!, shared: Int.random(in: 0..<10, using: &random) > 0)
            case 150..<185:
                let titles = (0..<Int.random(in: 1...4, using: &random)).compactMap { _ in entries.randomElement(using: &random) }
                try store.updateTitles(titles.map { ($0.id, $0.url, "Title \(step)") })
            case 185..<195: if let entry = entries.randomElement(using: &random) { try store.remove(entry.id) }
            case 195..<198:
                let received = (0..<3).map { _ in visit() }
                try store.applyShared(Array(try store.sharedHistory().dropLast(2)) + received, removedIDs: [], clearRanges: []) {}
                entries += received
            case 198: try store.clear(since: Date(timeIntervalSinceReferenceDate: clock - 5))
            default: _ = try store.forget(#require(BrowserSite(host: "site\(Int.random(in: 0..<9, using: &random)).test")))
            }
            let shared = try store.sharedHistory()
            if step % 20 == 0 || step > 1_580 {
                #expect(try VisitHistoryStore(fileURL: file, limit: limit).sharedHistory() == shared, "seed \(seed), step \(step)")
            }
            #expect(try store.count <= limit + limit / 1_000, "seed \(seed), step \(step)")
        }
    }

    @Test func erasedHistoryIsListedUntilSyncHasIt() throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("history.sqlite")
        let visits = (0..<3).map { HistoryEntry(title: "Page", url: URL(string: "https://example.test/\($0)")!, visitedAt: Date(timeIntervalSinceReferenceDate: Double($0))) }
        let store = try VisitHistoryStore(fileURL: file)
        for visit in visits { try store.record(visit, shared: true) }
        try store.remove(visits[0].id); try store.remove(visits[0].id)
        let cleared = try store.clear(since: visits[2].visitedAt)
        #expect(cleared.range.contains(visits[2].visitedAt) && !cleared.range.contains(visits[1].visitedAt))
        // Another connection reads what is on disk.
        #expect(try VisitHistoryStore(fileURL: file).historyDeletions() == [visits[0].id: .visit, cleared.id: .range(cleared.range)])
        #expect(try store.sharedHistory() == [visits[1]])
        try store.forgetHistoryDeletions([visits[0].id])
        #expect(try VisitHistoryStore(fileURL: file).historyDeletions() == [cleared.id: .range(cleared.range)])
        #expect(!String(decoding: try Data(contentsOf: file), as: UTF8.self).contains("example.test/0"))
        // Received deletions are in the replica already.
        try store.applyShared([], removedIDs: [visits[1].id], clearRanges: [cleared.range]) {}
        #expect(try store.historyDeletions().count == 1)
    }

    @Test func erasingAlsoListsVisitsDatedAfterNow() throws {
        let store = try VisitHistoryStore()
        let site = try #require(BrowserSite(host: "example.org"))
        func visit(_ host: String, _ hours: Double) -> HistoryEntry {
            HistoryEntry(title: "Page", url: URL(string: "https://\(host)/\(UUID())")!, visitedAt: .now.addingTimeInterval(hours * 3_600))
        }
        let past = visit("example.org", -1), ahead = visit("example.org", 1), elsewhere = visit("example.com", 1)
        for entry in [past, ahead, elsewhere] { try store.record(entry, shared: true) }
        _ = try store.forget(site)
        #expect(try store.page() == [elsewhere])
        #expect(try store.historyDeletions() == [ahead.id: .visit])
        let cleared = try store.clear(since: .distantPast)
        #expect(cleared.range.upperBound <= .now)
        #expect(try store.count == 0)
        #expect(try store.historyDeletions() == [ahead.id: .visit, elsewhere.id: .visit, cleared.id: .range(cleared.range)])
    }

    @Test func aVisitRecordedAgainReadsAsTheDatabaseKeptIt() throws {
        let store = try VisitHistoryStore()
        let visit = HistoryEntry(title: "First", url: URL(string: "https://example.test/first")!, visitedAt: Date(timeIntervalSinceReferenceDate: 100))
        try store.record(visit, shared: true)
        #expect(try store.sharedHistory().map(\.id) == [visit.id])
        try store.record(visit, shared: false)
        #expect(try store.sharedHistory().isEmpty)
        var again = visit
        again.title = "Again"; again.visitedAt += 50; again.visitCount = 9
        try store.record(again, shared: true)
        let shown = try #require(try store.sharedHistory().first)
        #expect(shown.title == "Again")
        #expect(shown.visitedAt == visit.visitedAt && shown.visitCount == visit.visitCount)
        #expect(try store.page() == [shown])
    }

    #if DEBUG
    @Test func aVisitDoesNotReadSharedHistoryOrCountEveryVisitAgain() throws {
        let store = try VisitHistoryStore()
        func visit(_ number: Int) -> HistoryEntry {
            HistoryEntry(title: "Page", url: URL(string: "https://example.test/\(number)")!, visitedAt: Date(timeIntervalSinceReferenceDate: Double(number)))
        }
        for number in 0..<600 { try store.record(visit(number), shared: true) }
        #expect(try store.sharedHistory().count == 500)
        let statements = store.statementCount, rows = store.rowsRead
        for number in 600..<700 { try store.record(visit(number), shared: true); _ = try store.sharedHistory() }
        print("VISIT_COST statements=\(Double(store.statementCount - statements) / 100) rows=\(Double(store.rowsRead - rows) / 100)")
        #expect(store.statementCount - statements <= 800)
        #expect(store.rowsRead - rows <= 200)
        #expect(try store.sharedHistory().first?.url == visit(699).url)
    }
    #endif

    @Test func theOldestVisitsGoInGroups() throws {
        let store = try VisitHistoryStore(limit: 2_000)
        for number in 0..<2_300 {
            try store.record(HistoryEntry(title: "Page", url: URL(string: "https://example.test/\(number)")!,
                                          visitedAt: Date(timeIntervalSinceReferenceDate: Double(number))), shared: false)
        }
        #expect((2_000...2_002).contains(try store.count))
        #expect(try store.page(limit: 1).first?.url.lastPathComponent == "2299")
    }
}
