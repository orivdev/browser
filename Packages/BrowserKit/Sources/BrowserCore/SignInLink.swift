import Foundation

/// Whether a link from another app should be asked about before it opens: it may need the person's sign-in,
/// or work only once, so opening it signed out could waste it. Read from the address alone, on this device.
/// Nothing is looked up, logged or kept.
///
/// An unknown parameter with a short plain value isn't a reason to ask. Anything that could be a one-time link is:
/// a needless question costs a click, a wasted link can't be opened again.
public enum SignInLink {
    public static func isLikely(_ url: URL) -> Bool {
        guard AddressResolver.isWebURL(url), let host = url.host?.lowercased() else { return false }
        // A known wrapper's own address says nothing. What it leads to does.
        if let destination = destination(inside: url) { return isLikely(destination) }
        let path = url.path(percentEncoded: true)
        return isSignedInService(host, path: path.lowercased())
            || host.split(separator: ".").dropLast(2).contains { signInHosts.contains(String($0)) }
            || pathAsks(path, host: host)
            || queryAsks(url.query(percentEncoded: true) ?? "", host: host)
            || fragmentAsks(url.fragment(percentEncoded: true) ?? "", host: host)
    }

    /// Where a known wrapper leads. Outlook puts one around every link in a message.
    public static func destination(inside url: URL) -> URL? {
        if let destination = RedirectUnwrapper.destination(for: url) { return destination }
        guard url.scheme?.lowercased() == "https", url.host?.lowercased().hasSuffix(".safelinks.protection.outlook.com") == true,
              let values = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.filter({ $0.name == "url" }), values.count == 1,
              let target = values[0].value.flatMap({ URL(string: $0, encodingInvalidCharacters: false) }), AddressResolver.isWebURL(target),
              target.host?.lowercased().hasSuffix(".safelinks.protection.outlook.com") != true else { return nil }
        return destination(inside: target) ?? target
    }

    // MARK: Services

    /// Services whose links mostly lead to a document, calendar or meeting for the people it's shared with.
    /// Each covers its subdomains. With paths, only addresses under one of them. Keep this short: a service
    /// belongs here only when its ordinary links need an account and nothing else in the address says so.
    private static let services: [(host: String, paths: [String])] = [
        ("docs.google.com", []), ("drive.google.com", []), ("calendar.google.com", []), ("meet.google.com", []),
        ("mail.google.com", []), ("accounts.google.com", []), ("myaccount.google.com", []),
        ("sharepoint.com", []), ("onedrive.live.com", []), ("1drv.ms", []), ("office.com", []),
        ("teams.microsoft.com", []), ("teams.live.com", []), ("outlook.live.com", []), ("login.microsoftonline.com", []),
        ("icloud.com", []), ("box.com", ["/s/", "/file/", "/folder/"]),
        ("dropbox.com", ["/s/", "/sh/", "/scl/", "/home", "/l/", "/t/", "/work"]),
        ("zoom.us", ["/j/", "/s/", "/w/", "/my/", "/wc/", "/rec/"]), ("webex.com", ["/meet/", "/join/"]),
        ("notion.so", []), ("figma.com", ["/file/", "/design/", "/board/", "/proto/", "/slides/"]),
        ("miro.com", ["/app/"]), ("airtable.com", ["/app"]), ("trello.com", ["/b/", "/c/"]),
        ("atlassian.net", []), ("slack.com", ["/archives/", "/client/"]), ("app.asana.com", []), ("linear.app", []),
    ]
    /// Parts of a site kept for signing in. Only in front of the site's own name: login.example.com.
    private static let signInHosts: Set<String> = [
        "login", "signin", "logon", "auth", "oauth", "sso", "idp", "account", "accounts", "myaccount", "webmail", "invite",
    ]
    private static func isSignedInService(_ host: String, path: String) -> Bool {
        services.contains { service in
            (host == service.host || host.hasSuffix("." + service.host))
                && (service.paths.isEmpty || service.paths.contains(where: path.hasPrefix))
        }
    }

    // MARK: Path

