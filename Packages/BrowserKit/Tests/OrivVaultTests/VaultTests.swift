import Foundation
@testable import OrivVault
import Synchronization
import XCTest

private final class TestClock: Sendable {
    private let date = Mutex(Date(timeIntervalSinceReferenceDate: 800_000_000))
    var now: Date { date.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { date.withLock { $0 += seconds } }
}

@MainActor final class VaultTests: XCTestCase {
    private let clock = TestClock()
    private let github = URL(string: "https://github.com/login")!

    private func makeVault(_ storage: any VaultStorage = MemoryVaultStorage(), key: VaultKey = .generate()) throws -> Vault {
        let clock = clock
        let vault = Vault(storage: storage, now: { clock.now })
        try vault.unlock(with: key)
        return vault
    }

    private var fresh: VaultRequester { .person(PresenceProof(verifiedAt: clock.now)) }

    func testLockedVaultShowsNothingAndRefusesChanges() throws {
        let vault = Vault(storage: MemoryVaultStorage())
        XCTAssertTrue(vault.isLocked)
        XCTAssertEqual(vault.entries, [])
        XCTAssertThrowsError(try vault.add(VaultEdit(sites: ["github.com"]))) { XCTAssertEqual($0 as? VaultError, .locked) }

        try vault.unlock(with: .generate())
        let entry = try vault.add(VaultEdit(sites: ["github.com"], username: "octo", password: "pw"))
        vault.lock()
        XCTAssertEqual(vault.entries, [])
        XCTAssertThrowsError(try vault.reveal(entry.id, for: fresh)) { XCTAssertEqual($0 as? VaultError, .locked) }
    }

    func testEntriesListWithoutSecretsAndTitlesComeFromTheSite() throws {
        let vault = try makeVault()
        let entry = try vault.add(VaultEdit(sites: ["https://www.example.com/sign-in"], username: "ann", password: "pw", notes: "pin 1234"))
        XCTAssertEqual(entry.title, "example.com")
        XCTAssertEqual(entry.sites, ["https://www.example.com"])
        XCTAssertTrue(entry.hasPassword)
        try vault.add(VaultEdit(title: "Bank", notes: "safe combination"), kind: .note)
        XCTAssertEqual(vault.entries.map(\.title), ["Bank", "example.com"])
        XCTAssertFalse(String(describing: vault.entries).contains("1234"))
    }

    func testPagesListExactHostLoginsFirstAndNeverOtherSitesOrDowngrades() throws {
        let vault = try makeVault()
        let main = try vault.add(VaultEdit(title: "main", sites: ["https://github.com"], username: "a", password: "1"))
        clock.advance(10)
        let gist = try vault.add(VaultEdit(title: "gist", sites: ["https://gist.github.com"], username: "b", password: "2"))
        try vault.add(VaultEdit(title: "other", sites: ["https://gitlab.com"], username: "c", password: "3"))
        try vault.add(VaultEdit(title: "note", notes: "github.com"), kind: .note)

        XCTAssertEqual(vault.entries(for: github).map(\.id), [main.id, gist.id], "exact host ahead of the newer same-site login")
        XCTAssertEqual(vault.entries(for: URL(string: "https://gist.github.com/x")!).map(\.id), [gist.id, main.id])
        XCTAssertEqual(vault.entries(for: URL(string: "http://github.com/login")!), [], "HTTPS logins never go to plain HTTP")
        XCTAssertEqual(vault.entries(for: URL(string: "https://github.com.evil.example/")!), [])
        try vault.moveToRecentlyDeleted(main.id)
        XCTAssertEqual(vault.entries(for: github).map(\.id), [gist.id])
    }

    func testRevealNeedsARecentPresenceCheckAndAgentsAreAlwaysRefused() throws {
        let vault = try makeVault()
        let entry = try vault.add(VaultEdit(sites: ["github.com"], username: "octo", password: "s3cret"))
        XCTAssertEqual(try vault.reveal(entry.id, for: fresh), "s3cret")

        let proof = PresenceProof(verifiedAt: clock.now)
        clock.advance(Vault.presenceLifetime + 1)
        XCTAssertThrowsError(try vault.reveal(entry.id, for: .person(proof))) { XCTAssertEqual($0 as? VaultAccessError, .presenceRequired) }
        let future = PresenceProof(verifiedAt: clock.now.addingTimeInterval(600))
        XCTAssertThrowsError(try vault.reveal(entry.id, for: .person(future))) { XCTAssertEqual($0 as? VaultAccessError, .presenceRequired) }
        XCTAssertThrowsError(try vault.reveal(entry.id, for: .agent(id: "agent"))) { XCTAssertEqual($0 as? VaultAccessError, .agentsCannotReadSecrets) }
    }

