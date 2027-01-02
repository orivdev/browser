import Foundation
import SQLite3

/// History this device erased, kept beside it until sync has saved the same deletion.
public enum HistoryDeletion: Equatable, Sendable {
    /// One visit, whose identifier the deletion has.
    case visit
    case range(ClosedRange<Date>)
}

/// Why the history database couldn't be used.
public enum VisitHistoryError: LocalizedError {
    /// SQLite says the file is corrupt, or no database at all. Trying again won't help.
    case damaged
    /// A newer version of the app made it.
    case newerVersion
    /// Anything else, most of which passes: a locked file, a full disk, no permission.
    case unavailable

    init(code: Int32) { self = [SQLITE_CORRUPT, SQLITE_NOTADB].contains(code & 0xFF) ? .damaged : .unavailable }
    public var errorDescription: String? { "The browsing history database could not be read or saved." }
}

/// A single SQLite connection protected by a lock. The session writes and pages
/// on the main actor; the suggestion actor reads and consumes its own change set.
public final class VisitHistoryStore: @unchecked Sendable {
    public static let maximumVisits = 50_000
    public static let sharedLimit = 500

    private let lock = NSLock()
    private let suggestionReaderLock = NSLock()
    private let db: OpaquePointer
    private let limit: Int
    private let fileURL: URL?
    /// When this database took the place of a damaged one. Nobody knows which older visits had been erased.
    public private(set) var lostHistoryThrough: Date?
    /// Whether it took that place just now.
    public private(set) var replacesDamagedFile = false
    private var suggestionChanges: Set<URL> = []
    private var suggestionsSeeded = false
    private static let suggestionDeltaLimit = 256
    /// The shared rows as they were last read, kept current so that a visit doesn't read them all again.
    /// Nil after a change it can't follow.
    private var sharedRows: [HistoryEntry]?
    /// At least as many rows as there are, or nil before the first count.
    private var rowBound: Int?
    /// Counting reads the whole index, so the oldest visits go in groups: about every fiftieth visit.
    private let trimSlack: Int
    #if DEBUG
    /// Statements run on this connection and rows they returned, for tests.
    private(set) var statementCount = 0, rowsRead = 0
    /// Lets a crash test look at the files on both sides of each commit.
    nonisolated(unsafe) static var probe: (() -> Void)?
    #endif

