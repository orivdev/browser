import AuthenticationServices
import Foundation
import Testing
@testable import OrivVault

@MainActor @Suite struct VaultExchangeTests {
    private func vault() throws -> Vault {
        let vault = Vault(storage: MemoryVaultStorage())
        try vault.unlock(with: .generate())
        return vault
    }

    private func field(_ value: String, _ type: ASImportableEditableField.FieldType = .string) -> ASImportableEditableField {
        .init(id: nil, fieldType: type, value: value)
    }

    private func item(_ title: String, urls: [String] = [], _ credentials: [ASImportableCredential],
                      androidApps: [ASImportableCredentialScope.AndroidAppID] = []) -> ASImportableItem {
        ASImportableItem(id: Data(title.utf8), created: .now, lastModified: .now, title: title,
                         scope: urls.isEmpty && androidApps.isEmpty ? nil
                            : ASImportableCredentialScope(urls: urls.compactMap(URL.init(string:)), androidApps: androidApps),
                         credentials: credentials)
    }

    private func export(_ items: [ASImportableItem]) -> ASExportedCredentialData {
        ASExportedCredentialData(accounts: [ASImportableAccount(id: Data("a".utf8), userName: "", email: "", collections: [], items: items)],
                                 formatVersion: .v1, exporterRelyingPartyIdentifier: "apple.com",
                                 exporterDisplayName: "Passwords", timestamp: .now)
    }

    private func login(_ user: String, _ password: String) -> ASImportableCredential {
        .basicAuthentication(.init(userName: field(user), password: field(password, .concealedString)))
    }

    @Test func readsLoginsAndNotesAndCountsWhatStaysBehind() throws {
        let totp = ASImportableCredential.totp(.init(secret: Data([1, 2, 3]), period: 30, digits: 6, userName: "ann", algorithm: .sha1))
        let passkey = ASImportableCredential.passkey(.init(credentialID: Data([1]), relyingPartyIdentifier: "example.org",
                                                           userName: "ann", userDisplayName: "Ann", userHandle: Data([2]), key: Data([3])))
        let file = try VaultExchange.file(from: export([
            item("Example", urls: ["https://example.com/login"], [login("ann@example.com", "pw1"), .note(.init(content: field("recovery codes in the safe")))]),
            item("Bank", urls: ["https://bank.example.org"], [login("ann", "pw2"), totp]),
            item("Wi-Fi", [.note(.init(content: field("router password")))]),
            item("Empty", urls: ["https://example.net"], [login("nobody", "")]),
            item("Passkey only", urls: ["https://example.org"], [passkey]),
            item("Codes only", [totp]),
            item("Android", [login("ann", "pw3")], androidApps: [.init(bundleID: "com.example.app", certificate: nil, name: nil)]),
        ]))
        #expect(file.format == .credentialExchange)
        #expect(file.sourceName == "Passwords")
        #expect(file.records.count == 3)
        let example = try #require(file.records.first { $0.title == "Example" })
        #expect(example.sites == ["https://example.com"])
        #expect(example.username == "ann@example.com")
        #expect(example.password == "pw1")
        #expect(example.notes == "recovery codes in the safe")
        #expect(file.records.contains { $0.kind == .note && $0.title == "Wi-Fi" && $0.notes == "router password" })
        #expect(file.withoutPassword == 1)
        #expect(file.verificationCodes == 2, "the bank login's code and the codes-only item")
        #expect(file.unsupported == 2, "the passkey and the Android-only login")
    }

    @Test func codesComeInWithTheirLoginOrOnTheirOwn() throws {
        let secret = Data("12345678901234567890".utf8)
        let totp = ASImportableCredential.totp(.init(secret: secret, period: 30, digits: 6, userName: "ann", algorithm: .sha256, issuer: "Bank"))
        let file = try VaultExchange.file(from: export([
            item("Bank", urls: ["https://bank.example.org"], [login("ann", "pw2"), totp]),
            item("Codes only", urls: ["https://codes.example"], [totp]),
        ]))
        #expect(file.verificationCodes == 0)
        #expect(file.records.count == 2)
        #expect(file.records.allSatisfy { OneTimeCodeSetup($0.oneTimeCode)?.algorithm == .sha256 })
        #expect(file.records.first { $0.title == "Codes only" }?.password == "")
    }

