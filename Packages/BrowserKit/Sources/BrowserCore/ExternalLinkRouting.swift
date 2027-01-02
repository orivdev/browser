import Foundation

/// Device-local policy; links clicked within a page never pass through this route.
public enum ExternalLinkRouting {
    public static let defaultsKey = "browser.openExternalLinksPrivately"
    public static func opensPrivately(defaults: UserDefaults? = .standard) -> Bool {
        defaults?.object(forKey: defaultsKey) as? Bool ?? true
    }
    public static func accepts(_ url: URL) -> Bool { AddressResolver.isWebURL(url) }
    /// The address to open for a link from another app. A user name or password in front of the site is left
    /// out: it can make one site look like another, and Oriv never signs in with it. Nil when it isn't a page's address.
    public static func address(of url: URL) -> URL? {
        if accepts(url) { return url }
        guard url.user != nil || url.password != nil,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.user = nil; parts.password = nil
        return parts.url.flatMap { accepts($0) ? $0 : nil }
    }
    /// Whether a link that can't be opened was meant to be a page.
    public static func isWebLink(_ url: URL) -> Bool { ["http", "https"].contains(url.scheme?.lowercased()) }
    public static func movableURL(_ url: URL?) -> URL? {
        url.flatMap { AddressResolver.isWebURL($0) ? $0 : nil }
    }
}
