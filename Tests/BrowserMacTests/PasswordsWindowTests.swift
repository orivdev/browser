import AppKit
import AuthenticationServices
import BrowserEngine
import OrivVault
import SwiftUI
import XCTest
@testable import PersonalBrowser

@MainActor private final class CountingPresence: PasswordPresence {
    var approves = true
    var duringVerification: (() -> Void)?
    private(set) var requests: [String] = []
    let clock: TestClock
    init(clock: TestClock) { self.clock = clock }
    func verify(reason: String) async -> PresenceProof? {
        requests.append(reason)
        duringVerification?()
        return approves ? PresenceProof(verifiedAt: clock.now) : nil
    }
}

private final class TestClock: @unchecked Sendable {
    var now = Date()
}

@MainActor final class PasswordsWindowTests: BackgroundUITestCase {
    private let clock = TestClock()

    private func makePasswords(_ presence: CountingPresence, directory: URL? = nil) async throws -> OrivPasswords {
        addTeardownBlock { @MainActor in
            PasswordForms.isEnabled = false
            PasswordForms.handler = nil
        }
        var configuration = OrivPasswords.Configuration.testing(presence: presence)
        configuration.directory = directory
        let clock = clock
        configuration.now = { clock.now }
        let passwords = OrivPasswords(configuration)
        passwords.isEnabled = true
        try await eventually("vault opens") { passwords.isReady }
        return passwords
    }

    func testLockDuringVerificationDiscardsLateReply() async throws {
        let presence = CountingPresence(clock: clock)
        let passwords = try await makePasswords(presence)
        presence.duringVerification = { [weak passwords] in passwords?.lockWindow() }
        let unlocked = await passwords.unlockWindow()
        XCTAssertFalse(unlocked)
        XCTAssertFalse(passwords.isWindowUnlocked)
        XCTAssertFalse(passwords.isVerifying)
        presence.duringVerification = nil
        _ = await passwords.unlockWindow()
        let entry = try XCTUnwrap(passwords.add(VaultEdit(password: "first"), kind: .login))
        clock.now += 70
        presence.duringVerification = { [weak passwords] in passwords?.lockWindow() }
        let late = await passwords.reveal(entry)
        XCTAssertNil(late)
        XCTAssertFalse(passwords.isWindowUnlocked)
        XCTAssertFalse(passwords.update(entry, with: VaultEdit(title: "late edit")))
    }

    func testCancelledRepeatCheckCanBeRetriedWithoutClosingWindow() async throws {
        let presence = CountingPresence(clock: clock)
        let passwords = try await makePasswords(presence)
        _ = await passwords.unlockWindow()
        let entry = try XCTUnwrap(passwords.add(VaultEdit(password: "first", notes: "note"), kind: .login))
        clock.now += 70
        presence.approves = false
        let failed = await passwords.reveal(entry)
        XCTAssertNil(failed)
        XCTAssertEqual(passwords.details(entry.id)?.notes, "note")
        presence.approves = true
        let retried = await passwords.reveal(entry)
        XCTAssertEqual(retried, "first")
        XCTAssertEqual(presence.requests.count, 3)
    }

    func testSavingDraftKeepsConcurrentChangesAndRejectsDeletedLogin() async throws {
        let passwords = try await makePasswords(CountingPresence(clock: clock))
        _ = await passwords.unlockWindow()
        let entry = try XCTUnwrap(passwords.add(VaultEdit(title: "First", password: "first", notes: "note"), kind: .login))
        var draft = PasswordDraft(entry: entry, password: "first", notes: "note")
        draft.title = "Renamed"
        try passwords.vault.update(entry.id, with: VaultEdit(password: "second", notes: "new note"))
        XCTAssertTrue(passwords.update(entry, with: draft.edit))
        XCTAssertEqual(passwords.vault.entry(entry.id)?.title, "Renamed")
        let current = await passwords.reveal(entry)
        XCTAssertEqual(current, "second")
        XCTAssertEqual(passwords.details(entry.id)?.notes, "new note")
        try passwords.vault.moveToRecentlyDeleted(entry.id)
        draft.title = "Stale"
        XCTAssertFalse(passwords.update(entry, with: draft.edit))
        XCTAssertEqual(passwords.vault.recentlyDeleted.first?.title, "Renamed")
    }

    func testCancelledImportCannotStartAReview() async throws {
        let passwords = try await makePasswords(CountingPresence(clock: clock))
        _ = await passwords.unlockWindow()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("username,password\nuser,first".utf8).write(to: url)
        let read = Task { try await passwords.importPlan(from: url) }
        read.cancel()
        do {
            _ = try await read.value
            XCTFail("cancelled sheet opened a review")
        } catch is CancellationError {}
        let plan = try await passwords.importPlan(from: url)
        XCTAssertEqual(plan.new.count, 1)
        XCTAssertTrue(passwords.vault.entries.isEmpty)
    }

    func testVerificationTimeoutIgnoresLateAnswer() async throws {
        let verification = PasswordVerification<Bool>()
        var answer: CheckedContinuation<Bool?, Never>?
        let task = Task {
            await verification.run(timeout: .milliseconds(100)) {
                await withCheckedContinuation { answer = $0 }
            }
        }
        try await eventually("verification starts") { answer != nil }
        let result = await task.value
        XCTAssertNil(result)
        answer?.resume(returning: true)
    }

    func testLockDuringExchangeDoesNotExport() async throws {
        let presence = CountingPresence(clock: clock)
        let passwords = try await makePasswords(presence)
        _ = await passwords.unlockWindow()
        presence.duringVerification = { [weak passwords] in passwords?.lockWindow() }
        let result = await passwords.exchangeExport(version: .v1)
        XCTAssertNil(result)
    }

    func testPendingSignInsExpireWithoutAnotherSubmission() async throws {
        let passwords = try await makePasswords(CountingPresence(clock: clock))
        let site = URL(string: "https://example.com")!
        let tab = UUID()
        passwords.submitted(.init(kind: .login, username: "sam", password: "pw", origin: site), tabID: tab)
        let prompt = try XCTUnwrap(passwords.prompt(for: tab))
        clock.now += 600
        try await eventually("the scheduled task removes the submission") { passwords.prompts.isEmpty }
        XCTAssertNil(passwords.nextSubmissionExpiry)
        passwords.accept(prompt)
        XCTAssertTrue(passwords.vault.entries.isEmpty)

        passwords.submitted(.init(kind: .username, username: "sam", password: "", origin: site), tabID: tab)
        XCTAssertEqual(passwords.nextSubmissionExpiry, clock.now.addingTimeInterval(300))
        clock.now += 300
        try await eventually("the remembered user name expires") { passwords.nextSubmissionExpiry == nil }
    }

    func testReplacementPromptHasItsOwnDeadlineAndRejectsLateActions() async throws {
        let passwords = try await makePasswords(CountingPresence(clock: clock))
        let site = URL(string: "https://example.com")!
        let tab = UUID()
        passwords.submitted(.init(kind: .login, username: "sam", password: "one", origin: site), tabID: tab)
        let first = try XCTUnwrap(passwords.prompt(for: tab))
        clock.now += 100
        passwords.submitted(.init(kind: .login, username: "sam", password: "two", origin: site), tabID: tab)
        let second = try XCTUnwrap(passwords.prompt(for: tab))
        clock.now += 500
        passwords.expireSubmissions()
        passwords.accept(first)
        XCTAssertEqual(passwords.prompt(for: tab)?.id, second.id)
        XCTAssertEqual(passwords.nextSubmissionExpiry, clock.now.addingTimeInterval(100))
        clock.now += 100
        passwords.accept(second)
        XCTAssertTrue(passwords.vault.entries.isEmpty)
        XCTAssertTrue(passwords.prompts.isEmpty)
        XCTAssertNil(passwords.nextSubmissionExpiry)
    }

