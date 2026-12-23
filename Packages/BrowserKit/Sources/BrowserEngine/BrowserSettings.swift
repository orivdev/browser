import BrowserCore
import Foundation
import Observation
import WebKit

/// The zoom kept for one site, and when it was last changed.
public struct SiteZoom: Codable, Equatable, Sendable {
    public static let range = 0.5...3.0
    public var zoom: Double
    public var changed = Date()
}

/// A device-local preference shared by regular profiles and profile-less sessions.
@MainActor @Observable
public final class PrivateTabIsolation {
    private static let key = "browser.isolatePrivateTabs"
    @ObservationIgnored private let defaults: UserDefaults?
    public var isEnabled: Bool { didSet { defaults?.set(isEnabled, forKey: Self.key) } }

    public init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        isEnabled = defaults?.object(forKey: Self.key) as? Bool ?? true
    }
}

@MainActor @Observable
public final class BrowserSettings {
    public let privacy: BrowserPrivacy
    public let privateTabIsolation: PrivateTabIsolation
    public let developerTools: DeveloperTools
    public var searchEngine: SearchEngine { didSet { defaults?.set(searchEngine.rawValue, forKey: "browser.searchEngine") } }
    public var restoreTabs: Bool { didSet { defaults?.set(restoreTabs, forKey: "browser.restoreTabs") } }
    public var defaultZoom: Double {
        didSet {
            defaults?.set(defaultZoom, forKey: "browser.defaultZoom")
            if defaultZoom != oldValue { onZoomChanged?() }
        }
    }
    /// Zoom the person chose on a site, by its address without "www.". It stays on this device
    /// because it suits this screen, and like permissions it names sites that were visited.
    public private(set) var siteZooms: [String: SiteZoom] = [:]
    @ObservationIgnored private var privateZooms: [String: SiteZoom] = [:]
    static let siteZoomLimit = 500
    public private(set) var rules: [String: SiteRule] = [:]
    private var privateRules: [String: SiteRule] = [:]
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored public var onRulesChanged: (() -> Void)?
    /// A site's zoom or the default changed, so every open page needs its zoom checked.
    @ObservationIgnored var onZoomChanged: (() -> Void)?
    /// Parts of pages the person hid, by site. Like zoom, they stay on this device.
    private var siteHiddenItems: [String: SiteHiddenItems] = [:]
    private var privateHiddenItems: [String: SiteHiddenItems] = [:]
    static let hiddenSiteLimit = 300
    @ObservationIgnored var onHiddenItemsChanged: (() -> Void)?
    /// The language pages are translated into, once the person has chosen one. Otherwise the first one they read.
    var translationLanguage: String? { didSet { defaults?.set(translationLanguage, forKey: "browser.translationLanguage") } }
    public var translationTarget: Locale.Language { translationLanguage.map(Locale.Language.init(identifier:)) ?? PageTranslator.preferredTarget() }

