import Foundation

/// Where a link from another app opens.
public enum LinkDestination: Codable, Hashable, Sendable {
    /// Signed out, in a private window.
    case privately
    case profile(UUID)
}

/// The app that sent a link. The identifier decides; the name is what people read.
public struct LinkSource: Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
    public static func == (a: Self, b: Self) -> Bool { a.id.caseInsensitiveCompare(b.id) == .orderedSame }
    public func hash(into hasher: inout Hasher) { hasher.combine(id.lowercased()) }
}

/// A site, or part of one, as someone types it: "github.com", "github.com/acme" or a pasted address.
/// It covers the site's subdomains and everything under its path.
public struct LinkSite: Codable, Hashable, Sendable {
    public let host: String
    public let port: Int?
    /// Lowercase: sites that tell "Acme" from "acme" apart are rarer than people who type either.
    public let path: [String]

    public init?(_ input: String) {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("*.") { text.removeFirst(2) }
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), AddressResolver.isWebURL(url), url.user == nil, url.password == nil,
              var host = url.host.flatMap(BrowserSite.normalizedHost) else { return nil }
        // "www." is left out, so a pasted address covers the whole site.
        if host.hasPrefix("www."), host.dropFirst(4).contains(".") { host.removeFirst(4) }
        // A single word would cover everything under ".com".
        guard host == "localhost" || host.contains(".") || host.contains(":") else { return nil }
        self.host = host
        port = url.port
        path = Self.path(of: url)
    }

    public var title: String {
        (host.contains(":") ? "[\(host)]" : host) + (port.map { ":\($0)" } ?? "") + path.map { "/" + $0 }.joined()
    }

    public func contains(_ url: URL) -> Bool {
        guard AddressResolver.isWebURL(url), let other = url.host.flatMap(BrowserSite.normalizedHost),
              other == host || other.hasSuffix("." + host), port == nil || port == url.port else { return false }
        return Self.path(of: url).starts(with: path)
    }

    /// The path as the page will load, with "." and ".." followed.
    private static func path(of url: URL) -> [String] {
        url.pathComponents.reduce(into: []) { parts, part in
            switch part {
            case "/", ".", "": break
            case "..": _ = parts.popLast()
            default: parts.append(part.lowercased())
            }
        }
    }
}

/// Sends links from an app, to a site, or both, to one place.
public struct LinkRule: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var source: LinkSource?
    public var site: LinkSite?
    public var destination: LinkDestination

    public init(id: UUID = UUID(), source: LinkSource? = nil, site: LinkSite? = nil, destination: LinkDestination) {
        self.id = id; self.source = source; self.site = site; self.destination = destination
    }

    /// Without an app or a site it would take every link, which is what the setting above the rules is for.
    public var isComplete: Bool { source != nil || site != nil }

    public func matches(_ url: URL, from sourceID: String?) -> Bool {
        guard isComplete else { return false }
        if let source, sourceID?.caseInsensitiveCompare(source.id) != .orderedSame { return false }
        return site?.contains(url) ?? true
    }
}

public enum LinkRules {
    public static let defaultsKey = "browser.linkRules"

    /// The first rule that matches and whose destination still exists.
    public static func match(_ url: URL, from sourceID: String?, in rules: [LinkRule], profiles: Set<UUID>) -> LinkRule? {
        rules.first { rule in
            if case .profile(let id) = rule.destination, !profiles.contains(id) { return false }
            return rule.matches(url, from: sourceID)
        }
    }

    public static func load(from defaults: UserDefaults?) -> [LinkRule] {
        guard let data = defaults?.data(forKey: defaultsKey),
              let saved = try? JSONDecoder().decode([Saved].self, from: data) else { return [] }
        return saved.compactMap(\.rule).filter(\.isComplete)
    }
    public static func save(_ rules: [LinkRule], to defaults: UserDefaults?) {
        guard let defaults, let data = try? JSONEncoder().encode(rules) else { return }
        defaults.set(data, forKey: defaultsKey)
    }

    /// One rule this version can't read doesn't lose the others.
    private struct Saved: Decodable {
        let rule: LinkRule?
        init(from decoder: any Decoder) throws { rule = try? LinkRule(from: decoder) }
    }
}
