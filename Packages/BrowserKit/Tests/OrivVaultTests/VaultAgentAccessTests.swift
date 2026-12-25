import Foundation
import Testing
@testable import OrivVault

@MainActor @Suite struct VaultAgentAccessTests {
    private final class Clock: @unchecked Sendable { var date = Date(timeIntervalSince1970: 1_800_000_000) }
    private let clock = Clock()
    private var person: VaultRequester { .person(PresenceProof(verifiedAt: clock.date)) }
    private let page = URL(string: "https://github.com/login")!

    private func vault() throws -> Vault {
        let clock = clock
        let vault = Vault(storage: MemoryVaultStorage(), now: { clock.date })
        try vault.unlock(with: .generate())
        return vault
    }

    @Test func agentsFillOnlyWithAGrantForTheSiteAndNeverReadWithIt() throws {
        let vault = try vault()
        let login = try vault.add(VaultEdit(title: "GitHub", sites: ["https://github.com"], username: "octo", password: "pw",
                                            oneTimeCode: "JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP"))
        let agent = VaultRequester.agent(id: "Claude")
        #expect(throws: VaultAccessError.agentAccessNotGranted) { try vault.credential(login.id, for: page, requester: agent) }
        #expect(vault.agentEntries(for: "Claude", page: page).isEmpty)

        #expect(throws: VaultAccessError.agentAccessNotGranted) { try vault.grantAgent("Claude", site: page, requester: agent) }
        try vault.grantAgent("Claude", site: page, requester: person)
        #expect(vault.agentEntries(for: "Claude", page: page).map(\.id) == [login.id])
        #expect(try vault.credential(login.id, for: page, requester: agent).password == "pw", "for Oriv to fill, not for the agent")
        #expect(try vault.oneTimeCode(login.id, for: page, requester: agent).code.count == 6)
        for other in ["https://gist.github.com/login", "https://github.com:8443/login"] {
            #expect(throws: VaultAccessError.agentAccessNotGranted, "a grant covers its exact origin only") {
                try vault.credential(login.id, for: URL(string: other)!, requester: agent)
            }
        }
        #expect(throws: VaultAccessError.agentsCannotReadSecrets) { try vault.reveal(login.id, for: agent) }
        #expect(throws: VaultAccessError.agentAccessNotGranted) {
            try vault.credential(login.id, for: page, requester: .agent(id: "Other agent"))
        }
        #expect(throws: VaultAccessError.siteMismatch, "never over plain HTTP") {
            try vault.credential(login.id, for: URL(string: "http://github.com/login")!, requester: agent)
        }
        #expect(vault.agentLog.map(\.action) == [.refused, .granted, .filled, .filledCode, .refused, .refused, .refused])
        #expect(vault.agentLog.allSatisfy { $0.item == nil || $0.item == "GitHub" })
    }

    @Test func agentsGetOnlyLoginsSavedForThePagesOwnHost() throws {
        let vault = try vault()
        let main = try vault.add(VaultEdit(sites: ["https://example.com"], username: "a", password: "pw"))
        let gist = URL(string: "https://gist.example.com/login")!
        try vault.grantAgent("Claude", site: gist, requester: person)
        #expect(vault.agentEntries(for: "Claude", page: gist).isEmpty, "a sibling host's login isn't offered to agents")
        #expect(throws: VaultAccessError.agentAccessNotGranted) {
            try vault.credential(main.id, for: gist, requester: .agent(id: "Claude"))
        }
        #expect(vault.entries(for: gist).map(\.id) == [main.id], "the person still gets it")
    }

    @Test func grantsExpireAndCanBeRevoked() throws {
        let vault = try vault()
        let login = try vault.add(VaultEdit(sites: ["https://github.com"], username: "octo", password: "pw"))
        let agent = VaultRequester.agent(id: "Claude")
        let grant = try vault.grantAgent("Claude", site: page, for: 24 * 60 * 60, requester: person)
        #expect(grant.expiresAt == clock.date.addingTimeInterval(Vault.longestAgentGrant), "never longer than 8 hours")
        clock.date += Vault.longestAgentGrant + 1
        #expect(vault.agentGrants.isEmpty)
        #expect(throws: VaultAccessError.agentAccessNotGranted) { try vault.credential(login.id, for: page, requester: agent) }

        let again = try vault.grantAgent("Claude", site: page, requester: person)
        _ = try vault.grantAgent("Claude", site: page, requester: person)
        #expect(vault.agentGrants.count == 1, "a new grant replaces the old one")
        #expect(vault.agentGrants.first?.id != again.id)
        vault.revokeAllAgentGrants()
        #expect(throws: VaultAccessError.agentAccessNotGranted) { try vault.credential(login.id, for: page, requester: agent) }
        #expect(vault.agentLog.suffix(2).map(\.action) == [.revoked, .refused])

        let stale = VaultRequester.person(PresenceProof(verifiedAt: clock.date - 600))
        #expect(throws: VaultAccessError.presenceRequired) { try vault.grantAgent("Claude", site: page, requester: stale) }
    }

    @Test func lockingEndsGrantsEvenWhenTheLogIsRestored() throws {
        let key = VaultKey.generate()
        let clock = clock
        let vault = Vault(storage: MemoryVaultStorage(), now: { clock.date })
        try vault.unlock(with: key)
        let entry = try vault.add(VaultEdit(sites: ["https://github.com"], username: "sample", password: "fixture"))
        try vault.grantAgent("Reader", site: page, requester: person)
        #expect(vault.agentEntries(for: "Reader", page: page).map(\.id) == [entry.id])
        let sealed = try vault.sealedAgentLog()

        vault.lock()
        #expect(vault.agentGrants.isEmpty)
        try vault.unlock(with: key)
        vault.restoreAgentLog(sealed)
        #expect(vault.agentLog.map(\.action) == [.granted])
        #expect(vault.entries(for: page).map(\.id) == [entry.id])
        #expect(vault.agentEntries(for: "Reader", page: page).isEmpty)
    }

    @Test func defaultPermissionEndsAtOneHour() throws {
        let vault = try vault()
        let grant = try vault.grantAgent("Reader", site: page, requester: person)
        clock.date += 3_599
        #expect(vault.agentGrant(for: "Reader", page: page) == grant)
        clock.date += 1
        #expect(vault.agentGrant(for: "Reader", page: page) == nil)
    }

    @Test func stoppingOneGrantLeavesTheOtherAndClearingOnlyRemovesActivity() throws {
        let vault = try vault()
        let first = try vault.grantAgent("First", site: page, requester: person)
        let second = try vault.grantAgent("Second", site: page, requester: person)
        vault.revokeAgentGrant(first.id)
        #expect(vault.agentGrants == [second])
        #expect(vault.agentLog.map(\.action) == [.granted, .granted, .revoked])
        #expect(vault.agentLog.last?.agent == first.agent)

        vault.clearAgentLog()
        #expect(vault.agentLog.isEmpty)
        #expect(vault.agentGrants == [second])
    }

    @Test func theLogIsSealedAndRestored() throws {
        let key = VaultKey.generate()
        let clock = clock
        let first = Vault(storage: MemoryVaultStorage(), now: { clock.date })
        try first.unlock(with: key)
        try first.grantAgent("Claude", site: page, requester: person)
        let sealed = try first.sealedAgentLog()
        #expect(!String(decoding: sealed, as: UTF8.self).contains("Claude"))
        first.lock()
        #expect(first.agentLog.isEmpty)
        try first.unlock(with: key)
        first.restoreAgentLog(sealed)
        #expect(first.agentLog.map(\.agent) == ["Claude"])

        let other = try vault()
        other.restoreAgentLog(sealed)
        #expect(other.agentLog.isEmpty, "another key can't read it")
    }
}