    public init(defaults: UserDefaults? = .standard, privateTabIsolation: PrivateTabIsolation? = nil,
                developerTools: DeveloperTools? = nil) {
        self.defaults = defaults
        self.privateTabIsolation = privateTabIsolation ?? PrivateTabIsolation(defaults: defaults)
        self.developerTools = developerTools ?? .shared
        privacy = BrowserPrivacy(defaults: defaults)
        searchEngine = defaults?.string(forKey: "browser.searchEngine").flatMap(SearchEngine.init(rawValue:)) ?? .duckDuckGo
        translationLanguage = defaults?.string(forKey: "browser.translationLanguage")
        restoreTabs = defaults?.object(forKey: "browser.restoreTabs") as? Bool ?? true
        let zoom = defaults?.double(forKey: "browser.defaultZoom") ?? 1
        defaultZoom = SiteZoom.range.contains(zoom) ? zoom : 1
        if let data = defaults?.data(forKey: "browser.siteRules"), let saved = try? JSONDecoder().decode([String: SiteRule].self, from: data) { rules = saved }
        if let data = defaults?.data(forKey: Self.siteZoomsKey), let saved = try? JSONDecoder().decode([String: SiteZoom].self, from: data) {
            siteZooms = saved.filter { SiteZoom.range.contains($0.value.zoom) }
        }
        if let data = defaults?.data(forKey: Self.hiddenItemsKey) {
            siteHiddenItems = (try? JSONDecoder().decode([String: SiteHiddenItems].self, from: data)) ?? [:]
        }
    }
    /// Restore every tab at launch: the user's choice, or a relaunch to install an update.
    public var restoresAllTabs: Bool { restoreTabs || UpdateRelaunch.isRecent(defaults == nil ? nil : .standard) }
    public func rule(for url: URL?, isPrivate: Bool) -> SiteRule {
        guard let url, let origin = SiteOrigin(url) else { return SiteRule() }
        return (isPrivate ? privateRules : rules)[origin.id] ?? SiteRule()
    }
    public func setRule(_ rule: SiteRule, for url: URL, isPrivate: Bool) {
        guard let origin = SiteOrigin(url) else { return }
        if isPrivate { privateRules[origin.id] = rule.isDefault ? nil : rule }
        else { rules[origin.id] = rule.isDefault ? nil : rule; persist() }
        onRulesChanged?()
    }
    public func removeRule(_ origin: String) { rules[origin] = nil; persist(); onRulesChanged?() }
    /// Clears every saved choice about a site: its permissions, its zoom and what is hidden on it.
    public func clearRules() {
        rules = [:]; privateRules = [:]; persist(); onRulesChanged?()
        clearZooms()
        clearHiddenItems()
    }
    public func applyRegularRules(_ incoming: [String: SiteRule]) {
        guard incoming.count <= 1_000, incoming.keys.allSatisfy({ key in URL(string: key).flatMap(SiteOrigin.init)?.id == key }) else { return }
        guard rules != incoming else { return }
        rules = incoming; persist(); onRulesChanged?()
    }
    public func endPrivateSession() { privateRules = [:]; privateZooms = [:]; privateHiddenItems = [:]; privacy.endPrivateSession() }

    private static let siteZoomsKey = "browser.siteZooms"
    private static let hiddenItemsKey = "browser.hiddenItems"
    /// The site a page belongs to. Nil for addresses that can't keep settings of their own.
    private static func siteKey(_ url: URL?) -> String? {
        url.flatMap { AddressResolver.isWebURL($0) ? URLDisplay.site($0)?.lowercased() : nil }
    }
    /// The zoom a page at this address opens with. Nil for addresses that can't have their own.
    func zoom(for url: URL?, isPrivate: Bool) -> Double? {
        Self.siteKey(url).map { (isPrivate ? privateZooms : siteZooms)[$0]?.zoom ?? defaultZoom }
    }
    /// Keeps a site's zoom, or forgets it when it matches the default. Returns false for an
    /// address that can't have its own.
    @discardableResult func setZoom(_ zoom: Double, for url: URL?, isPrivate: Bool) -> Bool {
        guard let key = Self.siteKey(url) else { return false }
        var zooms = isPrivate ? privateZooms : siteZooms
        zooms[key] = zoom == defaultZoom ? nil : SiteZoom(zoom: zoom)
        if zooms.count > Self.siteZoomLimit, let oldest = zooms.min(by: { $0.value.changed < $1.value.changed })?.key { zooms[oldest] = nil }
        if isPrivate { privateZooms = zooms } else { siteZooms = zooms; persistZooms() }
        onZoomChanged?()
        return true
    }
    public func clearZooms() {
        guard !siteZooms.isEmpty || !privateZooms.isEmpty else { return }
        siteZooms = [:]; privateZooms = [:]; persistZooms(); onZoomChanged?()
    }
    func forgetZooms(of site: BrowserSite) {
        let kept = siteZooms.filter { entry in URL(string: "https://\(entry.key)").map { !site.contains($0) } ?? true }
        guard kept.count != siteZooms.count else { return }
        siteZooms = kept; persistZooms(); onZoomChanged?()
    }
    private func persistZooms() {
        guard let defaults else { return }
        if siteZooms.isEmpty { defaults.removeObject(forKey: Self.siteZoomsKey) }
        else if let data = try? JSONEncoder().encode(siteZooms) { defaults.set(data, forKey: Self.siteZoomsKey) }
    }

    // MARK: Hidden items

