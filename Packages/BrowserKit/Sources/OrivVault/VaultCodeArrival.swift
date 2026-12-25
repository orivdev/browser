import BrowserCore
import Foundation

/// A verification code that came from a QR code, a setup link or another authenticator app, and
/// where it will be saved once the person agrees.
public struct VaultCodeArrival: Sendable, Equatable, Identifiable {
    public enum Destination: Hashable, Sendable {
        case newLogin
        case login(UUID)
        case skip
    }

    public let id: UUID
    public let setup: OneTimeCodeSetup
    /// A saved login already makes these exact codes.
    public let isAlreadySaved: Bool
    /// Logins that look like this code's account, the likeliest first.
    public let suggestions: [UUID]
    public var destination: Destination
    /// A person can explicitly request another copy of a code that was already saved.
    fileprivate let loginsAtReview: Set<UUID>

    /// What to call it: the website's name, or the account when there's no name.
    public var title: String {
        if !setup.issuer.isEmpty { return setup.issuer }
        return setup.account.isEmpty ? "Verification Code" : setup.account
    }
}

public struct VaultCodeSaveResult: Sendable, Equatable {
    /// Logins that now make the codes, new ones included.
    public let logins: [UUID]
    public init(logins: [UUID]) { self.logins = logins }
}

public extension Vault {
    /// Works out where each code belongs, without saving anything. `page` is the website whose
    /// setup link or QR code it was, when that's known.
    func codeArrivals(for setups: [OneTimeCodeSetup], page: URL? = nil) throws -> [VaultCodeArrival] {
        guard !isLocked else { throw VaultError.locked }
        let loginsAtReview = itemIDs
        let logins = loginsAtReview.compactMap(item).filter { !$0.isDeleted && $0.kind == .login }
        let saved = logins.compactMap { login in OneTimeCodeSetup(login.oneTimeCode) }
        let keys = Dictionary(uniqueKeysWithValues: logins.map { ($0.id, Self.siteKeys($0)) })
        var taken = Set<UUID>()
        return setups.map { setup in
            let issuer = Self.siteKey(setup.issuer)
            func sameAccount(_ login: VaultItem) -> Bool {
                !setup.account.isEmpty && login.username.compare(setup.account, options: .caseInsensitive) == .orderedSame
            }
            let matches = logins.filter { login in
                if let page, VaultSite.bestMatch(login.sites, page: page) != nil { return true }
                return !issuer.isEmpty && keys[login.id]?.contains(issuer) == true
            }.sorted { a, b in
                if sameAccount(a) != sameAccount(b) { return sameAccount(a) }
                if a.oneTimeCode.isEmpty != b.oneTimeCode.isEmpty { return a.oneTimeCode.isEmpty }
                return a.modifiedAt != b.modifiedAt ? a.modifiedAt > b.modifiedAt : a.id.uuidString < b.id.uuidString
            }
            let already = saved.contains { $0.makesSameCodes(as: setup) }
            var destination = VaultCodeArrival.Destination.newLogin
            if already {
                destination = .skip
            } else {
                // Only a login without a code is picked for the person; replacing one is their call.
                let free = matches.filter { $0.oneTimeCode.isEmpty && !taken.contains($0.id) }
                let exact = free.filter(sameAccount)
                // One login for the site is taken even when its names differ if the website itself
                // sent the code, or if either side doesn't say whose account it is.
                let only = matches.count == 1 ? free.first : nil
                if exact.count == 1, let login = exact.first {
                    destination = .login(login.id)
                } else if exact.isEmpty, let only, page != nil || setup.account.isEmpty || only.username.isEmpty {
                    destination = .login(only.id)
                }
            }
            if case .login(let id) = destination { taken.insert(id) }
            return VaultCodeArrival(id: UUID(), setup: setup, isAlreadySaved: already,
                                    suggestions: matches.map(\.id), destination: destination, loginsAtReview: loginsAtReview)
        }
    }

    /// Saves reviewed codes. Each one joins the login the person chose or becomes a new login.
    @discardableResult
    func save(_ arrivals: [VaultCodeArrival], page: URL? = nil) throws -> VaultCodeSaveResult {
        guard !isLocked else { throw VaultError.locked }
        // A login can disappear during review, or be chosen twice. Check the whole batch
        // before adding anything so a retry won't duplicate the earlier rows.
        var destinations = Set<UUID>()
        for arrival in arrivals {
            guard case .login(let id) = arrival.destination else { continue }
            guard let login = item(id), !login.isDeleted, login.kind == .login else { throw VaultError.notFound }
            guard destinations.insert(id).inserted else { throw VaultError.invalidCode }
        }
        let saved = Dictionary(grouping: allItems.filter {
            $0.kind == .login && !$0.isDeleted && $0.password.isEmpty && !$0.oneTimeCode.isEmpty
        }, by: \.oneTimeCode)
        var logins: [UUID] = []
        for arrival in arrivals {
            switch arrival.destination {
            case .skip:
                continue
            case .login(let id):
                try update(id, with: VaultEdit(oneTimeCode: arrival.setup.link))
                logins.append(id)
            case .newLogin:
                // Some setups name the website itself, such as "github.com".
                let named = arrival.setup.issuer.contains(".") ? VaultSite.normalize(arrival.setup.issuer) : nil
                let site = page.flatMap(VaultSite.origin) ?? named
                let sites = site.map { [$0] } ?? []
                // Reuse a new login committed before a later write in this batch failed.
                if let prior = saved[arrival.setup.link]?.first(where: {
                    !arrival.loginsAtReview.contains($0.id) && !destinations.contains($0.id)
                        && $0.sites == sites && $0.username == arrival.setup.account
                }) {
                    destinations.insert(prior.id)
                    logins.append(prior.id)
                    continue
                }
                let entry = try add(VaultEdit(title: arrival.setup.issuer, sites: sites,
                                  username: arrival.setup.account, oneTimeCode: arrival.setup.link))
                logins.append(entry.id)
            }
        }
        return VaultCodeSaveResult(logins: logins)
    }

    /// The names a login's website could go by in an authenticator app: its title, its site and
    /// the site's name without the ending, so "GitHub" finds a login for https://github.com.
    private static func siteKeys(_ login: VaultItem) -> Set<String> {
        var keys: Set<String> = [siteKey(login.title)]
        for host in login.sites.compactMap({ URL(string: $0)?.host }) {
            keys.insert(siteKey(host))
            guard let domain = BrowserSite(host: host)?.domain else { continue }
            keys.insert(siteKey(domain))
            if let name = domain.split(separator: ".").first { keys.insert(siteKey(String(name))) }
        }
        keys.remove("")
        return keys
    }

    private static func siteKey(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        let trimmed = folded.hasPrefix("www.") ? String(folded.dropFirst(4)) : folded
        return String(trimmed.unicodeScalars.filter(CharacterSet.alphanumerics.contains))
    }
}