    public init(fileURL: URL? = nil, limit: Int = maximumVisits) throws {
        self.limit = max(1, limit)
        trimSlack = self.limit / 1_000
        self.fileURL = fileURL
        if let fileURL {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        var connection: OpaquePointer?
        let result = sqlite3_open(fileURL?.path ?? ":memory:", &connection)
        guard result == SQLITE_OK, let connection else {
            sqlite3_close(connection)
            throw VisitHistoryError(code: result)
        }
        db = connection
        try run("PRAGMA secure_delete = ON")
        let version = try query("PRAGMA user_version") { sqlite3_column_int($0, 0) }.first
        guard version == 0 || version == 1 else { throw VisitHistoryError.newerVersion }
        if version == 0 {
            // Noted together with the tables, so a crash can't leave a new database that doesn't know.
            // No other database has that table.
            replacesDamagedFile = try fileURL.map { try !Self.damagedCopies(beside: $0).isEmpty } ?? false
            try run("""
            BEGIN IMMEDIATE;
            CREATE TABLE IF NOT EXISTS visits (
                id TEXT PRIMARY KEY NOT NULL, url TEXT NOT NULL, title TEXT NOT NULL,
                date REAL NOT NULL, visits INTEGER NOT NULL, typed INTEGER NOT NULL,
                local INTEGER NOT NULL, shared INTEGER NOT NULL,
                search TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS history_date ON visits(date DESC, id);
            CREATE INDEX IF NOT EXISTS history_url ON visits(url, date DESC, id);
            CREATE INDEX IF NOT EXISTS history_shared ON visits(date DESC, id) WHERE shared = 1;
            CREATE TABLE IF NOT EXISTS migration (id INTEGER PRIMARY KEY);
            \(replacesDamagedFile ? "CREATE TABLE lost_history AS SELECT \(Date.now.timeIntervalSinceReferenceDate) AS through;" : "")
            PRAGMA user_version = 1;
            COMMIT;
            """)
        }
        // Additive tables. Older releases can still open the existing visits schema.
        try run("""
            CREATE TABLE IF NOT EXISTS site_history_deletions (
                domain TEXT PRIMARY KEY NOT NULL, id TEXT NOT NULL, through REAL NOT NULL
            )
            """)
        // A removed visit's identifier, or the range that was cleared. Never an address or a title.
        try run("CREATE TABLE IF NOT EXISTS history_deletions (id TEXT PRIMARY KEY NOT NULL, since REAL, through REAL)")
        if try !query("SELECT 1 FROM sqlite_master WHERE name = 'lost_history'", row: { _ in }).isEmpty {
            lostHistoryThrough = try query("SELECT through FROM lost_history") {
                Date(timeIntervalSinceReferenceDate: sqlite3_column_double($0, 0))
            }.first
        }
        if let fileURL {
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        }
    }

    deinit { sqlite3_close(db) }

    // MARK: Damaged files

    /// Moves a damaged database out of the way, under the time it happened, and keeps the newest two.
    /// Only for `VisitHistoryError.damaged`, and after every store on that file has gone.
    public static func setAside(_ fileURL: URL, at date: Date = .now) throws {
        let files = FileManager.default, folder = fileURL.deletingLastPathComponent()
        let taken = Set(try damagedCopies(beside: fileURL).keys)
        let style = Date.ISO8601FormatStyle(timeSeparator: .omitted).year().month().day().time(includingFractionalSeconds: false).timeZone(separator: .omitted)
        var date = date, name: String
        repeat {
            name = "history-damaged-\(date.formatted(style)).sqlite"
            date += 1
        } while taken.contains(name)
        // The database goes last. A journal left behind would be played back into the new one.
        for suffix in ["-journal", "-wal", "-shm", ""] {
            let file = folder.appendingPathComponent(fileURL.lastPathComponent + suffix)
            guard files.fileExists(atPath: file.path) else { continue }
            try files.moveItem(at: file, to: folder.appendingPathComponent(name + suffix))
        }
        for (_, old) in try damagedCopies(beside: fileURL).sorted(by: { $0.key < $1.key }).dropLast(2) {
            for file in old { try? files.removeItem(at: file) }
        }
    }

    /// The files of each database set aside, by its name. Names sort by time.
    private static func damagedCopies(beside fileURL: URL) throws -> [String: [URL]] {
        let folder = fileURL.deletingLastPathComponent()
        let copies = try FileManager.default.contentsOfDirectory(atPath: folder.path).compactMap { name in
            name.wholeMatch(of: /(history-damaged-\d{4}-\d{2}-\d{2}T\d{6}Z\.sqlite)(-journal|-wal|-shm)?/)
                .map { (String($0.1), folder.appendingPathComponent(name)) }
        }
        return Dictionary(grouping: copies, by: \.0).mapValues { $0.map(\.1) }
    }

    /// They hold addresses, so they go when the person erases history.
    public func eraseDamagedCopies() throws {
        guard let fileURL else { return }
        for file in try Self.damagedCopies(beside: fileURL).values.joined() { try FileManager.default.removeItem(at: file) }
    }

    public func migrate(_ entries: [HistoryEntry]) throws {
        // An already-migrated profile can launch without a write transaction
        // or checking retention across all existing rows.
        if try lock.withLock({ try migrationComplete() }) { return }
        try write(prune: true) {
            guard try !migrationComplete() else { return [] }
            var shared = Set<URL>()
            for entry in entries.sorted(by: { $0.visitedAt > $1.visitedAt }) where AddressResolver.isWebURL(entry.url) {
                let share = shared.count < Self.sharedLimit && shared.insert(entry.url).inserted
                try insert(entry, local: true, shared: share)
            }
            try run("INSERT INTO migration VALUES (1)")
            return entries.map(\.url)
        }
    }

    private func migrationComplete() throws -> Bool {
        try !query("SELECT id FROM migration WHERE id = 1") { sqlite3_column_int($0, 0) }.isEmpty
    }

    public func record(_ entry: HistoryEntry, shared: Bool) throws {
        guard AddressResolver.isWebURL(entry.url) else { return }
        var isAsRecorded = false
        try write(prune: true, adding: 1, sharedRows: { rows in
            // Recorded before, the visit keeps its old address, date and counts, or stops being shared.
            guard isAsRecorded, !rows.contains(where: { $0.id == entry.id }) else { return nil }
            return shared ? Self.adding(entry, to: rows) : rows
        }) {
            if shared { _ = try demoteShared(where: "url = ?", [.text(entry.url.absoluteString)]) }
            isAsRecorded = try insert(entry, local: true, shared: shared)
            return [entry.url]
        }
    }

    /// What `sharedHistory()` returns after `entry` is recorded as shared, or nil if only reading can tell.
    private static func adding(_ entry: HistoryEntry, to rows: [HistoryEntry]) -> [HistoryEntry]? {
        let address = entry.url.absoluteString
        // Rows carry the address as it reads back from the database.
        guard let url = URL(string: address) else { return nil }
        var added = entry
        added.url = url
        var rows = rows.filter { $0.url.absoluteString != address }
        let index = rows.firstIndex {
            $0.visitedAt == added.visitedAt ? $0.id.uuidString > added.id.uuidString : $0.visitedAt < added.visitedAt
        }
        rows.insert(added, at: index ?? rows.endIndex)
        return Array(rows.prefix(sharedLimit))
    }

    @discardableResult public func updateTitle(id: UUID, url: URL, title: String) throws -> Bool {
        try updateTitles([(id, url, title)])
    }

    /// Corrects the titles of visits already recorded, together. Visits that have gone stay gone.
    @discardableResult public func updateTitles(_ titles: [(id: UUID, url: URL, title: String)]) throws -> Bool {
        var updated: [UUID: String] = [:]
        try write(sharedRows: { rows in
            rows.map { row in
                var row = row
                if let title = updated[row.id] { row.title = title }
                return row
            }
        }) {
            try titles.flatMap { id, url, title in
                let urls = try query("""
                    UPDATE visits SET title = ?, search = ?
                    WHERE id = ? AND url = ? AND title != ? RETURNING url
                    """, [.text(title), .text(Self.fold(title + " " + url.absoluteString)), .text(id.uuidString), .text(url.absoluteString), .text(title)], row: readURL)
                if !urls.isEmpty { updated[id] = title }
                return urls
            }
        }
        return !updated.isEmpty
    }

    /// Returns the address of the visit it removed.
    @discardableResult public func remove(_ id: UUID) throws -> URL? {
        var removed: [URL] = []
        try write {
            try execute("INSERT OR IGNORE INTO history_deletions VALUES (?, NULL, NULL)", [.text(id.uuidString)])
            removed = try delete(where: "id = ?", [.text(id.uuidString)])
            return removed
        }
        return removed.first
    }

    /// Visits removed and ranges cleared that sync hasn't saved yet. They're written together with the
    /// deletion itself, so no crash can leave one without the other.
    public func historyDeletions() throws -> [UUID: HistoryDeletion] {
        let rows = try lock.withLock {
            try query("SELECT id, since, through FROM history_deletions") { row -> (UUID, HistoryDeletion) in
                guard let id = UUID(uuidString: string(row, 0)) else { throw VisitHistoryError.unavailable }
                guard sqlite3_column_type(row, 1) != SQLITE_NULL else { return (id, .visit) }
                let since = sqlite3_column_double(row, 1), through = sqlite3_column_double(row, 2)
                guard since <= through else { throw VisitHistoryError.unavailable }
                return (id, .range(Date(timeIntervalSinceReferenceDate: since)...Date(timeIntervalSinceReferenceDate: through)))
            }
        }
        return try Dictionary(rows, uniquingKeysWith: { _, _ in throw VisitHistoryError.unavailable })
    }

    /// Sync has these in its own file now.
    public func forgetHistoryDeletions(_ ids: Set<UUID>) throws {
        guard !ids.isEmpty else { return }
        try write(sharedRows: { $0 }) {
            for id in ids { try execute("DELETE FROM history_deletions WHERE id = ?", [.text(id.uuidString)]) }
            return []
        }
    }

    public func forget(_ site: BrowserSite) throws -> [UUID: SiteHistoryDeletion] {
        var deletions: [UUID: SiteHistoryDeletion] = [:]
        try write {
            let cutoff = Date.now
            try execute("""
                INSERT INTO site_history_deletions VALUES (?, ?, ?)
                ON CONFLICT(domain) DO UPDATE SET through = max(through, excluded.through)
                """, [.text(site.domain), .text(UUID().uuidString), .real(cutoff.timeIntervalSinceReferenceDate)])
            deletions = try readSiteHistoryDeletions()
            try listLaterVisits(than: cutoff) { site.contains($0) }
            return try deleteSiteVisits([site: Date(timeIntervalSinceReferenceDate: .greatestFiniteMagnitude)])
        }
        return deletions
    }

    public func siteHistoryDeletions() throws -> [UUID: SiteHistoryDeletion] {
        try lock.withLock { try readSiteHistoryDeletions() }
    }

    private func readSiteHistoryDeletions() throws -> [UUID: SiteHistoryDeletion] {
        let rows = try query("SELECT domain, id, through FROM site_history_deletions") { row in
            guard let site = BrowserSite(host: string(row, 0)), let id = UUID(uuidString: string(row, 1)) else { throw VisitHistoryError.unavailable }
            return (id, SiteHistoryDeletion(site: site, through: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(row, 2))))
        }
        return try Dictionary(rows, uniquingKeysWith: { _, _ in throw VisitHistoryError.unavailable })
    }

