import Foundation

/// One login handed to a person nearby as a QR code: it goes from one screen to the other's
/// camera, never over a network or through a file. The text isn't a link, so only Oriv's own
/// scanner understands it and no other app can open it.
public struct VaultSharedLogin: Equatable, Sendable {
    public let title: String
    public let sites: [String]
    public let username: String
    public let password: String
    /// The setup link behind its verification codes, when the person chose to include them.
    public let oneTimeCode: String

    static let prefix = "ORIV-LOGIN:1:"
    /// A QR code with more than this gets too fine for a phone to read from a screen.
    static let largestText = 1200

    private struct Payload: Codable {
        var t: String, s: [String], u: String, p: String
        var c: String?
    }

    init(_ item: VaultItem, includesCode: Bool) {
        title = item.title
        sites = item.sites
        username = item.username
        password = item.password
        oneTimeCode = includesCode ? item.oneTimeCode : ""
    }

    /// Reads a scanned code. Nil when it isn't a shared login, or is damaged.
    public init?(_ text: String) {
        guard text.hasPrefix(Self.prefix), text.utf8.count <= Self.largestText * 2,
              let data = Data(base64Encoded: String(text.dropFirst(Self.prefix.count))),
              let payload = try? JSONDecoder().decode(Payload.self, from: data) else { return nil }
        sites = VaultSite.normalized(payload.s)
        // A scanned code comes from someone else: keep only what a login can hold.
        guard !(payload.p.isEmpty && payload.u.isEmpty), !sites.isEmpty || !payload.t.isEmpty else { return nil }
        title = payload.t
        username = payload.u
        password = payload.p
        oneTimeCode = payload.c.flatMap(OneTimeCodeSetup.init)?.link ?? ""
    }

    /// The text for the QR code, or nil when the login is too long to fit one that scans well.
    public var text: String? {
        let payload = Payload(t: title, s: sites, u: username, p: password, c: oneTimeCode.isEmpty ? nil : oneTimeCode)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(payload) else { return nil }
        let text = Self.prefix + data.base64EncodedString()
        return text.utf8.count <= Self.largestText ? text : nil
    }
}

extension VaultSharedLogin: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "VaultSharedLogin(sites: \(sites), password: <redacted>, code: <redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["sites": sites], displayStyle: .struct) }
}

/// What saving a login from someone else would do.
public enum VaultSharedLoginPlan: Equatable, Sendable {
    case new
    /// A login with the same website and user name is saved already. A replaced password moves to
    /// its history; otherwise only the missing verification code is added.
    case update(VaultEntry, replacesPassword: Bool)
    /// The same login is already saved.
    case alreadySaved(VaultEntry)
}

extension Vault {
    /// A login to show as a QR code. Same rules as `reveal`: a fresh check, and never for agents.
    public func sharedLogin(_ id: UUID, includesCode: Bool, for requester: VaultRequester) throws -> VaultSharedLogin {
        let item = try existing(id)
        switch requester {
        case .agent: throw VaultAccessError.agentsCannotReadSecrets
        case .person(let proof): try requireFresh(proof)
        }
        guard item.kind == .login, !item.isDeleted else { throw VaultAccessError.notALogin }
        return VaultSharedLogin(item, includesCode: includesCode)
    }

    public func plan(for login: VaultSharedLogin) throws -> VaultSharedLoginPlan {
        try requireUnlocked()
        let sites = Set(login.sites)
        let matches = allItems.filter {
            $0.kind == .login && !$0.isDeleted && !sites.isDisjoint(with: $0.sites)
                && $0.username.caseInsensitiveCompare(login.username) == .orderedSame
        }
        .sorted { ($0.modifiedAt, $0.id.uuidString) > ($1.modifiedAt, $1.id.uuidString) }
        if let same = matches.first(where: { $0.password == login.password && (login.oneTimeCode.isEmpty || !$0.oneTimeCode.isEmpty) }) {
            return .alreadySaved(VaultEntry(same))
        }
        guard let match = matches.first(where: { $0.password == login.password }) ?? matches.first else { return .new }
        return .update(VaultEntry(match), replacesPassword: !login.password.isEmpty && match.password != login.password)
    }

    /// Saves a login someone shared. An existing login keeps its title, notes and own
    /// verification code; only a missing code is filled in.
    @discardableResult
    public func save(_ login: VaultSharedLogin) throws -> VaultEntry {
        switch try plan(for: login) {
        case .alreadySaved(let entry): return entry
        case .new:
            return try add(VaultEdit(title: login.title, sites: login.sites, username: login.username, password: login.password,
                                     oneTimeCode: login.oneTimeCode.isEmpty ? nil : login.oneTimeCode))
        case .update(let entry, _):
            let addsCode = !login.oneTimeCode.isEmpty && !entry.hasOneTimeCode
            try update(entry.id, with: VaultEdit(password: login.password.isEmpty ? nil : login.password,
                                                 oneTimeCode: addsCode ? login.oneTimeCode : nil))
            return self.entry(entry.id) ?? entry
        }
    }
}