    func testClosingATabDropsItsPromptAndRememberedUserName() async throws {
        let passwords = try await makePasswords(CountingPresence(clock: clock))
        let site = URL(string: "https://example.com")!
        let tab = UUID(), other = UUID()
        let login = PasswordFormSubmission(kind: .login, username: "sam", password: "pw", origin: site)
        passwords.submitted(login, tabID: tab)
        passwords.submitted(login, tabID: other)
        passwords.submitted(.init(kind: .username, username: "sam", password: "", origin: site), tabID: tab)
        passwords.tabClosed(tab)
        XCTAssertNil(passwords.prompts[tab])
        XCTAssertNotNil(passwords.prompts[other])
        XCTAssertEqual(passwords.nextSubmissionExpiry, clock.now.addingTimeInterval(600))
        passwords.tabClosed(other)
        XCTAssertNil(passwords.nextSubmissionExpiry)
    }

    func testTheWindowShowsNothingUntilTouchIDAndLocksAgain() async throws {
        let presence = CountingPresence(clock: clock)
        let passwords = try await makePasswords(presence)
        let entry = try passwords.vault.add(VaultEdit(sites: ["https://github.com"], username: "octo", password: "pw", notes: "codes"))

        XCTAssertNil(passwords.details(entry.id))
        let locked = await passwords.reveal(entry)
        XCTAssertNil(locked)
        XCTAssertNil(passwords.add(VaultEdit(title: "Note"), kind: .note))
        XCTAssertThrowsError(try passwords.importPlan(for: Data("name,url,username,password\n".utf8)))
        XCTAssertTrue(presence.requests.isEmpty, "nothing asks for Touch ID before the window is unlocked")

        presence.approves = false
        let declined = await passwords.unlockWindow()
        XCTAssertFalse(declined)
        XCTAssertFalse(passwords.isWindowUnlocked)

        presence.approves = true
        let unlocked = await passwords.unlockWindow()
        XCTAssertTrue(unlocked)
        XCTAssertEqual(passwords.details(entry.id)?.notes, "codes")
        let password = await passwords.reveal(entry)
        XCTAssertEqual(password, "pw")
        XCTAssertEqual(presence.requests.count, 2, "one declined unlock, one unlock; revealing reuses the fresh check")

        passwords.lockWindow()
        XCTAssertNil(passwords.details(entry.id))
        let afterLock = await passwords.reveal(entry)
        XCTAssertNil(afterLock)
    }

    func testRevealingAsksAgainAfterAMinute() async throws {
        let presence = CountingPresence(clock: clock)
        let passwords = try await makePasswords(presence)
        let entry = try passwords.vault.add(VaultEdit(sites: ["https://github.com"], username: "octo", password: "pw"))
        _ = await passwords.unlockWindow()
        clock.now += 30
        _ = await passwords.reveal(entry)
        XCTAssertEqual(presence.requests.count, 1)
        clock.now += 40
        let again = await passwords.reveal(entry)
        XCTAssertEqual(again, "pw")
        XCTAssertEqual(presence.requests.count, 2)
        XCTAssertTrue(presence.requests.last?.contains("github.com") == true)
        XCTAssertNotNil(passwords.details(entry.id), "notes stay readable while the window is unlocked")
    }

    func testAddingEditingAndDeletingFromTheWindow() async throws {
        let passwords = try await makePasswords(CountingPresence(clock: clock))
        _ = await passwords.unlockWindow()

        var draft = PasswordDraft(kind: .login)
        XCTAssertFalse(draft.canSave)
        XCTAssertFalse(draft.isDirty)
        draft.username = "octo"
        draft.password = "first"
        draft.sites = ["github.com", "gist.github.com"]
        XCTAssertTrue(draft.canSave)
        XCTAssertTrue(draft.isDirty)
        let login = try XCTUnwrap(passwords.add(draft.edit, kind: draft.kind))
        XCTAssertEqual(login.sites, ["https://github.com", "https://gist.github.com"])
        XCTAssertEqual(login.title, "github.com")
        XCTAssertEqual(passwords.entries(for: URL(string: "https://github.com/login")!).map(\.id), [login.id])

        var edit = PasswordDraft(entry: login, password: "first", notes: "")
        XCTAssertFalse(edit.isDirty)
        XCTAssertEqual(edit.sites, ["github.com", "gist.github.com"])
        edit.password = "second"
        edit.sites.append("not a website")
        XCTAssertEqual(edit.invalidSites, ["not a website"])
        edit.sites.removeLast()
        XCTAssertTrue(passwords.update(login, with: edit.edit))
        let entry = try XCTUnwrap(passwords.vault.entry(login.id))
        let revealed = await passwords.reveal(entry)
        XCTAssertEqual(revealed, "second")
        XCTAssertEqual(passwords.details(login.id)?.passwordChanges.count, 1)
        let old = await passwords.revealHistory(entry, at: 0)
        XCTAssertEqual(old, "first")

        var note = PasswordDraft(kind: .note)
        XCTAssertTrue(note.sites.isEmpty)
        note.notes = "Router: hunter2"
        let saved = try XCTUnwrap(passwords.add(note.edit, kind: .note))
        XCTAssertEqual(saved.kind, .note)
        XCTAssertTrue(passwords.entries(for: URL(string: "https://github.com")!).allSatisfy { $0.kind == .login })

        XCTAssertTrue(passwords.moveToRecentlyDeleted(saved))
        XCTAssertFalse(passwords.vault.entries.contains { $0.id == saved.id })
        XCTAssertTrue(passwords.restore(saved))
        XCTAssertTrue(passwords.vault.entries.contains { $0.id == saved.id })
    }