    private func deleteSiteVisits(_ cutoffs: [BrowserSite: Date]) throws -> [URL] {
        guard !cutoffs.isEmpty else { return [] }
        let urls = try query("SELECT DISTINCT url FROM visits", row: readURL)
        var changed: [URL] = []
        for url in urls {
            guard let site = BrowserSite(url: url), let through = cutoffs[site] else { continue }
            changed += try delete(where: "url = ? AND date <= ?", [.text(url.absoluteString), .real(through.timeIntervalSinceReferenceDate)])
        }
        return changed
    }

    /// Lists each visit dated after `date`, as from a device whose clock is fast. A deletion up to now
    /// doesn't cover those, and one that reaches further would also erase visits still to come.
    private func listLaterVisits(than date: Date, where isErased: (URL) -> Bool = { _ in true }) throws {
        let later = try query("SELECT id, url FROM visits WHERE date > ?", [.real(date.timeIntervalSinceReferenceDate)]) { (string($0, 0), URL(string: string($0, 1))) }
        for (id, url) in later where url.map(isErased) != false {
            try execute("INSERT OR IGNORE INTO history_deletions VALUES (?, NULL, NULL)", [.text(id)])
        }
    }

    /// `historyDeletions` lists the cleared range, and any visit dated after it, until sync has them.
    @discardableResult public func clear(since: Date) throws -> (id: UUID, range: ClosedRange<Date>) {
        let id = UUID(), range = since...max(since, .now)
        try write(invalidateSuggestions: true) {
            try execute("INSERT INTO history_deletions VALUES (?, ?, ?)", [
                .text(id.uuidString), .real(range.lowerBound.timeIntervalSinceReferenceDate), .real(range.upperBound.timeIntervalSinceReferenceDate)
            ])
            try listLaterVisits(than: range.upperBound)
            if since == .distantPast {
                try run("DELETE FROM visits")
            } else {
                try execute("DELETE FROM visits WHERE date >= ?", [.real(since.timeIntervalSinceReferenceDate)])
            }
            return []
        }
        return (id, range)
    }

