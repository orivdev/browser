import CryptoKit
import Foundation
import Testing
@testable import OrivVault

@MainActor @Suite struct VaultPasskeyTests {
    private let person = VaultRequester.person(PresenceProof(verifiedAt: .now))
    private let handle = Data("user-123".utf8)

    private func vault(_ storage: MemoryVaultStorage = MemoryVaultStorage(), key: VaultKey = .generate()) throws -> Vault {
        let vault = Vault(storage: storage)
        try vault.unlock(with: key)
        return vault
    }

    /// Reads the public key back out of the attestation, as a website would.
    private func publicKey(from attestation: Data, credentialID: Data) throws -> P256.Signing.PublicKey {
        let bytes = [UInt8](attestation)
        // {"fmt": "none", "attStmt": {}, "authData": bstr}
        let prefix = CBOR.map([]).prefix(0) + Data([0xa3]) + CBOR.text("fmt") + CBOR.text("none") + CBOR.text("attStmt") + CBOR.map([]) + CBOR.text("authData")
        #expect(Data(bytes.prefix(prefix.count)) == prefix)
        var rest = Data(bytes.dropFirst(prefix.count))
        let head = rest.removeFirst()
        #expect(head == 0x58 || head == 0x59)
        let length = head == 0x58 ? Int(rest.removeFirst()) : (Int(rest.removeFirst()) << 8 | Int(rest.removeFirst()))
        let authData = Data(rest.prefix(length))
        #expect(authData.count == length)
        #expect(authData.prefix(32) == Data(SHA256.hash(data: Data("example.com".utf8))))
        #expect(authData[32] == 0x5d, "user present, verified, backup eligible, backed up, attested data")
        #expect(authData[33..<37] == Data([0, 0, 0, 0]))
        #expect(authData[37..<53] == Data(count: 16))
        let idLength = Int(authData[53]) << 8 | Int(authData[54])
        #expect(authData[55..<(55 + idLength)] == credentialID)
        let cose = authData.suffix(from: 55 + idLength)
        let x = cose.dropFirst(10).prefix(32)
        let y = cose.suffix(32)
        #expect(Data(cose.prefix(10)) == Data([0xa5, 0x01, 0x02, 0x03, 0x26, 0x20, 0x01, 0x21, 0x58, 0x20]))
        return try P256.Signing.PublicKey(rawRepresentation: x + y)
    }

    @Test func aPasskeyRegistersAndSignsInOnItsWebsite() throws {
        let vault = try vault()
        let registration = try vault.createPasskey(relyingParty: "example.com", userName: "ann", userHandle: handle, requester: person)
        let key = try publicKey(from: registration.attestationObject, credentialID: registration.credentialID)
        let entry = try #require(vault.entry(registration.itemID))
        #expect(entry.passkey?.relyingParty == "example.com")
        #expect(entry.passkey?.userName == "ann")
        #expect(entry.sites == ["https://example.com"])
        #expect(entry.hasPassword == false)
        #expect(vault.passkeyEntries(for: "example.com").map(\.id) == [entry.id])

        let challenge = Data(SHA256.hash(data: Data("client data".utf8)))
        let assertion = try vault.passkeyAssertion(entry.id, relyingParty: "example.com", clientDataHash: challenge, requester: person)
        #expect(assertion.credentialID == registration.credentialID)
        #expect(assertion.userHandle == handle)
        #expect(assertion.authenticatorData.count == 37)
        #expect(assertion.authenticatorData[32] == 0x1d)
        let signature = try P256.Signing.ECDSASignature(derRepresentation: assertion.signature)
        #expect(key.isValidSignature(signature, for: assertion.authenticatorData + challenge))
    }

