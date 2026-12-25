import Foundation

public extension URL {
    /// The same for two addresses that always open the same page: with and without the slash
    /// WebKit adds to a bare site, or an empty fragment.
    var pageAddress: String {
        var parts = URLComponents(url: self, resolvingAgainstBaseURL: false)
        if parts?.fragment?.isEmpty == true { parts?.fragment = nil }
        if parts?.host != nil, parts?.path.isEmpty == true { parts?.path = "/" }
        return parts?.string ?? absoluteString
    }
}

/// The regular tabs as they were at the end of one day.
public struct TabBackup: Codable, Identifiable, Equatable, Sendable {
    /// When these tabs were last changed.
    public var savedAt: Date
    public var tabs: [TabRecord]
    public var id: Date { savedAt }

    /// Nil when there's nothing worth keeping: empty tabs aren't.
    public init?(savedAt: Date, tabs: [TabRecord]) {
        let pages = tabs.filter { $0.url.map(AddressResolver.isWebURL) == true }
        guard !pages.isEmpty else { return nil }
        self.savedAt = savedAt
        self.tabs = pages
    }
}

/// One small file per day, on this device only, keeping the newest seven days that had tabs.
/// Only regular tabs may be passed here. Not thread-safe: use it from one queue at a time.
public struct TabBackupStore: Sendable {
    public static let limit = 7
    public let directory: URL
    private let calendar: Calendar

    public init(directory: URL, calendar: Calendar = .current) {
        self.directory = directory
        self.calendar = calendar
    }

    /// Newest first. A file that can't be read is left out.
    public func load() -> [TabBackup] { files().reversed().compactMap(read) }

    /// Keeps `backup` as its day's copy, in place of an earlier one from the same day.
    public func save(_ backup: TabBackup) throws {
        let url = directory.appendingPathComponent(name(for: backup.savedAt))
        let existing: TabBackup?
        do { existing = try decode(url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { existing = nil }
        if existing?.tabs != backup.tabs { try write(backup, to: url) }
        let days = files()
        guard days.count > Self.limit else { return }
        // A damaged copy isn't a usable day and mustn't evict a good one.
        for old in days.filter({ read($0) != nil }).dropLast(Self.limit) {
            try FileManager.default.removeItem(at: old)
        }
    }

    /// Drops the tabs `matches` picks from every day.
    public func removeTabs(where matches: (URL) -> Bool) throws {
        for file in files() {
            guard let backup = read(file) else { continue }
            let kept = backup.tabs.filter { $0.url.map(matches) != true }
            guard kept.count != backup.tabs.count else { continue }
            if let left = TabBackup(savedAt: backup.savedAt, tabs: kept) { try write(left, to: file) }
            else { try FileManager.default.removeItem(at: file) }
        }
    }

    public func removeAll() throws {
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
    }

    // MARK: Files

    private static let suffix = ".json"

    /// Named by the day where the person is, so names sort by date.
    private func name(for date: Date) -> String {
        var gregorian = Calendar(identifier: .gregorian); gregorian.timeZone = calendar.timeZone
        let day = gregorian.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0) + Self.suffix
    }

    /// Oldest first. Anything else in the folder is left alone.
    private func files() -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.wholeMatch(of: /\d{4}-\d{2}-\d{2}\.json/) != nil }.sorted().map(directory.appendingPathComponent)
    }

    private func read(_ url: URL) -> TabBackup? {
        try? decode(url)
    }

    private func decode(_ url: URL) throws -> TabBackup {
        let saved = try JSONDecoder().decode(TabBackup.self, from: Data(contentsOf: url))
        guard let backup = TabBackup(savedAt: saved.savedAt, tabs: saved.tabs) else { throw CocoaError(.fileReadCorruptFile) }
        return backup
    }

    private func write(_ backup: TabBackup, to url: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(backup).write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
