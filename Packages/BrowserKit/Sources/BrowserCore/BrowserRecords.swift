import Foundation

public enum TabContent: Codable, Hashable, Sendable {
    case home, web
    public var symbol: String { self == .home ? "safari" : "globe" }
}

public struct TabRecord: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var url: URL?
    public var isPinned: Bool
    public var content: TabContent
    var retiredDestination = false

    public init(id: UUID = UUID(), title: String = "New tab", url: URL? = nil, isPinned: Bool = false, content: TabContent? = nil) {
        self.id = id
        self.title = title
        self.url = url
        self.isPinned = isPinned
        self.content = content ?? (url == nil ? .home : .web)
    }

    private struct LegacyContentKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }
    private enum CodingKeys: String, CodingKey { case id, title, url, isPinned, content }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        title = try values.decode(String.self, forKey: .title)
        url = try values.decodeIfPresent(URL.self, forKey: .url)
        isPinned = try values.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        if values.contains(.content) {
            let kind = try values.nestedContainer(keyedBy: LegacyContentKey.self, forKey: .content)
            if kind.allKeys.count == 1, let key = kind.allKeys.first, ["workspace", "dashboard", "conversation"].contains(key.stringValue) {
                retiredDestination = true; content = .home; url = nil
            } else { content = try values.decode(TabContent.self, forKey: .content) }
        } else { content = url == nil ? .home : .web }
    }
}

public struct Bookmark: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var url: URL
    public var createdAt: Date

    public init(id: UUID = UUID(), title: String, url: URL, createdAt: Date = Date()) {
        self.id = id
        self.title = title
        self.url = url
        self.createdAt = createdAt
    }
}

public struct HistoryEntry: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var url: URL
    public var visitedAt: Date
    public var visitCount: Int
    public var typedCount: Int

    public init(id: UUID = UUID(), title: String, url: URL, visitedAt: Date = Date(), visitCount: Int = 1, typedCount: Int = 0) {
        self.id = id
        self.title = title
        self.url = url
        self.visitCount = min(max(1, visitCount), 1_000_000)
        self.typedCount = min(max(0, typedCount), 1_000_000)
        self.visitedAt = visitedAt
    }
    private enum CodingKeys: String, CodingKey { case id, title, url, visitedAt, visitCount, typedCount }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        title = try values.decode(String.self, forKey: .title)
        url = try values.decode(URL.self, forKey: .url)
        visitedAt = try values.decode(Date.self, forKey: .visitedAt)
        visitCount = min(max(1, try values.decodeIfPresent(Int.self, forKey: .visitCount) ?? 1), 1_000_000)
        typedCount = min(max(0, try values.decodeIfPresent(Int.self, forKey: .typedCount) ?? 0), 1_000_000)
    }
}

public struct BrowserSnapshot: Codable, Equatable, Sendable {
    public var version: Int
    public var tabs: [TabRecord]
    public var selectedTabID: UUID?
    public var bookmarks: [Bookmark]
    public var history: [HistoryEntry]
    public var legacyBookmarksImported: Bool?
    public var appliedOpenRequests: Set<UUID>?
    /// When each tab was last selected or left, keyed by tab id. Local to this device.
    public var tabLastActive: [String: Date]?
    /// Tabs closed by auto-archive, newest first. Local to this device.
    public var archivedTabs: [ArchivedTab]?
    /// Pairs of tabs shown side by side. Local to this device.
    public var splits: [TabSplit]?
    /// The last changes from sync that are in this session. Local to this device; older versions ignore it.
    public var appliedJournal: UUID?

    public init(tabs: [TabRecord] = [], selectedTabID: UUID? = nil,
                bookmarks: [Bookmark] = [], history: [HistoryEntry] = [], legacyBookmarksImported: Bool = false, appliedOpenRequests: Set<UUID> = []) {
        version = 3
        self.tabs = tabs
        self.selectedTabID = selectedTabID
        self.bookmarks = bookmarks
        self.history = history
        self.legacyBookmarksImported = legacyBookmarksImported
        self.appliedOpenRequests = appliedOpenRequests
    }