    func testSuggestionsIdentifyTheSavedHostOnlyForAnotherHostOnTheSite() throws {
        let vault = try makeVault()
        try vault.add(VaultEdit(title: "Mail", sites: ["unrelated.test", "accounts.example.com"], password: "pw"))
        let page = URL(string: "https://mail.example.com")!
        XCTAssertEqual(vault.entries(for: page).first?.otherHost, "accounts.example.com")
        XCTAssertNil(vault.entries.first?.otherHost)
        for host in ["accounts.example.com", "www.accounts.example.com"] {
            XCTAssertNil(try XCTUnwrap(vault.entries(for: URL(string: "https://\(host)")!).first).otherHost)
        }
        try vault.add(VaultEdit(sites: ["other.example.com", "www.mail.example.com"], password: "other"))
        let entries = vault.entries(for: page)
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries.compactMap(\.otherHost), ["accounts.example.com"])
    }

    func testCredentialsAreReleasedOnlyForPagesOnTheLoginsSite() throws {
        let vault = try makeVault()
        let entry = try vault.add(VaultEdit(sites: ["github.com"], username: "octo", password: "s3cret"))
        let credential = try vault.credential(entry.id, for: URL(string: "https://github.com/login?next=/")!, requester: fresh)
        XCTAssertEqual(credential.origin, "https://github.com")
        XCTAssertEqual(credential.username, "octo")
        XCTAssertEqual(credential.password, "s3cret")
        XCTAssertEqual(try vault.credential(entry.id, for: URL(string: "https://api.github.com/")!, requester: fresh).origin, "https://api.github.com")

        for page in ["https://github.com.evil.example/login", "https://evil.example/github.com", "http://github.com/login", "file:///tmp/github.com"] {
            XCTAssertThrowsError(try vault.credential(entry.id, for: URL(string: page)!, requester: fresh), page) {
                XCTAssertEqual($0 as? VaultAccessError, .siteMismatch)
            }
        }
        XCTAssertThrowsError(try vault.credential(entry.id, for: github, requester: .agent(id: "agent"))) {
            XCTAssertEqual($0 as? VaultAccessError, .agentAccessNotGranted)
        }
        let stale = PresenceProof(verifiedAt: clock.now.addingTimeInterval(-Vault.presenceLifetime - 1))
        XCTAssertThrowsError(try vault.credential(entry.id, for: github, requester: .person(stale))) {
            XCTAssertEqual($0 as? VaultAccessError, .presenceRequired)
        }
        let note = try vault.add(VaultEdit(title: "n", sites: ["github.com"], notes: "x"), kind: .note)
        XCTAssertThrowsError(try vault.credential(note.id, for: github, requester: fresh)) { XCTAssertEqual($0 as? VaultAccessError, .notALogin) }
    }

    func testCodeOnlyLoginKeepsItsSetupAndUsesThePageAndClock() throws {
        let vault = try makeVault()
        let page = try XCTUnwrap(URL(string: "https://example.com/verify"))
        let setup = try XCTUnwrap(OneTimeCodeSetup("jbsw y3dp-ehpk 3pxp"))
        let login = try vault.add(VaultEdit(sites: ["example.com"], username: "ann", oneTimeCode: "jbsw y3dp-ehpk 3pxp"))
        XCTAssertEqual(try vault.open(vault.sealed(login.id)).oneTimeCode, setup.link)
        XCTAssertFalse(login.hasPassword)
        XCTAssertEqual(vault.codeEntries(for: page).map(\.id), [login.id])
        for address in ["http://example.com/verify", "https://example.org/verify"] {
            let other = try XCTUnwrap(URL(string: address))
            XCTAssertTrue(vault.codeEntries(for: other).isEmpty)
            XCTAssertThrowsError(try vault.oneTimeCode(login.id, for: other, requester: fresh)) {
                XCTAssertEqual($0 as? VaultAccessError, .siteMismatch)
            }
        }
        let person = fresh
        let code = try vault.oneTimeCode(login.id, for: page, requester: person)
        XCTAssertEqual(code.code, setup.code(at: clock.now))
        XCTAssertEqual(code.expiresAt, setup.expiry(after: clock.now))
        clock.advance(Vault.presenceLifetime + 1)
        XCTAssertThrowsError(try vault.oneTimeCode(login.id, for: page, requester: person)) {
            XCTAssertEqual($0 as? VaultAccessError, .presenceRequired)
        }
        XCTAssertEqual(try vault.oneTimeCode(login.id, for: page, requester: fresh).code, setup.code(at: clock.now))
    }

    func testEditsKeepOldPasswordsInHistory() throws {
        let key = VaultKey.generate()
        let vault = try makeVault(key: key)
        let entry = try vault.add(VaultEdit(sites: ["github.com"], username: "octo", password: "first"))
        clock.advance(60)
        try vault.update(entry.id, with: VaultEdit(password: "second"))
        clock.advance(60)
        try vault.update(entry.id, with: VaultEdit(username: "octocat", password: "second"))
        XCTAssertEqual(vault.entry(entry.id)?.username, "octocat")
        XCTAssertEqual(try vault.reveal(entry.id, for: fresh), "second")
        let item = try vault.sealed(entry.id).open(with: key)
        XCTAssertEqual(item.passwordHistory.map(\.password), ["first"])
        XCTAssertEqual(item.fieldDates[.username], clock.now)
        XCTAssertEqual(item.fieldDates[.password], clock.now.addingTimeInterval(-60))
    }

