import Foundation

/// The order of a list of logins and notes.
public enum VaultSort: String, CaseIterable, Sendable, Identifiable {
    case title, website, recentlyChanged, recentlyAdded

    public var id: Self { self }

    /// `entries` in this order. Ties fall back to the title, so the list never jumps around.
    public func sorted(_ entries: [VaultEntry]) -> [VaultEntry] {
        let keyed = entries.map { (entry: $0, title: Self.title($0), site: self == .website ? Self.site($0) : "") }
        return keyed.sorted { a, b in
            switch self {
            case .title: break
            case .website where a.site != b.site:
                // Items without a website come last.
                if a.site.isEmpty != b.site.isEmpty { return b.site.isEmpty }
                return a.site.localizedStandardCompare(b.site) == .orderedAscending
            case .recentlyChanged where a.entry.modifiedAt != b.entry.modifiedAt: return a.entry.modifiedAt > b.entry.modifiedAt
            case .recentlyAdded where a.entry.createdAt != b.entry.createdAt: return a.entry.createdAt > b.entry.createdAt
            default: break
            }
            let order = a.title.localizedStandardCompare(b.title)
            return order == .orderedSame ? a.entry.id.uuidString < b.entry.id.uuidString : order == .orderedAscending
        }.map(\.entry)
    }

    private static func title(_ entry: VaultEntry) -> String { entry.title.isEmpty ? site(entry) : entry.title }

    private static func site(_ entry: VaultEntry) -> String {
        guard let host = entry.sites.first.flatMap(URL.init(string:))?.host(percentEncoded: false) else { return "" }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