    /// One of these has to be there, as the whole of a path part or together with `fillers`: "verify",
    /// "sign-in", "confirm-your-email". In "how-to-reset-a-router" the other words say it's an article.
    private static let triggers: Set<String> = [
        "signin", "login", "logon", "signon", "signup", "register", "registration", "sso", "saml", "saml2", "oauth", "oauth2",
        "oidc", "auth", "authenticate", "authentication", "authorize", "authorise", "authorization", "callback",
        "verify", "verification", "confirm", "confirmation", "activate", "activation", "reset", "recover", "recovery",
        "password", "passwordless", "forgot", "magic", "magiclink", "onetime", "otp", "token", "invite", "invites",
        "invitation", "invitations", "join", "accept", "redeem", "unsubscribe", "optout", "preferences",
        "checkout", "account", "myaccount", "inbox",
    ]
    private static let fillers: Set<String> = [
        "sign", "log", "in", "on", "up", "one", "time", "link", "code", "email", "mail", "e", "my", "your", "user", "users",
        "address", "new", "set", "create", "change", "opt", "out", "wp", "manage", "complete", "request", "team", "workspace",
    ]
    /// A last part after one of these is a subject, as in /wiki/Password or /docs/oauth.
    private static let subjects: Set<String> = [
        "wiki", "tag", "tags", "tagged", "topic", "topics", "category", "categories", "blog", "docs", "documentation",
        "article", "articles", "news", "dictionary", "definition", "package", "packages",
    ]
    /// Everything below one of these is about its subject too: /docs/auth/web/start, or a branch's name in a repository.
    private static let references: Set<String> = ["docs", "documentation", "help", "wiki", "tree", "blob"]
    /// What follows one of these is the public number of something to read, watch or buy, however long.
    private static let publicItems: Set<String> = [
        "article", "articles", "content", "story", "stories", "news", "post", "posts", "status", "p", "product", "products", "dp", "item",
        "watch", "video", "videos", "embed", "track", "album", "playlist", "artist", "episode", "show", "channel", "photo", "photos",
        "clip", "shorts", "live", "read", "commit", "commits", "tree", "blob",
    ]
    /// Mail click counters use these too, with codes longer than any song or post has.
    private static let ambiguousItems: Set<String> = ["p", "track"]
    /// Short links in front of a code, which can be shorter here than elsewhere.
    private static let linkParts: Set<String> = ["l", "e", "m", "link", "links"]
    /// Sites where the code is the public number of a story or a snippet.
    private static let publicHosts: Set<String> = ["apple.news", "gist.github.com"]

    private static func pathAsks(_ path: String, host: String) -> Bool {
        let parts = path.split(separator: "/").map(String.init)
        let isReference = ["docs.", "developer.", "developers."].contains(where: host.hasPrefix)
        for (index, raw) in parts.enumerated() {
            let pieces = raw.split(separator: ";").map(String.init)
            // Some older sites keep the session here: /cart;jsessionid=…
            if pieces.dropFirst().contains(where: { queryAsks($0, host: "") }) { return true }
            let part = pieces.first.map(decoded) ?? ""
            let parent = index > 0 ? parts[index - 1].lowercased() : ""
            let isLast = index == parts.count - 1
            let isSubject = index > 0 && (isReference || parts[..<index].contains { references.contains($0.lowercased()) })
                || isLast && subjects.contains(parent)
            if isSignInWords(part), !isSubject { return true }
            if !part.hasPrefix("@"), isEmail(part) { return true }
            // Map pages keep their place in one long part.
            guard !part.hasPrefix("data=!"), !isTitle(part), !publicHosts.contains(host) else { continue }
            if ambiguousItems.contains(parent) { if UUID(uuidString: part) == nil, looksRandom(part, atLeast: 24) { return true } else { continue } }
            if publicItems.contains(parent) { continue }
            if looksRandom(part, atLeast: linkParts.contains(parent) ? 16 : 20) { return true }
        }
        return false
    }
    private static func isSignInWords(_ part: String) -> Bool {
        var name = part
        // "login.php" is "login". A version or a site's name isn't an ending.
        if let dot = name.lastIndex(of: "."), ["php", "html", "htm", "aspx", "asp", "jsp", "do", "cgi"].contains(name[name.index(after: dot)...].lowercased()) {
            name = String(name[..<dot])
        }
        let words = words(in: name)
        guard !words.isEmpty else { return false }
        if triggers.contains(words.joined()) { return true }
        let joined = words.joined(separator: " ")
        let phrases = ["sign in", "log in", "sign on", "log on", "sign up", "opt out", "one time"]
        return words.allSatisfy { triggers.contains($0) || fillers.contains($0) }
            && (words.contains(where: triggers.contains) || phrases.contains(where: joined.contains))
    }
    /// A headline with a number at the end: three words or more that anyone could read.
    private static func isTitle(_ part: String) -> Bool {
        part.split(whereSeparator: { "-_ .".contains($0) }).count { word in
            word.count >= 3 && word.allSatisfy(\.isLetter) && word.dropFirst().allSatisfy(\.isLowercase)
        } >= 3
    }

