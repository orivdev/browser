import Foundation

/// How Oriv Passwords appears to the system's AutoFill, outside Oriv's own pages.
///
/// The system keeps a list of identities (a website and a user name, never a password) to suggest
/// above the keyboard. Choosing one asks Oriv's AutoFill extension for the password, which it
/// releases through `Vault.credential(_:for:requester:)` after Face ID or Touch ID, so the vault's
/// site rules apply there too.
public enum VaultAutoFill {
    public struct Identity: Hashable, Sendable {
        /// The website's host, such as `github.com`. The system matches it against the page.
        public let host: String
        public let username: String
        public let itemID: UUID
    }

    /// One identity per login and site, for logins that have a password. Sites on a non-default
    /// port are left out: the system's website identities have no port.
    public static func identities(for entries: [VaultEntry]) -> [Identity] {
        var seen = Set<Identity>()
        return entries
            .filter { $0.kind == .login && $0.deletedAt == nil && $0.hasPassword }
            .flatMap { entry in
                entry.sites.compactMap { site -> Identity? in
                    guard let url = URL(string: site), url.port == nil, let host = url.host, !host.isEmpty else { return nil }
                    return Identity(host: host, username: entry.username, itemID: entry.id)
                }
            }
            .filter { seen.insert($0).inserted }
    }

    /// A login's verification codes as the system suggests them, with a label such as
    /// `GitHub (sam)` since the system shows no user name for a code.
    public struct CodeIdentity: Hashable, Sendable {
        public let host: String
        public let label: String
        public let itemID: UUID
    }

    /// One code identity per login and site, for logins that have verification codes.
    public static func codeIdentities(for entries: [VaultEntry]) -> [CodeIdentity] {
        var seen = Set<CodeIdentity>()
        return entries
            .filter { $0.kind == .login && $0.deletedAt == nil && $0.hasOneTimeCode }
            .flatMap { entry in
                entry.sites.compactMap { site -> CodeIdentity? in
                    guard let url = URL(string: site), url.port == nil, let host = url.host, !host.isEmpty else { return nil }
                    let name = entry.title.isEmpty ? host : entry.title
                    return CodeIdentity(host: host, label: entry.username.isEmpty ? name : "\(name) (\(entry.username))", itemID: entry.id)
                }
            }
            .filter { seen.insert($0).inserted }
    }

    /// A login's passkey as the system suggests it.
    public struct PasskeyIdentity: Hashable, Sendable {
        public let relyingParty: String
        public let userName: String
        public let credentialID: Data
        public let userHandle: Data
        public let itemID: UUID
    }

    public static func passkeyIdentities(for entries: [VaultEntry]) -> [PasskeyIdentity] {
        entries.compactMap { entry in
            guard entry.kind == .login, entry.deletedAt == nil, let passkey = entry.passkey else { return nil }
            return PasskeyIdentity(relyingParty: passkey.relyingParty, userName: passkey.userName,
                                   credentialID: passkey.credentialID, userHandle: passkey.userHandle, itemID: entry.id)
        }
    }

    /// The page a system request names: a web address as given, or a bare domain as HTTPS.
    /// Returns nil for anything else, such as an app's own identifier.
    public static func page(for identifier: String, isURL: Bool) -> URL? {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = isURL ? trimmed : "https://" + trimmed
        guard let url = URL(string: text), VaultSite.origin(of: url) != nil else { return nil }
        return url
    }
}
