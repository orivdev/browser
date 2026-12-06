import Foundation

/// A site the command bar can search directly: type its keyword, press Tab, then the query.
/// Building the search address happens on this device; nothing is sent until the page opens.
public struct SiteSearch: Identifiable, Equatable, Codable, Sendable {
    public var name: String
    /// Typed shortcuts, lowercased, without spaces, such as "yt".
    public var keywords: [String]
    /// The site's host, used for matching and its icon.
    public var host: String
    /// The search address, with `%s` where the query goes.
    public var template: String

    public var id: String { name }

    public init(name: String, keywords: [String], host: String, template: String) {
        self.name = name; self.keywords = keywords; self.host = host; self.template = template
    }

    /// The search address for `query`, or nil when the query is empty or the result isn't a web address.
    public func url(for query: String) -> URL? {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, template.contains("%s"),
              let encoded = query.addingPercentEncoding(withAllowedCharacters: Self.queryAllowed),
              let url = URL(string: template.replacingOccurrences(of: "%s", with: encoded)),
              AddressResolver.isWebURL(url) else { return nil }
        return url
    }

    /// Keeps only characters that can't change the meaning of a query or path.
    private static let queryAllowed: CharacterSet = {
        var set = CharacterSet.urlQueryAllowed
        set.remove(charactersIn: "&+=#?/;:@$,%")
        return set
    }()

    /// The site whose keyword is `typed` exactly, or whose name or host starts with it.
    /// One- and two-letter text matches only an exact keyword, so ordinary typing stays quiet.
    public static func match(_ typed: String, in sites: [SiteSearch] = builtIn) -> SiteSearch? {
        let text = typed.trimmingCharacters(in: .whitespaces).lowercased()
        guard text.count >= 2, !text.contains(where: \.isWhitespace) else { return nil }
        if let exact = sites.first(where: { $0.keywords.contains(text) }) { return exact }
        guard text.count >= 3 else { return nil }
        return sites.first { site in
            let name = site.name.lowercased().filter { !$0.isWhitespace }
            let host = site.host.lowercased().replacingOccurrences(of: "www.", with: "")
            return name.hasPrefix(text) || host.hasPrefix(text)
        }
    }

    /// Oriv's built-in sites. Each address is the site's own public search page.
    public static let builtIn: [SiteSearch] = [
        SiteSearch(name: "YouTube", keywords: ["youtube", "yt"], host: "www.youtube.com",
                   template: "https://www.youtube.com/results?search_query=%s"),
        SiteSearch(name: "Wikipedia", keywords: ["wikipedia", "wiki"], host: "en.wikipedia.org",
                   template: "https://en.wikipedia.org/wiki/Special:Search?search=%s"),
        SiteSearch(name: "GitHub", keywords: ["github", "gh"], host: "github.com",
                   template: "https://github.com/search?q=%s"),
        SiteSearch(name: "Google", keywords: ["google"], host: "www.google.com",
                   template: "https://www.google.com/search?q=%s"),
        SiteSearch(name: "DuckDuckGo", keywords: ["duckduckgo", "ddg"], host: "duckduckgo.com",
                   template: "https://duckduckgo.com/?q=%s"),
        SiteSearch(name: "Bing", keywords: ["bing"], host: "www.bing.com",
                   template: "https://www.bing.com/search?q=%s"),
        SiteSearch(name: "Brave Search", keywords: ["brave"], host: "search.brave.com",
                   template: "https://search.brave.com/search?q=%s"),
        SiteSearch(name: "Google Maps", keywords: ["maps"], host: "www.google.com/maps",
                   template: "https://www.google.com/maps/search/%s"),
        SiteSearch(name: "Amazon", keywords: ["amazon"], host: "www.amazon.com",
                   template: "https://www.amazon.com/s?k=%s"),
        SiteSearch(name: "Reddit", keywords: ["reddit"], host: "www.reddit.com",
                   template: "https://www.reddit.com/search/?q=%s"),
        SiteSearch(name: "Stack Overflow", keywords: ["stackoverflow", "so"], host: "stackoverflow.com",
                   template: "https://stackoverflow.com/search?q=%s"),
        SiteSearch(name: "MDN", keywords: ["mdn"], host: "developer.mozilla.org",
                   template: "https://developer.mozilla.org/search?q=%s"),
        SiteSearch(name: "Apple Developer", keywords: ["appledev"], host: "developer.apple.com",
                   template: "https://developer.apple.com/search/?q=%s"),
        SiteSearch(name: "Hacker News", keywords: ["hackernews", "hn"], host: "hn.algolia.com",
                   template: "https://hn.algolia.com/?q=%s"),
        SiteSearch(name: "npm", keywords: ["npm"], host: "www.npmjs.com",
                   template: "https://www.npmjs.com/search?q=%s"),
        SiteSearch(name: "IMDb", keywords: ["imdb"], host: "www.imdb.com",
                   template: "https://www.imdb.com/find/?q=%s"),
    ]
}

/// Scores a command title against typed text, so "priv tab" finds "New Private Tab".
public enum CommandMatcher {
    /// Higher is better. Nil when some typed word matches neither the title nor a keyword.
    public static func score(_ query: String, title: String, keywords: [String] = []) -> Int? {
        let query = fold(query)
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return nil }
        let folded = fold(title)
        let titleWords = folded.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let keys = keywords.map(fold)
        var total = 0
        for word in words {
            if let index = titleWords.firstIndex(where: { $0.hasPrefix(word) }) {
                total += index == 0 ? 4 : 3
            } else if keys.contains(where: { $0.hasPrefix(word) }) {
                total += 2
            } else if word.count >= 3, folded.contains(word) {
                total += 1
            } else {
                return nil
            }
        }
        if folded == query { total += 10 } else if folded.hasPrefix(query) { total += 5 }
        return total
    }

    /// A strong match is one the command bar puts first, ahead of pages.
    public static func isStrong(_ score: Int, query: String) -> Bool {
        // One or two letters are still a search; they never jump ahead of it.
        guard query.filter({ !$0.isWhitespace }).count >= 3 else { return false }
        let words = query.split(whereSeparator: \.isWhitespace).count
        return score >= words * 3 + 5 || (words > 1 && score >= words * 3)
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespaces)
    }
}