    public var count: Int {
        get throws { try lock.withLock { try countRows() } }
    }

    public func page(search: String = "", offset: Int = 0, limit: Int = 100) throws -> [HistoryEntry] {
        try lock.withLock {
            if search.isEmpty {
                return try query("SELECT \(columns) FROM visits ORDER BY date DESC, id LIMIT ? OFFSET ?",
                                 [.int(limit), .int(offset)], row: readEntry)
            }
            return try query("SELECT \(columns) FROM visits WHERE instr(search, ?) > 0 ORDER BY date DESC, id LIMIT ? OFFSET ?",
                             [.text(Self.fold(search)), .int(limit), .int(offset)], row: readEntry)
        }
    }

    public func recentDistinct(limit: Int) throws -> [HistoryEntry] {
        try lock.withLock {
            try query("""
                SELECT \(columns) FROM visits AS candidate
                WHERE id = (SELECT id FROM visits WHERE url = candidate.url ORDER BY date DESC, id LIMIT 1)
                ORDER BY date DESC, id LIMIT ?
                """, [.int(limit)], row: readEntry)
        }
    }

    /// Rank destinations by total local visits, with the newest local title.
    public func frequentDestinations(limit: Int) throws -> [HistoryEntry] {
        guard limit > 0 else { return [] }
        return try lock.withLock {
            try query("""
                WITH ranked AS (
                    SELECT url, sum(visits) AS frequency, max(date) AS latestDate
                    FROM visits WHERE local = 1 GROUP BY url
                    ORDER BY frequency DESC, latestDate DESC, url LIMIT ?
                )
                SELECT latest.id, latest.url, latest.title, latest.date, ranked.frequency, latest.typed
                FROM ranked JOIN visits AS latest ON latest.id = (
                    SELECT id FROM visits WHERE url = ranked.url AND local = 1 ORDER BY date DESC, id LIMIT 1
                )
                ORDER BY ranked.frequency DESC, ranked.latestDate DESC, ranked.url
                """, [.int(limit)], row: readEntry)
        }
    }