    func testRecentlyDeletedRestoresAndEmptiesAfterThirtyDays() throws {
        let vault = try makeVault()
        let kept = try vault.add(VaultEdit(title: "kept", sites: ["a.example"]))
        let gone = try vault.add(VaultEdit(title: "gone", sites: ["b.example"]))
        try vault.moveToRecentlyDeleted(kept.id)
        try vault.moveToRecentlyDeleted(gone.id)
        XCTAssertEqual(vault.entries, [])
        XCTAssertEqual(Set(vault.recentlyDeleted.map(\.id)), [kept.id, gone.id])
        try vault.restore(kept.id)
        XCTAssertEqual(vault.entries.map(\.id), [kept.id])

        XCTAssertFalse(try vault.deletePermanently(kept.id))
        XCTAssertNotNil(vault.entry(kept.id), "only items in Recently Deleted can be removed for good")
        clock.advance(Vault.recentlyDeletedLifetime - 60)
        XCTAssertEqual(try vault.purgeExpired(), 0)
        clock.advance(120)
        XCTAssertEqual(try vault.purgeExpired(), 1)
        XCTAssertNil(vault.entry(gone.id))
        XCTAssertEqual(vault.recentlyDeleted, [])
    }

    func testItemsPersistAcrossLaunchesAndOnlyOpenWithTheRightKey() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("OrivVault-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = VaultKey.generate()
        let first = try makeVault(DirectoryVaultStorage(directory: directory), key: key)
        let entry = try first.add(VaultEdit(sites: ["github.com"], username: "octo", password: "s3cret"))
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(files, ["\(entry.id.uuidString).vaultitem"])
        let onDisk = try Data(contentsOf: directory.appendingPathComponent(files[0]))
        XCTAssertNil(onDisk.range(of: Data("s3cret".utf8)))
        XCTAssertNil(onDisk.range(of: Data("github".utf8)))

        let stray = directory.appendingPathComponent("\(UUID().uuidString).vaultitem")
        try Data("from a newer version".utf8).write(to: stray)

        let relaunched = Vault(storage: DirectoryVaultStorage(directory: directory))
        XCTAssertThrowsError(try relaunched.unlock(with: .generate())) { XCTAssertEqual($0 as? VaultError, .wrongKey) }
        XCTAssertTrue(relaunched.isLocked)
        try relaunched.unlock(with: key)
        XCTAssertEqual(relaunched.entries.map(\.id), [entry.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: stray.path), "unreadable files are never deleted")

        try relaunched.moveToRecentlyDeleted(entry.id)
        try relaunched.deletePermanently(entry.id)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [stray.lastPathComponent])
    }

    func testItemsFromOtherKeysOrVersionsAreCountedAndKept() throws {
        let key = VaultKey.generate()
        let other = try SealedItem.seal(VaultItem(title: "other key"), with: .generate())
        let future = SealedItem(id: UUID(), format: 2, keyID: key.identifier, ciphertext: Data([1, 2, 3]))
        let ours = try SealedItem.seal(VaultItem(title: "ours"), with: key)
        let storage = MemoryVaultStorage([other, future, ours])
        let vault = try makeVault(storage, key: key)
        XCTAssertEqual(vault.entries.map(\.title), ["ours"])
        XCTAssertEqual(vault.unreadableCount, 2)
        XCTAssertEqual(try storage.loadAll().count, 3)
    }

    func testChangesFromAnotherDeviceMergeFieldByField() throws {
        let key = VaultKey.generate()
        let mac = try makeVault(key: key)
        let phone = try makeVault(key: key)
        let entry = try mac.add(VaultEdit(sites: ["github.com"], username: "octo", password: "first"))
        try phone.receive(mac.sealed(entry.id))

        clock.advance(10)
        try mac.update(entry.id, with: VaultEdit(password: "from-mac"))
        clock.advance(10)
        try phone.update(entry.id, with: VaultEdit(username: "octocat"))
        try mac.receive(phone.sealed(entry.id))
        try phone.receive(mac.sealed(entry.id))

        for vault in [mac, phone] {
            XCTAssertEqual(vault.entry(entry.id)?.username, "octocat")
            XCTAssertEqual(try vault.reveal(entry.id, for: fresh), "from-mac")
        }
        XCTAssertEqual(try mac.sealed(entry.id).open(with: key), try phone.sealed(entry.id).open(with: key))
        XCTAssertThrowsError(try mac.receive(SealedItem.seal(VaultItem(), with: .generate()))) {
            XCTAssertEqual($0 as? VaultCryptoError, .wrongKey)
        }
    }
}
