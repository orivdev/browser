import AppKit
import BrowserEngine
import OrivVault
import SwiftUI
import XCTest
@testable import PersonalBrowser

@MainActor private final class CountingPresence: PasswordPresence {
    var approves = true
    private(set) var requests: [String] = []
    let clock: TestClock
    init(clock: TestClock) { self.clock = clock }
    func verify(reason: String) async -> PresenceProof? {
        requests.append(reason)
        return approves ? PresenceProof(verifiedAt: clock.now) : nil
    }
}

private final class TestClock: @unchecked Sendable {
    var now = Date()
}

@MainActor final class PasswordsWindowTests: BackgroundUITestCase {
    private let clock = TestClock()

    private func makePasswords(_ presence: CountingPresence) async throws -> OrivPasswords {
        addTeardownBlock { @MainActor in
            PasswordForms.isEnabled = false
            PasswordForms.handler = nil
        }
        var configuration = OrivPasswords.Configuration.testing(presence: presence)
        let clock = clock
        configuration.now = { clock.now }
        let passwords = OrivPasswords(configuration)
        passwords.isEnabled = true
        try await eventually("vault opens") { passwords.isReady }
        return passwords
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
        XCTAssertEqual(PasswordImportText.skippedLines(plan.file).count, 2)
        let result = try XCTUnwrap(passwords.apply(plan, replacingConflicts: true))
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