    public func sharedHistory() throws -> [HistoryEntry] {
        try lock.withLock {
            if let sharedRows { return sharedRows }
            let rows = try query("SELECT \(columns) FROM visits WHERE shared = 1 ORDER BY date DESC, id", row: readEntry)
            sharedRows = rows
            return rows
        }
    }

    /// The continuity journal retries this operation if either store fails.
    public func applyShared(_ entries: [HistoryEntry], removedIDs: Set<UUID>,
                            clearRanges: [ClosedRange<Date>], siteDeletions: Set<SiteHistoryDeletion> = [],
                            saveSession: () throws -> Void) throws {
        try write(prune: true) {
            var changed = Set<URL>()
            let localCutoffs = SiteHistoryDeletion.cutoffs(try readSiteHistoryDeletions().values)
            let incoming = Set(entries.map(\.id))
            let previous = try query("SELECT \(columns) FROM visits WHERE shared = 1", row: readEntry)
            for entry in previous where !incoming.contains(entry.id) {
                let id = Binding.text(entry.id.uuidString)
                _ = try demoteShared(where: "id = ?", [id])
                changed.insert(entry.url)
            }
            for id in removedIDs { changed.formUnion(try delete(where: "id = ?", [.text(id.uuidString)])) }
            let previousByID = try Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { _, _ in throw VisitHistoryError.unavailable })
            for entry in entries where entry != previousByID[entry.id] && AddressResolver.isWebURL(entry.url) {
                if !localCutoffs.isEmpty, let site = BrowserSite(url: entry.url),
                   let through = localCutoffs[site], entry.visitedAt <= through { continue }
                try insert(entry, local: false, shared: true)
                changed.insert(entry.url)
            }
            for range in clearRanges {
                changed.formUnion(try delete(where: "date BETWEEN ? AND ?", [
                    .real(range.lowerBound.timeIntervalSinceReferenceDate), .real(range.upperBound.timeIntervalSinceReferenceDate)
                ]))
            }
            changed.formUnion(try deleteSiteVisits(SiteHistoryDeletion.cutoffs(siteDeletions)))
            try saveSession()
            return Array(changed)
        }
    }

    public struct SuggestionVisit: Sendable {
        public let id: UUID
        public let address: String
        public let title: String
        public let visitedAt: Date
        public var visitCount: Int
        public var typedCount: Int
    }

    /// The first read returns all URL aggregates. Subsequent reads include
    /// only changed URLs, including those that no longer have any visits.
    public func suggestionDelta() throws -> (entries: [SuggestionVisit], changed: Set<URL>, replacesHistory: Bool) {
        try suggestionReaderLock.withLock { try readSuggestionDelta() }
    }

    private func readSuggestionDelta() throws -> (entries: [SuggestionVisit], changed: Set<URL>, replacesHistory: Bool) {
        while true {
            if let delta = try lock.withLock({ () throws -> ([SuggestionVisit], Set<URL>, Bool)? in
                if suggestionsSeeded && suggestionChanges.count <= Self.suggestionDeltaLimit {
                    let delta = try takeSuggestionChanges()
                    return (delta.entries, delta.changed, false)
                }
                suggestionsSeeded = true
                suggestionChanges.removeAll()
                return nil
            }) { return delta }

            do {
                // Release the connection between batches so the start page and
                // navigation can read or write while the suggestion actor seeds.
                var entries: [SuggestionVisit] = []
                var positions: [String: Int] = [:]
                var cursor: Int64 = 0
                while true {
                    let previous = cursor
                    let batch = try lock.withLock {
                        try query("SELECT \(columns), rowid FROM visits WHERE rowid > ? ORDER BY rowid LIMIT 256",
                                  [.int(Int(previous))]) { (try readSuggestionVisit($0), sqlite3_column_int64($0, 6)) }
                    }
                    guard let last = batch.last else { break }
                    cursor = last.1
                    for (entry, _) in batch {
                        if let position = positions[entry.address] {
                            entries[position] = Self.combine(entries[position], entry)
                        } else {
                            positions[entry.address] = entries.count
                            entries.append(entry)
                        }
                    }
                }
                let delta = try lock.withLock { () throws -> (entries: [SuggestionVisit], changed: Set<URL>)? in
                    guard suggestionsSeeded, suggestionChanges.count <= Self.suggestionDeltaLimit else {
                        suggestionsSeeded = false
                        return nil
                    }
                    return try takeSuggestionChanges()
                }
                guard let (updates, changed) = delta else { continue }
                for url in changed {
                    guard let position = positions.removeValue(forKey: url.absoluteString) else { continue }
                    let last = entries.count - 1
                    if position != last {
                        entries.swapAt(position, last)
                        positions[entries[position].address] = position
                    }
                    entries.removeLast()
                }
                entries.append(contentsOf: updates)
                return (entries, [], true)
            } catch {
                lock.withLock { suggestionsSeeded = false }
                throw error
            }
        }
    }

    private static func combine(_ previous: SuggestionVisit, _ entry: SuggestionVisit) -> SuggestionVisit {
        let useEntry = entry.visitedAt > previous.visitedAt
            || (entry.visitedAt == previous.visitedAt && entry.id.uuidString < previous.id.uuidString)
        var result = useEntry ? entry : previous
        result.visitCount = min(1_000_000, entry.visitCount + previous.visitCount)
        result.typedCount = min(1_000_000, entry.typedCount + previous.typedCount)
        return result
    }

    private func takeSuggestionChanges() throws -> (entries: [SuggestionVisit], changed: Set<URL>) {
        let entries = try suggestionChanges.flatMap { url in
            try query("""
                SELECT latest.id, latest.url, latest.title, latest.date, counts.visits, counts.typed
                FROM (SELECT \(columns) FROM visits WHERE url = ? ORDER BY date DESC, id LIMIT 1) AS latest
                CROSS JOIN (SELECT min(1000000, sum(visits)) AS visits, min(1000000, sum(typed)) AS typed
                            FROM visits WHERE url = ?) AS counts
                """, [.text(url.absoluteString), .text(url.absoluteString)], row: readSuggestionVisit)
        }
        let changed = suggestionChanges
        suggestionChanges.removeAll()
        return (entries, changed)
    }

    /// `added` is how many visits the change adds, if it's known. A change that adds any must prune.
    /// `sharedRows` follows the change in the rows already read; without it they're read again when next needed.
    private func write(prune: Bool = false, adding added: Int? = nil, invalidateSuggestions: Bool = false,
                       sharedRows follow: (([HistoryEntry]) -> [HistoryEntry]?)? = nil, _ changes: () throws -> [URL]) throws {
        try lock.withLock {
            let rows = sharedRows
            // Whatever goes wrong below, the rows are read again rather than guessed.
            sharedRows = nil
            try run("BEGIN IMMEDIATE")
            do {
                let changed = try changes()
                var evicted: [URL] = [], trimmed = false
                if prune {
                    if let added, let bound = rowBound, bound + added <= limit + trimSlack {
                        rowBound = bound + added
                    } else {
                        rowBound = nil
                        let count = try countRows()
                        if count > limit {
                            evicted = try delete(where: "id IN (SELECT id FROM visits ORDER BY date DESC, id LIMIT -1 OFFSET ?)", [.int(limit)])
                            trimmed = true
                        }
                        rowBound = min(count, limit)
                    }
                    let extraShared = try query("SELECT id FROM visits WHERE shared = 1 ORDER BY date DESC, id LIMIT -1 OFFSET ?",
                                                [.int(Self.sharedLimit)]) { string($0, 0) }
                    for id in extraShared { evicted += try demoteShared(where: "id = ?", [.text(id)]) }
                }
                #if DEBUG
                Self.probe?()
                #endif
                try run("COMMIT")
                #if DEBUG
                Self.probe?()
                #endif
                // The oldest visits can include shared ones.
                if !trimmed, let rows { sharedRows = follow?(rows) }
                if invalidateSuggestions {
                    suggestionsSeeded = false
                    suggestionChanges.removeAll()
                } else if suggestionsSeeded {
                    suggestionChanges.formUnion(changed)
                    suggestionChanges.formUnion(evicted)
                }
            } catch {
                try? run("ROLLBACK")
                rowBound = nil
                throw error
            }
        }
    }

    private let columns = "id, url, title, date, visits, typed"

    /// A visit recorded before keeps its address, date and counts. Returns whether the row is as given.
    @discardableResult private func insert(_ entry: HistoryEntry, local: Bool, shared: Bool) throws -> Bool {
        try query("""
            INSERT INTO visits VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET title = excluded.title, search = excluded.search, shared = excluded.shared
            RETURNING url, date, visits, typed
            """, [.text(entry.id.uuidString), .text(entry.url.absoluteString), .text(entry.title),
                  .real(entry.visitedAt.timeIntervalSinceReferenceDate), .int(entry.visitCount), .int(entry.typedCount),
                  .int(local ? 1 : 0), .int(shared ? 1 : 0), .text(Self.fold(entry.title + " " + entry.url.absoluteString))]) { row in
            string(row, 0) == entry.url.absoluteString && sqlite3_column_double(row, 1) == entry.visitedAt.timeIntervalSinceReferenceDate
                && sqlite3_column_int64(row, 2) == entry.visitCount && sqlite3_column_int64(row, 3) == entry.typedCount
        }.first == true
    }

    private func demoteShared(where predicate: String, _ values: [Binding]) throws -> [URL] {
        try execute("UPDATE visits SET shared = 0 WHERE shared = 1 AND (\(predicate))", values)
        // Received visits are only a projection until this device visits them itself.
        return try delete(where: "local = 0 AND shared = 0 AND (\(predicate))", values)
    }

    private func delete(where predicate: String, _ values: [Binding]) throws -> [URL] {
        try query("DELETE FROM visits WHERE \(predicate) RETURNING url", values, row: readURL)
    }

    private func countRows() throws -> Int {
        try query("SELECT count(*) FROM visits") { Int(sqlite3_column_int64($0, 0)) }.first ?? 0
    }

    private static func fold(_ string: String) -> String {
        string.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    private func readSuggestionVisit(_ statement: OpaquePointer) throws -> SuggestionVisit {
        guard let id = UUID(uuidString: string(statement, 0)) else { throw VisitHistoryError.unavailable }
        return SuggestionVisit(id: id, address: string(statement, 1), title: string(statement, 2),
                               visitedAt: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(statement, 3)),
                               visitCount: min(1_000_000, max(1, Int(sqlite3_column_int64(statement, 4)))),
                               typedCount: min(1_000_000, max(0, Int(sqlite3_column_int64(statement, 5)))))
    }

    private func readEntry(_ statement: OpaquePointer) throws -> HistoryEntry {
        guard let id = UUID(uuidString: string(statement, 0)), let url = URL(string: string(statement, 1)) else { throw VisitHistoryError.unavailable }
        return HistoryEntry(id: id, title: string(statement, 2), url: url,
                            visitedAt: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(statement, 3)),
                            visitCount: Int(sqlite3_column_int64(statement, 4)), typedCount: Int(sqlite3_column_int64(statement, 5)))
    }

    private func readURL(_ statement: OpaquePointer) throws -> URL {
        guard let url = URL(string: string(statement, 0)) else { throw VisitHistoryError.unavailable }
        return url
    }

    private func string(_ statement: OpaquePointer, _ column: Int32) -> String {
        guard let bytes = sqlite3_column_text(statement, column) else { return "" }
        return String(decoding: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(statement, column))), as: UTF8.self)
    }

    private enum Binding { case text(String), int(Int), real(Double) }
    /// What a statement that didn't work says about the file.
    private var failure: VisitHistoryError { VisitHistoryError(code: sqlite3_errcode(db)) }

    private func run(_ sql: String) throws {
        #if DEBUG
        statementCount += 1
        #endif
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw failure }
    }

    private func execute(_ sql: String, _ values: [Binding]) throws {
        _ = try query(sql, values) { _ in () }
    }

    private func query<T>(_ sql: String, _ values: [Binding] = [], row: (OpaquePointer) throws -> T) throws -> [T] {
        #if DEBUG
        statementCount += 1
        #endif
        var prepared: OpaquePointer?
        defer { sqlite3_finalize(prepared) }
        guard sqlite3_prepare_v2(db, sql, -1, &prepared, nil) == SQLITE_OK, let prepared else { throw failure }
        for (index, value) in values.enumerated() {
            let slot = Int32(index + 1)
            let result: Int32
            switch value {
            case .text(let text):
                result = text.withCString {
                    sqlite3_bind_text(prepared, slot, $0, Int32(text.utf8.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                }
            case .int(let value): result = sqlite3_bind_int64(prepared, slot, Int64(value))
            case .real(let value): result = sqlite3_bind_double(prepared, slot, value)
            }
            guard result == SQLITE_OK else { throw VisitHistoryError.unavailable }
        }
        var rows: [T] = []
        var status = sqlite3_step(prepared)
        while status == SQLITE_ROW {
            rows.append(try row(prepared))
            status = sqlite3_step(prepared)
        }
        guard status == SQLITE_DONE else { throw failure }
        #if DEBUG
        rowsRead += rows.count
        #endif
        return rows
    }
}
