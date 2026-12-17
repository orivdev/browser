import Foundation
@testable import OrivVault
import XCTest

@MainActor final class VaultSecurityTests: XCTestCase {
    private let key = VaultKey.generate()

    private func makeVault() throws -> Vault {
        let vault = Vault(storage: MemoryVaultStorage())
        try vault.unlock(with: key)
        return vault
    }

    func testWeakPasswords() {
        for weak in ["password", "Password1", "summer2024", "abcd1234", "qwertyui", "aaaaaaaa1", "abcabcabc", "12345678", "short", "98765432", "letmein!!"] {
            XCTAssertTrue(PasswordStrength.isWeak(weak), weak)
        }
        for strong in ["kodbyp-3exhuc-Fazhoq", "Tr0ub4dor&3x", "correct horse battery staple", "v8#Lq2!mZp", "G7xk2pQw9rTz"] {
            XCTAssertFalse(PasswordStrength.isWeak(strong), strong)
        }
        XCTAssertFalse(PasswordStrength.isWeak(""), "no password isn't a weak one")
        XCTAssertFalse(PasswordStrength.isWeak(PasswordGenerator.strongPassword()))
    }

    func testReusedAndWeakLoginsAreFlaggedButHiddenDeletedAndNotesAreNot() throws {
        let vault = try makeVault()
        let a = try vault.add(VaultEdit(sites: ["a.example"], password: "G7xk2pQw9rTz"))
        let b = try vault.add(VaultEdit(sites: ["b.example"], password: "G7xk2pQw9rTz"))
        let c = try vault.add(VaultEdit(sites: ["c.example"], password: "G7xk2pQw9rTz"))
        let weak = try vault.add(VaultEdit(sites: ["d.example"], password: "password1"))
        let fine = try vault.add(VaultEdit(sites: ["e.example"], password: "kodbyp-3exhuc-Fazhoq"))
        try vault.add(VaultEdit(title: "pin", notes: "1234"), kind: .note)
        try vault.add(VaultEdit(sites: ["f.example"], username: "no password"))

        var issues = vault.securityIssues
        XCTAssertEqual(Set(issues.keys), [a.id, b.id, c.id, weak.id])
        XCTAssertEqual(issues[a.id]?.reusedWith, 2)
        XCTAssertEqual(issues[weak.id], VaultSecurityIssue(isWeak: true))
        XCTAssertNil(issues[fine.id])

        try vault.moveToRecentlyDeleted(c.id)
        try vault.update(b.id, with: VaultEdit(hidesSecurityWarnings: true))
        issues = vault.securityIssues
        XCTAssertEqual(Set(issues.keys), [a.id, weak.id])
        XCTAssertEqual(issues[a.id]?.reusedWith, 1, "a hidden login still counts as a reuse of this password")
        XCTAssertTrue(vault.entry(b.id)!.hidesSecurityWarnings)
    }

    func testLeakCheckSendsOnlyPrefixesAndMatchesInsideTheVault() throws {
        let vault = try makeVault()
        // SHA-1 of "password" is 5BAA61E4C9B93F3F0682250B6CF8331B7EE68FD8.
        let leaked = try vault.add(VaultEdit(sites: ["a.example"], password: "password"))
        let safe = try vault.add(VaultEdit(sites: ["b.example"], password: "kodbyp-3exhuc-Fazhoq"))
        let prefixes = vault.leakCheckPrefixes()
        XCTAssertEqual(prefixes.count, 2)
        XCTAssertTrue(prefixes.contains("5BAA6"))
        XCTAssertTrue(prefixes.allSatisfy { $0.count == 5 })

        let response = "1E4C9B93F3F0682250B6CF8331B7EE68FD8:9545824\r\n0018A45C4D1DEF81644B54AB7F969B88D65:0\r\n"
        var ranges = Dictionary(uniqueKeysWithValues: prefixes.map { ($0, Set<String>()) })
        ranges["5BAA6"] = LeakRangeResponse.suffixes(from: response)
        XCTAssertEqual(ranges["5BAA6"]?.count, 1, "padding lines are dropped")
        vault.recordLeakCheck(ranges)
        XCTAssertEqual(vault.securityIssues[leaked.id]?.isLeaked, true)
        XCTAssertNil(vault.securityIssues[safe.id])
        XCTAssertEqual(vault.leakCheckPrefixes(), [], "checked passwords aren't sent again")
        XCTAssertEqual(vault.leakCheckPrefixes(all: true).count, 2)

        try vault.update(leaked.id, with: VaultEdit(password: "kodbyp-3exhuc-Fazhoz"))
        XCTAssertNil(vault.securityIssues[leaked.id], "a changed password is no longer the leaked one")
        XCTAssertEqual(vault.leakCheckPrefixes().count, 1, "only the new password needs a check")

        vault.lock()
        try vault.unlock(with: key)
        XCTAssertNil(vault.securityIssues[leaked.id])
        XCTAssertEqual(vault.leakCheckPrefixes().count, 2, "results last only while the vault is open")
    }
}
