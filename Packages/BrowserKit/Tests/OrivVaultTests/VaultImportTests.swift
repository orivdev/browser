import Foundation
@testable import OrivVault
import XCTest

@MainActor final class VaultImportTests: XCTestCase {
    private func makeVault() throws -> Vault {
        let vault = Vault(storage: MemoryVaultStorage())
        try vault.unlock(with: .generate())
        return vault
    }

    private func read(_ text: String) throws -> VaultImportFile { try VaultImporter.read(Data(text.utf8)) }

    func testCSVQuotingCommasAndLineBreaks() {
        let rows = CSV.rows("a,\"b,c\",\"say \"\"hi\"\"\"\r\n\"multi\nline\",,x\n")
        XCTAssertEqual(rows, [["a", "b,c", "say \"hi\""], ["multi\nline", "", "x"]])
    }

    func testApplePasswordsExport() throws {
        let file = try read("""
        \u{FEFF}Title,URL,Username,Password,Notes,OTPAuth
        github.com (octo),https://github.com/login,octo,s3cret,"Recovery codes, in the safe",otpauth://totp/GitHub?secret=ABC
        Example,https://www.example.com/,ann,pass,,
        No password,https://nopass.example,ann,,,
        """)
        XCTAssertEqual(file.format, .applePasswords)
        XCTAssertEqual(file.records.count, 2)
        XCTAssertEqual(file.records[0].sites, ["https://github.com"])
        XCTAssertEqual(file.records[0].title, "github.com (octo)")
        XCTAssertEqual(file.records[0].notes, "Recovery codes, in the safe")
        XCTAssertEqual(file.records[1].sites, ["https://www.example.com"])
        XCTAssertEqual(file.withoutPassword, 1)
        XCTAssertEqual(file.verificationCodes, 1)
    }

    func testChromeAndFirefoxExports() throws {
        let chrome = try read("name,url,username,password,note\naccounts.google.com,https://accounts.google.com/signin/v2,me@example.com,pw,\n")
        XCTAssertEqual(chrome.format, .chrome)
        XCTAssertEqual(chrome.records.first?.sites, ["https://accounts.google.com"])
        XCTAssertEqual(chrome.records.first?.username, "me@example.com")

        let firefox = try read("""
        "url","username","password","httpRealm","formActionOrigin","guid","timeCreated","timeLastUsed","timePasswordChanged"
        "https://www.mozilla.org","fox","pw1",,"https://www.mozilla.org","{1}","1","1","1"
        "chrome://FirefoxAccounts","fox","pw2",,,"{2}","1","1","1"
        """)
        XCTAssertEqual(firefox.format, .firefox)
        XCTAssertEqual(firefox.records.map(\.sites), [["https://www.mozilla.org"]])
        XCTAssertEqual(firefox.unsupported, 1, "a browser's own page isn't a website")
    }

    func testBitwardenCSV() throws {
        let file = try read("""
        folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp
        Work,1,login,GitHub,,,0,"https://github.com,androidapp://com.github.android",octo,pw,JBSWY3DP
        ,,note,Wi-Fi,"Router: hunter2",,0,,,,
        ,,login,App only,,,0,androidapp://com.example,me,pw,
        """)
        XCTAssertEqual(file.format, .bitwardenCSV)
        XCTAssertEqual(file.records.count, 2)
        XCTAssertEqual(file.records[0].sites, ["https://github.com"])
        XCTAssertEqual(file.records[1].kind, .note)
        XCTAssertEqual(file.records[1].notes, "Router: hunter2")
        XCTAssertEqual(file.verificationCodes, 1)
        XCTAssertEqual(file.unsupported, 1)
    }

