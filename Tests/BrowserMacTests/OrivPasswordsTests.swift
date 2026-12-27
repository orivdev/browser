import AppKit
import BrowserEngine
import OrivVault
import Synchronization
import WebKit
import XCTest
@testable import PersonalBrowser

@MainActor private final class ApprovingPresence: PasswordPresence {
    var approves = true
    private(set) var requests: [String] = []
    func verify(reason: String) async -> PresenceProof? {
        requests.append(reason)
        return approves ? PresenceProof(verifiedAt: .now) : nil
    }
}

/// Approves with the vault's own, shifted clock.
@MainActor private struct ShiftedPresence: PasswordPresence {
    let start: Date, edge: Date
    func verify(reason: String) async -> PresenceProof? {
        PresenceProof(verifiedAt: edge.addingTimeInterval(Date.now.timeIntervalSince(start)))
    }
}

@MainActor private final class RecordingForms: PasswordFormsHandler {
    var focus: PasswordFormFocus?
    var submissions: [PasswordFormSubmission] = []
    var keys: [PasswordFormKey] = []
    func passwordForms(_ forms: PasswordForms, in tab: BrowserTab, didFocus focus: PasswordFormFocus?) { self.focus = focus }
    func passwordForms(_ forms: PasswordForms, in tab: BrowserTab, didSubmit submission: PasswordFormSubmission) { submissions.append(submission) }
    func passwordForms(_ forms: PasswordForms, in tab: BrowserTab, didPress key: PasswordFormKey) { keys.append(key) }
    func passwordFormsDidType(_ forms: PasswordForms, in tab: BrowserTab) {}
}

private final class LeakRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var prefixes: [String] = []
    func append(_ prefix: String) { lock.withLock { prefixes.append(prefix) } }
    var all: [String] { lock.withLock { prefixes } }
}

@MainActor final class OrivPasswordsTests: BackgroundUITestCase {
    private let site = URL(string: "https://github.com")!
    private let fixture = "http://127.0.0.1:8768"

    private func makePasswords(presence: ApprovingPresence = ApprovingPresence()) async throws -> OrivPasswords {
        restoreFormsAfterTest()
        let passwords = OrivPasswords(.testing(presence: presence))
        passwords.isEnabled = true
        try await eventually("vault opens") { passwords.isReady }
        return passwords
    }

    /// Oriv Passwords switches the app-wide form script on; later tests must start with it off.
    private func restoreFormsAfterTest() {
        addTeardownBlock { @MainActor in
            PasswordForms.isEnabled = false
            PasswordForms.handler = nil
        }
    }

    private func login(_ username: String, _ password: String, kind: PasswordFormSubmission.Kind = .login,
                       origin: URL? = nil) -> PasswordFormSubmission {
        PasswordFormSubmission(kind: kind, username: username, password: password, origin: origin ?? site)
    }

    // MARK: Model

    func testOffByDefaultAndTurningOffLocksTheVault() async throws {
        restoreFormsAfterTest()
        let passwords = OrivPasswords(.testing(presence: ApprovingPresence()))
        XCTAssertFalse(passwords.isEnabled)
        XCTAssertEqual(passwords.status, .off)
        XCTAssertFalse(PasswordForms.isEnabled)
        passwords.isEnabled = true
        XCTAssertTrue(PasswordForms.isEnabled)
        try await eventually("vault opens") { passwords.isReady }
        XCTAssertEqual(passwords.syncStatus, .thisDeviceOnly)
        passwords.isEnabled = false
        XCTAssertEqual(passwords.status, .off)
        XCTAssertTrue(passwords.vault.isLocked)
        XCTAssertFalse(PasswordForms.isEnabled)
    }

    func testUpdatePromptRechecksAfterTheLoginWasDeleted() async throws {
        let passwords = try await makePasswords()
        let entry = try passwords.vault.add(VaultEdit(sites: ["example.test"], username: "user", password: "first"))
        let tab = UUID()
        passwords.submitted(login("user", "second", origin: URL(string: "https://example.test")), tabID: tab)
        let update = try XCTUnwrap(passwords.prompt(for: tab))
        XCTAssertTrue(update.isUpdate)
        try passwords.vault.moveToRecentlyDeleted(entry.id)
        XCTAssertFalse(passwords.accept(update))
        let replacement = try XCTUnwrap(passwords.prompt(for: tab))
        XCTAssertFalse(replacement.isUpdate)
        XCTAssertNotEqual(update.id, replacement.id)
        XCTAssertFalse(passwords.accept(update))
        XCTAssertTrue(passwords.accept(replacement))
        XCTAssertEqual(passwords.vault.entries.count, 1)
        XCTAssertNotEqual(passwords.vault.entries.first?.id, entry.id)
        XCTAssertEqual(passwords.vault.recentlyDeleted.first?.id, entry.id)
    }

    func testGeneratedPasswordWriteFailureKeepsOneRetryCardThroughSubmission() async throws {
        restoreFormsAfterTest()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var config = OrivPasswords.Configuration.testing(presence: ApprovingPresence())
        config.directory = root
        let passwords = OrivPasswords(config)
        defer { passwords.isEnabled = false }
        passwords.isEnabled = true
        try await eventually("vault opens") { passwords.isReady }
        let items = root.appendingPathComponent("Items")
        try FileManager.default.removeItem(at: items)
        try Data().write(to: items)
        let tab = UUID()
        let origin = try XCTUnwrap(URL(string: "https://example.test"))
        XCTAssertFalse(passwords.saveGenerated("generated", username: "", origin: origin, tabID: tab))
        let card = try XCTUnwrap(passwords.prompt(for: tab))
        XCTAssertTrue(card.saveFailed)
        XCTAssertEqual(card.submission.page, origin)
        XCTAssertFalse(passwords.accept(card))
        let form = login("user", "generated", kind: .signup, origin: origin)
        passwords.submitted(form, tabID: tab)
        XCTAssertEqual(passwords.prompt(for: tab)?.id, card.id)
        XCTAssertTrue(passwords.prompt(for: tab)?.saveFailed == true)
        try FileManager.default.removeItem(at: items)
        XCTAssertTrue(passwords.accept(card))
        XCTAssertEqual(passwords.vault.entries.first?.username, "user")
        passwords.submitted(form, tabID: tab)
        XCTAssertNil(passwords.prompt(for: tab))
        XCTAssertEqual(passwords.vault.entries.count, 1)
        XCTAssertTrue(passwords.saveGenerated("another", username: "other", origin: origin, tabID: tab))
        XCTAssertNil(passwords.prompt(for: tab))
    }

    func testGeneratedPasswordCanBeRetriedWhenVaultFinishesOpening() async throws {
        restoreFormsAfterTest()
        let passwords = OrivPasswords(.testing(presence: ApprovingPresence()))
        let tab = UUID()
        let origin = try XCTUnwrap(URL(string: "https://example.test"))
        passwords.isEnabled = true
        XCTAssertFalse(passwords.saveGenerated("generated", username: "user", origin: origin, tabID: tab))
        let card = try XCTUnwrap(passwords.prompt(for: tab))
        XCTAssertTrue(card.saveFailed)
        XCTAssertFalse(passwords.accept(card))
        try await eventually("vault opens") { passwords.isReady }
        XCTAssertTrue(passwords.accept(card))
        XCTAssertNil(passwords.prompt(for: tab))
        XCTAssertEqual(passwords.vault.entries.count, 1)
    }

    func testSavePromptSurvivesWriteFailureAndCanRetry() async throws {
        restoreFormsAfterTest()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var config = OrivPasswords.Configuration.testing(presence: ApprovingPresence())
        config.directory = root
        let passwords = OrivPasswords(config)
        defer { passwords.isEnabled = false }
        passwords.isEnabled = true
        try await eventually("vault opens") { passwords.isReady }
        let items = root.appendingPathComponent("Items")
        try FileManager.default.removeItem(at: items)
        try Data().write(to: items)
        let tab = UUID()
        passwords.submitted(login("user", "first", origin: URL(string: "https://example.test")), tabID: tab)
        let prompt = try XCTUnwrap(passwords.prompt(for: tab))
        XCTAssertFalse(passwords.accept(prompt))
        XCTAssertEqual(passwords.prompt(for: tab)?.id, prompt.id)
        XCTAssertTrue(passwords.prompt(for: tab)?.saveFailed == true)
        XCTAssertTrue(passwords.vault.entries.isEmpty)
        try FileManager.default.removeItem(at: items)
        XCTAssertTrue(passwords.accept(prompt))
        XCTAssertNil(passwords.prompt(for: tab))
        XCTAssertEqual(passwords.vault.entries.count, 1)
    }

    #if DEBUG
    /// Opening a thousand passwords took a quarter of a second, during which no window drew.
    func testOpeningReadsPasswordsOffTheMainThread() async throws {
        restoreFormsAfterTest()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let onMain = Mutex<[Bool]>([])
        DirectoryVaultStorage.onLoad.withLock { $0 = { url in
            if url.lastPathComponent == "Items" { onMain.withLock { $0.append(Thread.isMainThread) } }
        } }
        defer { DirectoryVaultStorage.onLoad.withLock { $0 = nil }; try? FileManager.default.removeItem(at: root) }
        var config = OrivPasswords.Configuration.testing(presence: ApprovingPresence())
        config.directory = root
        let passwords = OrivPasswords(config)
        passwords.isEnabled = true
        try await eventually("vault opens") { passwords.isReady }
        try passwords.vault.add(VaultEdit(title: "Saved", username: "user", password: "secret"))
        passwords.isEnabled = false
        passwords.isEnabled = true
        try await eventually("vault opens again") { passwords.isReady }
        XCTAssertEqual(passwords.vault.entries.map(\.title), ["Saved"])
        XCTAssertEqual(onMain.withLock { $0 }, [false, false])
        passwords.isEnabled = false
    }

    func testTurningOffDuringTheReadLeavesTheVaultLocked() async throws {
        restoreFormsAfterTest()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let hasStarted = Mutex(false), goOn = DispatchSemaphore(value: 0)
        var config = OrivPasswords.Configuration.testing(presence: ApprovingPresence())
        config.directory = root
        let passwords = OrivPasswords(config)
        passwords.isEnabled = true
        try await eventually("vault opens") { passwords.isReady }
        try passwords.vault.add(VaultEdit(title: "Saved", username: "user", password: "secret"))
        passwords.isEnabled = false
        DirectoryVaultStorage.onLoad.withLock { $0 = { _ in
            hasStarted.withLock { $0 = true }
            // On the main thread the test itself would stop.
            if !Thread.isMainThread, goOn.wait(timeout: .now() + 10) == .timedOut { XCTFail("The read was never let go on") }
        } }
        defer { DirectoryVaultStorage.onLoad.withLock { $0 = nil }; try? FileManager.default.removeItem(at: root) }
        passwords.isEnabled = true
        try await eventually("the read starts") { hasStarted.withLock { $0 } }
        XCTAssertFalse(passwords.isReady)
        passwords.isEnabled = false
        DirectoryVaultStorage.onLoad.withLock { $0 = nil }
        goOn.signal()
        // Turning it on again opens the vault by a read of its own, whichever of the two ends first.
        passwords.isEnabled = true
        try await eventually("vault opens again") { passwords.isReady }
        XCTAssertEqual(passwords.vault.entries.count, 1)
        passwords.isEnabled = false
        XCTAssertTrue(passwords.vault.isLocked)
        XCTAssertEqual(passwords.status, .off)
    }

