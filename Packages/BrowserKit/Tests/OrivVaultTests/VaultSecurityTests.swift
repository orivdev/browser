import Foundation
import Observation
@testable import OrivVault
import XCTest

private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

private final class Flag: @unchecked Sendable { var isSet = false }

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

    /// The Passwords window reads the warnings several times for each redraw and for every row.
    func testWarningsAreWorkedOutOncePerChange() throws {
        let vault = try makeVault()
        for index in 0..<500 { try vault.add(VaultEdit(sites: ["https://site\(index).example"], password: "password\(index)")) }
        let id = try XCTUnwrap(vault.entries.first?.id)
        #if DEBUG
        let start = vault.securityChecks
        #endif
        for _ in 0..<4 { XCTAssertEqual(vault.securityIssues.count, 500) }
        #if DEBUG
        XCTAssertEqual(vault.securityChecks - start, 500)
        #endif

        // Everything the warnings depend on must show at once, and to views watching them.
        func changes(_ name: String, _ change: () throws -> Void) throws {
            let before = vault.securityIssues, notified = Flag()
            withObservationTracking { _ = vault.securityIssues } onChange: { notified.isSet = true }
            try change()
            XCTAssertNotEqual(vault.securityIssues, before, name)
            XCTAssertTrue(notified.isSet, name)
        }
        try changes("new password") { try vault.update(id, with: VaultEdit(password: "kodbyp-3exhuc-Fazhoq")) }
        try changes("new login") { try vault.add(VaultEdit(sites: ["https://new.example"], password: "password1")) }
        try changes("leaked") {
            vault.recordLeakCheck([String(Vault.leakHash("kodbyp-3exhuc-Fazhoq").prefix(5)): [String(Vault.leakHash("kodbyp-3exhuc-Fazhoq").dropFirst(5))]])
        }
        try changes("warnings hidden") { try vault.update(id, with: VaultEdit(hidesSecurityWarnings: true)) }
        try changes("warnings shown") { try vault.update(id, with: VaultEdit(hidesSecurityWarnings: false)) }
        try changes("leak check off") { vault.clearLeakCheck() }
        let other = try XCTUnwrap(vault.entries.first { $0.id != id }?.id)
        try changes("deleted") { try vault.moveToRecentlyDeleted(other) }
        try changes("restored") { try vault.restore(other) }
        try changes("locked") { vault.lock() }
        XCTAssertEqual(vault.securityIssues, [:])
    }

    /// A few hundred random changes: the kept warnings must always match a fresh look at every login.
    func testKeptWarningsStayRightThroughRandomChanges() throws {
        let seed = UInt64.random(in: 1...UInt64.max)
        var random = SeededGenerator(state: seed)
        let vault = try makeVault()
        let passwords = ["password", "summer2024", "kodbyp-3exhuc-Fazhoq", "G7xk2pQw9rTz", "", "v8#Lq2!mZp"]
        for step in 0..<400 {
            let active = vault.entries.map(\.id).sorted { $0.uuidString < $1.uuidString }
            let deleted = vault.recentlyDeleted.map(\.id).sorted { $0.uuidString < $1.uuidString }
            let any = active.randomElement(using: &random), gone = deleted.randomElement(using: &random)
            let action = Int.random(in: 0..<11, using: &random)
            switch action {
            case 0, 1, 2: try vault.add(VaultEdit(sites: ["https://\(step).example"], password: passwords.randomElement(using: &random)!))
            case 3: if let any { try vault.update(any, with: VaultEdit(password: passwords.randomElement(using: &random)!)) }
            case 4: if let any { try vault.update(any, with: VaultEdit(hidesSecurityWarnings: Bool.random(using: &random))) }
            case 5: if let any { try vault.moveToRecentlyDeleted(any) }
            case 6: if let gone { try vault.restore(gone) }
            case 7: if let gone { try vault.deletePermanently(gone) }
            case 8:
                let leaks = Dictionary(grouping: passwords.filter { !$0.isEmpty && Bool.random(using: &random) }.map(Vault.leakHash)) { String($0.prefix(5)) }
                    .mapValues { Set($0.map { String($0.dropFirst(5)) }) }
                vault.recordLeakCheck(leaks)
            case 9: vault.clearLeakCheck()
            default: vault.lock(); XCTAssertEqual(vault.securityIssues, [:], "seed \(seed), step \(step)"); try vault.unlock(with: key)
            }
            XCTAssertEqual(vault.securityIssues, vault.findSecurityIssues(), "seed \(seed), step \(step), action \(action)")
        }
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