    @Test func otherWebsitesAgentsAndStaleChecksAreRefused() throws {
        let vault = try vault()
        let registration = try vault.createPasskey(relyingParty: "example.com", userName: "ann", userHandle: handle, requester: person)
        let challenge = Data(count: 32)
        #expect(throws: VaultAccessError.siteMismatch) {
            try vault.passkeyAssertion(registration.itemID, relyingParty: "evil.example", clientDataHash: challenge, requester: person)
        }
        #expect(throws: VaultAccessError.agentAccessNotGranted) {
            try vault.passkeyAssertion(registration.itemID, relyingParty: "example.com", clientDataHash: challenge, requester: .agent(id: "bot"))
        }
        let stale = VaultRequester.person(PresenceProof(verifiedAt: .now - 600))
        #expect(throws: VaultAccessError.presenceRequired) {
            try vault.passkeyAssertion(registration.itemID, relyingParty: "example.com", clientDataHash: challenge, requester: stale)
        }
        #expect(throws: VaultAccessError.presenceRequired) {
            try vault.createPasskey(relyingParty: "example.com", userName: "bob", userHandle: handle, requester: stale)
        }
        #expect(throws: VaultAccessError.siteMismatch) {
            try vault.createPasskey(relyingParty: "not a host", userName: "bob", userHandle: handle, requester: person)
        }
        #expect(vault.holdsPasskey([registration.credentialID]))
        #expect(!vault.holdsPasskey([Data(count: 16)]))
        #expect(!String(describing: try #require(vault.item(registration.itemID)?.passkey)).contains("privateKey"))
    }

    @Test func theInboxJoinsTheVaultAndReplacesOrJoinsTheRightLogin() throws {
        let key = VaultKey.generate()
        let main = try vault(key: key)
        let saved = try main.add(VaultEdit(sites: ["https://example.com"], username: "ann", password: "pw"))
        let inbox = try vault(key: key)
        let first = try inbox.createPasskey(relyingParty: "example.com", userName: "ann", userHandle: handle, requester: person)
        let other = try inbox.createPasskey(relyingParty: "example.org", userName: "bob", userHandle: handle, requester: person)
        #expect(try main.absorb(inbox) == 2)
        #expect(inbox.entries.isEmpty)
        #expect(main.entry(saved.id)?.passkey?.credentialID == first.credentialID, "joins the saved login with that user name")
        #expect(main.entry(saved.id)?.hasPassword == true)
        #expect(main.entry(other.itemID)?.passkey?.relyingParty == "example.org")
        #expect(main.entries.count == 2)

        let again = try inbox.createPasskey(relyingParty: "example.com", userName: "ann", userHandle: handle, requester: person)
        try main.absorb(inbox)
        #expect(main.entry(saved.id)?.passkey?.credentialID == again.credentialID, "a new passkey for the same account replaces the old one")
        #expect(main.entries.count == 2)
    }

    @Test func passkeysSyncAndCanBeRemoved() throws {
        let key = VaultKey.generate()
        let mac = try vault(key: key)
        let registration = try mac.createPasskey(relyingParty: "example.com", userName: "ann", userHandle: handle, requester: person)
        let phone = try vault(key: key)
        try phone.receive(try mac.sealed(registration.itemID))
        let challenge = Data(count: 32)
        let assertion = try phone.passkeyAssertion(registration.itemID, relyingParty: "example.com", clientDataHash: challenge, requester: person)
        #expect(assertion.credentialID == registration.credentialID)

        try mac.update(registration.itemID, with: VaultEdit(removesPasskey: true))
        #expect(mac.entry(registration.itemID)?.passkey == nil)
        try phone.receive(try mac.sealed(registration.itemID))
        #expect(phone.entry(registration.itemID)?.passkey == nil)
    }

    @Test func cborEncodesCanonicalHeads() {
        #expect(CBOR.int(23) == Data([0x17]))
        #expect(CBOR.int(24) == Data([0x18, 0x18]))
        #expect(CBOR.int(-7) == Data([0x26]))
        #expect(CBOR.int(500) == Data([0x19, 0x01, 0xf4]))
        #expect(CBOR.text("fmt") == Data([0x63, 0x66, 0x6d, 0x74]))
        #expect(CBOR.bytes(Data(count: 32)).prefix(2) == Data([0x58, 0x20]))
    }
}
