import BrowserCore
import Foundation

/// How Sort Tabs orders the tabs that aren't pinned.
public enum TabSort: String, CaseIterable, Identifiable, Sendable {
    case site, title, recent
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .site: "By Site"
        case .title: "By Title"
        case .recent: "By Last Used"
        }
    }
}

extension BrowserSession {
    /// Tabs whose page is already open in another tab of the same kind. One tab for each page is
    /// left out, and so is any tab that's pinned, on screen, in a split or in the middle of something.
    public func duplicateTabIDs(isPrivate: Bool) -> [UUID] {
        // Private tabs can each have their own sign-ins, so the same address isn't always the same page.
        struct Page: Hashable { let address: String, store: ObjectIdentifier? }
        var pages: [Page: [BrowserTab]] = [:]
        for tab in tabs where tab.isPrivate == isPrivate {
            guard let address = tab.url?.pageAddress else { continue }
            let store = isPrivate ? tab.websiteDataStore.map { ObjectIdentifier($0) } : nil
            if isPrivate, store == nil { continue }
            pages[Page(address: address, store: store), default: []].append(tab)
        }
        var closing = Set<UUID>()
        for same in pages.values where same.count > 1 {
            var spare = same.filter { !mustStayOpen($0) }
            // With nothing else holding the page open, the tab used last stays.
            if spare.count == same.count, let latest = spare.max(by: { $0.lastActiveAt < $1.lastActiveAt }) {
                spare.removeAll { $0 === latest }
            }
            closing.formUnion(spare.map(\.id))
        }
        return orderedTabs.map(\.id).filter(closing.contains)
    }

    /// The same order `sortTabs` would give, for tabs that aren't pinned.
    func sorted(_ unpinned: [BrowserTab], by sort: TabSort) -> [BrowserTab] {
        // The two tabs of a split move as one, placed by the first.
        var units: [[BrowserTab]] = [], placed = Set<UUID>()
        for tab in unpinned where !placed.contains(tab.id) {
            let partner = split(containing: tab.id)?.partner(of: tab.id).flatMap { id in unpinned.first { $0.id == id } }
            let unit = [tab] + (partner.map { [$0] } ?? [])
            placed.formUnion(unit.map(\.id)); units.append(unit)
        }
        // Start pages go last, in any order of the rest.
        let pages = units.filter { $0[0].url != nil }, blanks = units.filter { $0[0].url == nil }
        let ordered: [[BrowserTab]]
        switch sort {
        case .title:
            ordered = stable(pages) { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
        case .site:
            let names = Dictionary(uniqueKeysWithValues: pages.map { ($0[0].id, $0[0].url.flatMap { BrowserSite(url: $0)?.domain ?? $0.host } ?? "") })
            ordered = stable(pages) { names[$0.id, default: ""].localizedStandardCompare(names[$1.id, default: ""]) == .orderedAscending }
        case .recent:
            func used(_ tab: BrowserTab) -> Date { tab.id == selectedTabID ? .distantFuture : tab.lastActiveAt }
            ordered = stable(pages) { used($0) > used($1) }
        }
        return (ordered + blanks).flatMap { $0 }
    }

    /// Tabs that compare equal keep the order they were in.
    private func stable(_ units: [[BrowserTab]], _ before: (BrowserTab, BrowserTab) -> Bool) -> [[BrowserTab]] {
        units.enumerated().sorted { a, b in
            if before(a.element[0], b.element[0]) { return true }
            return !before(b.element[0], a.element[0]) && a.offset < b.offset
        }.map(\.element)
    }

    private func mustStayOpen(_ tab: BrowserTab) -> Bool {
        tab.isPinned || tab.id == selectedTabID || split(containing: tab.id) != nil || isBusy(tab)
    }
}