    /// The first setup has nothing to read, so its key needn't wait for a turn in the background.
    func testTheFirstSetupOpensAtOnceAndOffersItsRecoveryKey() async throws {
        restoreFormsAfterTest()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), cloud = MemoryCloud()
        let onMain = Mutex<[Bool]>([])
        DirectoryVaultStorage.onLoad.withLock { $0 = { url in
            if url.path.hasPrefix(root.path), url.lastPathComponent == "Items" { onMain.withLock { $0.append(Thread.isMainThread) } }
        } }
        defer { DirectoryVaultStorage.onLoad.withLock { $0 = nil }; try? FileManager.default.removeItem(at: root) }
        var config = OrivPasswords.Configuration.testing(cloud: cloud, presence: ApprovingPresence())
        config.directory = root
        let passwords = OrivPasswords(config)
        passwords.isEnabled = true
        try await eventually("vault opens") { passwords.isReady }
        let shown = try XCTUnwrap(passwords.newRecoveryKey)
        XCTAssertNil(cloud.recovery, "Nobody has saved it yet")
        XCTAssertEqual(onMain.withLock { $0 }, [true])
        let answer = await passwords.confirm(shown)
        XCTAssertEqual(answer, .saved)
        XCTAssertEqual(try shown.unwrap(XCTUnwrap(cloud.recovery)).identifier, cloud.key?.identifier)
        passwords.isEnabled = false
        passwords.isEnabled = true
        try await eventually("vault opens again") { passwords.isReady }
        XCTAssertNil(passwords.newRecoveryKey)
        XCTAssertEqual(onMain.withLock { $0 }, [true, false], "Later openings read in the background")
        passwords.isEnabled = false
    }
    #endif

    func testRecoveryFinishingAfterTurningOffCannotReopenVault() async throws {
        restoreFormsAfterTest()
        let cloud = MemoryCloud()
        let recovery = RecoveryKey.generate()
        cloud.recovery = try recovery.wrap(.generate())
        let passwords = OrivPasswords(.testing(cloud: cloud, presence: ApprovingPresence()))
        passwords.isEnabled = true
        try await eventually("waiting for recovery") { passwords.status == .needsRecoveryKey }
        cloud.onRecovery = { [weak passwords] in passwords?.isEnabled = false }
        _ = await passwords.recover(with: recovery.displayString)
        XCTAssertEqual(passwords.status, .off)
        XCTAssertTrue(passwords.vault.isLocked)
        XCTAssertFalse(passwords.isWindowUnlocked)
    }

    func testFailedDailyBackupRetriesAfterFolderBecomesWritable() async throws {
        restoreFormsAfterTest()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let key = VaultKey.generate()
        let disk = DirectoryVaultStorage(directory: root.appendingPathComponent("Items"))
        try disk.save(SealedItem.seal(VaultItem(title: "fixture"), with: key))
        let backups = root.appendingPathComponent("Backups")
        try Data().write(to: backups)
        var config = OrivPasswords.Configuration.testing(presence: ApprovingPresence())
        config.directory = root
        config.keychain = MemoryVaultKeychain(key)
        let passwords = OrivPasswords(config)
        defer { passwords.isEnabled = false }
        passwords.isEnabled = true
        try await eventually("opens despite backup failure") { passwords.isReady }
        try FileManager.default.removeItem(at: backups)
        passwords.appDidBecomeActive()
        try await eventually("backed up") { VaultBackup.snapshots(in: backups).count == 1 }
    }

    /// A new device starts empty. What the first sync brings is backed up the same day.
    func testTheFirstSyncIntoAnEmptyVaultIsBackedUp() async throws {
        restoreFormsAfterTest()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let backups = root.appendingPathComponent("Backups"), key = VaultKey.generate(), cloud = MemoryCloud()
        cloud.key = key
        cloud.recovery = try RecoveryKey.generate().wrap(key)
        _ = try await cloud.push([VaultCloudItem(sealed: SealedItem.seal(VaultItem(title: "from another device"), with: key), tag: nil)])
        // Quitting part way through an earlier backup left this.
        let leftover = backups.appendingPathComponent(".partial-\(UUID())")
        try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)
        var config = OrivPasswords.Configuration.testing(cloud: cloud, presence: ApprovingPresence())
        config.directory = root
        config.keychain = MemoryVaultKeychain(key)
        let passwords = OrivPasswords(config)
        passwords.isEnabled = true
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Items").path), "It opens empty")
        try await eventually("synced") { passwords.vault.entries.count == 1 }
        try await eventually("backed up") { VaultBackup.snapshots(in: backups).count == 1 }
        let made = try XCTUnwrap(VaultBackup.snapshots(in: backups).first)
        XCTAssertEqual(try DirectoryVaultStorage(directory: made).loadAll().count, 1)
        try await eventually("nothing is left over") { !FileManager.default.fileExists(atPath: leftover.path) }
        passwords.isEnabled = false
    }

    func testAnEmptyVaultStillClearsAnInterruptedBackup() async throws {
        restoreFormsAfterTest()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let leftovers = [".partial-", ".old-"].map { root.appendingPathComponent("Backups/\($0)\(UUID())") }
        for folder in leftovers { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        var config = OrivPasswords.Configuration.testing(presence: ApprovingPresence())
        config.directory = root
        let passwords = OrivPasswords(config)
        passwords.isEnabled = true
        try await eventually("cleared") { leftovers.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) } }
        passwords.isEnabled = false
    }

    #if DEBUG
    /// Puts three logins and yesterday's backup in `root`, for a launch that makes today's.
    private func vaultDueForABackup(in root: URL) throws -> (OrivPasswords.Configuration, DirectoryVaultStorage, yesterday: URL) {
        let key = VaultKey.generate(), disk = DirectoryVaultStorage(directory: root.appendingPathComponent("Items"))
        for title in ["first", "second", "third"] { try disk.save(SealedItem.seal(VaultItem(title: title), with: key)) }
        var config = OrivPasswords.Configuration.testing(presence: ApprovingPresence())
        config.directory = root
        config.keychain = MemoryVaultKeychain(key)
        let yesterday = try XCTUnwrap(VaultBackup.snapshotIfNeeded(items: disk.directory, backups: root.appendingPathComponent("Backups"),
                                                                   now: .now.addingTimeInterval(-86400)))
        return (config, disk, yesterday)
    }

    func testTheDailyBackupLeavesTheMainThreadFree() async throws {
        restoreFormsAfterTest()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let (config, disk, _) = try vaultDueForABackup(in: root), onMain = Mutex<[Bool]>([])
        DirectoryVaultStorage.onBackupCopy.withLock { $0 = { url in
            if url.path == disk.directory.path { onMain.withLock { $0.append(Thread.isMainThread) } }
        } }
        defer { DirectoryVaultStorage.onBackupCopy.withLock { $0 = nil }; try? FileManager.default.removeItem(at: root) }
        let passwords = OrivPasswords(config)
        passwords.isEnabled = true
        try await eventually("backed up") { VaultBackup.snapshots(in: root.appendingPathComponent("Backups")).count == 2 }
        XCTAssertGreaterThanOrEqual(onMain.withLock { $0.count }, 3)
        XCTAssertFalse(onMain.withLock { $0.contains(true) })
        passwords.isEnabled = false
    }

    /// If the new passkey never reached the website, only the old one still works. So an interrupted backup
    /// must not have been the last place with it.
    func testAnInterruptedBackupKeepsTheOldCopyOfAReplacedPasskey() async throws {
        restoreFormsAfterTest()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), relaunched = root.appendingPathExtension("relaunched")
        let key = VaultKey.generate(), cloud = MemoryCloud(), goOn = DispatchSemaphore(value: 0)
        func passkey(in folder: URL) throws -> Data {
            let vault = Vault(storage: DirectoryVaultStorage(directory: folder))
            try vault.unlock(with: key)
            return try vault.createPasskey(relyingParty: "example.com", userName: "user", userHandle: Data("user".utf8),
                                           requester: .person(PresenceProof(verifiedAt: .now))).credentialID
        }
        let old = try passkey(in: root.appendingPathComponent("Items")), new = try passkey(in: PasswordsLocation.inbox(in: root))
        cloud.key = key
        cloud.recovery = try RecoveryKey.generate().wrap(key)
        DirectoryVaultStorage.onBackupCopy.withLock { $0 = { url in
            guard url.path.hasPrefix(root.appendingPathComponent("Items").path), !Thread.isMainThread else { return }
            if goOn.wait(timeout: .now() + 10) == .timedOut { XCTFail("The copy was never let go on") }
            goOn.signal()
        } }
        defer {
            DirectoryVaultStorage.onBackupCopy.withLock { $0 = nil }
            for folder in [root, relaunched] { try? FileManager.default.removeItem(at: folder) }
        }
        func launch(in folder: URL) async throws -> OrivPasswords {
            var config = OrivPasswords.Configuration.testing(cloud: cloud, presence: ApprovingPresence())
            config.directory = folder
            config.keychain = MemoryVaultKeychain(key)
            let passwords = OrivPasswords(config)
            passwords.isEnabled = true
            try await eventually("opened") { passwords.isReady }
            return passwords
        }
        let first = try await launch(in: root)
        XCTAssertTrue(first.isBackingUp)
        first.absorbInbox()  // as when the extension says that it saved something
        first.appDidBecomeActive()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(first.vault.entries.compactMap(\.passkey?.credentialID), [old], "The list shows, without the new one yet")
        XCTAssertEqual(cloud.pushes, 0)
        try FileManager.default.copyItem(at: root, to: relaunched)  // what a crash now would leave

        goOn.signal()
        try await eventually("taken in and synced") { first.vault.entries.compactMap(\.passkey?.credentialID) == [new] && cloud.pushes > 0 }
        first.isEnabled = false

        let second = try await launch(in: relaunched)
        try await eventually("taken in") { second.vault.entries.compactMap(\.passkey?.credentialID) == [new] }
        let copies = try VaultBackup.snapshots(in: relaunched.appendingPathComponent("Backups"))
            .flatMap { try DirectoryVaultStorage(directory: $0).loadAll() }.compactMap { try $0.open(with: key).passkey?.credentialID }
        XCTAssertEqual(copies, [old])
        second.isEnabled = false
    }

    /// A passkey made after yesterday's backup, which another device has replaced. iCloud's answer with the
    /// new one has come, but today's backup is under way, held at its first file.
    @MainActor private struct Replacement {
        let passwords: OrivPasswords, cloud: MemoryCloud, root: URL, key: VaultKey, old: Data, new: Data, held: DispatchSemaphore
        var shown: [Data] { passwords.vault.entries.compactMap(\.passkey?.credentialID) }
        func saved(in folder: URL) throws -> [Data] {
            try DirectoryVaultStorage(directory: folder).loadAll().compactMap { try $0.open(with: key).passkey?.credentialID }
        }
    }

    private func withAReplacementArrivingDuringABackup(_ check: (Replacement) async throws -> Void) async throws {
        restoreFormsAfterTest()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), items = root.appendingPathComponent("Items")
        let key = VaultKey.generate(), cloud = MemoryCloud(), clock = Mutex(Date.now), held = DispatchSemaphore(value: 0)
        let now: @Sendable () -> Date = { clock.withLock { $0 } }
        func makePasskey(in vault: Vault) throws -> Data {
            try vault.createPasskey(relyingParty: "example.com", userName: "user", userHandle: Data("user".utf8),
                                    requester: .person(PresenceProof(verifiedAt: now()))).credentialID
        }
        cloud.key = key
        cloud.recovery = try RecoveryKey.generate().wrap(key)
        try DirectoryVaultStorage(directory: items).save(SealedItem.seal(VaultItem(title: "other"), with: key))
        var config = OrivPasswords.Configuration.testing(cloud: cloud, presence: ApprovingPresence())
        config.directory = root
        config.keychain = MemoryVaultKeychain(key)
        config.now = now
        let passwords = OrivPasswords(config)
        defer {
            DirectoryVaultStorage.onBackupCopy.withLock { $0 = nil }
            held.signal()
            passwords.isEnabled = false
            try? FileManager.default.removeItem(at: root)
        }
        passwords.isEnabled = true
        try await eventually("backed up and synced") { passwords.isReady && !passwords.isBackingUp && cloud.pushes == 1 }
        let old = try makePasskey(in: passwords.vault)
        passwords.syncSoon(delay: 0)
        try await eventually("sent") { cloud.pushes == 2 }

        clock.withLock { $0 += 86400 }
        let other = Vault(storage: MemoryVaultStorage(), now: now), inbox = Vault(storage: MemoryVaultStorage(), now: now)
        try other.unlock(with: key)
        try inbox.unlock(with: key)
        let otherSync = VaultSync(vault: other, transport: cloud, stateURL: nil)
        try await otherSync.sync()
        let new = try makePasskey(in: inbox)
        try other.absorb(inbox)
        try await otherSync.sync()
        XCTAssertEqual(other.entries.compactMap(\.passkey?.credentialID), [new], "It replaces the old one")

        let (waiting, answer) = AsyncStream<Void>.makeStream()
        cloud.answersAfter = waiting
        passwords.syncSoon(delay: 0)
        try await eventually("waiting for iCloud") { cloud.isWaiting }
        DirectoryVaultStorage.onBackupCopy.withLock { $0 = { url in
            guard url.path == items.path, !Thread.isMainThread else { return }  // there the test itself would stop
            if held.wait(timeout: .now() + 10) == .timedOut { XCTFail("The copy was never let go on") }
            held.signal()
        } }
        passwords.appDidBecomeActive()
        XCTAssertTrue(passwords.isBackingUp)
        cloud.answersAfter = nil
        answer.finish()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(passwords.isBackingUp)
        try await check(Replacement(passwords: passwords, cloud: cloud, root: root, key: key, old: old, new: new, held: held))
    }

    func testASyncAlreadyWaitingForICloudKeepsTheOldPasskeyUntilTheBackupIsDone() async throws {
        try await withAReplacementArrivingDuringABackup { it in
            XCTAssertEqual(it.shown, [it.old])
            XCTAssertEqual(try it.saved(in: it.root.appendingPathComponent("Items")), [it.old], "What a crash now would leave")
            it.held.signal()
            try await eventually("the new one") { it.shown == [it.new] }
            let backups = VaultBackup.snapshots(in: it.root.appendingPathComponent("Backups"))
            XCTAssertEqual(backups.count, 2)
            XCTAssertEqual(try it.saved(in: XCTUnwrap(backups.first)), [it.old])
        }
    }

    func testTurningOffDuringThatWaitAppliesNothingAndTheNextSyncBringsIt() async throws {
        for opensAgainAtOnce in [false, true] {
            try await withAReplacementArrivingDuringABackup { it in
                let asked = it.cloud.tokens.count
                it.passwords.isEnabled = false
                if opensAgainAtOnce {
                    it.passwords.isEnabled = true
                    try await eventually("opened again") { it.passwords.isReady }
                    XCTAssertEqual(it.shown, [it.old])
                }
                it.held.signal()
                try await eventually("backed up") { !it.passwords.isBackingUp }
                if !opensAgainAtOnce {
                    try await Task.sleep(for: .milliseconds(100))
                    XCTAssertEqual(try it.saved(in: it.root.appendingPathComponent("Items")), [it.old])
                    it.passwords.isEnabled = true
                }
                try await eventually("the new one") { it.shown == [it.new] }
                XCTAssertEqual(it.cloud.tokens[asked], it.cloud.tokens[asked - 1], "It asks from the same place again")
            }
        }
    }

    /// A sync that ends after Oriv Passwords was turned off and on must leave the next ones alone, or turning it off
    /// again no longer stops them.
    func testASyncFromBeforeTurningOffLeavesTheNextOnesAlone() async throws {
        restoreFormsAfterTest()
        let key = VaultKey.generate(), cloud = MemoryCloud()
        cloud.key = key
        cloud.recovery = try RecoveryKey.generate().wrap(key)
        var config = OrivPasswords.Configuration.testing(cloud: cloud, presence: ApprovingPresence())
        config.keychain = MemoryVaultKeychain(key)
        let passwords = OrivPasswords(config)
        defer { cloud.holdsAnswers = false; cloud.held.forEach { $0.resume() }; cloud.held = []; passwords.isEnabled = false }
        passwords.isEnabled = true
        try await eventually("synced") { if case .synced = passwords.syncStatus { true } else { false } }
        cloud.holdsAnswers = true
        passwords.syncSoon(delay: 0)
        try await eventually("the first one waits for iCloud") { cloud.held.count == 1 }
        passwords.isEnabled = false
        passwords.isEnabled = true
        try await eventually("opened again") { passwords.isReady && cloud.cancelled == 1 }
        try await Task.sleep(for: .milliseconds(200))  // The next one has seen the first and tries again in two seconds.
        XCTAssertEqual(cloud.held.count, 1)
        cloud.held.removeFirst().resume()
        try await Task.sleep(for: .milliseconds(200))
        passwords.appDidBecomeActive()
        try await eventually("a new one waits for iCloud") { cloud.held.count == 1 }
        try await Task.sleep(for: .milliseconds(2300))
        XCTAssertEqual(cloud.held.count, 1, "One at a time")
        passwords.isEnabled = false
        try await eventually("turning off stops it") { cloud.cancelled == 2 }
    }

    func testLockingAndChangingPasswordsDuringTheDailyBackup() async throws {
        restoreFormsAfterTest()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let backups = root.appendingPathComponent("Backups")
        let (config, disk, yesterday) = try vaultDueForABackup(in: root)
        func files(_ folder: URL) throws -> [String: Data] {
            try Dictionary(uniqueKeysWithValues: FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
        }
        let before = try files(disk.directory), goOn = DispatchSemaphore(value: 0)
        DirectoryVaultStorage.onBackupCopy.withLock { $0 = { url in
            guard url.path == disk.directory.path, !Thread.isMainThread else { return }  // there the test itself would stop
            if goOn.wait(timeout: .now() + 10) == .timedOut { XCTFail("The copy was never let go on") }
            goOn.signal()
        } }
        defer { DirectoryVaultStorage.onBackupCopy.withLock { $0 = nil }; try? FileManager.default.removeItem(at: root) }
        let passwords = OrivPasswords(config)
        passwords.isEnabled = true
        try await eventually("opened") { passwords.isReady }
        XCTAssertTrue(passwords.isBackingUp)
        XCTAssertEqual(VaultBackup.snapshots(in: backups), [yesterday], "Today's isn't there before it's whole")
        let first = try XCTUnwrap(passwords.vault.entries.first { $0.title == "first" })
        let second = try XCTUnwrap(passwords.vault.entries.first { $0.title == "second" })
        try passwords.vault.update(first.id, with: VaultEdit(title: "changed"))
        try passwords.vault.moveToRecentlyDeleted(second.id)
        try passwords.vault.deletePermanently(second.id)
        passwords.isEnabled = false
        XCTAssertTrue(passwords.vault.isLocked)
        XCTAssertEqual(try files(yesterday), before)
        // Opening again doesn't begin a second one.
        passwords.isEnabled = true
        try await eventually("opened again") { passwords.isReady }
        try passwords.vault.add(VaultEdit(title: "new"))
        passwords.appDidBecomeActive()
        let partial = try FileManager.default.contentsOfDirectory(atPath: backups.path).filter { $0.hasPrefix(".") }
        XCTAssertEqual(partial.count, 1)
        goOn.signal()
        try await eventually("backed up") { !passwords.isBackingUp }
        let made = VaultBackup.snapshots(in: backups)
        XCTAssertEqual(made.count, 2)
        XCTAssertEqual(try files(XCTUnwrap(made.first)), before, "It holds the moment it began")
        XCTAssertEqual(Set(passwords.vault.entries.map(\.title)), ["changed", "third", "new"])
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: backups.path).contains { $0.hasPrefix(".") })
        passwords.isEnabled = false
    }
    #endif

    func testSavePromptSavesUpdatesAndStaysQuietForKnownLogins() async throws {
        let passwords = try await makePasswords()
        let tab = UUID()
        passwords.submitted(login("octo", "first"), tabID: tab)
        let prompt = try XCTUnwrap(passwords.prompt(for: tab))
        XCTAssertFalse(prompt.isUpdate)
        XCTAssertEqual(prompt.site, "github.com")
        XCTAssertFalse(String(describing: prompt).contains("first"), "prompts never print the password")
        passwords.accept(prompt)
        XCTAssertNil(passwords.prompt(for: tab))
        XCTAssertEqual(passwords.vault.entries.map(\.username), ["octo"])

        passwords.submitted(login("octo", "first"), tabID: tab)
        XCTAssertNil(passwords.prompt(for: tab), "already saved")

        passwords.submitted(login("octo", "second", kind: .change), tabID: tab)
        let update = try XCTUnwrap(passwords.prompt(for: tab))
        XCTAssertTrue(update.isUpdate)
        passwords.dismiss(update)
        XCTAssertNil(passwords.prompt(for: tab))
        passwords.submitted(login("octo", "second", kind: .change), tabID: tab)
        passwords.accept(try XCTUnwrap(passwords.prompt(for: tab)))
        XCTAssertEqual(passwords.vault.entries.count, 1)
        let entry = try XCTUnwrap(passwords.vault.entries.first)
        let credential = await passwords.credential(entry, for: site)
        XCTAssertEqual(credential?.password, "second")
    }

    func testNeverForThisWebsiteStopsPromptsUntilAllowed() async throws {
        let passwords = try await makePasswords()
        let tab = UUID()
        passwords.submitted(login("octo", "first"), tabID: tab)
        passwords.neverSave(for: try XCTUnwrap(passwords.prompt(for: tab)))
        XCTAssertEqual(passwords.neverSave, ["https://github.com"])
        passwords.submitted(login("octo", "first"), tabID: tab)
        XCTAssertNil(passwords.prompt(for: tab))
        passwords.allowSaving("https://github.com")
        passwords.submitted(login("octo", "first"), tabID: tab)
        XCTAssertNotNil(passwords.prompt(for: tab))
    }

    func testTwoStepSignInRemembersTheUsernameForTheSameSiteAndTab() async throws {
        let passwords = try await makePasswords()
        let tab = UUID()
        passwords.submitted(login("octo", "", kind: .username), tabID: tab)
        XCTAssertNil(passwords.prompt(for: tab))
        passwords.submitted(login("", "first"), tabID: UUID())
        XCTAssertEqual(passwords.prompts.values.first?.submission.username, "", "another tab doesn't get the username")
        passwords.submitted(login("", "first"), tabID: tab)
        XCTAssertEqual(passwords.prompt(for: tab)?.submission.username, "octo")

        let other = UUID()
        passwords.submitted(login("octo", "", kind: .username), tabID: other)
        passwords.submitted(login("", "pw", origin: URL(string: "https://gitlab.com")!), tabID: other)
        XCTAssertEqual(passwords.prompt(for: other)?.submission.username, "", "another site doesn't get the username")
    }

    func testFillingNeedsPresenceAndTheLoginsSite() async throws {
        let presence = ApprovingPresence()
        let passwords = try await makePasswords(presence: presence)
        passwords.submitted(login("octo", "first"), tabID: UUID())
        passwords.accept(try XCTUnwrap(passwords.prompts.values.first))
        let entry = try XCTUnwrap(passwords.entries(for: site).first)
        XCTAssertEqual(passwords.entries(for: URL(string: "https://gitlab.com")!), [])

        presence.approves = false
        let refused = await passwords.credential(entry, for: site)
        XCTAssertNil(refused)
        XCTAssertEqual(presence.requests, ["fill your password for github.com"])
        presence.approves = true
        let other = await passwords.credential(entry, for: URL(string: "https://gitlab.com")!)
        XCTAssertNil(other, "never released to another site")
        let filled = await passwords.credential(entry, for: site)
        XCTAssertEqual(filled?.username, "octo")
        XCTAssertEqual(presence.requests.count, 2, "a check from the last minute is reused")
    }

    func testStrongPasswordsAreSavedWhenUsedAndLearnTheUsernameOnSubmit() async throws {
        let passwords = try await makePasswords()
        passwords.saveGenerated("kodbyp-3exhuc-Fazhoq", username: "", origin: site)
        XCTAssertEqual(passwords.vault.entries.count, 1)
        let tab = UUID()
        passwords.submitted(login("new-user", "kodbyp-3exhuc-Fazhoq", kind: .signup), tabID: tab)
        XCTAssertNil(passwords.prompt(for: tab), "no prompt for a password Oriv already saved")
        XCTAssertEqual(passwords.vault.entries.first?.username, "new-user")
    }

    func testLeakCheckIsOptInSendsOnlyHashPrefixesAndForgetsResultsWhenOff() async throws {
        restoreFormsAfterTest()
        let requests = LeakRequests()
        let passwords = OrivPasswords(.testing(presence: ApprovingPresence(), leakRange: { prefix in
            requests.append(prefix)
            // SHA-1 of "password" is 5BAA61E4C9B93F3F0682250B6CF8331B7EE68FD8.
            return prefix == "5BAA6" ? "1E4C9B93F3F0682250B6CF8331B7EE68FD8:12\r\nFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF:0\r\n" : ""
        }))
        passwords.isEnabled = true
        try await eventually("vault opens") { passwords.isReady }
        let unlocked = await passwords.unlockWindow()
        XCTAssertTrue(unlocked)
        let leaked = try XCTUnwrap(passwords.add(VaultEdit(sites: ["a.example"], password: "password"), kind: .login))
        passwords.add(VaultEdit(sites: ["b.example"], password: "kodbyp-3exhuc-Fazhoq"), kind: .login)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(requests.all, [], "nothing is sent until the person turns the check on")
        XCTAssertEqual(passwords.securityIssues[leaked.id], VaultSecurityIssue(isWeak: true))

        passwords.leakCheckEnabled = true
        try await eventually("leak check finishes") { if case .checked = passwords.leakCheck { true } else { false } }
        XCTAssertEqual(requests.all.count, 2)
        XCTAssertTrue(requests.all.allSatisfy { $0.count == 5 && $0.allSatisfy(\.isHexDigit) })
        XCTAssertEqual(passwords.securityIssues[leaked.id]?.isLeaked, true)

        XCTAssertTrue(passwords.setHidesSecurityWarnings(true, for: leaked))
        XCTAssertNil(passwords.securityIssues[leaked.id])
        XCTAssertTrue(passwords.setHidesSecurityWarnings(false, for: leaked))

        passwords.leakCheckEnabled = false
        XCTAssertEqual(passwords.securityIssues[leaked.id]?.isLeaked, false)
        XCTAssertEqual(passwords.leakCheck, .idle)
        passwords.lockWindow()
        XCTAssertEqual(passwords.securityIssues, [:], "warnings show only in the unlocked window")
    }

    func testLeakCheckBatchesUniquePrefixesAndStaysOffAfterDisabling() async throws {
        actor StandIn {
            var requests: [String] = []
            var active = 0
            var peak = 0
            func lookup(_ prefix: String) async throws -> String {
                requests.append(prefix)
                active += 1
                peak = max(peak, active)
                defer { active -= 1 }
                try await Task.sleep(for: .milliseconds(30))
                return ""
            }
        }
        restoreFormsAfterTest()
        let service = StandIn()
        let passwords = OrivPasswords(.testing(presence: ApprovingPresence(), leakRange: { try await service.lookup($0) }))
        passwords.isEnabled = true
        try await eventually("vault opens") { passwords.isReady }
        _ = await passwords.unlockWindow()
        for index in 0..<16 {
            passwords.add(VaultEdit(sites: ["site\(index).example"], password: "sample-\(index % 8)"), kind: .login)
        }
        let expected = passwords.vault.leakCheckPrefixes()
        XCTAssertGreaterThan(expected.count, 6)
        let before = await service.requests
        XCTAssertTrue(before.isEmpty)
        passwords.leakCheckEnabled = true
        try await eventually("all batches finish") { if case .checked = passwords.leakCheck { true } else { false } }
        let peak = await service.peak
        XCTAssertLessThanOrEqual(peak, 6)
        let sent = await service.requests
        XCTAssertEqual(sent.sorted(), expected.sorted())
        XCTAssertTrue(sent.allSatisfy { $0.count == 5 && $0.allSatisfy(\.isHexDigit) })
        passwords.checkForLeaks()
        XCTAssertTrue(passwords.vault.leakCheckPrefixes().isEmpty)
        passwords.leakCheckEnabled = false
        passwords.add(VaultEdit(sites: ["another.example"], password: "sample-other"), kind: .login)
        passwords.checkForLeaks()
        try await Task.sleep(for: .milliseconds(100))
        let after = await service.requests
        XCTAssertEqual(after, sent)
        XCTAssertEqual(passwords.leakCheck, .idle)
    }

    /// A stand-in leak service that answers when the test says so.
    private actor HeldLeaks {
        private(set) var requests: [String] = []
        private var refused: Set<String> = []
        private var waiting: [CheckedContinuation<Void, Never>] = []
        private var held = true
        func refuse(_ prefixes: Set<String>) { refused = prefixes }
        func release() { held = false; waiting.forEach { $0.resume() }; waiting = [] }
        func hold() { held = true }
        func lookup(_ prefix: String) async throws -> String {
            requests.append(prefix)
            if held { await withCheckedContinuation { waiting.append($0) } }
            if refused.contains(prefix) { throw URLError(.timedOut) }
            return ""
        }
    }

    private func unlocked(_ configuration: OrivPasswords.Configuration) async throws -> OrivPasswords {
        let passwords = OrivPasswords(configuration)
        addTeardownBlock { @MainActor in passwords.isEnabled = false }
        passwords.isEnabled = true
        try await eventually("vault opens") { passwords.isReady }
        let unlocked = await passwords.unlockWindow()
        XCTAssertTrue(unlocked)
        return passwords
    }

    func testPasswordsChangedDuringALeakCheckAreCheckedNextAndRefusalsAreNotRepeated() async throws {
        restoreFormsAfterTest()
        let service = HeldLeaks()
        let passwords = try await unlocked(.testing(presence: ApprovingPresence(), leakRange: { try await service.lookup($0) }))
        let first = try XCTUnwrap(passwords.add(VaultEdit(sites: ["a.example"], password: "sample-first"), kind: .login))
        let refused = passwords.vault.leakCheckPrefixes()
        await service.refuse(refused)
        passwords.add(VaultEdit(sites: ["b.example"], password: "sample-second"), kind: .login)
        let before = passwords.vault.leakCheckPrefixes()
        passwords.leakCheckEnabled = true
        try await eventually("the check starts") { await service.requests.count == 2 }

        // One new, one changed and one imported while the service has yet to answer.
        passwords.add(VaultEdit(sites: ["c.example"], password: "sample-third"), kind: .login)
        XCTAssertTrue(passwords.update(first, with: VaultEdit(username: "someone")))
        let file = VaultImportFile(format: .credentialExchange,
                                   records: [VaultImportRecord(title: "Example", username: "ann", password: "sample-fourth")],
                                   withoutPassword: 0, verificationCodes: 0, unsupported: 0, sourceName: "Example")
        let imported = try await passwords.apply(passwords.importPlan(for: file), replacingConflicts: false)
        XCTAssertEqual(imported.added, 1)
        let all = passwords.vault.leakCheckPrefixes()
        XCTAssertEqual(all.count, 4)
        await service.release()
        try await eventually("everything has been asked about") { await Set(service.requests) == all && passwords.leakCheck != .checking }
        XCTAssertEqual(passwords.vault.leakCheckPrefixes(), refused, "only the refused one is still open")
        XCTAssertEqual(passwords.leakCheck, .failed, "a refusal still shows")
        try await Task.sleep(for: .milliseconds(200))
        let requests = await service.requests
        XCTAssertEqual(requests.sorted(), all.sorted(), "each is asked about once")
        XCTAssertTrue(before.isSubset(of: all))

        // The person's own next step asks again.
        await service.refuse([])
        passwords.checkForLeaks()
        try await eventually("the refused one is checked") { if case .checked = passwords.leakCheck { true } else { false } }
        XCTAssertTrue(passwords.vault.leakCheckPrefixes().isEmpty)
    }

    func testAPasswordFromAnotherDeviceIsCheckedForLeaksOnlyWhileUnlocked() async throws {
        restoreFormsAfterTest()
        let service = HeldLeaks(), cloud = MemoryCloud()
        await service.release()
        let peer = try await unlocked(.testing(cloud: cloud, presence: ApprovingPresence()))
        try await eventually("peer synced") { if case .synced = peer.syncStatus { true } else { false } }
        let passwords = try await unlocked(.testing(cloud: cloud, presence: ApprovingPresence(),
                                                    leakRange: { try await service.lookup($0) }))
        try await eventually("synced") { if case .synced = passwords.syncStatus { true } else { false } }
        passwords.leakCheckEnabled = true

        func send(_ password: String) async throws -> String {
            let entry = try peer.vault.add(VaultEdit(sites: ["a.example"], username: password, password: password))
            peer.syncSoon(delay: 0)
            try await eventually("sent") { cloud.savedIDs.contains(entry.id) }
            let known = passwords.vault.leakCheckPrefixes(all: true)
            passwords.syncSoon(delay: 0)
            try await eventually("received") { passwords.vault.entry(entry.id) != nil }
            return try XCTUnwrap(passwords.vault.leakCheckPrefixes(all: true).subtracting(known).first)
        }
        let first = try await send("sample-first")
        try await eventually("checked after the pull") { await service.requests == [first] }

        let refusedPrefix = "sample-refused"
        await service.hold()
        let refused = try await send(refusedPrefix)
        await service.refuse([refused])
        try await eventually("asked") { await service.requests == [first, refused] }
        await service.release()
        try await eventually("refused") { passwords.leakCheck == .failed }
        let third = try await send("sample-third")
        try await eventually("only the new one is asked about") { await service.requests == [first, refused, third] }

        passwords.lockWindow()
        _ = try await send("sample-locked")
        try await Task.sleep(for: .milliseconds(200))
        let requests = await service.requests
        XCTAssertEqual(requests, [first, refused, third], "nothing is asked while locked")
    }

    private func prefix(_ password: String) throws -> String {
        let vault = Vault(storage: MemoryVaultStorage())
        try vault.unlock(with: .generate())
        try vault.add(VaultEdit(sites: ["a.example"], password: password))
        return try XCTUnwrap(vault.leakCheckPrefixes().first)
    }

    /// Two devices sharing `cloud`, both synced. Only the second one checks for leaks.
    private func devices(_ cloud: MemoryCloud, _ service: HeldLeaks) async throws -> (peer: OrivPasswords, mine: OrivPasswords) {
        let peer = try await unlocked(.testing(cloud: cloud, presence: ApprovingPresence()))
        try await eventually("peer synced") { if case .synced = peer.syncStatus { true } else { false } }
        let mine = try await unlocked(.testing(cloud: cloud, presence: ApprovingPresence(),
                                               leakRange: { try await service.lookup($0) }))
        try await eventually("synced") { if case .synced = mine.syncStatus { true } else { false } }
        mine.leakCheckEnabled = true
        return (peer, mine)
    }

    func testAPulledPasswordIsCheckedForLeaksWhenTheUploadAfterItFails() async throws {
        restoreFormsAfterTest()
        let service = HeldLeaks(), cloud = MemoryCloud()
        await service.release()
        let (peer, mine) = try await devices(cloud, service)
        let sent = try peer.vault.add(VaultEdit(sites: ["a.example"], password: "sample-pulled"))
        peer.syncSoon(delay: 0)
        try await eventually("sent") { cloud.savedIDs.contains(sent.id) }
        // A note has something to upload but no password to check.
        try mine.vault.add(VaultEdit(title: "note", notes: "example"), kind: .note)
        cloud.refusingPushes = true
        mine.syncSoon(delay: 0)
        try await eventually("the upload fails") { if case .paused = mine.syncStatus { true } else { false } }
        XCTAssertNotNil(mine.vault.entry(sent.id))
        let expected = try prefix("sample-pulled")
        try await eventually("the pulled password is checked") { await service.requests == [expected] }

        // Trying again brings nothing new, so nothing is asked.
        cloud.refusingPushes = false
        mine.syncSoon(delay: 0)
        try await eventually("synced again") { if case .synced = mine.syncStatus { true } else { false } }
        try await Task.sleep(for: .milliseconds(200))
        let requests = await service.requests
        XCTAssertEqual(requests, [expected])
    }

    func testAPasswordTakenFromAnUploadConflictIsCheckedForLeaks() async throws {
        restoreFormsAfterTest()
        let service = HeldLeaks(), cloud = MemoryCloud()
        await service.release()
        let (peer, mine) = try await devices(cloud, service)
        let shared = try peer.vault.add(VaultEdit(sites: ["a.example"], password: "sample-old"))
        peer.syncSoon(delay: 0)
        try await eventually("sent") { cloud.savedIDs.contains(shared.id) }
        mine.syncSoon(delay: 0)
        let old = try prefix("sample-old"), new = try prefix("sample-conflict")
        try await eventually("the first password is checked") { await service.requests == [old] }

        // Both change it. This device's pull misses the other change, so its upload runs into it.
        try mine.vault.update(shared.id, with: VaultEdit(username: "someone"))
        try await Task.sleep(for: .milliseconds(20))
        cloud.hidesChanges = true
        try peer.vault.update(shared.id, with: VaultEdit(password: "sample-conflict"))
        let pushes = cloud.pushes
        peer.syncSoon(delay: 0)
        try await eventually("the other change is sent") { cloud.pushes > pushes && peer.syncStatus != .syncing }
        cloud.findsConflicts = true
        mine.syncSoon(delay: 0)
        try await eventually("the conflict is settled") { cloud.conflicts == 1 && mine.syncStatus != .syncing }
        try await eventually("the password from it is checked") { await service.requests == [old, new] }
    }

    func testALoginSavedFromTheBrowserIsCheckedForLeaksOnlyWhileUnlockedAndOn() async throws {
        restoreFormsAfterTest()
        let service = HeldLeaks()
        await service.release()
        let passwords = try await unlocked(.testing(presence: ApprovingPresence(), leakRange: { try await service.lookup($0) }))
        func save(_ password: String) async throws {
            let tab = UUID()
            passwords.submitted(login(password, password), tabID: tab)
            XCTAssertTrue(passwords.accept(try XCTUnwrap(passwords.prompt(for: tab))))
            try await Task.sleep(for: .milliseconds(100))
        }
        try await save("sample-off")
        var requests = await service.requests
        XCTAssertEqual(requests, [], "the check is off")

        passwords.leakCheckEnabled = true
        let off = try prefix("sample-off"), saved = try prefix("sample-saved"), locked = try prefix("sample-locked")
        try await eventually("turned on") { await service.requests == [off] }
        try await save("sample-saved")
        try await eventually("the saved login is checked") { await service.requests == [off, saved] }

        passwords.lockWindow()
        try await save("sample-locked")
        requests = await service.requests
        XCTAssertEqual(requests, [off, saved], "nothing is asked while locked")
        _ = await passwords.unlockWindow()
        try await eventually("unlocking checks it") { await service.requests == [off, saved, locked] }

        // A refused prefix isn't asked about again because something else was saved.
        let refused = try prefix("sample-refused"), last = try prefix("sample-last")
        await service.refuse([refused])
        try await save("sample-refused")
        try await eventually("refused") { passwords.leakCheck == .failed }
        try await save("sample-last")
        try await eventually("only the new one is asked about") { await service.requests == [off, saved, locked, refused, last] }
    }

    func testLockingDuringALeakCheckStartsNoOther() async throws {
        restoreFormsAfterTest()
        let service = HeldLeaks()
        let passwords = try await unlocked(.testing(presence: ApprovingPresence(), leakRange: { try await service.lookup($0) }))
        passwords.leakCheckEnabled = true
        passwords.add(VaultEdit(sites: ["a.example"], password: "sample-first"), kind: .login)
        let first = try prefix("sample-first"), second = try prefix("sample-second")
        try await eventually("the check starts") { await service.requests == [first] }
        passwords.add(VaultEdit(sites: ["b.example"], password: "sample-second"), kind: .login)
        passwords.lockWindow()
        await service.release()
        try await eventually("it ends") { passwords.leakCheck != .checking }
        try await Task.sleep(for: .milliseconds(200))
        let requests = await service.requests
        XCTAssertEqual(requests, [first])
        _ = await passwords.unlockWindow()
        try await eventually("unlocking checks the other") { await service.requests == [first, second] }
    }

    func testLockingStopsALongLeakCheckAndUnlockingFinishesIt() async throws {
        restoreFormsAfterTest()
        let service = HeldLeaks()
        let passwords = try await unlocked(.testing(presence: ApprovingPresence(), leakRange: { try await service.lookup($0) }))
        for number in 0..<20 { passwords.add(VaultEdit(sites: ["site\(number).example"], password: "sample-long-\(number)"), kind: .login) }
        let all = passwords.vault.leakCheckPrefixes()
        XCTAssertGreaterThan(all.count, 6)
        passwords.leakCheckEnabled = true
        try await eventually("the first requests wait") { await service.requests.count == 6 }
        passwords.lockWindow()
        await service.release()
        try await eventually("it ends") { passwords.leakCheck != .checking }
        try await Task.sleep(for: .milliseconds(200))
        var requests = await service.requests
        XCTAssertEqual(requests.count, 6, "nothing more is sent after locking")
        XCTAssertEqual(passwords.leakCheck, .idle, "it doesn't claim to have checked everything")
        _ = await passwords.unlockWindow()
        try await eventually("unlocking checks the rest") { if case .checked = passwords.leakCheck { true } else { false } }
        requests = await service.requests
        XCTAssertEqual(requests.count, all.count, "none is asked twice")
        XCTAssertEqual(Set(requests), all)
    }

    func testLockingBeforeALeakCheckBeginsSendsNothing() async throws {
        restoreFormsAfterTest()
        let service = HeldLeaks()
        await service.release()
        let passwords = try await unlocked(.testing(presence: ApprovingPresence(), leakRange: { try await service.lookup($0) }))
        passwords.add(VaultEdit(sites: ["a.example"], password: "sample-long-1"), kind: .login)
        let all = passwords.vault.leakCheckPrefixes()
        XCTAssertEqual(all.count, 1)
        passwords.leakCheckEnabled = true
        passwords.lockWindow()
        try await eventually("it ends") { passwords.leakCheck != .checking }
        var requests = await service.requests
        XCTAssertEqual(requests.count, 0)
        XCTAssertEqual(passwords.leakCheck, .idle)
        _ = await passwords.unlockWindow()
        try await eventually("unlocking checks it") { if case .checked = passwords.leakCheck { true } else { false } }
        requests = await service.requests
        XCTAssertEqual(Set(requests), all)
    }

    func testDeleteNowNeedsTheUnlockedWindowAndOnlyTakesDeletedItems() async throws {
        let passwords = try await makePasswords()
        let unlocked = await passwords.unlockWindow()
        XCTAssertTrue(unlocked)
        let entry = try XCTUnwrap(passwords.add(VaultEdit(sites: ["a.example"], password: "pw"), kind: .login))
        let other = try XCTUnwrap(passwords.add(VaultEdit(sites: ["b.example"], password: "pw"), kind: .login))
        XCTAssertFalse(passwords.deletePermanently(entry))
        XCTAssertNotNil(passwords.vault.entry(entry.id), "an item not in Recently Deleted stays")
        XCTAssertTrue(passwords.moveToRecentlyDeleted(entry))
        XCTAssertTrue(passwords.moveToRecentlyDeleted(other))
        passwords.lockWindow()
        XCTAssertFalse(passwords.deletePermanently(entry))
        XCTAssertFalse(passwords.emptyRecentlyDeleted())
        let again = await passwords.unlockWindow()
        XCTAssertTrue(again)
        XCTAssertTrue(passwords.deletePermanently(entry))
        XCTAssertNil(passwords.vault.entry(entry.id))
        let later = try XCTUnwrap(passwords.add(VaultEdit(sites: ["c.example"], password: "pw"), kind: .login))
        XCTAssertTrue(passwords.moveToRecentlyDeleted(later))
        XCTAssertTrue(passwords.emptyRecentlyDeleted([try XCTUnwrap(passwords.vault.entry(other.id))]))
        XCTAssertEqual(passwords.vault.recentlyDeleted.map(\.id), [later.id], "one deleted after the question stays")
        // While a question is open, another device can recover the item and delete it again.
        let asked = try XCTUnwrap(passwords.vault.entry(later.id))
        XCTAssertTrue(passwords.restore(asked))
        XCTAssertTrue(passwords.moveToRecentlyDeleted(asked))
        XCTAssertNotEqual(passwords.vault.entry(later.id)?.deletedAt, asked.deletedAt)
        XCTAssertFalse(passwords.emptyRecentlyDeleted([asked]), "nothing went")
        XCTAssertFalse(passwords.deletePermanently(asked), "nothing went")
        XCTAssertEqual(passwords.vault.recentlyDeleted.map(\.id), [later.id], "a newer deletion stays")
        XCTAssertTrue(passwords.emptyRecentlyDeleted())
        XCTAssertEqual(passwords.vault.recentlyDeleted, [])
        XCTAssertFalse(passwords.emptyRecentlyDeleted())
    }

    func testRecoveryKeyIsShownOnceForANewICloudVault() async throws {
        restoreFormsAfterTest()
        let passwords = OrivPasswords(.testing(cloud: MemoryCloud(), presence: ApprovingPresence()))
        passwords.isEnabled = true
        try await eventually("vault opens") { passwords.isReady }
        let key = try XCTUnwrap(passwords.newRecoveryKey)
        XCTAssertNotNil(RecoveryKey(key.displayString))
        try await eventually("first sync") { if case .synced = passwords.syncStatus { true } else { false } }
    }

    func testTurningOffClearsSessionButReopeningKeepsSavedItems() async throws {
        restoreFormsAfterTest()
        let passwords = OrivPasswords(.testing(cloud: MemoryCloud(), presence: ApprovingPresence()))
        defer { passwords.isEnabled = false }
        passwords.isEnabled = true
        try await eventually("initial sync") { if case .synced = passwords.syncStatus { true } else { false } }
        let first = try XCTUnwrap(passwords.newRecoveryKey)
        let opened = await passwords.unlockWindow()
        XCTAssertTrue(opened)
        let saved = try passwords.vault.add(VaultEdit(title: "saved"))
        passwords.submitted(login("fixture", "example"), tabID: UUID())
        XCTAssertEqual(passwords.prompts.count, 1)
        passwords.isEnabled = false
        XCTAssertTrue(passwords.vault.isLocked)
        XCTAssertFalse(passwords.isWindowUnlocked)
        XCTAssertNil(passwords.newRecoveryKey)
        XCTAssertTrue(passwords.prompts.isEmpty)
        XCTAssertTrue(passwords.vault.entries.isEmpty)
        passwords.isEnabled = true
        try await eventually("reopened") { passwords.isReady }
        XCTAssertEqual(passwords.vault.entry(saved.id)?.title, "saved")
        let second = try XCTUnwrap(passwords.newRecoveryKey, "Nobody confirmed the first one")
        XCTAssertNotEqual(second, first)
    }

    /// Quitting is no answer to the recovery key, and neither is turning Oriv Passwords off.
    func testARecoveryKeyNobodyConfirmedIsReplacedAtTheNextStart() async throws {
        restoreFormsAfterTest()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), cloud = MemoryCloud()
        defer { try? FileManager.default.removeItem(at: root) }
        var config = OrivPasswords.Configuration.testing(cloud: cloud, presence: ApprovingPresence())
        config.directory = root
        func launch() async throws -> OrivPasswords {
            let passwords = OrivPasswords(config)
            passwords.isEnabled = true
            // A sync still running could write to the files the next one reads.
            try await eventually("vault opens and syncs") { if case .synced = passwords.syncStatus { passwords.isReady } else { false } }
            return passwords
        }
        let first = try await launch(), unseen = try XCTUnwrap(first.newRecoveryKey)
        // The process ends here: nothing more is asked of it, and the next one has only the files, the keychain and iCloud.
        let second = try await launch(), shown = try XCTUnwrap(second.newRecoveryKey)
        XCTAssertNotEqual(shown, unseen)
        XCTAssertNil(cloud.recovery, "Nobody has saved a key")
        let files = try FileManager.default.subpathsOfDirectory(atPath: root.path).compactMap { try? Data(contentsOf: root.appendingPathComponent($0)) }
        for text in [shown.displayString, shown.displayString.replacingOccurrences(of: "-", with: "")] {
            XCTAssertFalse(files.contains { $0.range(of: Data(text.utf8)) != nil }, "The key itself is never written down")
        }
        _ = await second.confirm(unseen)
        XCTAssertEqual(second.newRecoveryKey, shown, "The answer was about another key")
        XCTAssertNil(cloud.recovery)
        // Done, but iCloud can't be reached.
        cloud.refusingRecovery = true
        guard case .failed(let problem) = await second.confirm(shown) else { return XCTFail("There is no copy") }
        XCTAssertTrue(problem.hasSuffix(OrivStrings.recoveryKeyNotNow), problem)
        XCTAssertEqual(second.newRecoveryKey, shown, "It stays on screen")
        // Not Now.
        second.closeRecoveryKey(shown)
        XCTAssertNil(second.newRecoveryKey)
        let third = try await launch(), last = try XCTUnwrap(third.newRecoveryKey, "It's asked again")
        cloud.refusingRecovery = false
        let answer = await third.confirm(last)
        XCTAssertEqual(answer, .saved)
        XCTAssertNil(third.newRecoveryKey)
        let held = try XCTUnwrap(cloud.recovery)
        XCTAssertEqual(try last.unwrap(held).identifier, cloud.key?.identifier)
        let fourth = try await launch()
        XCTAssertNil(fourth.newRecoveryKey)
        XCTAssertEqual(cloud.recovery, held)
        for passwords in [first, second, third, fourth] { passwords.isEnabled = false }
    }

    func testAKeySavedOnAnotherDeviceFirstIsTheOneInUse() async throws {
        restoreFormsAfterTest()
        let cloud = MemoryCloud()
        let devices = (0..<2).map { _ in OrivPasswords(.testing(cloud: cloud, presence: ApprovingPresence())) }
        defer { devices.forEach { $0.isEnabled = false } }
        for device in devices {
            device.isEnabled = true
            try await eventually("a key to save, and a sync") { if case .synced = device.syncStatus { device.newRecoveryKey != nil } else { false } }
        }
        let theirs = try XCTUnwrap(devices[1].newRecoveryKey), mine = try XCTUnwrap(devices[0].newRecoveryKey)
        let first = await devices[1].confirm(theirs), held = cloud.recovery, second = await devices[0].confirm(mine)
        XCTAssertEqual(first, .saved)
        XCTAssertEqual(second, .otherKeyInUse)
        XCTAssertEqual(devices[0].newRecoveryKey, mine, "It says so before it closes")
        XCTAssertEqual(cloud.recovery, held)
        devices[0].closeRecoveryKey(mine)
        XCTAssertNil(devices[0].newRecoveryKey)
    }

    /// iCloud can take minutes to give up.
    func testNotNowAppearsWhileICloudTakesTooLong() async throws {
        let answering = RecoveryKeyAnswering(patience: .milliseconds(10))
        var answer: CheckedContinuation<Void, Never>?
        answering.send { await withCheckedContinuation { answer = $0 }; return .saved }
        try await eventually("a way out") { answering.offersNotNow && answer != nil }
        XCTAssertTrue(answering.isSending)
        XCTAssertNil(answering.problem)
        answer?.resume()
        try await eventually("the answer") { answering.answer == .saved }
        XCTAssertFalse(answering.isSending)

        let quick = RecoveryKeyAnswering()
        quick.send { .saved }
        try await eventually("the answer") { quick.answer == .saved }
        XCTAssertFalse(quick.offersNotNow, "Nothing went wrong")
    }

    func testPasswordsNoDeviceHereCanOpenAreLeftAloneWithWhatToDo() async throws {
        restoreFormsAfterTest()
        let cloud = MemoryCloud(), mac = OrivPasswords(.testing(cloud: cloud, presence: ApprovingPresence()))
        defer { mac.isEnabled = false }
        mac.isEnabled = true
        try await eventually("vault opens") { mac.isReady }
        let key = cloud.key
        try mac.vault.add(VaultEdit(title: "Fixture"))
        mac.syncSoon(delay: 0)
        try await eventually("the item is in iCloud") { !cloud.savedIDs.isEmpty }
        cloud.key = nil
        let new = OrivPasswords(.testing(cloud: cloud, presence: ApprovingPresence()))
        defer { new.isEnabled = false }
        new.isEnabled = true
        try await eventually("it says what to do") {
            if case .failed(let text) = new.status { text.contains("Open Oriv on a device that has them") } else { false }
        }
        XCTAssertNil(cloud.key, "No second key")
        cloud.key = key
        new.retry()
        try await eventually("vault opens") { new.isReady }
    }

    func testASetupFromBeforeTurningOffNeverReplacesTheKeyOnScreen() async throws {
        restoreFormsAfterTest()
        let cloud = MemoryCloud(), passwords = OrivPasswords(.testing(cloud: cloud, presence: ApprovingPresence()))
        defer { passwords.isEnabled = false }
        // iCloud can answer long after nobody waits for it.
        var answer: CheckedContinuation<Void, Never>?
        cloud.atNextKeySave = { await withCheckedContinuation { answer = $0 } }
        passwords.isEnabled = true
        try await eventually("the first setup waits for iCloud") { answer != nil }
        passwords.isEnabled = false
        passwords.isEnabled = true
        // Long enough for the second to finish, if it didn't take turns.
        try await Task.sleep(for: .milliseconds(200))
        answer?.resume()
        try await eventually("a key to save, and a sync") { if case .synced = passwords.syncStatus { passwords.newRecoveryKey != nil } else { false } }
        // And for the first to end, however late it goes on.
        try await Task.sleep(for: .milliseconds(200))
        let shown = try XCTUnwrap(passwords.newRecoveryKey), result = await passwords.confirm(shown)
        XCTAssertEqual(result, .saved)
        XCTAssertEqual(try shown.unwrap(XCTUnwrap(cloud.recovery)).identifier, cloud.key?.identifier)
    }

    func testTurningOffWhileICloudTakesTheRecoveryCopyLeavesNoKeyOnScreen() async throws {
        restoreFormsAfterTest()
        let cloud = MemoryCloud(), passwords = OrivPasswords(.testing(cloud: cloud, presence: ApprovingPresence()))
        defer { passwords.isEnabled = false }
        passwords.isEnabled = true
        try await eventually("a key to save") { passwords.newRecoveryKey != nil }
        let shown = try XCTUnwrap(passwords.newRecoveryKey)
        cloud.onRecoverySaved = { [weak passwords] in passwords?.isEnabled = false }
        _ = await passwords.confirm(shown)
        XCTAssertNil(passwords.newRecoveryKey, "Nothing appears once it's off")
        cloud.onRecoverySaved = nil
        passwords.isEnabled = true
        try await eventually("opens and syncs") { if case .synced = passwords.syncStatus { passwords.isReady } else { false } }
        XCTAssertNil(passwords.newRecoveryKey, "It was saved")
        XCTAssertEqual(try shown.unwrap(XCTUnwrap(cloud.recovery)).identifier, cloud.key?.identifier)
    }

    func testAVaultStartedOfflineShowsItsKeyOnceICloudAnswers() async throws {
        restoreFormsAfterTest()
        let cloud = MemoryCloud()
        cloud.refusingRecords = true
        let passwords = OrivPasswords(.testing(cloud: cloud, presence: ApprovingPresence()))
        defer { passwords.isEnabled = false }
        passwords.isEnabled = true
        try await eventually("paused") { if case .paused = passwords.syncStatus { passwords.isReady } else { false } }
        XCTAssertNil(passwords.newRecoveryKey)
        cloud.refusingRecords = false
        passwords.syncSoon(delay: 0)
        try await eventually("a key to save") { passwords.newRecoveryKey != nil }
        XCTAssertNil(cloud.recovery)
    }

    func testRefusedRecordsStayLocalThenUploadWithoutSyncingNeverList() async throws {
        restoreFormsAfterTest()
        let cloud = MemoryCloud()
        cloud.refusingRecords = true
        let mac = OrivPasswords(.testing(cloud: cloud, presence: ApprovingPresence()))
        defer { mac.isEnabled = false }
        mac.isEnabled = true
        try await eventually("paused") { if case .paused = mac.syncStatus { mac.isReady } else { false } }
        let entry = try mac.vault.add(VaultEdit(title: "offline"))
        mac.submitted(login("fixture", "example"), tabID: UUID())
        mac.neverSave(for: try XCTUnwrap(mac.prompts.values.first))
        XCTAssertTrue(mac.isNeverSaved(site))
        XCTAssertFalse(mac.syncsWithICloud)
        XCTAssertEqual(cloud.savedIDs, [])
        cloud.refusingRecords = false
        mac.appDidBecomeActive()
        try await eventually("reconnected") { if case .synced = mac.syncStatus { true } else { false } }
        XCTAssertEqual(cloud.savedIDs, [entry.id])
        XCTAssertNotNil(mac.newRecoveryKey)
        let peer = OrivPasswords(.testing(cloud: cloud, presence: ApprovingPresence()))
        defer { peer.isEnabled = false }
        peer.isEnabled = true
        try await eventually("peer synced") { peer.vault.entry(entry.id) != nil }
        XCTAssertTrue(peer.neverSave.isEmpty)
    }

    func testIndependentlyCreatedVaultPausesWithoutReplacingEitherCopy() async throws {
        restoreFormsAfterTest()
        let cloud = MemoryCloud()
        let first = OrivPasswords(.testing(cloud: cloud, presence: ApprovingPresence()))
        defer { first.isEnabled = false }
        first.isEnabled = true
        try await eventually("first vault synced") { if case .synced = first.syncStatus { true } else { false } }
        let remote = try first.vault.add(VaultEdit(title: "remote"))
        first.syncSoon(delay: 0)
        try await eventually("first item uploaded") { cloud.savedIDs == [remote.id] }
        var config = OrivPasswords.Configuration.testing(cloud: cloud, presence: ApprovingPresence())
        let own = VaultKey.generate()
        config.keychain = MemoryVaultKeychain(own)
        let second = OrivPasswords(config)
        defer { second.isEnabled = false }
        second.isEnabled = true
        let expected = OrivPasswords.SyncStatus.paused(OrivPasswords.message(for: VaultSyncError.keyMismatch))
        try await eventually("separate vault paused") { second.isReady && second.syncStatus == expected }
        let local = try second.vault.add(VaultEdit(title: "local"))
        let attempts = cloud.keySaveAttempts
        second.syncSoon(delay: 0)
        try await eventually("second preparation finished") { cloud.keySaveAttempts > attempts }
        XCTAssertEqual(second.syncStatus, expected)
        XCTAssertEqual(try config.keychain.load()?.identifier, own.identifier)
        XCTAssertEqual(second.vault.entries.map(\.id), [local.id])
        XCTAssertEqual(cloud.savedIDs, [remote.id])
    }

    func testDeviceOnlyVaultExpiresDeletedItemsWhenReopenedAfterThirtyDays() async throws {
        restoreFormsAfterTest()
        let then = Date.now.addingTimeInterval(-31 * 86400)
        var config = OrivPasswords.Configuration.testing(presence: ApprovingPresence())
        let clock = Mutex(then)
        config.now = { clock.withLock { $0 } }
        let passwords = OrivPasswords(config)
        defer { passwords.isEnabled = false }
        passwords.isEnabled = true
        try await eventually("opened") { passwords.isReady }
        let entry = try passwords.vault.add(VaultEdit(title: "expired"))
        XCTAssertTrue(passwords.moveToRecentlyDeleted(entry))
        passwords.isEnabled = false
        clock.withLock { $0 = .now }
        passwords.isEnabled = true
        try await eventually("reopened") { passwords.isReady }
        XCTAssertTrue(passwords.vault.recentlyDeleted.isEmpty)
    }

    func testDailyBackupAfterAnotherDayOfUseWithoutRestart() async throws {
        restoreFormsAfterTest()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Daily-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let backups = root.appendingPathComponent("Backups")
        let key = VaultKey.generate()
        let disk = DirectoryVaultStorage(directory: root.appendingPathComponent("Items"))
        try disk.save(SealedItem.seal(VaultItem(title: "fixture"), with: key))
        var config = OrivPasswords.Configuration.testing(cloud: MemoryCloud(), presence: ApprovingPresence())
        config.directory = root
        config.keychain = MemoryVaultKeychain(key)
        let today = Date.now
        let tomorrow = today.addingTimeInterval(86400)
        let clock = Mutex(today)
        config.now = { clock.withLock { $0 } }
        let passwords = OrivPasswords(config)
        defer { passwords.isEnabled = false }
        passwords.isEnabled = true
        try await eventually("first sync") { passwords.syncStatus == .synced(today) }
        try await eventually("first backup") { !passwords.isBackingUp }
        XCTAssertEqual(VaultBackup.snapshots(in: backups).count, 1)
        clock.withLock { $0 = tomorrow }
        try passwords.vault.add(VaultEdit(title: "second day"))
        passwords.appDidBecomeActive()
        try await eventually("next day sync") { passwords.syncStatus == .synced(tomorrow) }
        try await eventually("next day backup") { !passwords.isBackingUp }
        XCTAssertEqual(VaultBackup.snapshots(in: backups).count, 2)
    }

    func testAccountSwitchPausesSetupAndRetryButOpensLocalPasswords() async throws {
        restoreFormsAfterTest()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Account-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let home = MemoryCloud()
        var config = OrivPasswords.Configuration.testing(cloud: home, presence: ApprovingPresence())
        config.directory = root
        let first = OrivPasswords(config)
        first.isEnabled = true
        try await eventually("initial sync") { if case .synced = first.syncStatus { true } else { false } }
        let saved = try first.vault.add(VaultEdit(title: "local"))
        first.isEnabled = false

        let other = MemoryCloud()
        other.account = "other"
        config.cloud = other
        let reopened = OrivPasswords(config)
        defer { reopened.isEnabled = false }
        reopened.isEnabled = true
        let paused = OrivPasswords.SyncStatus.paused(OrivPasswords.message(for: VaultSyncError.accountChanged))
        try await eventually("local vault opened with sync paused") { reopened.isReady && reopened.syncStatus == paused }
        XCTAssertEqual(reopened.vault.entries.map(\.id), [saved.id])
        let checks = other.accountChecks
        reopened.syncSoon(delay: 0)
        try await eventually("retry checked the account") { other.accountChecks > checks && reopened.syncStatus == paused }
        XCTAssertNil(reopened.newRecoveryKey)
        XCTAssertEqual(other.keySaveAttempts, 0)
        XCTAssertEqual(other.keyReads, 0)
        XCTAssertTrue(other.savedIDs.isEmpty)

        let recovery = RecoveryKey.generate()
        other.recovery = try recovery.wrap(.generate())
        let message = await reopened.recover(with: recovery.displayString)
        XCTAssertEqual(message, OrivPasswords.message(for: VaultSyncError.accountChanged))
        XCTAssertEqual(other.keyReads, 0)
        XCTAssertEqual(other.keySaveAttempts, 0)
        XCTAssertEqual(reopened.vault.entries.map(\.id), [saved.id])

        reopened.isEnabled = false
        other.key = .generate()
        config.keychain = MemoryVaultKeychain()
        let missingKey = OrivPasswords(config)
        defer { missingKey.isEnabled = false }
        missingKey.isEnabled = true
        try await eventually("other account refused") {
            missingKey.status == .failed(OrivPasswords.message(for: VaultSyncError.accountChanged))
        }
        XCTAssertNil(try config.keychain.load())
        XCTAssertEqual(other.keyReads, 0)
        XCTAssertEqual(other.keySaveAttempts, 0)
    }

    func testOversizedItemsAreReportedUntilTheyFit() async throws {
        restoreFormsAfterTest()
        let cloud = MemoryCloud()
        let passwords = OrivPasswords(.testing(cloud: cloud, presence: ApprovingPresence()))
        defer { passwords.isEnabled = false }
        passwords.isEnabled = true
        try await eventually("initial sync") { if case .synced = passwords.syncStatus { true } else { false } }
        let note = try passwords.vault.add(VaultEdit(notes: String(repeating: "x", count: 160_000)), kind: .note)
        let small = try passwords.vault.add(VaultEdit(title: "small"))
        passwords.syncSoon(delay: 0)
        try await eventually("size warning") {
            passwords.syncStatus == .partial("1 item is too large for iCloud and stays on this Mac.")
        }
        XCTAssertEqual(cloud.savedIDs, [small.id])
        XCTAssertEqual(OrivPasswords.sizeWarning(2), "2 items are too large for iCloud and stay on this Mac.")
        try passwords.vault.update(note.id, with: VaultEdit(notes: "short"))
        passwords.syncSoon(delay: 0)
        try await eventually("note uploaded") { if case .synced = passwords.syncStatus { true } else { false } }
        XCTAssertEqual(cloud.savedIDs, [small.id, note.id])
    }

    func testDeviceOnlyMaintenancePurgesAndBacksUpOnANewDayAndStopsWhenOff() async throws {
        restoreFormsAfterTest()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Local-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = Mutex(Date.now)
        var config = OrivPasswords.Configuration.testing(presence: ApprovingPresence())
        config.directory = root
        config.now = { clock.withLock { $0 } }
        let passwords = OrivPasswords(config)
        defer { passwords.isEnabled = false }
        passwords.isEnabled = true
        try await eventually("opened") { passwords.isReady }
        let expired = try passwords.vault.add(VaultEdit(title: "expired"))
        try passwords.vault.add(VaultEdit(title: "kept"))
        try passwords.vault.moveToRecentlyDeleted(expired.id)
        clock.withLock { $0 += Vault.recentlyDeletedLifetime }
        passwords.appDidBecomeActive()
        XCTAssertNil(passwords.vault.entry(expired.id))
        let backups = root.appendingPathComponent("Backups")
        try await eventually("backed up") { !passwords.isBackingUp }
        XCTAssertEqual(VaultBackup.snapshots(in: backups).count, 1)
        let files = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Items").path)
        XCTAssertEqual(files.count, 1)
        passwords.isEnabled = false
        clock.withLock { $0 += 86400 }
        passwords.appDidBecomeActive()
        XCTAssertEqual(VaultBackup.snapshots(in: backups).count, 1)
    }

    func testOfflinePurgeSurvivesTurningPasswordsOffUntilSyncResumes() async throws {
        restoreFormsAfterTest()
        let cloud = MemoryCloud()
        let clock = Mutex(Date.now)
        var config = OrivPasswords.Configuration.testing(cloud: cloud, presence: ApprovingPresence())
        config.now = { clock.withLock { $0 } }
        let passwords = OrivPasswords(config)
        defer { passwords.isEnabled = false }
        passwords.isEnabled = true
        try await eventually("initial sync") { if case .synced = passwords.syncStatus { true } else { false } }
        let entry = try passwords.vault.add(VaultEdit(title: "expired"))
        try passwords.vault.moveToRecentlyDeleted(entry.id)
        passwords.syncSoon(delay: 0)
        try await eventually("deleted item uploaded") { cloud.savedIDs == [entry.id] }
        clock.withLock { $0 += Vault.recentlyDeletedLifetime }
        cloud.offline = true
        passwords.appDidBecomeActive()
        try await eventually("offline purge") {
            if case .paused = passwords.syncStatus { passwords.vault.entry(entry.id) == nil } else { false }
        }
        XCTAssertEqual(cloud.savedIDs, [entry.id])
        passwords.isEnabled = false
        cloud.offline = false
        passwords.isEnabled = true
        try await eventually("deletion delivered") { passwords.isReady && cloud.savedIDs.isEmpty }
        XCTAssertNil(passwords.vault.entry(entry.id))
    }

    // MARK: Pages

    private func mount(_ webView: WKWebView) -> NSWindow {
        let window = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                                             styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = webView
        BackgroundUIMode.show(window, key: true)
        return window
    }

    private func open(_ path: String, title: String, isPrivate: Bool = false) async throws -> (BrowserController, BrowserTab, NSWindow, RecordingForms) {
        try XCTSkipUnless(BackgroundUIMode.isEnabled, "Passwords tests run off-screen only")
        restoreFormsAfterTest()
        PasswordForms.isEnabled = true
        let recorder = RecordingForms()
        PasswordForms.handler = recorder
        let controller = BrowserController(testing: true)
        let tab = controller.session.addTab(isPrivate: isPrivate, load: false)
        let window = mount(tab.webView)
        tab.navigate(to: try XCTUnwrap(URL(string: fixture + path)))
        try await waitForFixtureCondition("\(path) fixture", timeout: 15) { tab.title == title && !tab.isLoading }
        XCTAssertTrue(window.makeFirstResponder(tab.webView))
        return (controller, tab, window, recorder)
    }

    private func page(_ tab: BrowserTab, _ script: String) async throws -> Any? {
        try await tab.webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
    }

    func testLoginFormsReportFocusFillAfterApprovalAndCaptureTheSentLogin() async throws {
        let (controller, tab, window, recorder) = try await open("/login", title: "AutoFill check")
        defer { tab.close(); window.close(); controller.shutdown() }
        _ = try await page(tab, "document.querySelector('input[type=password]').focus()")
        try await eventually("password focus", scaleForWebKit: true) { recorder.focus?.kind == .password }
        let focus = try XCTUnwrap(recorder.focus)
        XCTAssertEqual(focus.origin.absoluteString, fixture)
        XCTAssertTrue(focus.isMainFrame)
        let rect = try XCTUnwrap(focus.rect)
        XCTAssertGreaterThan(rect.width, 20)
        XCTAssertNotNil(OrivPasswordsTests.viewRect(rect, tab.webView))

        let wrongOrigin = await tab.passwordForms.fill(username: "demo", password: "pw", origin: URL(string: "https://example.com")!)
        XCTAssertNil(wrongOrigin, "the script refuses a frame on another origin")
        let filled = await tab.passwordForms.fill(username: "demo", password: "s3cret-pw", origin: focus.origin)
        XCTAssertEqual(filled, .password)
        let values = try await page(tab, "return [...document.querySelectorAll('input')].map(i => i.value).join('|')") as? String
        XCTAssertEqual(values, "demo|s3cret-pw")

        _ = try await page(tab, "document.querySelector('form').requestSubmit(); document.querySelector('input[type=password]').type = 'text'")
        try await Task.sleep(for: .milliseconds(1500))
        XCTAssertEqual(recorder.submissions, [], "still asking for the password, even with it shown as text")
        _ = try await page(tab, "document.querySelector('form').remove()")
        try await eventually("submission", scaleForWebKit: true) { !recorder.submissions.isEmpty }
        XCTAssertEqual(recorder.submissions.map(\.kind), [.login])
        XCTAssertEqual(recorder.submissions.first?.username, "demo")
        XCTAssertEqual(recorder.submissions.first?.password, "s3cret-pw")
        XCTAssertEqual(recorder.submissions.first?.origin.absoluteString, fixture)
    }

    func testPageScriptsCantReachTheFormScript() async throws {
        let (controller, tab, window, _) = try await open("/login", title: "AutoFill check")
        defer { tab.close(); window.close(); controller.shutdown() }
        let visible = try await page(tab, "return typeof window.__orivPasswordForms + ',' + typeof window.webkit?.messageHandlers?.passwordFormSubmit") as? String
        XCTAssertEqual(visible, "undefined,undefined")
    }

    func testPrivateTabsFillButNeverReportWhatWasSent() async throws {
        let (controller, tab, window, recorder) = try await open("/login", title: "AutoFill check", isPrivate: true)
        defer { tab.close(); window.close(); controller.shutdown() }
        _ = try await page(tab, "document.querySelector('input[type=password]').focus()")
        try await eventually("password focus", scaleForWebKit: true) { recorder.focus?.kind == .password }
        let filled = await tab.passwordForms.fill(username: "demo", password: "pw", origin: try XCTUnwrap(recorder.focus?.origin))
        XCTAssertEqual(filled, .password)
        _ = try await page(tab, "document.querySelector('form').requestSubmit()")
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(recorder.submissions, [])
    }

    func testSignUpFormsTakeAStrongPasswordInEveryNewPasswordField() async throws {
        let (controller, tab, window, recorder) = try await open("/signup", title: "Sign up")
        defer { tab.close(); window.close(); controller.shutdown() }
        _ = try await page(tab, "document.querySelector('[name=username]').value = 'new-user'; document.querySelector('input[type=password]').focus()")
        try await eventually("new password focus", scaleForWebKit: true) { recorder.focus?.kind == .newPassword }
        let username = await tab.passwordForms.fillNewPassword("kodbyp-3exhuc-Fazhoq", origin: try XCTUnwrap(recorder.focus?.origin))
        XCTAssertEqual(username, "new-user")
        let value = try await page(tab, "return document.querySelector('input[type=password]').value") as? String
        XCTAssertEqual(value, "kodbyp-3exhuc-Fazhoq")
        _ = try await page(tab, "document.querySelector('form').requestSubmit(); document.querySelector('form').remove()")
        try await eventually("submission", scaleForWebKit: true) { !recorder.submissions.isEmpty }
        XCTAssertEqual(recorder.submissions.first?.kind, .signup)
        XCTAssertEqual(recorder.submissions.first?.username, "new-user")
    }

    func testASignInThatIsAskedForAgainIsNeverOfferedForSaving() async throws {
        let (controller, tab, window, recorder) = try await open("/login", title: "AutoFill check")
        defer { tab.close(); window.close(); controller.shutdown() }
        _ = try await page(tab, """
            document.querySelector('[name=username]').value = 'demo';
            document.querySelector('input[type=password]').value = 'mistyped';
            document.querySelector('form').requestSubmit();
            setTimeout(() => { location.href = '/login?failed'; }, 50);
            """)
        try await waitForFixtureCondition("the page asks again", timeout: 15) { tab.url?.query() == "failed" && !tab.isLoading }
        try await Task.sleep(for: .milliseconds(3000))
        // Leaving for a page with no password field doesn't bring the mistyped login back.
        _ = try await page(tab, "document.querySelector('form').remove()")
        try await Task.sleep(for: .milliseconds(1500))
        XCTAssertEqual(recorder.submissions, [])
    }

    func testASignUpThatLeadsToTheSignInPageIsStillOffered() async throws {
        let (controller, tab, window, recorder) = try await open("/signup", title: "Sign up")
        defer { tab.close(); window.close(); controller.shutdown() }
        _ = try await page(tab, """
            document.querySelector('[name=username]').value = 'new-user';
            for (const input of document.querySelectorAll('input[type=password]')) input.value = 'my-own-new-pw';
            document.querySelector('form').requestSubmit();
            setTimeout(() => { location.href = '/login'; }, 50);
            """)
        try await eventually("submission", scaleForWebKit: true) { !recorder.submissions.isEmpty }
        XCTAssertEqual(tab.title, "AutoFill check", "waits until the sign-up form is gone")
        XCTAssertEqual(recorder.submissions.map(\.kind), [.signup])
        XCTAssertEqual(recorder.submissions.first?.password, "my-own-new-pw")
    }

    func testTwoStepSignInsOfferTheSameLoginOnThePasswordPage() async throws {
        let (controller, tab, window, _) = try await open("/login-2step", title: "Sign in · username")
        defer { tab.close(); window.close(); controller.shutdown() }
        let passwords = OrivPasswords(.testing(presence: ApprovingPresence()))
        passwords.isEnabled = true
        try await eventually("vault opens") { passwords.isReady }
        let origin = try XCTUnwrap(URL(string: fixture))
        for name in ["octo", "hubot"] {
            _ = try passwords.vault.add(VaultEdit(sites: [fixture], username: name, password: "pw-\(name)"))
        }
        let assistant = PasswordAssistant(passwords: passwords)
        assistant.install()
        defer { assistant.hide() }
        let picked = try XCTUnwrap(passwords.entries(for: origin).last)
        _ = try await page(tab, "document.querySelector('[name=username]').focus()")
        try await eventually("logins offered", scaleForWebKit: true) { assistant.panel.model.items.count == 2 }
        // The same when the field gets its focus while the vault is still opening.
        let field = try XCTUnwrap(tab.passwordForms.focus)
        func focusWhileOpening() {
            assistant.passwordForms(tab.passwordForms, in: tab, didFocus: nil)
            passwords.isEnabled = false
            passwords.isEnabled = true
            XCTAssertFalse(passwords.isReady)
            assistant.passwordForms(tab.passwordForms, in: tab, didFocus: field)
            XCTAssertFalse(assistant.panel.isVisible)
        }
        // By the time it's open the person may be somewhere else.
        assistant.hasKeyboard = { _ in false }
        focusWhileOpening()
        try await eventually("vault opens again") { passwords.isReady }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(assistant.panel.isVisible)
        assistant.hasKeyboard = { _ in true }
        focusWhileOpening()
        try await eventually("logins offered once it's open") { assistant.panel.isVisible && assistant.panel.model.items.count == 2 }
        assistant.panel.model.choose(.login(picked))
        try await waitForFixtureCondition("user name filled", timeout: 10) {
            (try? await self.page(tab, "return document.querySelector('[name=username]').value") as? String) == picked.username
        }
        assistant.panel.model.items = []
        _ = try await page(tab, "document.querySelector('form').requestSubmit()")
        try await waitForFixtureCondition("password step", timeout: 15) { tab.title == "Sign in · password" && !tab.isLoading }
        _ = try await page(tab, "document.querySelector('input[type=password]').focus()")
        try await eventually("password offered at once", scaleForWebKit: true) { assistant.panel.model.items.first == .login(picked) }
        XCTAssertEqual(assistant.panel.model.selected, 0, "Return fills the password of the login picked on the first page")
    }

    func testAFinishedFillHoldsBackTheListButTheUserNameAloneDoesNot() throws {
        let controller = BrowserController(testing: true)
        defer { controller.shutdown() }
        let tab = controller.session.addTab(load: false), other = controller.session.addTab(load: false)
        let entry = UUID()
        let whole = PasswordFillMemory(tab: tab, origin: site, filled: .password, entry: entry)
        XCTAssertTrue(whole.holdsBack(.username, in: tab, on: site))
        XCTAssertTrue(whole.holdsBack(.password, in: tab, on: site))
        XCTAssertFalse(whole.holdsBack(.code, in: tab, on: site))
        XCTAssertNil(whole.continues(.password, in: tab, on: site))
        let half = PasswordFillMemory(tab: tab, origin: site, filled: .username, entry: entry)
        XCTAssertTrue(half.holdsBack(.username, in: tab, on: site))
        XCTAssertFalse(half.holdsBack(.password, in: tab, on: site))
        XCTAssertEqual(half.continues(.password, in: tab, on: site), entry)
        XCTAssertNil(half.continues(.password, in: other, on: site))
        XCTAssertNil(half.continues(.password, in: tab, on: URL(string: "https://gitlab.com")!))
        XCTAssertNil(half.continues(.password, in: tab, on: site, now: .now.addingTimeInterval(61)))
    }

    func testAStrongPasswordForASavedLoginWaitsUntilConfirmed() async throws {
        let passwords = try await makePasswords()
        let entry = try passwords.vault.add(VaultEdit(sites: ["https://github.com"], username: "octo", password: "old-pw"))
        passwords.saveGenerated("kodbyp-3exhuc-Fazhoq", username: "octo", origin: site)
        XCTAssertNotNil(passwords.vault.entry(entry.id)?.pendingPasswordDate)
        XCTAssertFalse(passwords.resolvePending(entry, worked: true), "only the unlocked Passwords window decides")
        let before = await passwords.credential(entry, for: site)
        XCTAssertEqual(before?.password, "old-pw", "the saved password keeps filling until the change is confirmed")
        let tab = UUID()
        passwords.submitted(login("octo", "kodbyp-3exhuc-Fazhoq", kind: .change), tabID: tab)
        passwords.accept(try XCTUnwrap(passwords.prompt(for: tab)))
        XCTAssertNil(passwords.vault.entry(entry.id)?.pendingPasswordDate, "accepting the prompt confirms it")
        let after = await passwords.credential(entry, for: site)
        XCTAssertEqual(after?.password, "kodbyp-3exhuc-Fazhoq")
    }

    func testCodesAboutToRunOutAreSwappedForTheNextOne() async throws {
        restoreFormsAfterTest()
        let start = Date.now
        // One second before a code runs out, moving with the real clock.
        let edge = Date(timeIntervalSince1970: 1_700_000_010 - 1)
        var configuration = OrivPasswords.Configuration.testing(presence: ShiftedPresence(start: start, edge: edge))
        configuration.now = { edge.addingTimeInterval(Date.now.timeIntervalSince(start)) }
        let passwords = OrivPasswords(configuration)
        passwords.isEnabled = true
        try await eventually("vault opens") { passwords.isReady }
        let entry = try passwords.vault.add(VaultEdit(sites: ["https://github.com"], username: "octo", oneTimeCode: "JBSWY3DPEHPK3PXP"))
        let filled = await passwords.oneTimeCode(entry, for: site)
        let code = try XCTUnwrap(filled)
        XCTAssertGreaterThan(code.expiresAt.timeIntervalSince(edge), 25, "the next code, not the one about to run out")
    }

    func testCodeFieldsAreFoundByTheirNamesAndLabels() async throws {
        let (controller, tab, window, recorder) = try await open("/otp", title: "Verification code")
        defer { tab.close(); window.close(); controller.shutdown() }
        func kind(_ html: String) async throws -> PasswordFormFocus.Kind? {
            _ = try await tab.webView.callAsyncJavaScript(
                "document.activeElement?.blur(); document.querySelector('form').innerHTML = html; await new Promise(r => setTimeout(r, 60)); document.querySelector('#x').focus();",
                arguments: ["html": html], in: nil, contentWorld: .page)
            try await Task.sleep(for: .milliseconds(150))
            return recorder.focus?.kind
        }
        for html in [#"<input id="x" name="otpCode">"#, #"<input id="x" name="mfaCode">"#, #"<input id="x" name="totpPin" type="tel">"#,
                     #"<input id="x" name="twoFactorCode">"#, #"<input id="x" name="otc">"#, #"<input id="x" name="tfa_code">"#,
                     #"<input id="x" placeholder="Enter 6-digit code">"#, #"<input id="x" name="passcode" inputmode="numeric">"#,
                     #"<label>Security code <input id="x"></label>"#, #"<label>Code <input id="x" maxlength="6"></label>"#,
                     #"<label>Código de verificación <input id="x"></label>"#, #"<input id="x" type="password" name="otp">"#,
                     #"<input id="x" maxlength="1" inputmode="numeric">"# + String(repeating: #"<input maxlength="1" inputmode="numeric">"#, count: 5)] {
            let found = try await kind(html)
            XCTAssertEqual(found, .code, html)
        }
        for html in [#"<input id="x" name="zipCode" inputmode="numeric">"#, #"<label>PIN code <input id="x" maxlength="6"></label>"#,
                     #"<input id="x" name="promo_code" maxlength="8">"#, #"<input id="x" name="countryCode" type="tel">"#,
                     #"<input id="x" name="code">"#, #"<input name="cardNumber"><input id="x" name="securityCode" maxlength="4">"#,
                     #"<input id="x" name="postal" autocomplete="postal-code" maxlength="6">"#] {
            let found = try await kind(html)
            XCTAssertNil(found, html)
        }
        for html in [#"<input id="x" type="password" name="password">"#, #"<label>Login PIN <input id="x" type="password"></label>"#,
                     #"<input id="x" type="password" name="accessCode">"#] {
            let found = try await kind(html)
            XCTAssertEqual(found, .password, html)
        }
    }

    func testChangePasswordFormsSendTheNewPassword() async throws {
        let (controller, tab, window, recorder) = try await open("/change-password", title: "Change password")
        defer { tab.close(); window.close(); controller.shutdown() }
        _ = try await page(tab, """
            const [current, created] = document.querySelectorAll('input[type=password]');
            current.value = 'old-pw'; created.value = 'new-pw';
            document.querySelector('form').requestSubmit();
            """)
        try await eventually("submission", scaleForWebKit: true) { !recorder.submissions.isEmpty }
        XCTAssertEqual(recorder.submissions.first?.kind, .change)
        XCTAssertEqual(recorder.submissions.first?.password, "new-pw")
    }

    func testTwoStepSignInSendsTheUsernameFirst() async throws {
        let (controller, tab, window, recorder) = try await open("/login-2step", title: "Sign in · username")
        defer { tab.close(); window.close(); controller.shutdown() }
        _ = try await page(tab, "document.querySelector('[name=username]').value = 'octo'; document.querySelector('form').requestSubmit()")
        try await waitForFixtureCondition("password step", timeout: 15) { tab.title == "Sign in · password" && !tab.isLoading }
        XCTAssertEqual(recorder.submissions.map(\.kind), [.username])
        XCTAssertEqual(recorder.submissions.first?.username, "octo")
        XCTAssertEqual(recorder.submissions.first?.password, "")
    }

    func testCodeFieldsReportAsCodesAndTakeOnlyDigits() async throws {
        let (controller, tab, window, recorder) = try await open("/otp", title: "Verification code")
        defer { tab.close(); window.close(); controller.shutdown() }
        _ = try await page(tab, "document.querySelector('input').focus()")
        try await eventually("code focus", scaleForWebKit: true) { recorder.focus?.kind == .code }
        let origin = try XCTUnwrap(recorder.focus?.origin)
        let wrongOrigin = await tab.passwordForms.fillCode("123456", origin: URL(string: "https://example.com")!)
        XCTAssertFalse(wrongOrigin)
        let letters = await tab.passwordForms.fillCode("12ab56", origin: origin)
        XCTAssertFalse(letters, "only digits go into a code field")
        let filled = await tab.passwordForms.fillCode("123456", origin: origin)
        XCTAssertTrue(filled)
        let value = try await page(tab, "return document.querySelector('input').value") as? String
        XCTAssertEqual(value, "123456")
    }

    func testCodeBoxesTakeADigitEachAndCardSecurityCodesAreLeftAlone() async throws {
        let (controller, tab, window, recorder) = try await open("/otp-boxes", title: "Verification code boxes")
        defer { tab.close(); window.close(); controller.shutdown() }
        _ = try await page(tab, "document.querySelector('input').focus()")
        try await eventually("code focus", scaleForWebKit: true) { recorder.focus?.kind == .code }
        let filled = await tab.passwordForms.fillCode("654321", origin: try XCTUnwrap(recorder.focus?.origin))
        XCTAssertTrue(filled)
        let values = try await page(tab, "return [...document.querySelectorAll('input')].map(i => i.value).join('')") as? String
        XCTAssertEqual(values, "654321")

        let (cardController, card, cardWindow, cardRecorder) = try await open("/card", title: "Card")
        defer { card.close(); cardWindow.close(); cardController.shutdown() }
        _ = try await page(card, "document.querySelector('input[name=cvc]').focus()")
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertNil(cardRecorder.focus, "a card's security code isn't a verification code")
    }

    func testHiddenSuggestionPanelRetiresItsSelection() async throws {
        let passwords = try await makePasswords()
        let assistant = PasswordAssistant(passwords: passwords)
        let model = assistant.panel.model
        model.items = [.strongPassword("sample")]
        model.selected = 0
        model.hovered = 0
        XCTAssertFalse(assistant.panel.isVisible)
        assistant.hide()
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertNil(model.selected)
        XCTAssertNil(model.hovered)
    }

    func testSuggestionsLineUpWithTheFieldUnderTheToolbarAndAtAnyZoom() async throws {
        let (controller, tab, window, recorder) = try await open("/login", title: "AutoFill check")
        defer { tab.close(); window.close(); controller.shutdown() }
        let webView = tab.webView
        webView.obscuredContentInsets = NSEdgeInsets(top: 52, left: 0, bottom: 0, right: 0)
        webView.pageZoom = 1.25
        _ = try await page(tab, """
            const input = document.querySelector('input[type=password]');
            input.style.cssText = 'position: fixed; top: 100px; left: 60px; box-sizing: border-box; padding: 0; margin: 0; background: rgb(255, 0, 0); border: 0; width: 240px; height: 40px; outline: none';
            input.focus();
            """)
        try await eventually("password focus", scaleForWebKit: true) { recorder.focus?.kind == .password && recorder.focus?.rect?.height ?? 0 > 30 }
        let rect = try XCTUnwrap(Self.viewRect(try XCTUnwrap(recorder.focus?.rect), webView))
        XCTAssertEqual(rect.height, 50, accuracy: 1, "40 CSS pixels at 125%")
        XCTAssertEqual(webView.isFlipped ? rect.minY : webView.bounds.height - rect.maxY, 52 + 125, accuracy: 1, "below the toolbar inset")
        let snapshot = WKSnapshotConfiguration()
        // Snapshot coordinates start below the inset; this rect covers the whole view.
        snapshot.rect = NSRect(x: 0, y: -webView.obscuredContentInsets.top, width: webView.bounds.width, height: webView.bounds.height)
        let image = try await webView.takeSnapshot(configuration: snapshot)
        let bitmap = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil).map(NSBitmapImageRep.init(cgImage:)))
        let scale = CGFloat(bitmap.pixelsWide) / webView.bounds.width
        func color(_ x: CGFloat, _ y: CGFloat) -> NSColor? {
            let flippedY = webView.isFlipped ? y : webView.bounds.height - y
            return bitmap.colorAt(x: Int(x * scale), y: Int(flippedY * scale))?.usingColorSpace(.sRGB)
        }
        let inside = try XCTUnwrap(color(rect.midX, rect.midY))
        XCTAssertGreaterThan(inside.redComponent, 0.9)
        XCTAssertLessThan(inside.greenComponent, 0.2)
        let below = try XCTUnwrap(color(rect.midX, webView.isFlipped ? rect.maxY + 8 : rect.minY - 8))
        XCTAssertLessThan(below.redComponent - below.greenComponent, 0.3, "the field ends where Oriv thinks it does")
    }

    private static func viewRect(_ rect: CGRect, _ webView: WKWebView) -> NSRect? {
        PasswordAssistant.viewRect(for: rect, in: webView)
    }
}

