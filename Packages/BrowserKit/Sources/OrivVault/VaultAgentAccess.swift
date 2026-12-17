import CryptoKit
import Foundation

/// The person's permission for one agent to sign in on one website for a while. A grant never
/// lets the agent read a password or code: Oriv fills them into the agent's page itself, after
/// checking the page's site again.
public struct VaultAgentGrant: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: UUID
    /// The agent's name as it introduced itself, such as `Claude`.
    public let agent: String
    /// The website's origin, such as `https://github.com`. Unlike a person's fills, it covers only
    /// that exact origin: not other hosts on the site (`gist.github.com`), other ports or plain
    /// HTTP. Agents follow links a page puts in front of them, so they get no more than was shown.
    public let site: String
    public let grantedAt: Date
    public let expiresAt: Date
}

/// One line of the agent access log. Titles and sites only, never a secret.
public struct VaultAgentEvent: Codable, Sendable, Equatable, Identifiable {
    public enum Action: String, Codable, Sendable {
        case granted, filled, filledCode, refused, revoked
    }

    public let id: UUID
    public let date: Date
    public let agent: String
    public let site: String
    public let item: String?
    public let action: Action
}

public extension Vault {
    /// How long the person can allow an agent at most, and the usual choice.
    static let longestAgentGrant: TimeInterval = 8 * 60 * 60
    static let defaultAgentGrant: TimeInterval = 60 * 60
    /// Log lines kept, newest last.
    static let agentLogLimit = 500

    /// Grants still in force, soonest to expire first.
    var agentGrants: [VaultAgentGrant] {
        let date = now()
        return agentGrantList.filter { $0.expiresAt > date }.sorted { $0.expiresAt < $1.expiresAt }
    }

    /// Allows an agent to have Oriv fill logins and codes on a website. Only the person can
    /// grant, right after Touch ID; a new grant for the same agent and site replaces the old one.
    @discardableResult
    func grantAgent(_ agent: String, site page: URL, for duration: TimeInterval = Vault.defaultAgentGrant,
                    requester: VaultRequester) throws -> VaultAgentGrant {
        try requireUnlocked()
        guard case .person(let proof) = requester else { throw VaultAccessError.agentAccessNotGranted }
        try requireFresh(proof)
        let name = agent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let origin = VaultSite.origin(of: page) else { throw VaultAccessError.siteMismatch }
        let date = now()
        let grant = VaultAgentGrant(id: UUID(), agent: name, site: origin, grantedAt: date,
                                    expiresAt: date.addingTimeInterval(min(max(duration, 60), Self.longestAgentGrant)))
        agentGrantList.removeAll { $0.expiresAt <= date || ($0.agent == name && $0.site == origin) }
        agentGrantList.append(grant)
        record(grant.agent, site: origin, item: nil, .granted)
        return grant
    }

    /// Ends a grant now.
    func revokeAgentGrant(_ id: UUID) {
        guard let grant = agentGrantList.first(where: { $0.id == id }) else { return }
        agentGrantList.removeAll { $0.id == id }
        record(grant.agent, site: grant.site, item: nil, .revoked)
    }

    /// Ends every grant, for example when the person turns agent access off.
    func revokeAllAgentGrants() {
        for grant in agentGrants { revokeAgentGrant(grant.id) }
        agentGrantList = []
    }

    /// The grant that lets this agent act on this page, if any.
    func agentGrant(for agent: String, page: URL) -> VaultAgentGrant? {
        let date = now()
        return agentGrants.first { grant in
            grant.agent == agent && grant.expiresAt > date && grant.site == VaultSite.origin(of: page)
        }
    }

    /// Logins an agent may ask Oriv to fill on a page: references only, and only with a grant.
    func agentEntries(for agent: String, page: URL) -> [VaultEntry] {
        agentGrant(for: agent, page: page) == nil ? [] : entries(for: page).filter { VaultSite.bestMatch($0.sites, page: page) == .sameHost }
    }

    /// The log sealed with the vault key, for the app to keep on this device.
    func sealedAgentLog() throws -> Data {
        let plaintext = try JSONEncoder().encode(agentLog)
        return try sealAgentLog(plaintext)
    }

    /// Restores a log kept from an earlier session. A log under another key is ignored.
    func restoreAgentLog(_ data: Data) {
        guard let plaintext = try? openAgentLog(data),
              let events = try? JSONDecoder().decode([VaultAgentEvent].self, from: plaintext) else { return }
        let known = Set(agentLog.map(\.id))
        agentLog = Array((events.filter { !known.contains($0.id) } + agentLog).suffix(Self.agentLogLimit))
    }

    func clearAgentLog() { agentLog = [] }
}

extension Vault {
    /// Lets an agent's request through only with a grant for its site; logs either way.
    func requireGrant(_ agent: String, page: URL, item: VaultItem, action: VaultAgentEvent.Action) throws {
        let site = VaultSite.origin(of: page) ?? page.absoluteString
        // An agent gets a login only on the login's own host, never a sibling host on the site.
        guard agentGrant(for: agent, page: page) != nil, VaultSite.bestMatch(item.sites, page: page) == .sameHost else {
            record(agent, site: site, item: item.title, .refused)
            throw VaultAccessError.agentAccessNotGranted
        }
        record(agent, site: site, item: item.title, action)
    }

    func record(_ agent: String, site: String, item: String?, _ action: VaultAgentEvent.Action) {
        agentLog.append(VaultAgentEvent(id: UUID(), date: now(), agent: agent, site: site, item: item, action: action))
        if agentLog.count > Self.agentLogLimit { agentLog.removeFirst(agentLog.count - Self.agentLogLimit) }
    }
}