    @Test func passkeysMoveBetweenPasswordManagersAndStillSignIn() async throws {
        let person = VaultRequester.person(PresenceProof(verifiedAt: .now))
        let source = try vault()
        let made = try source.createPasskey(relyingParty: "example.com", userName: "ann", userHandle: Data("ann".utf8), requester: person)
        let exported = try source.exchangeExport(for: person)
        let credentials = exported.accounts.flatMap(\.items).flatMap(\.credentials)
        #expect(credentials.count == 1, "a passkey-only login sends no empty password")

        let target = try vault()
        let saved = try target.add(VaultEdit(sites: ["https://example.com"], username: "ann", password: "pw"))
        let file = try VaultExchange.file(from: exported)
        #expect(file.passkeys.count == 1)
        #expect(file.unsupported == 0)
        let plan = try target.importPlan(for: file)
        #expect(plan.newPasskeys.count == 1)
        #expect(try await target.apply(plan, replacingConflicts: false).added == 1)
        #expect(target.entry(saved.id)?.passkey?.credentialID == made.credentialID, "joins the saved login for that account")
        let signed = try target.passkeyAssertion(saved.id, relyingParty: "example.com", clientDataHash: Data(count: 32), requester: person)
        #expect(signed.credentialID == made.credentialID)
        #expect(try target.importPlan(for: file).newPasskeys.isEmpty, "importing again adds nothing")
    }

    @Test func importingAnotherPasskeyForTheSameAccountKeepsBoth() async throws {
        let person = VaultRequester.person(PresenceProof(verifiedAt: .now))
        let target = try vault()
        let source = try vault()
        let saved = try target.createPasskey(relyingParty: "example.com", userName: "sam", userHandle: Data([1]), requester: person)
        let other = try source.createPasskey(relyingParty: "example.com", userName: "sam", userHandle: Data([1]), requester: person)
        let file = try VaultExchange.file(from: source.exchangeExport(for: person))
        let plan = try target.importPlan(for: file)
        #expect(try await target.apply(plan, replacingConflicts: true) == plan.changes(replacingConflicts: true))
        #expect(target.entry(saved.itemID)?.passkey?.credentialID == saved.credentialID)
        #expect(target.entries.count == 2)
        #expect(target.entries.contains { $0.id != saved.itemID && $0.passkey?.credentialID == other.credentialID })
        let repeated = try target.importPlan(for: file)
        #expect(repeated.newPasskeys.isEmpty)
        #expect(repeated.alreadySaved == 1)
        #expect(repeated.changes(replacingConflicts: true).total == 0)
    }

    @Test func anEmptyExportIsRefused() {
        #expect(throws: VaultImportError.empty) { try VaultExchange.file(from: export([])) }
    }

    @Test func exportsEveryLoginAndNoteOnlyToThePerson() throws {
        let vault = try vault()
        _ = try vault.add(VaultEdit(title: "Example", sites: ["https://example.com"], username: "ann", password: "pw", notes: "hint",
                                    oneTimeCode: "otpauth://totp/Example:ann?secret=JBSWY3DPEHPK3PXP&issuer=Example&digits=8"))
        _ = try vault.add(VaultEdit(title: "Wi-Fi", notes: "router"), kind: .note)
        let gone = try vault.add(VaultEdit(sites: ["https://example.net"], username: "old", password: "x"))
        try vault.moveToRecentlyDeleted(gone.id)

        #expect(throws: VaultAccessError.agentsCannotReadSecrets) { try vault.exchangeExport(for: .agent(id: "agent")) }

        let data = try vault.exchangeExport(for: .person(PresenceProof(verifiedAt: .now)))
        #expect(data.exporterRelyingPartyIdentifier == "oriv.dev")
        let items = data.accounts.flatMap(\.items)
        #expect(items.count == 2, "Recently Deleted stays behind")

        // A round trip through Oriv's own reader gives back the same logins and notes.
        let file = try VaultExchange.file(from: data)
        let login = try #require(file.records.first { $0.kind == .login })
        #expect(login.sites == ["https://example.com"])
        #expect(login.username == "ann")
        #expect(login.password == "pw")
        #expect(login.notes == "hint")
        #expect(OneTimeCodeSetup(login.oneTimeCode)?.digits == 8, "verification codes travel too")
        #expect(OneTimeCodeSetup(login.oneTimeCode)?.issuer == "Example")
        #expect(file.records.contains { $0.kind == .note && $0.title == "Wi-Fi" && $0.notes == "router" })
    }

    @Test func aStaleCheckCantExport() throws {
        let vault = try vault()
        _ = try vault.add(VaultEdit(sites: ["https://example.com"], username: "ann", password: "pw"))
        #expect(throws: (any Error).self) {
            try vault.exchangeExport(for: .person(PresenceProof(verifiedAt: .now.addingTimeInterval(-3600))))
        }
    }
}