/// An in-memory iCloud for the recovery-key check.
@MainActor private final class MemoryCloud: VaultCloudTransport {
    private var items: [UUID: VaultCloudItem] = [:]
    var key: VaultKey?
    var recovery: WrappedVaultKey?
    var account = "account"
    private(set) var accountChecks = 0
    private(set) var keyReads = 0
    private var revision = 0
    var refusingRecords = false
    var offline = false
    var refusingPushes = false
    /// Changes other devices made aren't in the next pull, as when they arrive just after it.
    var hidesChanges = false
    var findsConflicts = false
    /// Holds an answer back until this ends.
    var answersAfter: AsyncStream<Void>?
    private(set) var isWaiting = false
    /// Keeps every answer until its turn comes in `held`, even for a sync that was cancelled.
    var holdsAnswers = false
    var held: [CheckedContinuation<Void, Never>] = []
    private(set) var cancelled = 0
    /// Where each question for changes started from.
    private(set) var tokens: [Data?] = []
    private(set) var pushes = 0
    private(set) var conflicts = 0
    private(set) var keySaveAttempts = 0
    var savedIDs: Set<UUID> { Set(items.keys) }

    private func checkAvailability() throws {
        if refusingRecords { throw NSError(domain: "CKErrorDomain", code: 15) }
    }