    public func sanitized() -> BrowserSnapshot {
        var result = self
        var identifiers = Set<UUID>()
        result.tabs = tabs.filter { record in
            guard !record.retiredDestination, identifiers.insert(record.id).inserted else { return false }
            return record.url.map(AddressResolver.isWebURL) ?? true
        }
        if !result.tabs.contains(where: { $0.id == selectedTabID }) {
            result.selectedTabID = result.tabs.first?.id
        }
        result.bookmarks = bookmarks.filter { AddressResolver.isBookmarkURL($0.url) }
        result.history = Array(history.filter { AddressResolver.isWebURL($0.url) }.prefix(500))
        result.archivedTabs = archivedTabs.map { archived in
            Array(archived.filter { $0.record.url.map(AddressResolver.isWebURL) == true }.prefix(ArchivedTab.limit))
        }
        if let splits {
            var used = Set<UUID>()
            let ids = Set(result.tabs.map(\.id))
            result.splits = splits.filter {
                $0.leading != $0.trailing && ids.contains($0.leading) && ids.contains($0.trailing)
                    && used.insert($0.leading).inserted && used.insert($0.trailing).inserted
            }.map { var split = $0; split.fraction = TabSplit.clamp(split.fraction); return split }
            if result.splits?.isEmpty == true { result.splits = nil }
        }
        if let activity = tabLastActive {
            let ids = Set(result.tabs.map(\.id.uuidString))
            result.tabLastActive = activity.filter { ids.contains($0.key) }
        }
        return result
    }
}

/// Two tabs shown side by side in one window. `fraction` is the leading pane's share of the width.
public struct TabSplit: Codable, Identifiable, Equatable, Sendable {
    public static let defaultFraction = 0.5
    /// Neither pane may take less than this share of the width.
    public static let minimumFraction = 0.2
    public var id: UUID
    public var leading: UUID
    public var trailing: UUID
    public var fraction: Double

    public init(id: UUID = UUID(), leading: UUID, trailing: UUID, fraction: Double = TabSplit.defaultFraction) {
        self.id = id
        self.leading = leading
        self.trailing = trailing
        self.fraction = Self.clamp(fraction)
    }

    public var tabIDs: [UUID] { [leading, trailing] }
    public func contains(_ tabID: UUID?) -> Bool { tabID == leading || tabID == trailing }
    public func partner(of tabID: UUID?) -> UUID? {
        tabID == leading ? trailing : tabID == trailing ? leading : nil
    }
    public static func clamp(_ fraction: Double) -> Double {
        guard fraction.isFinite else { return defaultFraction }
        return min(max(fraction, minimumFraction), 1 - minimumFraction)
    }
}

/// A tab that auto-archive closed after it went unused, kept so it can be found and reopened.
public struct ArchivedTab: Codable, Identifiable, Equatable, Sendable {
    /// The archive keeps the newest tabs, up to this many.
    public static let limit = 200
    public var record: TabRecord
    public var archivedAt: Date
    public var id: UUID { record.id }

    public init(record: TabRecord, archivedAt: Date) {
        self.record = record
        self.archivedAt = archivedAt
    }
}

/// How long a tab may go unused before auto-archive closes it. Off unless chosen.
public enum AutoArchivePolicy: String, CaseIterable, Codable, Sendable {
    public static let key = "autoArchiveIdleTabs"
    case never = "Never", twelveHours = "After 12 hours", oneDay = "After 1 day",
         oneWeek = "After 1 week", thirtyDays = "After 30 days"

    /// "1 day", for sentences such as "Tabs unused for 1 day are archived".
    public var durationText: String {
        switch self {
        case .never: "never"
        case .twelveHours: "12 hours"
        case .oneDay: "1 day"
        case .oneWeek: "1 week"
        case .thirtyDays: "30 days"
        }
    }

    public var interval: TimeInterval? {
        switch self {
        case .never: nil
        case .twelveHours: 12 * 3600
        case .oneDay: 24 * 3600
        case .oneWeek: 7 * 24 * 3600
        case .thirtyDays: 30 * 24 * 3600
        }
    }
}
