import Foundation
import Testing
@testable import OrivVault

@MainActor @Suite struct VaultAutoFillTests {
    private func vault() throws -> Vault {
        let vault = Vault(storage: MemoryVaultStorage())
        try vault.unlock(with: .generate())
        return vault
    }

    @Test func oneIdentityPerLoginAndSiteWithoutSecrets() throws {
        let vault = try vault()
        let login = try vault.add(VaultEdit(sites: ["https://example.com", "www.example.org"], username: "ann", password: "pw"))
        let identities = VaultAutoFill.identities(for: vault.entries)
        #expect(Set(identities) == [
            .init(host: "example.com", username: "ann", itemID: login.id),
            .init(host: "www.example.org", username: "ann", itemID: login.id),
        ])
    }

    @Test func leavesOutNotesDeletedItemsLoginsWithoutPasswordsAndPorts() throws {
        let vault = try vault()
        _ = try vault.add(VaultEdit(title: "Wi-Fi", notes: "secret"), kind: .note)
        _ = try vault.add(VaultEdit(sites: ["example.com"], username: "no-password"))
        _ = try vault.add(VaultEdit(sites: ["https://example.com:8443"], username: "port", password: "pw"))
        let deleted = try vault.add(VaultEdit(sites: ["example.net"], username: "gone", password: "pw"))
        try vault.moveToRecentlyDeleted(deleted.id)
        #expect(VaultAutoFill.identities(for: vault.entries + vault.recentlyDeleted).isEmpty)
    }

    @Test func codeIdentitiesNameTheLoginAndSkipLoginsWithoutCodes() throws {
        let vault = try vault()
        let key = "JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP"
        let named = try vault.add(VaultEdit(title: "GitHub", sites: ["github.com"], username: "ann", password: "pw", oneTimeCode: key))
        let bare = try vault.add(VaultEdit(sites: ["example.com"], oneTimeCode: key))
        _ = try vault.add(VaultEdit(sites: ["example.org"], username: "plain", password: "pw"))
        let gone = try vault.add(VaultEdit(sites: ["example.net"], oneTimeCode: key))
        try vault.moveToRecentlyDeleted(gone.id)
        #expect(Set(VaultAutoFill.codeIdentities(for: vault.entries + vault.recentlyDeleted)) == [
            .init(host: "github.com", label: "GitHub (ann)", itemID: named.id),
            .init(host: "example.com", label: "example.com", itemID: bare.id),
        ])
    }

    @Test func passkeySuggestionsFollowRegistrationAndRemoval() throws {
        let vault = try vault()
        let handle = Data("sample-account".utf8)
        let registration = try vault.createPasskey(relyingParty: "example.com", userName: "ann", userHandle: handle,
                                                   requester: .person(PresenceProof(verifiedAt: .now)))
        #expect(VaultAutoFill.passkeyIdentities(for: vault.entries) == [
            .init(relyingParty: "example.com", userName: "ann", credentialID: registration.credentialID,
                  userHandle: handle, itemID: registration.itemID)
        ])
        #expect(VaultAutoFill.identities(for: vault.entries).isEmpty)
        try vault.update(registration.itemID, with: VaultEdit(removesPasskey: true))
        #expect(VaultAutoFill.passkeyIdentities(for: vault.entries).isEmpty)
    }

    @Test func requestsBecomePages() {
        #expect(VaultAutoFill.page(for: "example.com", isURL: false)?.absoluteString == "https://example.com")
        #expect(VaultAutoFill.page(for: "https://example.com/login", isURL: true)?.absoluteString == "https://example.com/login")
        #expect(VaultAutoFill.page(for: "http://example.com/login", isURL: true)?.absoluteString == "http://example.com/login")
        #expect(VaultAutoFill.page(for: "com.example.app", isURL: true) == nil)
        #expect(VaultAutoFill.page(for: "", isURL: false) == nil)
    }

    @Test func aDomainRequestFillsOnlyThatSitesLogins() throws {
        let vault = try vault()
        let login = try vault.add(VaultEdit(sites: ["example.com"], username: "ann", password: "pw"))
        let proof = VaultRequester.person(PresenceProof(verifiedAt: .now))
        let page = try #require(VaultAutoFill.page(for: "example.com", isURL: false))
        #expect(try vault.credential(login.id, for: page, requester: proof).password == "pw")
        let other = try #require(VaultAutoFill.page(for: "example.net", isURL: false))
        #expect(throws: VaultAccessError.siteMismatch) { try vault.credential(login.id, for: other, requester: proof) }
        let plain = try #require(VaultAutoFill.page(for: "http://example.com", isURL: true))
        #expect(throws: VaultAccessError.siteMismatch) { try vault.credential(login.id, for: plain, requester: proof) }
    }
}
