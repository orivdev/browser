import BrowserCore
import Foundation

/// Which pages a saved login belongs to. Logins match their exact host first, then other hosts
/// on the same registrable site (`accounts.example.com` for `example.com`). A login saved over
/// HTTPS never matches a plain-HTTP page, so a downgraded connection can't receive it.
public enum VaultSite {
    public enum Match: Int, Comparable, Sendable {
        case sameSite = 1, sameHost = 2
        public static func < (lhs: Match, rhs: Match) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// The origin a login is stored under: lowercase scheme and host, plus any non-default port.
    /// Bare hosts are taken as HTTPS. Returns nil for anything that isn't a web address.
    public static func normalize(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let text = trimmed.contains("://") ? trimmed : "https://" + trimmed
        // A typed origin never carries a user name, so `mailto:a@b` can't become `https://b`.
        guard let url = URL(string: text), url.user == nil, url.password == nil else { return nil }
        return origin(of: url)
    }

    static func normalized(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.compactMap(normalize).filter { seen.insert($0).inserted }
    }

    public static func origin(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased(), !host.isEmpty, BrowserSite(host: host) != nil else { return nil }
        let display = host.contains(":") ? "[\(host)]" : host
        if let port = url.port, port != defaultPort(scheme) { return "\(scheme)://\(display):\(port)" }
        return "\(scheme)://\(display)"
    }

    /// How closely a stored origin matches a page, or nil if the login must not be offered there.
    public static func match(_ stored: String, page: URL) -> Match? {
        guard let storedURL = URL(string: stored), let storedScheme = storedURL.scheme,
              let storedHost = storedURL.host?.lowercased(),
              let pageOrigin = origin(of: page), let pageURL = URL(string: pageOrigin),
              let pageScheme = pageURL.scheme, let pageHost = pageURL.host else { return nil }
        if storedScheme == "https" && pageScheme != "https" { return nil }
        let samePort = port(storedURL) == port(pageURL) || (storedURL.port == nil && pageURL.port == nil)
        if storedHost == pageHost && samePort { return .sameHost }
        guard let storedSite = BrowserSite(host: storedHost), let pageSite = BrowserSite(host: pageHost),
              storedSite == pageSite else { return nil }
        return .sameSite
    }

    /// The best match among an item's origins.
    public static func bestMatch(_ sites: [String], page: URL) -> Match? {
        sites.compactMap { match($0, page: page) }.max()
    }

    /// Treat www as equivalent for display only. Agent permissions still require an exact host.
    static func suggestion(_ sites: [String], page: URL) -> (match: Match, otherHost: String?)? {
        func bare(_ host: String) -> String { host.hasPrefix("www.") ? String(host.dropFirst(4)) : host }
        guard let host = page.host?.lowercased() else { return nil }
        var first: String?
        var sameName = false
        for site in sites {
            guard let match = match(site, page: page) else { continue }
            if match == .sameHost { return (.sameHost, nil) }
            guard let saved = URL(string: site)?.host else { continue }
            if bare(saved) == bare(host) { sameName = true }
            if first == nil { first = saved }
        }
        guard let first else { return nil }
        return (.sameSite, sameName ? nil : first)
    }

    private static func port(_ url: URL) -> Int? { url.port ?? url.scheme.flatMap(defaultPort) }
    private static func defaultPort(_ scheme: String) -> Int? {
        switch scheme { case "https": 443; case "http": 80; default: nil }
    }
}