    func testBitwardenJSON() throws {
        let file = try read("""
        {"encrypted": false, "items": [
          {"type": 1, "name": "GitHub", "notes": null, "login": {"username": "octo", "password": "pw", "totp": null,
            "uris": [{"uri": "https://github.com/session"}, {"uri": "https://gist.github.com"}]}},
          {"type": 2, "name": "Note", "notes": "text"},
          {"type": 3, "name": "Visa", "card": {}},
          {"type": 1, "name": "Passkey only", "login": {"username": "me", "password": null, "uris": []}}
        ]}
        """)
        XCTAssertEqual(file.format, .bitwardenJSON)
        XCTAssertEqual(file.records.map(\.kind), [.login, .note])
        XCTAssertEqual(file.records[0].sites, ["https://github.com", "https://gist.github.com"])
        XCTAssertEqual(file.unsupported, 1)
        XCTAssertEqual(file.withoutPassword, 1)
        XCTAssertThrowsError(try read(#"{"encrypted": true, "encKeyValidation_DO_NOT_EDIT": "x", "data": "y"}"#)) {
            XCTAssertEqual($0 as? VaultImportError, .encrypted)
        }
        XCTAssertThrowsError(try read(#"{"passwordProtected": true, "salt": "x"}"#)) {
            XCTAssertEqual($0 as? VaultImportError, .encrypted)
        }
    }

    func testUnrecognizedFiles() {
        for text in ["", "just some text", "a,b,c\n1,2,3", "{\"hello\": 1}", "Title,URL,Username,Password\n"] {
            XCTAssertThrowsError(try read(text), text)
        }
        XCTAssertThrowsError(try VaultImporter.read(Data(count: VaultImporter.maximumSize + 1))) {
            XCTAssertEqual($0 as? VaultImportError, .tooLarge)
        }
    }

    func testPlanSortsNewDuplicatesAndConflicts() throws {
        let vault = try makeVault()
        let octo = try vault.add(VaultEdit(sites: ["https://github.com"], username: "octo", password: "old"))
        try vault.add(VaultEdit(sites: ["https://example.com"], username: "ann", password: "same"))
        let file = try read("""
        name,url,username,password
        GitHub,https://github.com,Octo,new
        Example,https://example.com,ann,same
        Example,https://example.com,ann,same
        Fresh,https://fresh.example,bo,one
        Fresh,https://fresh.example,bo,two
        """)
        let plan = try vault.importPlan(for: file)
        XCTAssertEqual(plan.new.map(\.password), ["one", "two"], "two passwords for one new account both come in")
        XCTAssertEqual(plan.alreadySaved, 2)
        XCTAssertEqual(plan.conflicts.map(\.existing), [octo.id])

        let kept = try vault.apply(plan, replacingConflicts: false)
        XCTAssertEqual(kept, VaultImportResult(added: 2, updated: 0))
        let proof = VaultRequester.person(PresenceProof(verifiedAt: .now))
        XCTAssertEqual(try vault.reveal(octo.id, for: proof), "old")
        XCTAssertEqual(try vault.importPlan(for: file).new.count, 0, "importing again adds nothing")
    }

    func testReplacingConflictsKeepsTheOldPasswordInHistory() throws {
        let vault = try makeVault()
        let octo = try vault.add(VaultEdit(sites: ["https://github.com"], username: "octo", password: "old"))
        let plan = try vault.importPlan(for: read("name,url,username,password\nGitHub,https://github.com,octo,new\n"))
        XCTAssertEqual(try vault.apply(plan, replacingConflicts: true), VaultImportResult(added: 0, updated: 1))
        let proof = VaultRequester.person(PresenceProof(verifiedAt: .now))
        XCTAssertEqual(try vault.reveal(octo.id, for: proof), "new")
        XCTAssertEqual(try vault.details(octo.id, for: proof).passwordChanges.count, 1)
        XCTAssertEqual(try vault.revealHistory(octo.id, at: 0, for: proof), "old")
    }

    func testDetailsAndHistoryRefuseAgentsAndStaleChecks() throws {
        let vault = try makeVault()
        let entry = try vault.add(VaultEdit(sites: ["https://github.com"], username: "octo", password: "a", notes: "n"))
        try vault.update(entry.id, with: VaultEdit(password: "b"))
        XCTAssertThrowsError(try vault.details(entry.id, for: .agent(id: "x")))
        XCTAssertThrowsError(try vault.revealHistory(entry.id, at: 0, for: .agent(id: "x")))
        let stale = VaultRequester.person(PresenceProof(verifiedAt: .now.addingTimeInterval(-120)))
        XCTAssertThrowsError(try vault.revealHistory(entry.id, at: 0, for: stale)) {
            XCTAssertEqual($0 as? VaultAccessError, .presenceRequired)
        }
        XCTAssertEqual(try vault.details(entry.id, for: stale).notes, "n")
    }

    func testRecordsNeverPrintSecrets() throws {
        let record = VaultImportRecord(sites: ["https://a.example"], username: "u", password: "topsecret", notes: "private")
        for text in [String(describing: record), String(reflecting: record), "\(record)"] {
            XCTAssertFalse(text.contains("topsecret"))
            XCTAssertFalse(text.contains("private"))
        }
        var dumped = ""
        dump(record, to: &dumped)
        XCTAssertFalse(dumped.contains("topsecret"))
    }
}
