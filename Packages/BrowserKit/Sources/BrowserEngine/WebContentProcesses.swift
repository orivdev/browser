import Foundation
import WebKit

/// Which website each tab's web content process is showing, for Oriv Pulse on the same Mac.
///
/// macOS names every WebKit content process "Oriv Web Content", so a performance monitor can't
/// tell which site is using the CPU or memory. Tabs register here when their web view is created
/// and report navigations, crashes and closures; nothing is collected until a listener (the Mac
/// app's `PulseSiteSharing`) sets `onChange`. Private tabs are never included, and only the site's
/// host name is reported: no paths, queries, titles or history.
@MainActor public final class WebContentProcesses {
    public static let shared = WebContentProcesses()

    private let tabs = NSHashTable<BrowserTab>.weakObjects()

    /// Called on the main actor after any tab's process or site may have changed. Nil means nobody
    /// is listening, so tabs' reports cost nothing.
    public var onChange: (() -> Void)?

    init() {}

    func track(_ tab: BrowserTab) {
        tabs.add(tab)
        onChange?()
    }

    func tabDidChange() {
        onChange?()
    }

    /// Process identifier → sites shown in it, for every live, non-private tab.
    public func sitesByProcess() -> [Int32: [String]] {
        Self.sitesByProcess(tabs.allObjects.compactMap { tab in
            tab.webContentProcessID.map { (pid: $0, url: tab.url, isPrivate: tab.isPrivate) }
        })
    }

    /// One process can host several tabs, and WebKit may share a process between tabs of a site.
    nonisolated static func sitesByProcess(_ entries: [(pid: Int32, url: URL?, isPrivate: Bool)]) -> [Int32: [String]] {
        var sites: [Int32: Set<String>] = [:]
        for entry in entries where !entry.isPrivate && entry.pid > 0 {
            guard let site = site(of: entry.url) else { continue }
            sites[entry.pid, default: []].insert(site)
        }
        return sites.mapValues { $0.sorted() }
    }

    /// "https://www.github.com/apple/swift?tab=readme" → "github.com". Only web pages count.
    nonisolated static func site(of url: URL?) -> String? {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              var host = url.host(percentEncoded: true)?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }

    /// The file Oriv Pulse reads: `{"version":1,"processes":[{"pid":123,"sites":["github.com"]}]}`.
    nonisolated public static func encode(_ sites: [Int32: [String]]) -> Data {
        let processes = sites.keys.sorted().map { pid -> [String: Any] in ["pid": Int(pid), "sites": sites[pid] ?? []] }
        let object: [String: Any] = ["version": 1, "processes": processes]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }
}

extension BrowserTab {
    /// The web content process showing this tab, if its web view exists. Uses WebKit's
    /// `_webProcessIdentifier`, checked first so a WebKit without it returns nil instead of failing.
    /// Only Oriv Pulse, a Mac app, needs it, so the iPhone app never contains the name.
    var webContentProcessID: Int32? {
        #if os(macOS)
        guard let view = webViewIfLoaded, view.responds(to: Self.processSelector),
              let pid = (view.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value, pid > 0 else { return nil }
        return pid
        #else
        return nil
        #endif
    }

    #if os(macOS)
    private static let processSelector = NSSelectorFromString("_webProcessIdentifier")
    #endif
}
