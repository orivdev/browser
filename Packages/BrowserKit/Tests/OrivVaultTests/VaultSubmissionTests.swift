import Foundation
@testable import OrivVault
import XCTest

@MainActor final class VaultSubmissionTests: XCTestCase {
    private let page = URL(string: "https://github.com/login")!

    private func makeVault() throws -> Vault {
        let vault = Vault(storage: MemoryVaultStorage())
        try vault.unlock(with: .generate())
        return vault
    }

    private func submission(_ username: String, _ password: String, page: URL? = nil) -> VaultSubmission {
        VaultSubmission(page: page ?? self.page, username: username, password: password)
    }

    func testNewLoginsAreSavedForThePageOrigin() throws {
        let vault = try makeVault()
        let sent = submission(" octo@example.com ", "first")
        XCTAssertEqual(vault.plan(for: sent), .new)
        let entry = try XCTUnwrap(vault.save(sent, as: .new))
        XCTAssertEqual(entry.sites, ["https://github.com"])
        XCTAssertEqual(entry.username, "octo@example.com")
        XCTAssertEqual(vault.plan(for: sent), .unchanged(entry.id))
        XCTAssertEqual(vault.plan(for: submission("OCTO@example.com", "first")), .unchanged(entry.id), "usernames ignore case")
    }

    func testChangedPasswordsUpdateTheSameAccountOnly() throws {
        let vault = try makeVault()
        let octo = try XCTUnwrap(vault.save(submission("octo", "first"), as: .new))
        let other = submission("hubot", "second")
        XCTAssertEqual(vault.plan(for: other), .new)
        let changed = submission("octo", "second")
        XCTAssertEqual(vault.plan(for: changed), .updatePassword(octo.id))
        try vault.save(changed, as: .updatePassword(octo.id))
        XCTAssertEqual(vault.plan(for: changed), .unchanged(octo.id))
        XCTAssertEqual(vault.entries.count, 1)
    }

    func testAPasswordAloneUpdatesTheSitesOnlyLogin() throws {
        let vault = try makeVault()
        let octo = try XCTUnwrap(vault.save(submission("octo", "first"), as: .new))
        XCTAssertEqual(vault.plan(for: submission("", "first")), .unchanged(octo.id))
        XCTAssertEqual(vault.plan(for: submission("", "second")), .updatePassword(octo.id))
        try vault.save(submission("hubot", "third"), as: .new)
        XCTAssertEqual(vault.plan(for: submission("", "fourth")), .new, "two logins: the password alone can't say which one")
    }

    func testAStrongPasswordSavedBeforeSignUpLearnsItsUsername() throws {
        let vault = try makeVault()
        let saved = try XCTUnwrap(vault.save(submission("", "kodbyp-3exhuc-Fazhoq"), as: .new))
        let signUp = submission("new-user", "kodbyp-3exhuc-Fazhoq")
        XCTAssertEqual(vault.plan(for: signUp), .addUsername(saved.id))
        try vault.save(signUp, as: .addUsername(saved.id))
        XCTAssertEqual(vault.entry(saved.id)?.username, "new-user")
        XCTAssertEqual(vault.plan(for: signUp), .unchanged(saved.id))
    }

    func testAStrongPasswordForASavedLoginIsKeptWithoutReplacingIt() throws {
        let vault = try makeVault()
        let octo = try XCTUnwrap(vault.save(submission("octo", "old"), as: .new))
        try vault.keepGenerated(submission("octo", "new-strong"))
        XCTAssertEqual(vault.entries.count, 1)
        XCTAssertNotNil(vault.entry(octo.id)?.pendingPasswordDate)
        let person = VaultRequester.person(PresenceProof(verifiedAt: .now))
        XCTAssertEqual(try vault.reveal(octo.id, for: person), "old")
        XCTAssertEqual(try vault.revealPending(octo.id, for: person), "new-strong")
        XCTAssertThrowsError(try vault.revealPending(octo.id, for: .agent(id: "a")))
        XCTAssertThrowsError(try vault.revealPending(octo.id, for: .person(PresenceProof(verifiedAt: .now.addingTimeInterval(-120)))))

        // It survives being sealed and opened, as after a restart or on another device.
        let sealed = try vault.sealed(octo.id)
        XCTAssertEqual(try vault.open(sealed).pendingPassword, "new-strong")

        try vault.confirmPending(octo.id)
        XCTAssertEqual(try vault.reveal(octo.id, for: person), "new-strong")
        XCTAssertNil(vault.entry(octo.id)?.pendingPasswordDate)
        XCTAssertEqual(try vault.revealHistory(octo.id, at: 0, for: person), "old")

        try vault.keepGenerated(submission("octo", "another"))
        try vault.discardPending(octo.id)
        XCTAssertNil(vault.entry(octo.id)?.pendingPasswordDate)
        XCTAssertEqual(try vault.reveal(octo.id, for: person), "new-strong")
        XCTAssertEqual(try vault.revealHistory(octo.id, at: 0, for: person), "another", "a wrong answer can be undone")

        try vault.keepGenerated(submission("fresh", "sign-up"))
        XCTAssertEqual(vault.entries.count, 2, "a new account is saved at once")
    }

    func testSubmissionsNeverMatchOtherSitesOrPlainHTTP() throws {
        let vault = try makeVault()
        try vault.save(submission("octo", "first"), as: .new)
        XCTAssertEqual(vault.plan(for: submission("octo", "first", page: URL(string: "https://gitlab.com")!)), .new)
        XCTAssertEqual(vault.plan(for: submission("octo", "first", page: URL(string: "http://github.com")!)), .new)
        XCTAssertNil(vault.plan(for: submission("octo", "", page: page)), "nothing to save without a password")
        XCTAssertNil(vault.plan(for: submission("octo", "pw", page: URL(string: "file:///tmp/a.html")!)))
    }

    func testLocalFixturesAreSavable() throws {
        let vault = try makeVault()
        let local = URL(string: "http://127.0.0.1:8768/login")!
        let entry = try XCTUnwrap(vault.save(submission("demo", "pw", page: local), as: .new))
        XCTAssertEqual(entry.sites, ["http://127.0.0.1:8768"])
        XCTAssertEqual(vault.entries(for: local).map(\.id), [entry.id])
    }

    func testSubmissionsNeverPrintThePassword() {
        let sent = submission("octo", "hunter2-secret")
        XCTAssertFalse(String(describing: sent).contains("hunter2"))
        XCTAssertFalse(String(reflecting: sent).contains("hunter2"))
        var dumped = ""
        dump(sent, to: &dumped)
        XCTAssertFalse(dumped.contains("hunter2"))
    }
}