    func testImportingThroughTheWindow() async throws {
        let passwords = try await makePasswords(CountingPresence(clock: clock))
        _ = await passwords.unlockWindow()
        try passwords.vault.add(VaultEdit(sites: ["https://github.com"], username: "octo", password: "old"))
        let csv = """
        Title,URL,Username,Password,Notes,OTPAuth
        GitHub,https://github.com,octo,new,,otpauth://totp/x
        Example,https://example.com,ann,pw,,
        ,https://nopass.example,bo,,,
        """
        let plan = try passwords.importPlan(for: Data(csv.utf8))
        XCTAssertEqual(plan.new.count, 1)
        XCTAssertEqual(plan.conflicts.count, 1)
        XCTAssertEqual(PasswordImportText.skippedLines(plan).count, 2)
        let result = try await passwords.apply(plan, replacingConflicts: true)
        XCTAssertEqual(result, VaultImportResult(added: 1, updated: 1))
        XCTAssertEqual(PasswordImportText.summary(result), "Added 1 item and updated 1 password.")
        XCTAssertEqual(passwords.vault.entries.count, 2)

        XCTAssertThrowsError(try passwords.importPlan(for: Data(#"{"encrypted": true}"#.utf8))) {
            XCTAssertTrue(PasswordImportText.message(for: $0).contains("encrypted"))
        }
        XCTAssertThrowsError(try passwords.importPlan(for: Data("hello".utf8))) {
            XCTAssertTrue(PasswordImportText.message(for: $0).hasPrefix("Oriv couldn’t read this file."))
        }
    }

    func testAnImportThatStopsHalfwaySaysWhatWasSaved() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let passwords = try await makePasswords(CountingPresence(clock: clock), directory: root)
        _ = await passwords.unlockWindow()
        let saved = try passwords.vault.add(VaultEdit(sites: ["https://demo.example"], username: "sam", password: "same"))
        let file = root.appendingPathComponent("Items/\(saved.id.uuidString).vaultitem")
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file.path); try? FileManager.default.removeItem(at: root) }
        // The new login can be saved, but not the code for the one that's there.
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: file.path)
        let plan = try passwords.importPlan(for: Data("url,username,password,totp\nmail.example,kim,other,\ndemo.example,sam,same,JBSWY3DPEHPK3PXP".utf8))
        var rest = plan
        do {
            _ = try await passwords.apply(plan, replacingConflicts: false)
            XCTFail("The file can't be replaced")
        } catch let stopped as VaultImportStopped {
            rest = stopped.rest
            XCTAssertEqual(PasswordImportText.stopped(stopped, replacingConflicts: false),
                           "Oriv saved 1 of 2 changes, but couldn’t save the rest. Import again to add only what’s missing.")
        }
        XCTAssertEqual(passwords.vault.entries.count, 2)
        do {
            _ = try await passwords.apply(rest, replacingConflicts: false)
            XCTFail("The file still can't be replaced")
        } catch { XCTAssertTrue(PasswordImportText.stopped(error, replacingConflicts: false).hasPrefix("Oriv saved 1 of 2 changes")) }
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file.path)
        let result = try await passwords.apply(rest, replacingConflicts: false)
        XCTAssertEqual(PasswordImportText.summary(result), "Added 1 item and 1 verification code to Oriv Passwords.")
        XCTAssertEqual(passwords.vault.entries.count, 2, "Nothing twice")

        passwords.lockWindow()
        do { _ = try await passwords.apply(plan, replacingConflicts: false); XCTFail("Passwords are locked") }
        catch { XCTAssertEqual(PasswordImportText.stopped(error, replacingConflicts: false), "Oriv couldn’t save the imported passwords. Nothing was changed.") }
    }

    /// A new vault in a folder of its own, and an import that takes a while.
    private func importMany() async throws -> (passwords: OrivPasswords, importing: Task<VaultImportResult, any Error>, saved: () -> Int) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let passwords = try await makePasswords(CountingPresence(clock: clock), directory: root)
        _ = await passwords.unlockWindow()
        let rows = (0..<4_000).map { "site\($0).example,user,pw\($0)" }.joined(separator: "\n")
        let plan = try passwords.importPlan(for: Data(("url,username,password\n" + rows).utf8))
        let items = root.appendingPathComponent("Items")
        let saved = { ((try? FileManager.default.contentsOfDirectory(atPath: items.path)) ?? []).count { $0.hasSuffix(".vaultitem") } }
        let importing = Task { try await passwords.apply(plan, replacingConflicts: false) }
        try await eventually("saving starts") { saved() > 0 }
        return (passwords, importing, saved)
    }

    func testLockingOrTurningOffStopsAnImport() async throws {
        for turnsOff in [false, true] {
            let (passwords, importing, saved) = try await importMany()
            if turnsOff { passwords.isEnabled = false } else { passwords.lockWindow() }
            let atLock = saved()
            XCTAssertLessThan(atLock, 4_000)
            do { _ = try await importing.value; XCTFail("It went on after locking") }
            catch let stopped as VaultImportStopped { XCTAssertEqual(stopped.rest.savedEarlier.added, atLock) }
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(saved(), atLock, "Something was written after locking")
            if !turnsOff { XCTAssertEqual(passwords.vault.entries.count, atLock) }
            passwords.isEnabled = false
        }
    }

    func testQuittingDuringAnImportAsksFirst() async throws {
        let (passwords, importing, _) = try await importMany()
        let app = AppDelegate()
        app.passwords = passwords
        var question: String?
        app.asksToQuit = { question = $0.informativeText; return false }
        XCTAssertEqual(app.applicationShouldTerminate(NSApp), .terminateCancel)
        XCTAssertEqual(question, "Oriv is still importing passwords. What isn’t saved yet will be missing until you import again.")
        app.asksToQuit = { _ in true }
        XCTAssertEqual(app.applicationShouldTerminate(NSApp), .terminateNow)
        let result = try await importing.value
        XCTAssertEqual(result.added, 4_000, "Keep Browsing lets it finish")
        question = nil
        app.asksToQuit = { question = $0.informativeText; return false }
        XCTAssertEqual(app.applicationShouldTerminate(NSApp), .terminateNow)
        XCTAssertNil(question, "Nothing to ask once it's done")
        passwords.isEnabled = false
    }

    func testAnImportSaysWhatItLeftOutAndWhy() async throws {
        let passwords = try await makePasswords(CountingPresence(clock: clock))
        _ = await passwords.unlockWindow()
        let sam = try passwords.vault.add(VaultEdit(sites: ["https://demo.example"], username: "sam", password: "old", oneTimeCode: "KRSXG5CTMVRXEZLU"))
        let code = try passwords.importPlan(for: Data("url,username,password,totp\ndemo.example,sam,old,JBSWY3DPEHPK3PXP".utf8))
        XCTAssertEqual(code.alreadySaved, 0)
        XCTAssertEqual(PasswordImportText.skippedLines(code), ["The verification code for 1 login, because a different one is already saved for it. The saved one stays."])

        let plan = try passwords.importPlan(for: Data("url,username,password\ndemo.example,sam,new\nmail.example,kim,pw".utf8))
        try passwords.vault.update(sam.id, with: VaultEdit(password: "newest"))
        let result = try await passwords.apply(plan, replacingConflicts: true)
        XCTAssertEqual(PasswordImportText.summary(result),
                       "Added 1 item to Oriv Passwords. 1 saved login changed after you reviewed the import, so Oriv left it as it is.")
        let again = try await passwords.apply(plan, replacingConflicts: true)
        XCTAssertEqual(PasswordImportText.summary(again), "1 saved login changed after you reviewed the import, so Oriv left it as it is.")
    }

    func testTheExportIsOnlyOfferedForDeletionWhenEverythingCameIn() async throws {
        let passwords = try await makePasswords(CountingPresence(clock: clock))
        _ = await passwords.unlockWindow()
        func plan(_ rows: String) throws -> VaultImportPlan { try passwords.importPlan(for: Data(("url,username,password,totp\n" + rows).utf8)) }
        let first = try plan("demo.example,sam,pw,JBSWY3DPEHPK3PXP"), second = try plan("demo.example,sam,pw,KRSXG5CTMVRXEZLU")
        let all = try await passwords.apply(first, replacingConflicts: false)
        XCTAssertFalse(PasswordImportText.needsExport(all, of: first, replacingConflicts: false))
        // The other code turns out to be a different one only after the review.
        let left = try await passwords.apply(second, replacingConflicts: false)
        XCTAssertEqual(PasswordImportText.summary(left), "1 verification code was left out, because a different one is already saved for its login.")
        XCTAssertTrue(PasswordImportText.needsExport(left, of: second, replacingConflicts: false))

        let mixed = try plan("mail.example,kim,pw,\nnone.example,bo,,\n"), added = try await passwords.apply(mixed, replacingConflicts: false)
        XCTAssertEqual(added.added, 1)
        XCTAssertTrue(PasswordImportText.needsExport(added, of: mixed, replacingConflicts: false), "One login had no password")
        let changed = try plan("mail.example,kim,new,JBSWY3DPEHPK3PXP")
        XCTAssertEqual(PasswordImportText.action(changed.changes(replacingConflicts: true)), "Import 2 Changes")
        XCTAssertEqual(PasswordImportText.action(changed.changes(replacingConflicts: false)), "Import 1 Change")
        let kept = try await passwords.apply(changed, replacingConflicts: false)
        XCTAssertTrue(PasswordImportText.needsExport(kept, of: changed, replacingConflicts: false), "Its password is only in the export")
        let replacing = try plan("mail.example,kim,new,JBSWY3DPEHPK3PXP"), replaced = try await passwords.apply(replacing, replacingConflicts: true)
        XCTAssertEqual(replaced.updated, 1)
        XCTAssertFalse(PasswordImportText.needsExport(replaced, of: replacing, replacingConflicts: true))

        let again = try plan("demo.example,sam,pw,JBSWY3DPEHPK3PXP")
        try passwords.vault.moveToRecentlyDeleted(XCTUnwrap(passwords.vault.entries.first { $0.title == "demo.example" }).id)
        let deleted = try await passwords.apply(again, replacingConflicts: false)
        XCTAssertTrue(PasswordImportText.needsExport(deleted, of: again, replacingConflicts: false), "It was saved at the review, but not at the end")
    }

    func testCodeOnlyDraftShowsItsCodeAndRemainingTimeUntilLocked() async throws {
        let passwords = try await makePasswords(CountingPresence(clock: clock))
        _ = await passwords.unlockWindow()
        var draft = PasswordDraft(kind: .login)
        draft.title = "Demo"
        draft.oneTimeCode = "jbsw y3dp-ehpk 3pxp"
        XCTAssertTrue(draft.canSave)
        let entry = try XCTUnwrap(passwords.add(draft.edit, kind: .login))
        let setup = try XCTUnwrap(OneTimeCodeSetup(draft.oneTimeCode))
        let link = await passwords.oneTimeCodeLink(entry)
        XCTAssertEqual(link, setup.link)
        let code = try XCTUnwrap(passwords.oneTimeCode(entry))
        XCTAssertEqual(code.code, setup.code(at: clock.now))
        XCTAssertEqual(code.expiresAt, setup.expiry(after: clock.now))
        XCTAssertEqual(OneTimeCodeView.grouped("012345"), "012 345")
        XCTAssertEqual(OneTimeCodeView.grouped("01234567"), "0123 4567")
        passwords.lockWindow()
        XCTAssertNil(passwords.oneTimeCode(entry))
    }

    func testSecurityWarningProvidesTheWebsiteChangePasswordURL() async throws {
        let passwords = try await makePasswords(CountingPresence(clock: clock))
        _ = await passwords.unlockWindow()
        let entry = try passwords.vault.add(VaultEdit(sites: ["https://demo.example/login"], password: "short"))
        let warning = try XCTUnwrap(passwords.securityIssues[entry.id])
        XCTAssertEqual(warning.title, "Weak password")
        XCTAssertFalse(warning.explanation.isEmpty)
        XCTAssertEqual(entry.changePasswordURL?.absoluteString, "https://demo.example/.well-known/change-password")
    }

    func testImportErrorsExplainMalformedAndOversizedFilesWithoutSaving() async throws {
        let passwords = try await makePasswords(CountingPresence(clock: clock))
        _ = await passwords.unlockWindow()
        let cases: [(Data, VaultImportError, String)] = [
            (Data("{\"items\":[".utf8), .unrecognized, "couldn’t read"),
            (Data("name,url\nDemo,https://demo.example".utf8), .unrecognized, "couldn’t read"),
            (Data(count: VaultImporter.maximumSize + 1), .tooLarge, "too large")
        ]
        for (data, expected, message) in cases {
            XCTAssertThrowsError(try passwords.importPlan(for: data)) {
                XCTAssertEqual($0 as? VaultImportError, expected)
                XCTAssertTrue(PasswordImportText.message(for: $0).contains(message))
            }
        }
        XCTAssertTrue(passwords.vault.entries.isEmpty)
    }

    private func confirmImport(_ plan: VaultImportPlan, source: PasswordImportSource, passwords: OrivPasswords) async throws {
        let host = NSHostingView(rootView: PasswordsImportSheet(passwords: passwords, step: .review(plan, source: source))
            .fixedSize().browserAppearance(.light))
        let window = BackgroundUIMode.Window(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        BackgroundUIMode.show(window, key: true)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(300))
        window.layoutEditor()
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        XCTAssertTrue(window.performKeyEquivalent(with: event))
        try await Task.sleep(for: .milliseconds(200))
    }

    func testImportReviewDefaultsToKeepingSavedPasswords() async throws {
        let passwords = try await makePasswords(CountingPresence(clock: clock))
        _ = await passwords.unlockWindow()
        let saved = try passwords.vault.add(VaultEdit(sites: ["demo.example"], username: "sam", password: "old"))
        let csv = "url,username,password\ndemo.example,sam,new\nmail.example,kim,other"
        let plan = try passwords.importPlan(for: Data(csv.utf8))
        XCTAssertEqual(passwords.vault.entries.count, 1)
        try await confirmImport(plan, source: .file(URL(filePath: "/synthetic.csv")), passwords: passwords)
        XCTAssertEqual(passwords.vault.entries.count, 2)
        let kept = await passwords.reveal(saved)
        XCTAssertEqual(kept, "old")
    }

    func testReviewCanImportOnlyAMissingVerificationCode() async throws {
        let passwords = try await makePasswords(CountingPresence(clock: clock))
        _ = await passwords.unlockWindow()
        let saved = try passwords.vault.add(VaultEdit(sites: ["demo.example"], username: "sam", password: "same"))
        let csv = "url,username,password,totp\ndemo.example,sam,same,JBSWY3DPEHPK3PXP"
        let plan = try passwords.importPlan(for: Data(csv.utf8))
        XCTAssertEqual(plan.newCodes.map(\.existing), [saved.id])
        try await confirmImport(plan, source: .file(URL(filePath: "/synthetic.csv")), passwords: passwords)
        XCTAssertEqual(passwords.vault.entry(saved.id)?.hasOneTimeCode, true)
    }

    func testMixedImportCountsEachChangeOnce() async throws {
        let passwords = try await makePasswords(CountingPresence(clock: clock))
        _ = await passwords.unlockWindow()
        try passwords.vault.add(VaultEdit(sites: ["demo.example"], username: "sam", password: "old"))
        let sender = Vault(storage: MemoryVaultStorage())
        try sender.unlock(with: .generate())
        let person = VaultRequester.person(PresenceProof(verifiedAt: .now))
        _ = try sender.createPasskey(relyingParty: "demo.example", userName: "sam", userHandle: Data([1]), requester: person)
        let csv = """
        url,username,password,totp
        demo.example,sam,new,JBSWY3DPEHPK3PXP
        mail.example,kim,other,KRSXG5CTMVRXEZLU
        """
        var file = try passwords.importPlan(for: Data(csv.utf8)).file
        file.passkeys = try VaultExchange.file(from: sender.exchangeExport(for: person)).passkeys
        let plan = try passwords.importPlan(for: file)
        XCTAssertEqual(plan.changes(replacingConflicts: false).total, 3)
        let changes = plan.changes(replacingConflicts: true)
        XCTAssertEqual(changes.total, 4)
        XCTAssertEqual(PasswordImportText.rows(changes).map(\.value), [1, 1, 1, 1])
        let result = try await passwords.apply(plan, replacingConflicts: true)
        XCTAssertEqual(result, changes)
        let summary = PasswordImportText.summary(result)
        for part in ["1 item", "1 verification code", "1 passkey", "1 password"] {
            XCTAssertTrue(summary.contains(part))
        }
    }

    func testReviewCanImportOnlyAPasskey() async throws {
        let passwords = try await makePasswords(CountingPresence(clock: clock))
        _ = await passwords.unlockWindow()
        let sender = Vault(storage: MemoryVaultStorage())
        try sender.unlock(with: .generate())
        let person = VaultRequester.person(PresenceProof(verifiedAt: .now))
        let key = try sender.createPasskey(relyingParty: "demo.example", userName: "sam", userHandle: Data([1]), requester: person)
        let file = try VaultExchange.file(from: sender.exchangeExport(for: person))
        let plan = try passwords.importPlan(for: file)
        XCTAssertEqual(plan.newPasskeys.count, 1)
        XCTAssertTrue(passwords.vault.entries.isEmpty)
        try await confirmImport(plan, source: .app(file.sourceName), passwords: passwords)
        XCTAssertTrue(passwords.vault.holdsPasskey([key.credentialID]))
    }

    func testThePresenterLocksAfterALongTimeInTheBackground() async throws {
        let passwords = try await makePasswords(CountingPresence(clock: clock))
        let presenter = PasswordsWindowPresenter(passwords: passwords)
        _ = await passwords.unlockWindow()
        let now = Date()
        presenter.resignedActiveAt = now.addingTimeInterval(-60)
        presenter.returnedToForeground(now: now)
        XCTAssertTrue(passwords.isWindowUnlocked, "a short trip away keeps the window open")
        presenter.resignedActiveAt = now.addingTimeInterval(-PasswordsWindowPresenter.backgroundLockDelay)
        let generation = presenter.state.maskGeneration
        presenter.returnedToForeground(now: now)
        XCTAssertFalse(passwords.isWindowUnlocked)
        XCTAssertGreaterThan(presenter.state.maskGeneration, generation)
    }

    func testThePresenterLocksInTheBackgroundWithoutAReturn() async throws {
        let passwords = try await makePasswords(CountingPresence(clock: clock))
        let presenter = PasswordsWindowPresenter(passwords: passwords)
        _ = await passwords.unlockWindow()
        presenter.wentToBackground(lockingAfter: 0.05)
        try await eventually("the window locks by itself") { !passwords.isWindowUnlocked }
        _ = await passwords.unlockWindow()
        presenter.wentToBackground(lockingAfter: 0.2)
        presenter.returnedToForeground()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(passwords.isWindowUnlocked, "coming back in time cancels the lock")
    }

    func testLosingFocusMasksAndClosingLocksTheWindow() async throws {
        let passwords = try await makePasswords(CountingPresence(clock: clock))
        let presenter = PasswordsWindowPresenter(passwords: passwords)
        XCTAssertEqual(PasswordsWindowPresenter.backgroundLockDelay, 300)
        _ = await passwords.unlockWindow()
        XCTAssertTrue(passwords.isWindowUnlocked)
        let generation = presenter.state.maskGeneration
        presenter.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        XCTAssertGreaterThan(presenter.state.maskGeneration, generation)
        XCTAssertTrue(passwords.isWindowUnlocked)

        presenter.state.beginEditing(PasswordDraft(kind: .login))
        presenter.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        XCTAssertNil(presenter.state.editID)
        XCTAssertFalse(passwords.isWindowUnlocked)
    }

    func testTurningOffLocksTheWindow() async throws {
        let passwords = try await makePasswords(CountingPresence(clock: clock))
        _ = await passwords.unlockWindow()
        passwords.isEnabled = false
        XCTAssertFalse(passwords.isWindowUnlocked)
        let reopened = await passwords.unlockWindow()
        XCTAssertFalse(reopened, "a vault that's off can't be unlocked")
    }

    func testSearchMatchesTitlesUserNamesAndSites() throws {
        let vault = Vault(storage: MemoryVaultStorage())
        try vault.unlock(with: .generate())
        let entry = try vault.add(VaultEdit(title: "Work", sites: ["https://github.com"], username: "octo@example.com", password: "pw"))
        for query in ["", "work", "OCTO", "github", "  git  "] { XCTAssertTrue(entry.matches(query), query) }
        XCTAssertFalse(entry.matches("gitlab"))
        XCTAssertEqual(entry.subtitle, "octo@example.com")
        let note = try vault.add(VaultEdit(notes: "x"), kind: .note)
        XCTAssertEqual(note.displayTitle, "Untitled Note")
        XCTAssertEqual(note.subtitle, "Secure note")
    }

    func testCopiedSecretExpiresAfterNinetySecondsWithoutClearingANewerCopy() async throws {
        let original = NSPasteboard(name: .init("oriv-test-\(UUID())"))
        let replaced = NSPasteboard(name: .init("oriv-test-\(UUID())"))
        defer { original.releaseGlobally(); replaced.releaseGlobally() }
        XCTAssertEqual(SecretPasteboard.lifetime, .seconds(90))
        let start = ContinuousClock.now
        SecretPasteboard.copy("first", secret: true, pasteboard: replaced)
        SecretPasteboard.copy("second", secret: false, pasteboard: replaced)
        SecretPasteboard.copy("sample", secret: true, pasteboard: original)
        XCTAssertEqual(original.string(forType: .string), "sample")
        // The production timer uses real time. Only these two named test boards participate.
        try await eventually("the copied secret expires", timeout: 100, poll: .milliseconds(500)) {
            original.string(forType: .string) == nil
        }
        XCTAssertGreaterThanOrEqual(start.duration(to: .now), .seconds(90))
        XCTAssertEqual(replaced.string(forType: .string), "second")
    }

    func testQuittingClearsOnlyTheLastUnchangedExpiringCopy() {
        let board = NSPasteboard(name: .init("oriv-test-\(UUID())"))
        defer { board.releaseGlobally() }
        SecretPasteboard.copy("first", secret: true, pasteboard: board)
        SecretPasteboard.copy("second", secret: true, pasteboard: board)
        SecretPasteboard.clearOnQuit()
        XCTAssertNil(board.string(forType: .string))

        SecretPasteboard.copy("sample", secret: true, pasteboard: board)
        board.prepareForNewContents(with: .currentHostOnly)
        board.setString("sample", forType: .string)
        board.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        SecretPasteboard.clearOnQuit()
        XCTAssertEqual(board.string(forType: .string), "sample", "Even identical text from a newer copy stays put")
    }

    func testCopiedPasswordsAreConcealedFromClipboardManagers() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("oriv-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        SecretPasteboard.copy("pw", secret: true, pasteboard: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), "pw")
        XCTAssertNotNil(pasteboard.data(forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")))
        SecretPasteboard.copy("octo", secret: false, pasteboard: pasteboard)
        XCTAssertNil(pasteboard.data(forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")))
    }
}

extension PasswordsWindowTests {
    private func openEditor(_ kind: VaultItem.Kind) async throws -> PasswordsWindowPresenter {
        let passwords = try await makePasswords(CountingPresence(clock: clock))
        _ = await passwords.unlockWindow()
        XCTAssertFalse(PasswordsExchange.shared.isReceiving)
        XCTAssertFalse(PasswordsExchange.shared.hasPending)
        let presenter = PasswordsWindowPresenter(passwords: passwords)
        presenter.state.newItemRequest = kind
        presenter.show()
        let window = try XCTUnwrap(presenter.window)
        window.setContentSize(NSSize(width: 1000, height: 1250))
        addTeardownBlock { @MainActor in presenter.window?.close() }
        XCTAssertTrue(BackgroundUIMode.isOutsideAllScreens(window.frame))
        try await eventually("editor opens") { window.field(.title) != nil }
        XCTAssertNil(window.attachedSheet)
        return presenter
    }

    func testDismissedFieldCannotReadOrReplaceTheNextPassword() throws {
        let state = PasswordsWindowState()
        state.beginEditing(PasswordDraft(kind: .login))
        let field = state.binding(for: try XCTUnwrap(state.editID)).password
        field.wrappedValue = "first"
        XCTAssertEqual(field.wrappedValue, "first")
        state.endEditing()
        XCTAssertEqual(field.wrappedValue, "")
        state.beginEditing(PasswordDraft(kind: .login))
        let next = state.binding(for: try XCTUnwrap(state.editID)).password
        next.wrappedValue = "second"
        field.wrappedValue = "late"
        XCTAssertEqual(field.wrappedValue, "")
        XCTAssertEqual(next.wrappedValue, "second")
    }

    func testSaveFirstLoginInWindow() async throws {
        let presenter = try await openEditor(.login)
        let window = try XCTUnwrap(presenter.window)
        let passwords = presenter.passwords
        try window.type("Example", in: .title)
        try window.type("reader", in: .username)
        try window.type("sample", in: .password)
        try window.type("JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP", in: .code)
        try window.type("example.com", in: .website(0))
        try await window.press("passwordsAddWebsiteButton")
        try await eventually("second website") { window.field(.website(1)) != nil }
        try window.type("login.example.com", in: .website(1))
        try window.save()
        try await eventually("editor closes") { window.field(.title) == nil }
        XCTAssertEqual(passwords.vault.entries.count, 1)
        let login = try XCTUnwrap(passwords.vault.entries.first)
        XCTAssertEqual(login.title, "Example")
        XCTAssertEqual(login.username, "reader")
        XCTAssertTrue(login.hasOneTimeCode)
        XCTAssertEqual(login.sites, ["https://example.com", "https://login.example.com"])
        let revealed = await passwords.reveal(login)
        XCTAssertEqual(revealed, "sample")
    }

    func testSaveNoteWithTextEditorActiveAndSaveTwice() async throws {
        let presenter = try await openEditor(.note)
        let window = try XCTUnwrap(presenter.window)
        let passwords = presenter.passwords
        try window.type("Home", in: .title)
        let notes = try XCTUnwrap(window.views(try XCTUnwrap(window.contentView)).compactMap { $0 as? NSTextView }
            .first { $0.isEditable && !$0.isFieldEditor })
        XCTAssertTrue(window.makeFirstResponder(notes))
        notes.insertText("First line\nSecond line", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertTrue(window.firstResponder === notes)
        try window.save(twice: true)
        try await eventually("note saved") { window.field(.title) == nil }
        XCTAssertEqual(passwords.vault.entries.count, 1)
        let note = try XCTUnwrap(passwords.vault.entries.first)
        XCTAssertEqual(note.kind, .note)
        XCTAssertEqual(passwords.details(note.id)?.notes, "First line\nSecond line")
    }

    func testSaveWithEachLoginFieldActive() async throws {
        let presenter = try await openEditor(.login)
        let window = try XCTUnwrap(presenter.window)
        let passwords = presenter.passwords
        try window.type("Example", in: .title)
        try await window.press("togglePassword")
        try await eventually("password hidden") { window.field(.password) is NSSecureTextField }
        try window.type("first", in: .password)
        try window.save()
        try await eventually("first entry selected") { window.marker("passwordsEditButton") != nil }
        let id = try XCTUnwrap(passwords.vault.entries.first?.id)

        let edits: [(EditorField, String)] = [
            (.password, "second"), (.username, "reader"),
            (.code, "JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP"), (.title, "Work")
        ]
        for (field, text) in edits {
            try await window.press("passwordsEditButton")
            try await eventually("editing selected entry") { window.field(field) != nil }
            if field == .password {
                try await window.press("togglePassword")
                try await eventually("password shown") {
                    window.field(field) != nil && !(window.field(field) is NSSecureTextField)
                }
            }
            let editor = try window.type(text, in: field)
            if field == .title {
                editor.setMarkedText("日", selectedRange: NSRange(location: 1, length: 0),
                                     replacementRange: NSRange(location: text.utf16.count, length: 0))
                XCTAssertTrue(editor.hasMarkedText())
            }
            try window.save()
            try await eventually("edit finished") { window.field(field) == nil }
        }
        XCTAssertEqual(passwords.vault.entries.count, 1)
        let entry = try XCTUnwrap(passwords.vault.entry(id))
        XCTAssertEqual(entry.title, "Work日")
        XCTAssertEqual(entry.username, "reader")
        XCTAssertTrue(entry.hasOneTimeCode)
        let password = await passwords.reveal(entry)
        XCTAssertEqual(password, "second")
    }

    func testDiscardAndLockWhileEditing() async throws {
        let presenter = try await openEditor(.login)
        let window = try XCTUnwrap(presenter.window)
        let passwords = presenter.passwords
        try window.type("discard", in: .password)
        try window.cancel()
        try await window.confirm("Discard")
        try await eventually("discarded") { window.attachedSheet == nil && window.field(.title) == nil }
        XCTAssertTrue(passwords.vault.entries.isEmpty)
        presenter.state.newItemRequest = .login
        try await eventually("editing before lock") { window.field(.password) != nil }
        try window.type("secret", in: .password)
        let field = presenter.state.binding(for: try XCTUnwrap(presenter.state.editID)).password
        XCTAssertEqual(field.wrappedValue, "secret")
        presenter.lock()
        XCTAssertTrue(field.wrappedValue.isEmpty)
        window.layoutEditor()
        try await eventually("locked") { window.field(.password) == nil }
        _ = await passwords.unlockWindow()
        presenter.state.newItemRequest = .login
        try await eventually("fresh edit") { window.field(.password) != nil }
        XCTAssertEqual(window.field(.password)?.stringValue, "")
        try window.cancel()
        try await eventually("clean edit needs no confirmation") { window.field(.title) == nil }
        XCTAssertTrue(passwords.vault.entries.isEmpty)
    }

    func testClosingTheWindowAsksBeforeAnUnsavedEditIsLost() async throws {
        let presenter = try await openEditor(.login)
        let window = try XCTUnwrap(presenter.window)
        let passwords = presenter.passwords
        try window.type("unsaved", in: .password)
        window.performClose(nil)
        try await window.confirm("Keep Editing")
        try await eventually("the question closes") { window.attachedSheet == nil }
        XCTAssertTrue(presenter.window === window)
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(window.field(.password)?.stringValue, "unsaved")

        window.performClose(nil)
        try await window.confirm("Discard")
        try await eventually("the window closes") { presenter.window == nil && !window.isVisible }
        XCTAssertNil(presenter.state.editID)
        XCTAssertFalse(passwords.isWindowUnlocked)
        XCTAssertTrue(passwords.vault.entries.isEmpty)
    }

    func testClosingTheWindowWithNothingToLoseDoesNotAsk() async throws {
        let presenter = try await openEditor(.login)
        let window = try XCTUnwrap(presenter.window)
        window.performClose(nil)
        try await eventually("the window closes") { presenter.window == nil && !window.isVisible }
        XCTAssertNil(window.attachedSheet)
    }

    func testImportAsksBeforeAnUnsavedEditIsLost() async throws {
        let presenter = try await openEditor(.login)
        let window = try XCTUnwrap(presenter.window)
        try window.type("unsaved", in: .password)
        presenter.state.importRequested = true
        try await window.confirm("Keep Editing")
        try await eventually("the question closes") { window.attachedSheet == nil }
        XCTAssertEqual(window.field(.password)?.stringValue, "unsaved")
        XCTAssertFalse(presenter.state.importRequested, "The import doesn't come back by itself")

        presenter.state.importRequested = true
        try await window.confirm("Discard")
        try await eventually("the import opens") {
            window.field(.title) == nil && window.attachedSheet?.contentView.map { root in
                !window.views(root).contains { ($0 as? NSButton)?.title == "Keep Editing" }
            } == true
        }
        XCTAssertTrue(presenter.passwords.vault.entries.isEmpty)
        try window.cancel()
        try await eventually("import dismissed") { window.attachedSheet == nil }
    }

    /// Locking and turning the vault off never wait for an answer, not even with the question open.
    func testLockingAndTurningOffDoNotWaitForTheQuestion() async throws {
        let presenter = try await openEditor(.login)
        let window = try XCTUnwrap(presenter.window)
        let passwords = presenter.passwords
        try window.type("unsaved", in: .password)
        window.performClose(nil)
        try await eventually("the question is open") { window.attachedSheet != nil }
        presenter.lock()
        XCTAssertFalse(passwords.isWindowUnlocked)
        XCTAssertNil(presenter.state.editID)
        try await eventually("the question goes with the edit") { window.attachedSheet == nil && window.field(.password) == nil }

        _ = await passwords.unlockWindow()
        presenter.state.newItemRequest = .login
        try await eventually("editing again") { window.field(.password) != nil }
        try window.type("unsaved", in: .password)
        passwords.isEnabled = false
        XCTAssertFalse(passwords.isWindowUnlocked)
        window.performClose(nil)
        try await eventually("an off vault closes at once") { presenter.window == nil && !window.isVisible }
    }

    func testDeleteWhileEditing() async throws {
        let presenter = try await openEditor(.login)
        let window = try XCTUnwrap(presenter.window)
        let passwords = presenter.passwords
        try window.type("delete", in: .password)
        try window.save()
        let id = try XCTUnwrap(passwords.vault.entries.first?.id)
        try await window.press("passwordsEditButton")
        try await eventually("editing login") { window.field(.username) != nil }
        try window.type("change", in: .username)
        XCTAssertNil(window.attachedSheet)
        try await window.press("passwordsDeleteButton")
        try await window.confirm("Delete")
        try await eventually("deleted") { passwords.vault.recentlyDeleted.count == 1 && window.field(.title) == nil }
        XCTAssertEqual(passwords.vault.recentlyDeleted.first?.id, id)
        XCTAssertTrue(passwords.vault.entries.isEmpty)
    }

    func testUndoTakesBackOnlyItsOwnRemoval() async throws {
        let passwords = try await makePasswords(CountingPresence(clock: clock))
        _ = await passwords.unlockWindow()
        let entry = try XCTUnwrap(passwords.add(VaultEdit(title: "Atlas", password: "first"), kind: .login))
        XCTAssertNil(passwords.removal(of: entry), "Nothing to undo before a removal")
        XCTAssertTrue(passwords.moveToRecentlyDeleted(entry))
        let first = try XCTUnwrap(passwords.removal(of: entry))

        // Another device recovers it, then deletes it again.
        clock.now += 1
        try passwords.vault.restore(entry.id)
        XCTAssertFalse(passwords.canUndo(first))
        clock.now += 1
        try passwords.vault.moveToRecentlyDeleted(entry.id)
        XCTAssertFalse(passwords.undo(first))
        XCTAssertNotNil(passwords.vault.entry(entry.id)?.deletedAt, "An old offer leaves a later deletion alone")

        let second = try XCTUnwrap(passwords.removal(of: entry))
        XCTAssertNotEqual(first.id, second.id)
        passwords.lockWindow()
        XCTAssertFalse(passwords.undo(second), "Not while locked")
        _ = await passwords.unlockWindow()
        XCTAssertTrue(passwords.undo(second))
        XCTAssertNil(passwords.vault.entry(entry.id)?.deletedAt)

        XCTAssertTrue(passwords.moveToRecentlyDeleted(entry))
        let third = try XCTUnwrap(passwords.removal(of: entry))
        XCTAssertTrue(passwords.deletePermanently(entry))
        XCTAssertFalse(passwords.undo(third))
        XCTAssertNil(passwords.vault.entry(entry.id))
    }

    /// Deletes the one saved login from its editor, as `testDeleteWhileEditing` does.
    private func deleteFromEditor(_ window: NSWindow) async throws {
        try await window.press("passwordsEditButton")
        try await eventually("editing") { window.field(.title) != nil }
        try await window.press("passwordsDeleteButton")
        try await window.confirm("Delete")
        try await eventually("Undo is offered") { window.marker("passwordsUndoBanner") != nil }
    }

    func testTheUndoOfferLeavesWhenAnotherDeviceDeletesTheLoginAgain() async throws {
        let presenter = try await openEditor(.login)
        let window = try XCTUnwrap(presenter.window)
        let passwords = presenter.passwords
        try window.type("delete", in: .password)
        try window.save()
        let id = try XCTUnwrap(passwords.vault.entries.first?.id)
        try await deleteFromEditor(window)
        clock.now += 1
        try passwords.vault.restore(id)
        clock.now += 1
        try passwords.vault.moveToRecentlyDeleted(id)
        // The offer leaves by itself after six seconds.
        try await eventually("the offer leaves", timeout: 4, exact: true) { window.marker("passwordsUndoBanner") == nil }
        XCTAssertEqual(passwords.vault.recentlyDeleted.map(\.id), [id])
    }

    /// The list you were in keeps its Undo: Codes and Security delete the same way as All.
    func testDeletingFromCodesOrSecurityOffersAnUndoThatWorks() async throws {
        for scope in [PasswordsScope.codes, .security] {
            let passwords = try await makePasswords(CountingPresence(clock: clock))
            _ = await passwords.unlockWindow()
            var edit = VaultEdit(title: "Atlas", password: "password")
            edit.oneTimeCode = "otpauth://totp/Example?secret=JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP"
            let entry = try XCTUnwrap(passwords.add(edit, kind: .login))
            let state = PasswordsWindowState()
            let hosting = NSHostingController(rootView: PasswordsWindowView(passwords: passwords, state: state, selection: entry.id, scope: scope)
                .browserAppearance(.light))
            hosting.sceneBridgingOptions = [.toolbars, .title]
            let window = BackgroundUIMode.Window(contentRect: .zero, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentViewController = hosting
            window.setContentSize(NSSize(width: 1000, height: 1000))
            state.window = window
            BackgroundUIMode.show(window, key: true)

            try await deleteFromEditor(window)
            XCTAssertEqual(passwords.vault.recentlyDeleted.map(\.id), [entry.id], "\(scope)")
            try window.pressUndo()
            try await eventually("the login is back in \(scope)") { passwords.vault.entries.map(\.id) == [entry.id] }
            try await eventually("the offer ends") { window.marker("passwordsUndoBanner") == nil }
        }
    }

    func testIncomingExchangeWaitsForDraftAndCurrentSheet() async throws {
        let presenter = try await openEditor(.login)
        let window = try XCTUnwrap(presenter.window)
        let exchange = PasswordsExchange.shared
        defer { while exchange.next() != nil {} }
        try window.type("Example", in: .title)
        exchange.deliver(problem: "Import failed.")
        window.layoutEditor()
        XCTAssertTrue(exchange.hasPending)
        XCTAssertNil(window.attachedSheet)
        try window.save()
        try await eventually("exchange after save") { !exchange.hasPending && window.attachedSheet != nil }
        XCTAssertEqual(presenter.passwords.vault.entries.first?.title, "Example")
        let setup = PasswordsCodeSetup.shared
        let previous = setup.present
        setup.present = {}
        defer { setup.present = previous; _ = setup.take() }
        XCTAssertTrue(setup.receive(try XCTUnwrap(URL(string: "otpauth://totp/Example?secret=JBSWY3DPEHPK3PXP"))))
        window.layoutEditor()
        XCTAssertNotNil(setup.pending)
        try window.cancel()
        try await eventually("code review after import") { setup.pending == nil && window.attachedSheet != nil }
        try window.cancel()
        try await eventually("review dismissed") { window.attachedSheet == nil }
    }

    func testSecondIncomingExchangeOpensAfterTheFirstCloses() async throws {
        let presenter = try await openEditor(.login)
        let window = try XCTUnwrap(presenter.window)
        let exchange = PasswordsExchange.shared
        let (present, importer) = (exchange.present, exchange.importer)
        exchange.present = {}
        defer { exchange.present = present; exchange.importer = importer; while exchange.next() != nil {} }
        exchange.importer = { _ in
            VaultImportFile(format: .credentialExchange, records: [VaultImportRecord(title: "Example", username: "ann", password: "first")],
                            withoutPassword: 0, verificationCodes: 0, unsupported: 0, sourceName: "Example")
        }
        for _ in 0..<3 {
            let activity = NSUserActivity(activityType: ASCredentialExchangeActivity)
            activity.userInfo = [ASCredentialImportToken: UUID()]
            exchange.receive(activity)
        }
        window.layoutEditor()
        XCTAssertTrue(exchange.hasPending)
        XCTAssertNil(window.attachedSheet, "an unfinished login keeps them waiting")
        try window.cancel()
        // Each review closes before the next one opens, until none waits.
        for left in [2, 1, 0] {
            try await eventually("a review opens with \(left) more waiting") { window.attachedSheet != nil && exchange.hasPending == (left > 0) }
            let sheet = window.attachedSheet
            try window.cancel()
            try await eventually("the review closes") { window.attachedSheet !== sheet }
        }
        try await eventually("nothing is left") { window.attachedSheet == nil }
    }

    /// What another app sent holds passwords, so nothing of it may outlast the open window.
    func testClosingTurningOffOrLockingForgetsIncomingPasswords() async throws {
        for way in ["lock", "close", "turn off"] {
            let presenter = try await openEditor(.login)
            let window = try XCTUnwrap(presenter.window), passwords = presenter.passwords
            let exchange = PasswordsExchange.shared
            let (present, importer) = (exchange.present, exchange.importer)
            exchange.present = {}
            defer { exchange.present = present; exchange.importer = importer; while exchange.next() != nil {} }
            var asked = 0, replies: [CheckedContinuation<Void, Never>] = []
            exchange.importer = { _ in
                asked += 1
                if asked == 2 { await withCheckedContinuation { replies.append($0) } }
                return VaultImportFile(format: .credentialExchange, records: [VaultImportRecord(title: "Example", username: "ann", password: "first")],
                                       withoutPassword: 0, verificationCodes: 0, unsupported: 0, sourceName: "Example")
            }
            for _ in 0..<3 {
                let activity = NSUserActivity(activityType: ASCredentialExchangeActivity)
                activity.userInfo = [ASCredentialImportToken: UUID()]
                exchange.receive(activity)
            }
            for _ in 0..<50 { await Task.yield() }
            XCTAssertEqual(asked, 0, "an unfinished login is open, so nothing can be reviewed yet: \(way)")
            try window.cancel()
            try await eventually("the first review opens") { window.attachedSheet != nil }
            XCTAssertEqual(asked, 1, "the others wait unread: \(way)")
            let review = window.attachedSheet
            try window.cancel()
            try await eventually("the second is on its way") { window.attachedSheet !== review && asked == 2 && !replies.isEmpty }

            switch way {
            case "lock": presenter.lock()
            case "close": window.close()
            default: passwords.isEnabled = false
            }
            replies.forEach { $0.resume() }
            for _ in 0..<50 { await Task.yield() }
            XCTAssertFalse(exchange.isReceiving, way)
            let (file, error) = exchange.take()
            XCTAssertNil(file, "what was read is gone: \(way)")
            XCTAssertEqual(error, PasswordsExchange.lockedMessage, way)
            XCTAssertEqual(exchange.hasPending, way != "turn off", "an export nobody read waits for the next unlock: \(way)")
            XCTAssertEqual(asked, 2, way)
            while exchange.next() != nil {}
            presenter.window?.close()
        }
    }

    func testAnExportThatArrivesWhileLockedOpensAfterUnlocking() async throws {
        let passwords = try await makePasswords(CountingPresence(clock: clock))
        let presenter = PasswordsWindowPresenter(passwords: passwords), exchange = PasswordsExchange.shared
        addTeardownBlock { @MainActor in presenter.window?.close() }
        let (present, importer) = (exchange.present, exchange.importer)
        exchange.present = {}
        defer { exchange.present = present; exchange.importer = importer; while exchange.next() != nil {} }
        var asked = 0
        exchange.importer = { _ in
            asked += 1
            return VaultImportFile(format: .credentialExchange, records: [VaultImportRecord(title: "Example", username: "ann", password: "first")],
                                   withoutPassword: 0, verificationCodes: 0, unsupported: 0, sourceName: "Example")
        }
        let activity = NSUserActivity(activityType: ASCredentialExchangeActivity)
        activity.userInfo = [ASCredentialImportToken: UUID()]
        exchange.receive(activity)
        presenter.show()
        presenter.lock()
        let window = try XCTUnwrap(presenter.window)
        window.layoutEditor()
        XCTAssertEqual(asked, 0)
        XCTAssertNil(window.attachedSheet)
        _ = await passwords.unlockWindow()
        try await eventually("the review opens") { window.attachedSheet != nil }
        XCTAssertEqual(asked, 1)
        XCTAssertFalse(exchange.hasPending)
        try window.cancel()
        try await eventually("the review closes") { window.attachedSheet == nil }
    }

    #if DEBUG
    /// One redraw read the warnings about four times, and each time looked at every password again.
    func testDrawingTheWindowWorksOutEachWarningOnce() async throws {
        let passwords = try await makePasswords(CountingPresence(clock: clock))
        for index in 0..<200 { try passwords.vault.add(VaultEdit(sites: ["https://site\(index).example"], password: "password\(index)")) }
        _ = await passwords.unlockWindow()
        let presenter = PasswordsWindowPresenter(passwords: passwords)
        addTeardownBlock { @MainActor in presenter.window?.close() }
        let start = passwords.vault.securityChecks
        presenter.show()
        let window = try XCTUnwrap(presenter.window)
        try await eventually("the list is drawn") { window.layoutEditor(); return passwords.vault.securityChecks > start }
        for _ in 0..<5 { window.layoutEditor(); try await Task.sleep(for: .milliseconds(40)) }
        let checks = passwords.vault.securityChecks - start
        print("PASSWORDS_SECURITY_CHECKS \(checks) for 200 logins")
        XCTAssertEqual(checks, 200)
    }
    #endif

    func testSetupLinkWaitsForSaveAndImportClosesEditor() async throws {
        let presenter = try await openEditor(.login)
        let window = try XCTUnwrap(presenter.window)
        let setup = PasswordsCodeSetup.shared
        let present = setup.present
        setup.present = {}
        defer { setup.present = present; _ = setup.take() }
        try window.type("Example", in: .title)
        let link = try XCTUnwrap(URL(string: "otpauth://totp/Example?secret=JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP"))
        XCTAssertTrue(setup.receive(link))
        window.layoutEditor()
        XCTAssertNotNil(setup.pending)
        XCTAssertNil(window.attachedSheet)
        try window.save()
        try await eventually("setup link taken") { setup.pending == nil && window.attachedSheet != nil }
        try window.cancel()
        try await eventually("review dismissed") { window.attachedSheet == nil }
        presenter.state.newItemRequest = .login
        try await eventually("new edit") { window.field(.password) != nil }
        try window.type("unsaved", in: .password)
        presenter.state.importRequested = true
        window.layoutEditor()
        try await window.confirm("Discard")
        try await eventually("import replaces edit") { window.field(.title) == nil && window.attachedSheet != nil }
        XCTAssertEqual(presenter.passwords.vault.entries.count, 1)
        try window.cancel()
        try await eventually("import dismissed") { window.attachedSheet == nil }
    }
}

private enum EditorField: Equatable {
    case title, username, password, code, website(Int)
}

@MainActor private extension NSWindow {
    func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }

    func field(_ id: EditorField) -> NSTextField? {
        guard let contentView else { return nil }
        let fields = views(contentView).compactMap { $0 as? NSTextField }.filter(\.isEditable)
        switch id {
        case .title: return fields.first { ["GitHub", "Wi-Fi at home"].contains($0.placeholderString ?? "") }
        case .username: return fields.first { $0.placeholderString == "Email or user name" }
        case .password: return fields.first { $0.placeholderString == "Password" }
        case .code: return fields.first { $0.placeholderString == PasswordsCodeText.fieldPrompt }
        case .website(let index):
            let sites = fields.filter { $0.placeholderString == "example.com" }
                .sorted { $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY }
            return sites.dropFirst(index).first
        }
    }

    @discardableResult
    func type(_ value: String, in id: EditorField) throws -> NSTextView {
        let control = try XCTUnwrap(field(id), String(describing: id))
        XCTAssertTrue(makeFirstResponder(control))
        let editor = try XCTUnwrap(control.currentEditor() as? NSTextView)
        XCTAssertTrue(firstResponder === editor)
        editor.insertText(value, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        return editor
    }

    func marker(_ name: String) -> NSView? {
        let roots = [contentView].compactMap { $0 } + (toolbar?.items.compactMap(\.view) ?? [])
        return roots.flatMap(views).first { $0.identifier?.rawValue == name && !$0.bounds.isEmpty }
    }

    func layoutEditor() {
        contentView?.layoutSubtreeIfNeeded()
        displayIfNeeded()
    }

    func save(twice: Bool = false) throws { try shortcut("\r", code: 36, modifiers: .command, twice: twice) }
    func cancel() throws { try (attachedSheet ?? self).shortcut("\u{1b}", code: 53, modifiers: []) }

    private func shortcut(_ key: String, code: UInt16, modifiers: NSEvent.ModifierFlags, twice: Bool = false) throws {
        layoutEditor()
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber, context: nil,
            characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
        XCTAssertTrue(performKeyEquivalent(with: event))
        if twice { _ = performKeyEquivalent(with: event) }
        layoutEditor()
    }

    func confirm(_ name: String) async throws {
        func button() -> NSButton? {
            attachedSheet?.contentView.flatMap { views($0).compactMap { $0 as? NSButton }.first { $0.title == name } }
        }
        try await eventually(name) { button() != nil }
        try XCTUnwrap(button()).performClick(nil)
        layoutEditor()
    }

    /// The banner's Undo is the only system button in it: × has a style of its own.
    func pressUndo() throws {
        let banner = try XCTUnwrap(marker("passwordsUndoBanner")), root = try XCTUnwrap(contentView)
        let frame = banner.convert(banner.bounds, to: nil)
        let undo = views(root).compactMap { $0 as? NSButton }.first {
            let button = $0.convert($0.bounds, to: nil)
            return frame.contains(NSPoint(x: button.midX, y: button.midY))
        }
        try XCTUnwrap(undo, "Undo").performClick(nil)
    }

    func press(_ name: String) async throws {
        layoutEditor()
        try await eventually(name) { self.marker(name) != nil }
        let marker = try XCTUnwrap(marker(name))
        let point = marker.convert(NSPoint(x: marker.bounds.midX, y: marker.bounds.midY), to: nil)
        let root = try XCTUnwrap(contentView?.superview)
        if let button = views(root).compactMap({ $0 as? NSButton }).first(where: {
            !$0.isHiddenOrHasHiddenAncestor && $0.convert($0.bounds, to: nil).contains(point)
        }) {
            button.performClick(nil)
        } else {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSApp.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)))
            }
        }
        layoutEditor()
    }
}