    func accountIdentifier() async throws -> String { accountChecks += 1; return account }
    func fetchChanges(since token: Data?) async throws -> VaultCloudChanges {
        if offline { throw VaultSyncError.noAccount }
        tokens.append(token)
        let changes = VaultCloudChanges(changed: hidesChanges ? [] : Array(items.values), deleted: [], token: Data("\(revision)".utf8))
        if let answersAfter {
            isWaiting = true
            for await _ in answersAfter {}
            isWaiting = false
        }
        if holdsAnswers {
            await withTaskCancellationHandler { await withCheckedContinuation { held.append($0) } } onCancel: {
                Task { @MainActor in self.cancelled += 1 }
            }
        }
        return changes
    }
    func push(_ pushed: [VaultCloudItem]) async throws -> [UUID: VaultPushOutcome] {
        if refusingPushes { throw URLError(.networkConnectionLost) }
        revision += 1
        pushes += 1
        var outcomes: [UUID: VaultPushOutcome] = [:]
        for item in pushed {
            if findsConflicts, let current = items[item.sealed.id], current.tag != item.tag {
                conflicts += 1
                outcomes[item.sealed.id] = .conflict(current)
                continue
            }
            let tag = Data("\(revision)".utf8)
            items[item.sealed.id] = VaultCloudItem(sealed: item.sealed, tag: tag)
            outcomes[item.sealed.id] = .saved(tag: tag)
        }
        return outcomes
    }
    func delete(_ ids: [UUID]) async throws { ids.forEach { items[$0] = nil } }
    func fetchKey() async throws -> VaultKey? { keyReads += 1; try checkAvailability(); return key }
    func saveKeyIfAbsent(_ key: VaultKey) async throws -> VaultKey {
        if let hold = atNextKeySave { atNextKeySave = nil; await hold() }
        keySaveAttempts += 1
        try checkAvailability()
        if let existing = self.key { return existing }
        self.key = key
        return key
    }
    var onRecovery: (() -> Void)?
    var onRecoverySaved: (() -> Void)?
    var refusingRecovery = false
    /// Runs once, when the next setup saves its key.
    var atNextKeySave: (() async -> Void)?
    func fetchRecovery() async throws -> WrappedVaultKey? { keyReads += 1; onRecovery?(); return recovery }
    func saveRecoveryIfAbsent(_ wrapped: WrappedVaultKey) async throws -> WrappedVaultKey {
        if refusingRecovery { throw URLError(.notConnectedToInternet) }
        if let recovery { return recovery }
        recovery = wrapped
        onRecoverySaved?()
        return wrapped
    }
}