    // MARK: Query and fragment

    /// Words in a parameter's name that say what it holds.
    private static let secretWords: Set<String> = [
        "token", "signature", "sig", "ticket", "session", "sessionid", "jsessionid", "phpsessid", "invite", "invitation", "invitecode",
        "email", "mail", "recipient", "otp", "oob", "auth", "authorization", "oauth", "sso", "saml", "samlrequest", "samlresponse", "relaystate",
        "jwt", "nonce", "secret", "password", "passcode", "pwd", "credential", "hmac", "magic", "login", "signin",
        "verify", "verification", "confirm", "confirmation", "activate", "activation", "reset", "unsubscribe",
        "callback", "return", "returnto", "returnurl", "expires", "expiry",
    ]
    /// Names that hold where to go next, when their value is an address.
    private static let returnNames: Set<String> = ["next", "continue", "dest", "destination", "goto", "to", "back", "target", "service", "url", "uri", "u"]
    /// Ordinary parameters whose values can be long, odd or anything the person typed.
    private static let harmless: Set<String> = [
        "q", "query", "search", "search_query", "keyword", "keywords", "term", "text", "title", "list", "pp",
        // Search result pages and shops add these for themselves.
        "ei", "ved", "sxsrf", "gs_lcrp", "gs_lp", "sca_esv", "iflsig", "usg", "cvid", "content-id", "click_key", "trackingid", "lipi", "sei",
        "g_ep", "tfs", "tfu", "place-id", "dib", "dib_tag", "linkid", "itmmeta", "algo_pvid", "label", "unique_share_id", "share_id", "context",
        // Newsletters and app links add these.
        "_bhlid", "_kx", "cid", "_branch_referrer", "unlocked_article_code",
    ]
    private static let harmlessPrefixes = ["pf_rd_", "pd_rd_"]
    /// Sharing markers that mean something else on other sites.
    private static func isSharingMarker(_ name: String, host: String) -> Bool {
        func on(_ sites: [String]) -> Bool { sites.contains { host == $0 || host.hasSuffix("." + $0) } }
        return switch name {
        case "si": on(["youtube.com", "youtu.be", "spotify.com"])
        case "t": on(["x.com", "twitter.com"])
        default: false
        }
    }

