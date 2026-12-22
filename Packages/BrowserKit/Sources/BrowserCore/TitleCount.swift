import Foundation

/// The unread count some sites put in their page title, such as `(3) Home / X` or
/// `Inbox (12) - Gmail`, taken apart so a tab can show the count beside a steady title.
public struct TitleCount: Equatable, Sendable {
    /// Digits as the site wrote them, such as `3`, `1,204` or `99+`.
    public let count: String
    public let title: String

    /// A number in brackets can also be part of a name, such as `(500) Days of Summer`. So it's a
    /// count only on sites known to show one, or when `isKnown`: the number changed while the
    /// rest of the title stayed.
    public init?(_ title: String, host: String?, isKnown: Bool = false) {
        guard title.contains("("), let parts = Self.leading(title) ?? Self.mailbox(title, host: host) else { return nil }
        guard isKnown || host?.lowercased() == Self.gmail || Self.isCounting(host) else { return nil }
        self = parts
    }

    /// Whether two titles of one page differ only by a leading count.
    public static func isCountChange(from old: String, to new: String) -> Bool {
        guard old != new else { return false }
        let before = leading(old), after = leading(new)
        guard before != nil || after != nil else { return false }
        return (before?.title ?? old) == (after?.title ?? new)
    }

    /// What fits in a small badge.
    public var badge: String {
        let digits = count.filter(\.isNumber)
        return (Int(digits) ?? 100) > 99 ? "99+" : count
    }

    private init(count: String, title: String) { self.count = count; self.title = title }

    private static let gmail = "mail.google.com"
    private static let sites: Set<String> = [
        "youtube.com", "x.com", "twitter.com", "linkedin.com", "facebook.com", "messenger.com", "instagram.com",
        "threads.net", "threads.com", "whatsapp.com", "reddit.com", "discord.com", "tiktok.com", "pinterest.com",
        "quora.com", "telegram.org", "bsky.app", "twitch.tv",
    ]

    private static func isCounting(_ host: String?) -> Bool {
        guard let host, let site = BrowserSite(host: host) else { return false }
        return sites.contains(site.domain)
    }

    private static func leading(_ title: String) -> TitleCount? {
        guard title.hasPrefix("("), let close = title.firstIndex(of: ")") else { return nil }
        let count = String(title[title.index(after: title.startIndex)..<close])
        let rest = title[title.index(after: close)...].drop { $0 == " " }
        guard isNumber(count), !rest.isEmpty else { return nil }
        return TitleCount(count: count, title: String(rest))
    }

    /// Gmail puts the count after the folder's name.
    private static func mailbox(_ title: String, host: String?) -> TitleCount? {
        guard host?.lowercased() == gmail, let open = title.range(of: " ("),
              let close = title.range(of: ") - ", range: open.upperBound..<title.endIndex) else { return nil }
        let count = String(title[open.upperBound..<close.lowerBound])
        guard isNumber(count) else { return nil }
        return TitleCount(count: count, title: title[..<open.lowerBound] + " - " + title[close.upperBound...])
    }

    private static func isNumber(_ text: String) -> Bool {
        guard let first = text.first, first.isASCII, first.isNumber, first != "0", text.count <= 7 else { return false }
        return text.dropLast().allSatisfy { ($0.isASCII && $0.isNumber) || $0 == "," || $0 == "." } &&
            text.last.map { ($0.isASCII && $0.isNumber) || $0 == "+" } == true
    }
}
