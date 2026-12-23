import Foundation

/// How a page's address is shown under its title in lists. Pure formatting; no navigation or storage.
public enum URLDisplay {
    /// Host without a leading "www.", plus a non-default port.
    public static func site(_ url: URL) -> String? {
        guard var host = url.host(percentEncoded: false), !host.isEmpty else { return nil }
        if host.lowercased().hasPrefix("www.") { host.removeFirst(4) }
        let defaultPort = url.scheme == "http" ? 80 : url.scheme == "https" ? 443 : nil
        if let port = url.port, port != defaultPort { host += ":\(port)" }
        return host
    }

    /// A link's destination in three parts, so the host can stand out from the rest.
    public struct LinkText: Equatable, Sendable {
        public let prefix: String, host: String, rest: String
        public var full: String { prefix + host + rest }
    }

    /// Where a link goes, for the address shown while pointing at it. Nil for script and in-page
    /// data links, which go nowhere a person could check.
    public static func linkText(_ url: URL) -> LinkText? {
        let limit = 400
        switch url.scheme?.lowercased() {
        case "http", "https":
            guard let site = site(url) else { return nil }
            var rest = url.path(percentEncoded: false)
            if rest == "/" { rest = "" }
            if let query = url.query(percentEncoded: false), !query.isEmpty { rest += "?" + query }
            if let fragment = url.fragment(percentEncoded: false), !fragment.isEmpty { rest += "#" + fragment }
            return LinkText(prefix: url.scheme?.lowercased() == "http" ? "http://" : "", host: visible(site),
                            rest: visible(String(rest.prefix(limit))))
        case "mailto", "tel", "sms", "facetime", "facetime-audio":
            let address = url.absoluteString.dropFirst((url.scheme?.count ?? 0) + 1).prefix { $0 != "?" }
            guard !address.isEmpty else { return nil }
            let text = address.removingPercentEncoding ?? String(address)
            let action = switch url.scheme?.lowercased() { case "mailto": "Email "; case "sms": "Message "; default: "Call " }
            return LinkText(prefix: action, host: visible(String(text.prefix(limit))), rest: "")
        // The link holds the secret behind the codes, so it isn't shown.
        case "otpauth", "otpauth-migration": return LinkText(prefix: "", host: "Set up a verification code", rest: "")
        case nil, "javascript", "data", "blob", "about": return nil
        default: return LinkText(prefix: "", host: visible(String(url.absoluteString.prefix(limit))), rest: "")
        }
    }

    /// Escapes characters that hide or reorder text, so an address can't be made to read as another.
    private static func visible(_ text: String) -> String {
        text.unicodeScalars.map { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .spaceSeparator, .privateUse, .unassigned, .surrogate:
                String(scalar).utf8.map { String(format: "%%%02X", $0) }.joined()
            default: String(scalar)
            }
        }.joined()
    }

    /// The line under a row's title, or nil when it would only repeat the title.
    ///
    /// The host is shown when the title is something else. Path, then query, then fragment are added
    /// only as far as needed to tell this row apart from other rows in `peers` that show the same title.
    /// A title that is empty or equal to the host shows the address itself when it has a path or port.
    public static func secondaryLine(title: String, url: URL?, peers: [(title: String, url: URL)] = []) -> String? {
        Context(peers).secondaryLine(title: title, url: url)
    }

    /// The rows of one visible list, grouped by displayed title once so each row's line is cheap.
    public struct Context: Sendable {
        private let groups: [String: [URL]]
        public init(_ rows: [(title: String, url: URL)]) {
            groups = Dictionary(grouping: rows.map { (URLDisplay.titleKey($0.title, url: $0.url), $0.url) }, by: \.0)
                .mapValues { $0.map(\.1) }
        }
        public func secondaryLine(title: String, url: URL?) -> String? {
            guard let url, let site = URLDisplay.site(url) else { return nil }
            let key = URLDisplay.titleKey(title, url: url)
            let rivals = (groups[key] ?? []).filter { $0 != url }
            let titleIsAddress = key == site.lowercased() || key == url.host(percentEncoded: false)?.lowercased()
            var level = titleIsAddress ? 1 : 0
            while level < 3, rivals.contains(where: { URLDisplay.line($0, level: level) == URLDisplay.line(url, level: level) }) { level += 1 }
            let result = URLDisplay.line(url, level: level)
            return result.lowercased() == key ? nil : result
        }
    }

    fileprivate static func titleKey(_ title: String, url: URL) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // Empty row titles display the bare host in both apps; the port still belongs on the secondary line.
        return trimmed.isEmpty ? (url.host(percentEncoded: false)?.lowercased() ?? "") : trimmed
    }

    /// 0: site, 1: + path, 2: + query, 3: + fragment.
    fileprivate static func line(_ url: URL, level: Int) -> String {
        var text = site(url) ?? url.absoluteString
        guard level >= 1 else { return text }
        let path = url.path(percentEncoded: false)
        if path != "/" { text += path }
        if level >= 2, let query = url.query(percentEncoded: false), !query.isEmpty { text += "?" + query }
        if level >= 3, let fragment = url.fragment(percentEncoded: false), !fragment.isEmpty { text += "#" + fragment }
        return text
    }
}
