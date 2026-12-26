import Foundation
@testable import OrivVault
import Synchronization
import XCTest

/// Fails once after the given number of successful writes, then allows a retry.
private final class FullDuringImport: VaultStorage {
    private let storage = MemoryVaultStorage()
    private let remaining: Mutex<Int>

    init(after writes: Int) { remaining = Mutex(writes) }
    func loadAll() throws -> [SealedItem] { try storage.loadAll() }
    func remove(id: UUID) throws { try storage.remove(id: id) }
    func save(_ item: SealedItem) throws {
        let full = remaining.withLock { count in
            defer { count -= 1 }
            return count == 0
        }
        if full { throw CocoaError(.fileWriteOutOfSpace) }
        try storage.save(item)
    }
}

@MainActor final class VaultImportTests: XCTestCase {
    private func makeVault() throws -> Vault {
        let vault = Vault(storage: MemoryVaultStorage())
        try vault.unlock(with: .generate())
        return vault
    }

    private func read(_ text: String) throws -> VaultImportFile { try VaultImporter.read(Data(text.utf8)) }

    func testRetryAfterPartialImportKeepsEachLoginAndNoteOnce() throws {
        let vault = Vault(storage: FullDuringImport(after: 2))
        let key = VaultKey.generate()
        try vault.unlock(with: key)
        let records = [
            VaultImportRecord(kind: .note, title: "Example", notes: "first"),
            VaultImportRecord(sites: ["example.test"], username: "user", password: "one"),
            VaultImportRecord(sites: ["example.test"], username: "user", password: "two"),
            VaultImportRecord(kind: .note, title: "Example", notes: "second")
        ]
        let file = VaultImportFile(format: .csv, records: records, withoutPassword: 0, verificationCodes: 0, unsupported: 0)
        let plan = try vault.importPlan(for: file)
        XCTAssertThrowsError(try vault.apply(plan, replacingConflicts: false)) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteOutOfSpace)
        }
        XCTAssertEqual(vault.entries.count, 2)
        vault.lock()
        try vault.unlock(with: key)
        XCTAssertEqual(try vault.apply(plan, replacingConflicts: false), VaultImportResult(added: 2, updated: 0))
        XCTAssertEqual(vault.entries.count, 4)
        XCTAssertEqual(try vault.apply(plan, replacingConflicts: false).added, 0)
        let deleted = try XCTUnwrap(vault.entries.first { $0.kind == .login })
        try vault.moveToRecentlyDeleted(deleted.id)
        XCTAssertEqual(try vault.apply(plan, replacingConflicts: false).added, 1)
        XCTAssertEqual(vault.entries.count, 4)
    }

    func testApplyPreservesRepeatedRowsInTheReview() throws {
        let vault = try makeVault()
        let record = VaultImportRecord(sites: ["example.test"], username: "user", password: "one")
        let file = VaultImportFile(format: .csv, records: [record, record], withoutPassword: 0, verificationCodes: 0, unsupported: 0)
        let plan = VaultImportPlan(file: file, new: file.records, alreadySaved: 0, conflicts: [], newCodes: [])
        XCTAssertEqual(try vault.apply(plan, replacingConflicts: false), plan.changes(replacingConflicts: false))
        XCTAssertEqual(vault.entries.count, 2)
        XCTAssertEqual(try vault.apply(plan, replacingConflicts: false).added, 0)
    }

    func testRetryAfterPartialCodeImportDoesNotDuplicateNewLogins() throws {
        let vault = Vault(storage: FullDuringImport(after: 1))
        try vault.unlock(with: .generate())
        let setups = try [UInt8(1), 2].map { byte in
            try XCTUnwrap(OneTimeCodeSetup(secret: Data(repeating: byte, count: 20), issuer: "Example", account: "user"))
        }
        let arrivals = try vault.codeArrivals(for: setups)
        XCTAssertThrowsError(try vault.save(arrivals)) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteOutOfSpace)
        }
        let first = try XCTUnwrap(vault.entries.first)
        let result = try vault.save(arrivals)
        XCTAssertEqual(result.logins.first, first.id)
        XCTAssertEqual(result.logins.count, 2)
        XCTAssertEqual(vault.entries.count, 2)
        XCTAssertEqual(Set(vault.allItems.map(\.oneTimeCode)), Set(setups.map(\.link)))
        var copy = try vault.codeArrivals(for: [setups[0]])
        XCTAssertTrue(copy[0].isAlreadySaved)
        copy[0].destination = .newLogin
        try vault.save(copy)
        XCTAssertEqual(vault.entries.count, 3, "an explicitly requested copy still creates a login")
        try vault.save(copy)
        XCTAssertEqual(vault.entries.count, 3)
    }

    func testCSVPreservesLastPasswordAndRejectsTruncatedQuotes() throws {
        let csv = "username,password\nexample,  with spaces  "
        XCTAssertEqual(try read(csv).records.first?.password, "  with spaces  ")
        XCTAssertEqual(try VaultImporter.read(XCTUnwrap(csv.data(using: .utf16))).records.first?.password, "  with spaces  ")
        XCTAssertThrowsError(try read("username,password\nexample,\"unfinished\nother,second"))
    }

    func testFileReadStopsAtLimitAndRejectsExcessiveCSVStructure() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("username,password\nexample,first".utf8).write(to: url)
        XCTAssertEqual(try VaultImporter.read(from: url).records.first?.password, "first")
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: UInt64(VaultImporter.maximumSize) + 1)
        try file.close()
        XCTAssertThrowsError(try VaultImporter.read(from: url)) {
            XCTAssertEqual($0 as? VaultImportError, .tooLarge)
        }
        let excessive = VaultImporter.maximumSize / MemoryLayout<String>.stride + 1
        XCTAssertThrowsError(try read("username,password\n" + String(repeating: ",", count: excessive))) {
            XCTAssertEqual($0 as? VaultImportError, .tooLarge)
        }
    }

    func testLargeReviewPreservesOverlapAndDistinctAccounts() throws {
        let vault = try makeVault()
        let records = (0..<3000).map { VaultImportRecord(sites: ["site\($0).example.test"], username: "user", password: "same") }
        let duplicate = VaultImportRecord(sites: ["example.com", "site20.example.test"], username: "USER", password: "same")
        let file = VaultImportFile(format: .csv, records: records + [duplicate], withoutPassword: 0, verificationCodes: 0, unsupported: 0)
        let plan = try vault.importPlan(for: file)
        XCTAssertEqual(plan.new.count, records.count)
        XCTAssertEqual(plan.alreadySaved, 1)
        try vault.apply(plan, replacingConflicts: false)
        let repeated = try vault.importPlan(for: file)
        XCTAssertTrue(repeated.new.isEmpty && repeated.conflicts.isEmpty)
        XCTAssertEqual(repeated.alreadySaved, records.count + 1)
    }

    func testCSVQuotingCommasAndLineBreaks() throws {
        let rows = try CSV.rows("a,\"b,c\",\"say \"\"hi\"\"\"\r\n\"multi\nline\",,x\n")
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

    func testVerificationCodesComeInAndFillSavedLoginsThatLackOne() throws {
        let vault = Vault(storage: MemoryVaultStorage())
        try vault.unlock(with: .generate())
        let saved = try vault.add(VaultEdit(sites: ["https://github.com"], username: "octo", password: "s3cret"))
        let file = try read("""
        Title,URL,Username,Password,Notes,OTPAuth
        GitHub,https://github.com,octo,s3cret,,otpauth://totp/GitHub:octo?secret=JBSWY3DPEHPK3PXP&issuer=GitHub
        Bank,https://bank.example,ann,pw,,otpauth://totp/Bank?secret=KRSXG5CTMVRXEZLUKN2XAZLSKNSWG4TFOQ
        Codes only,https://codes.example,me,,,JBSWY3DPEHPK3PXP
        Steam,https://store.steampowered.com,me,pw,,steam://ABCDEFGHIJKL
        """)
        XCTAssertEqual(file.records.count, 4)
        XCTAssertEqual(file.verificationCodes, 1, "the Steam code can't be read")
        XCTAssertTrue(file.records[2].password.isEmpty, "a login with only a code still comes in")
        let plan = try vault.importPlan(for: file)
        XCTAssertEqual(plan.newCodes.map(\.existing), [saved.id])
        XCTAssertEqual(plan.codesAdded, 3)
        try vault.apply(plan, replacingConflicts: false)
        let me = VaultRequester.person(PresenceProof(verifiedAt: .now))
        XCTAssertTrue(vault.entry(saved.id)!.hasOneTimeCode)
        XCTAssertEqual(try vault.oneTimeCode(saved.id, for: me)?.code.count, 6)
        XCTAssertEqual(vault.entries.filter(\.hasOneTimeCode).count, 3)
        XCTAssertThrowsError(try vault.oneTimeCode(saved.id, for: .agent(id: "a"))) {
            XCTAssertEqual($0 as? VaultAccessError, .agentsCannotReadSecrets)
        }
        let page = URL(string: "https://github.com/sessions/two-factor")!
        XCTAssertEqual(vault.codeEntries(for: page).map(\.id), [saved.id])
        XCTAssertNoThrow(try vault.oneTimeCode(saved.id, for: page, requester: me))
        XCTAssertThrowsError(try vault.oneTimeCode(saved.id, for: URL(string: "https://evil.example")!, requester: me))
        XCTAssertThrowsError(try vault.oneTimeCode(saved.id, for: page, requester: .person(PresenceProof(verifiedAt: .distantPast))))
        XCTAssertThrowsError(try vault.update(saved.id, with: VaultEdit(oneTimeCode: "nope"))) {
            XCTAssertEqual($0 as? VaultError, .invalidCode)
        }
        try vault.update(saved.id, with: VaultEdit(oneTimeCode: ""))
        XCTAssertFalse(vault.entry(saved.id)!.hasOneTimeCode, "removing a code")
    }

    func testARowWithOnlyACodeNeverTakesASavedPasswordAway() throws {
        let link = try XCTUnwrap(OneTimeCodeSetup("KRSXG5CTMVRXEZLU")?.link)
        for (savedCode, expected) in [("", OneTimeCodeSetup("JBSWY3DPEHPK3PXP")?.link), (link, link)] {
            let vault = try makeVault()
            let entry = try vault.add(VaultEdit(title: "Mine", sites: ["https://demo.example"], username: "sam", password: "saved", notes: "note", oneTimeCode: savedCode))
            // Every other field the row leaves empty stays as it is too.
            let plan = try vault.importPlan(for: read("title,url,username,password,notes,totp\n,demo.example,SAM,,,JBSWY3DPEHPK3PXP"))
            XCTAssertTrue(plan.conflicts.isEmpty && plan.new.isEmpty, "Nothing to choose between")
            XCTAssertEqual(plan.alreadySaved, 1)
            XCTAssertEqual(plan.newCodes.count, savedCode.isEmpty ? 1 : 0)
            try vault.apply(plan, replacingConflicts: true)
            let item = try XCTUnwrap(vault.item(entry.id))
            XCTAssertEqual([item.title, item.username, item.password, item.notes], ["Mine", "sam", "saved", "note"])
            XCTAssertEqual(item.sites, ["https://demo.example"])
            XCTAssertEqual(item.oneTimeCode, expected)
        }
        // The other way round, a login saved for its code gets the password.
        let vault = try makeVault()
        let entry = try vault.add(VaultEdit(sites: ["https://demo.example"], username: "sam", oneTimeCode: link))
        let plan = try vault.importPlan(for: read("url,username,password\ndemo.example,sam,new"))
        try vault.apply(plan, replacingConflicts: true)
        XCTAssertEqual(vault.item(entry.id)?.password, "new")
        XCTAssertEqual(vault.item(entry.id)?.oneTimeCode, link)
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

    func testGenericCSVReviewAndKeepSavedDoNotReplaceThePassword() throws {
        let vault = try makeVault()
        let entry = try vault.add(VaultEdit(sites: ["https://demo.example"], username: "sam", password: "saved"))
        let file = try read("Website,Email,Password,Comments\ndemo.example,sam,incoming,work")
        XCTAssertEqual(file.format, .csv)
        let plan = try vault.importPlan(for: file)
        XCTAssertEqual(plan.conflicts.map(\.existing), [entry.id])
        let person = VaultRequester.person(PresenceProof(verifiedAt: .now))
        XCTAssertEqual(try vault.reveal(entry.id, for: person), "saved")
        XCTAssertEqual(try vault.apply(plan, replacingConflicts: false), .init(added: 0, updated: 0))
        XCTAssertEqual(try vault.reveal(entry.id, for: person), "saved")
        XCTAssertTrue(try vault.details(entry.id, for: person).passwordChanges.isEmpty)
    }

    func testBitwardenCodeCanBeTheOnlyAdditionToASavedLogin() throws {
        let json = #"{ "items": [{"type":1,"login":{"username":"sam","password":"same","uris":[{"uri":"https://demo.example"}],"totp":"JBSWY3DPEHPK3PXP"}},{"type":4}] }"#
        let csv = "type,login_uri,login_username,login_password,login_totp\nlogin,https://demo.example,sam,same,JBSWY3DPEHPK3PXP\nidentity,,,,"
        for text in [csv, json] {
            let vault = try makeVault()
            let entry = try vault.add(VaultEdit(sites: ["https://demo.example"], username: "sam", password: "same"))
            let plan = try vault.importPlan(for: read(text))
            XCTAssertEqual(plan.file.unsupported, 1)
            XCTAssertTrue(plan.new.isEmpty && plan.conflicts.isEmpty)
            XCTAssertEqual(plan.newCodes.map(\.existing), [entry.id])
            XCTAssertFalse(try XCTUnwrap(vault.entry(entry.id)).hasOneTimeCode)
            try vault.apply(plan, replacingConflicts: false)
            let person = VaultRequester.person(PresenceProof(verifiedAt: .now))
            XCTAssertEqual(try vault.oneTimeCodeLink(entry.id, for: person), OneTimeCodeSetup("JBSWY3DPEHPK3PXP")?.link)
            XCTAssertEqual(try vault.reveal(entry.id, for: person), "same")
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