    /// What is hidden on the site a page belongs to.
    public func hiddenItems(for url: URL?, isPrivate: Bool) -> [HiddenItem] {
        Self.siteKey(url).flatMap { (isPrivate ? privateHiddenItems : siteHiddenItems)[$0]?.items } ?? []
    }
    public var hiddenItemSiteCount: Int { siteHiddenItems.count }
    func hide(_ item: HiddenItem, for url: URL?, isPrivate: Bool) {
        var items = hiddenItems(for: url, isPrivate: isPrivate).filter { $0.selector != item.selector || $0.path != item.path }
        items.append(item)
        setHiddenItems(Array(items.suffix(SiteHiddenItems.limit)), for: url, isPrivate: isPrivate)
    }
    func unhide(_ item: HiddenItem, for url: URL?, isPrivate: Bool) {
        setHiddenItems(hiddenItems(for: url, isPrivate: isPrivate).filter { $0 != item }, for: url, isPrivate: isPrivate)
    }
    /// Brings back everything hidden on a site.
    public func showHiddenItems(for url: URL?, isPrivate: Bool) { setHiddenItems([], for: url, isPrivate: isPrivate) }
    /// Brings back everything hidden on every site.
    public func clearHiddenItems() {
        guard !siteHiddenItems.isEmpty || !privateHiddenItems.isEmpty else { return }
        siteHiddenItems = [:]; privateHiddenItems = [:]; persistHiddenItems(); onHiddenItemsChanged?()
    }
    func forgetHiddenItems(of site: BrowserSite) {
        let kept = siteHiddenItems.filter { entry in URL(string: "https://\(entry.key)").map { !site.contains($0) } ?? true }
        guard kept.count != siteHiddenItems.count else { return }
        siteHiddenItems = kept; persistHiddenItems(); onHiddenItemsChanged?()
    }
    private func setHiddenItems(_ items: [HiddenItem], for url: URL?, isPrivate: Bool) {
        guard let key = Self.siteKey(url) else { return }
        var sites = isPrivate ? privateHiddenItems : siteHiddenItems
        sites[key] = items.isEmpty ? nil : SiteHiddenItems(items: items)
        if sites.count > Self.hiddenSiteLimit, let oldest = sites.min(by: { $0.value.changed < $1.value.changed })?.key { sites[oldest] = nil }
        if isPrivate { privateHiddenItems = sites } else { siteHiddenItems = sites; persistHiddenItems() }
        onHiddenItemsChanged?()
    }
    private func persistHiddenItems() {
        guard let defaults else { return }
        if siteHiddenItems.isEmpty { defaults.removeObject(forKey: Self.hiddenItemsKey) }
        else if let data = try? JSONEncoder().encode(siteHiddenItems) { defaults.set(data, forKey: Self.hiddenItemsKey) }
    }
    private func persist() { if let data = try? JSONEncoder().encode(rules) { defaults?.set(data, forKey: "browser.siteRules") } }
}

@MainActor @Observable
public final class WebsiteDataManager {
    public private(set) var records: [WKWebsiteDataRecord] = []
    public private(set) var isWorking = false
    @ObservationIgnored private let store: WKWebsiteDataStore
    public init(store: WKWebsiteDataStore) { self.store = store }
    public func refresh() async {
        guard !isWorking else { return }
        isWorking = true; defer { isWorking = false }
        records = await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()).sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }
    /// Removal the user asked for waits for a running refresh instead of being skipped,
    /// since the caller then reports it as done.
    private func waitUntilIdle() async {
        while isWorking { try? await Task.sleep(for: .milliseconds(50)) }
    }
    public func remove(_ records: [WKWebsiteDataRecord]) async {
        await waitUntilIdle()
        isWorking = true
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: records)
        isWorking = false
        await refresh()
    }
    public func remove(site: BrowserSite) async throws {
        guard !isWorking else { throw CocoaError(.fileLocking, userInfo: [NSLocalizedDescriptionKey: "Website data is busy. Try again when the other operation finishes."]) }
        isWorking = true; defer { isWorking = false }
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let matching = await store.dataRecords(ofTypes: types).filter { site.contains(host: $0.displayName) }
        if !matching.isEmpty { await store.removeData(ofTypes: types, for: matching) }
        let cookies = store.httpCookieStore
        for cookie in await cookies.allCookies() where site.contains(host: cookie.domain) {
            await cookies.deleteCookie(cookie)
        }
        records = await store.dataRecords(ofTypes: types).sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }
    public func clear(since: Date, cacheOnly: Bool) async {
        await waitUntilIdle()
        isWorking = true
        let types = cacheOnly ? Set([WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeOfflineWebApplicationCache]) : WKWebsiteDataStore.allWebsiteDataTypes()
        await store.removeData(ofTypes: types, modifiedSince: since)
        isWorking = false
        await refresh()
    }
}