    private static func queryAsks(_ query: String, host: String) -> Bool {
        query.split(separator: "&").contains { pair in
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = decoded(String(parts[0])), key = name.lowercased()
            let value = parts.count > 1 ? decoded(String(parts[1]).replacingOccurrences(of: "+", with: " ")) : ""
            if URLCleaner.isTracking(key) || harmless.contains(key) || isSharingMarker(key, host: host)
                || harmlessPrefixes.contains(where: key.hasPrefix) { return false }
            return nameAsks(name) || valueAsks(value, name: key) || (parts.count == 1 && looksRandom(name, atLeast: 16))
        }
    }
    private static func nameAsks(_ name: String) -> Bool {
        let key = name.lowercased()
        // On its own it's the code itself. In country_code or promo_code it isn't.
        if key == "code" || key.hasPrefix("x-amz-") || key.hasPrefix("x-goog-") || key == "key-pair-id" { return true }
        return words(in: name).contains(where: secretWords.contains)
            || ["token", "signature"].contains(where: key.hasSuffix)
            || ["redirect", "returnurl", "returnto"].contains(where: key.hasPrefix)
    }
    private static func valueAsks(_ value: String, name: String) -> Bool {
        let lower = value.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") { return true }
        if value.hasPrefix("/"), returnNames.contains(name) { return true }
        return isEmail(value) || looksRandom(value, atLeast: 16)
    }
    private static func fragmentAsks(_ fragment: String, host: String) -> Bool {
        // A place in the text, which can quote anything.
        guard !fragment.isEmpty, !fragment.hasPrefix(":~:") else { return false }
        // Some sites keep their whole address here: #/reset/…?token=…
        if fragment.hasPrefix("/") || fragment.hasPrefix("!/") {
            let parts = fragment.split(separator: "?", maxSplits: 1)
            return pathAsks(String(parts[0]), host: "") || (parts.count > 1 && queryAsks(String(parts[1]), host: host))
        }
        if fragment.contains("=") { return queryAsks(fragment, host: host) }
        // A number made only of digits and a to f is a place in a page, as in a list of changes.
        let text = decoded(fragment)
        return looksRandom(text, atLeast: 16) && mixesCase(text.utf8.filter(isLetterOrDigit))
    }

    // MARK: Text

    private static func decoded(_ text: String) -> String { text.removingPercentEncoding ?? text }

    /// Lowercase words, split at marks and inside names such as "returnTo".
    private static func words(in text: String) -> [String] {
        var words: [String] = [], current = "", last: Character?
        for character in text {
            if !character.isLetter && !character.isNumber {
                if !current.isEmpty { words.append(current); current = "" }
            } else {
                if character.isUppercase, last?.isLowercase == true, !current.isEmpty { words.append(current); current = "" }
                current += character.lowercased()
            }
            last = character
        }
        return current.isEmpty ? words : words + [current]
    }

    private static func isEmail(_ text: String) -> Bool {
        let parts = text.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !text.contains(" ") else { return false }
        let domain = parts[1].split(separator: ".", omittingEmptySubsequences: false)
        return domain.count >= 2 && domain.allSatisfy { !$0.isEmpty } && (domain.last?.count ?? 0) >= 2 && domain.last?.allSatisfy(\.isLetter) == true
    }

    /// Whether a machine made this up: a long run that keeps changing between letters and digits, or between
    /// capitals and small letters. Numbers, words, names and product codes don't.
    static func looksRandom(_ text: String, atLeast length: Int) -> Bool {
        if UUID(uuidString: text) != nil { return true }
        let runs = text.utf8.split { !isLetterOrDigit($0) }
        if runs.contains(where: { $0.count >= length && isScrambled($0) }) { return true }
        // Codes may hold "-" and "_". Only changes inside each run count, so a product name doesn't.
        let all = runs.reduce(0) { $0 + $1.count }
        let changes = runs.reduce(0) { $0 + digitChanges($1) }
        return all >= length && changes >= 3 && mixesCase(runs.flatMap { Array($0) })
    }
    private static func isLetterOrDigit(_ byte: UInt8) -> Bool { isDigit(byte) || isCapital(byte) || (97...122).contains(byte) }
    private static func isDigit(_ byte: UInt8) -> Bool { (48...57).contains(byte) }
    private static func isCapital(_ byte: UInt8) -> Bool { (65...90).contains(byte) }
    private static func digitChanges(_ run: some Sequence<UInt8>) -> Int {
        zip(run, run.dropFirst()).count { isDigit($0) != isDigit($1) }
    }
    private static func isScrambled(_ run: some Sequence<UInt8>) -> Bool { digitChanges(run) >= 3 || mixesCase(run) }
    /// About as many capitals as small letters. "GettingStarted" has far fewer.
    private static func mixesCase(_ run: some Sequence<UInt8>) -> Bool {
        let letters = run.filter { !isDigit($0) }
        let share = Double(letters.count(where: isCapital)) / Double(max(1, letters.count))
        return (0.3...0.7).contains(share)
    }
}
