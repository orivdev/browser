import Foundation
@testable import OrivVault
import Synchronization
import XCTest

/// An in-memory stand-in for the vault's iCloud zones, with CloudKit's change-tag and
/// change-token behavior.
@MainActor final class FakeVaultServer {
    struct Stored { var sealed: SealedItem; var version: Int }
    var records: [UUID: Stored] = [:]
    var log: [(sequence: Int, id: UUID, deleted: Bool)] = []
    var sequence = 0
    var key: VaultKey?
    var recovery: WrappedVaultKey?
    var account = "account-a"
    var failDeletes = false
    var expireTokens = false
    var resetPending = false
    var pushes = 0

    func record(_ id: UUID, deleted: Bool) {
        sequence += 1
        log.append((sequence, id, deleted))
    }

    /// What CloudKit does after a zone is deleted: everything is gone and old tokens fail.
    func wipe() {
        records = [:]
        log = []
        recovery = nil
        resetPending = true
    }
}

@MainActor final class FakeVaultTransport: VaultCloudTransport {
    let server: FakeVaultServer
    init(_ server: FakeVaultServer) { self.server = server }

    func accountIdentifier() async throws -> String { server.account }

    func fetchChanges(since token: Data?) async throws -> VaultCloudChanges {
        if server.resetPending, token != nil { server.resetPending = false; throw VaultSyncError.remoteReset }
        server.resetPending = false
        if server.expireTokens, token != nil { server.expireTokens = false; throw VaultSyncError.tokenExpired }
        let since = token.flatMap { Int(String(decoding: $0, as: UTF8.self)) } ?? 0
        var changed: [UUID] = []
        var deleted: [UUID] = []
        for entry in server.log where entry.sequence > since {
            changed.removeAll { $0 == entry.id }
            deleted.removeAll { $0 == entry.id }
            if entry.deleted { deleted.append(entry.id) } else { changed.append(entry.id) }
        }
        return VaultCloudChanges(changed: changed.compactMap { id in server.records[id].map { cloud($0) } },
                                 deleted: deleted, token: Data(String(server.sequence).utf8))
    }

    func push(_ items: [VaultCloudItem]) async throws -> [UUID: VaultPushOutcome] {
        server.pushes += 1
        var outcomes: [UUID: VaultPushOutcome] = [:]
        for item in items {
            let id = item.sealed.id
            let tagVersion = item.tag.flatMap { Int(String(decoding: $0, as: UTF8.self)) }
            if let current = server.records[id], tagVersion != current.version {
                outcomes[id] = .conflict(cloud(current))
                continue
            }
            let version = (server.records[id]?.version ?? 0) + 1
            server.records[id] = .init(sealed: item.sealed, version: version)
            server.record(id, deleted: false)
            outcomes[id] = .saved(tag: Data(String(version).utf8))
        }
        return outcomes
    }

    func delete(_ ids: [UUID]) async throws {
        if server.failDeletes { throw VaultSyncError.noAccount }
        for id in ids where server.records.removeValue(forKey: id) != nil { server.record(id, deleted: true) }
    }

    func fetchKey() async throws -> VaultKey? { server.key }
    func saveKeyIfAbsent(_ key: VaultKey) async throws -> VaultKey {
        if let existing = server.key { return existing }
        server.key = key
        return key
    }
    func fetchRecovery() async throws -> WrappedVaultKey? { server.recovery }
    func saveRecoveryIfAbsent(_ wrapped: WrappedVaultKey) async throws -> WrappedVaultKey {
        if let existing = server.recovery { return existing }
        server.recovery = wrapped
        return wrapped
    }

    private func cloud(_ stored: FakeVaultServer.Stored) -> VaultCloudItem {
        VaultCloudItem(sealed: stored.sealed, tag: Data(String(stored.version).utf8))
    }
}

private final class Clock: Sendable {
    private let date = Mutex(Date(timeIntervalSinceReferenceDate: 800_000_000))
    var now: Date { date.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { date.withLock { $0 += seconds } }
}

@MainActor final class VaultSyncTests: XCTestCase {
    private let clock = Clock()
    private let server = FakeVaultServer()
    private var directories: [URL] = []

    override func tearDown() async throws {
        for directory in directories { try? FileManager.default.removeItem(at: directory) }
    }

    private struct Device {
        let vault: Vault
        let sync: VaultSync
        let directory: URL
    }

    private func makeDevice(key: VaultKey, directory: URL? = nil) throws -> Device {
        let directory = directory ?? FileManager.default.temporaryDirectory.appendingPathComponent("OrivVaultSync-\(UUID().uuidString)")
        directories.append(directory)
        let clock = clock
        let vault = Vault(storage: DirectoryVaultStorage(directory: directory.appendingPathComponent("Items")), now: { clock.now })
        try vault.unlock(with: key)
        let sync = VaultSync(vault: vault, transport: FakeVaultTransport(server), stateURL: directory.appendingPathComponent("sync.json"))
        return Device(vault: vault, sync: sync, directory: directory)
    }

    private var proof: VaultRequester { .person(PresenceProof(verifiedAt: clock.now)) }

    func testItemsReachAnotherDeviceAndEditsOnBothConverge() async throws {
        let key = VaultKey.generate()
        let mac = try makeDevice(key: key)
        let phone = try makeDevice(key: key)
        let github = try mac.vault.add(VaultEdit(sites: ["github.com"], username: "octo", password: "one"))
        try mac.vault.add(VaultEdit(title: "Door", notes: "4321"), kind: .note)
        var report = try await mac.sync.sync()
        XCTAssertEqual(report.uploaded, 2)

        report = try await phone.sync.sync()
        XCTAssertEqual(report.received, 2)
        XCTAssertEqual(report.uploaded, 0, "items that came from iCloud aren't sent back")
        XCTAssertEqual(phone.vault.entries.map(\.title), ["Door", "github.com"])

        clock.advance(10)
        try mac.vault.update(github.id, with: VaultEdit(password: "from-mac"))
        clock.advance(10)
        try phone.vault.update(github.id, with: VaultEdit(username: "octocat"))
        try await mac.sync.sync()
        report = try await phone.sync.sync()
        XCTAssertEqual(report.uploaded, 1, "the merged item goes back up")
        try await mac.sync.sync()

        for device in [mac, phone] {
            XCTAssertEqual(device.vault.entry(github.id)?.username, "octocat")
            XCTAssertEqual(try device.vault.reveal(github.id, for: proof), "from-mac")
        }
        XCTAssertEqual(mac.vault.item(github.id), phone.vault.item(github.id))
        XCTAssertEqual(mac.vault.item(github.id)?.passwordHistory.map(\.password), ["one"])
        let pushes = server.pushes
        try await mac.sync.sync()
        try await phone.sync.sync()
        XCTAssertEqual(server.pushes, pushes, "nothing to upload once both match")
    }

    func testConflictingUploadsMergeInsteadOfOverwriting() async throws {
        let key = VaultKey.generate()
        let mac = try makeDevice(key: key)
        let phone = try makeDevice(key: key)
        let entry = try mac.vault.add(VaultEdit(sites: ["example.com"], username: "a", password: "1"))
        try await mac.sync.sync()
        try await phone.sync.sync()

        clock.advance(5)
        try phone.vault.update(entry.id, with: VaultEdit(notes: "phone note"))
        try await phone.sync.sync()
        clock.advance(5)
        try mac.vault.update(entry.id, with: VaultEdit(password: "2"))
        // The Mac uploads without having downloaded the phone's change first.
        let outcomes = try await FakeVaultTransport(server).push([VaultCloudItem(sealed: mac.vault.sealed(entry.id), tag: Data("1".utf8))])
        guard case .conflict = outcomes[entry.id] else { return XCTFail("stale tag must conflict") }
        try await mac.sync.sync()
        try await phone.sync.sync()
        XCTAssertEqual(phone.vault.item(entry.id)?.notes, "phone note")
        XCTAssertEqual(try phone.vault.reveal(entry.id, for: proof), "2")
        XCTAssertEqual(mac.vault.item(entry.id), phone.vault.item(entry.id))
    }

    func testChangesMadeBeforeAQuitUploadOnTheNextLaunchAndStateHoldsNoPlaintext() async throws {
        let key = VaultKey.generate()
        let mac = try makeDevice(key: key)
        let entry = try mac.vault.add(VaultEdit(sites: ["example.com"], username: "ann", password: "secret-one"))
        try await mac.sync.sync()
        try mac.vault.update(entry.id, with: VaultEdit(password: "secret-two"))

        let relaunched = try makeDevice(key: key, directory: mac.directory)
        let report = try await relaunched.sync.sync()
        XCTAssertEqual(report.uploaded, 1)
        XCTAssertEqual(try server.records[entry.id]?.sealed.open(with: key).password, "secret-two")
        let state = try Data(contentsOf: mac.directory.appendingPathComponent("sync.json"))
        for plaintext in ["secret", "ann", "example"] { XCTAssertNil(state.range(of: Data(plaintext.utf8))) }
    }

    func testRemoteDeletionsOnlyRemoveItemsAlreadyInRecentlyDeleted() async throws {
        let key = VaultKey.generate()
        let mac = try makeDevice(key: key)
        let phone = try makeDevice(key: key)
        let kept = try mac.vault.add(VaultEdit(title: "kept", sites: ["a.example"]))
        let binned = try mac.vault.add(VaultEdit(title: "binned", sites: ["b.example"]))
        try await mac.sync.sync()
        try await phone.sync.sync()
        try phone.vault.moveToRecentlyDeleted(binned.id)
        try await phone.sync.sync()
        try await mac.sync.sync()
        XCTAssertEqual(mac.vault.recentlyDeleted.map(\.id), [binned.id])

        // Something removes both records from iCloud outright.
        try await FakeVaultTransport(server).delete([kept.id, binned.id])
        let report = try await mac.sync.sync()
        XCTAssertEqual(report.removed, 1)
        XCTAssertNil(mac.vault.entry(binned.id))
        XCTAssertNotNil(mac.vault.entry(kept.id), "an active item survives a remote deletion")
        XCTAssertNotNil(server.records[kept.id], "and goes back up")
    }

    func testItemsLeaveEveryDeviceThirtyDaysAfterDeletion() async throws {
        let key = VaultKey.generate()
        let mac = try makeDevice(key: key)
        let phone = try makeDevice(key: key)
        let entry = try mac.vault.add(VaultEdit(sites: ["example.com"], password: "x"))
        try await mac.sync.sync()
        try await phone.sync.sync()
        try mac.vault.moveToRecentlyDeleted(entry.id)
        try await mac.sync.sync()
        try await phone.sync.sync()
        XCTAssertEqual(phone.vault.recentlyDeleted.map(\.id), [entry.id])

        clock.advance(Vault.recentlyDeletedLifetime + 1)
        let report = try await mac.sync.sync()
        XCTAssertEqual(report.removed, 1)
        XCTAssertNil(server.records[entry.id])
        try await phone.sync.sync()
        XCTAssertNil(phone.vault.entry(entry.id))
    }

    func testDeleteNowRemovesTheItemFromICloudAndOtherDevices() async throws {
        let key = VaultKey.generate()
        let mac = try makeDevice(key: key)
        let phone = try makeDevice(key: key)
        let entry = try mac.vault.add(VaultEdit(sites: ["example.com"], password: "x"))
        let other = try mac.vault.add(VaultEdit(sites: ["other.example"], password: "y"))
        try await mac.sync.sync()
        try await phone.sync.sync()
        try mac.vault.moveToRecentlyDeleted(entry.id)
        try mac.vault.moveToRecentlyDeleted(other.id)
        try await mac.sync.sync()
        try await phone.sync.sync()

        XCTAssertEqual(try mac.vault.emptyRecentlyDeleted(), 2)
        let report = try await mac.sync.sync()
        XCTAssertEqual(report.removed, 2)
        XCTAssertNil(server.records[entry.id])
        XCTAssertEqual(mac.vault.recentlyDeleted, [], "this device's own earlier upload doesn't bring them back")
        try await phone.sync.sync()
        XCTAssertEqual(phone.vault.recentlyDeleted, [])
        let again = try await mac.sync.sync()
        XCTAssertEqual(again.removed, 0, "each removal is sent once")
    }

    func testAdditionsMergeOnTheirOwnDatesAndSurviveAnOlderCopy() throws {
        var mac = VaultItem(sites: ["example.com"], password: "x", createdAt: clock.now)
        var phone = mac
        mac.apply(VaultEdit(hidesSecurityWarnings: true), at: clock.now.addingTimeInterval(5))
        phone.apply(VaultEdit(oneTimeCode: "otpauth://totp/a?secret=JBSWY3DPEHPK3PXP"), at: clock.now.addingTimeInterval(10))
        let merged = VaultItem.merge(mac, phone)
        XCTAssertTrue(merged.hidesSecurityWarnings)
        XCTAssertEqual(merged.oneTimeCode, "otpauth://totp/a?secret=JBSWY3DPEHPK3PXP")
        XCTAssertEqual(VaultItem.merge(phone, mac), merged)

        // Oriv 0.30.28 and earlier drop fields they don't know when they save a copy.
        var older = merged
        older.additions = nil
        XCTAssertEqual(VaultItem.merge(merged, older).additions, merged.additions)
        XCTAssertEqual(VaultItem.merge(older, merged).additions, merged.additions)

        // And they can still read an item that has them.
        struct Old: Decodable { let id: UUID; let fieldDates: [String: Date] }
        let data = try JSONEncoder().encode(merged)
        XCTAssertEqual(try JSONDecoder().decode(Old.self, from: data).fieldDates.count, VaultItem.Field.allCases.count)
        XCTAssertFalse(String(describing: merged).contains("JBSW"))
    }

    func testAnotherAppleAccountStopsSyncBeforeAnythingIsSent() async throws {
        let mac = try makeDevice(key: .generate())
        try mac.vault.add(VaultEdit(sites: ["example.com"], password: "x"))
        try await mac.sync.sync()
        XCTAssertEqual(mac.sync.accountIdentifier, "account-a")
        server.account = "account-b"
        try mac.vault.add(VaultEdit(sites: ["other.example"], password: "y"))
        let pushes = server.pushes
        do { try await mac.sync.sync(); XCTFail("expected accountChanged") }
        catch { XCTAssertEqual(error as? VaultSyncError, .accountChanged) }
        XCTAssertEqual(server.pushes, pushes)
    }

    func testExpiredTokensAndResetZonesRecoverWithoutLosingItems() async throws {
        let key = VaultKey.generate()
        let mac = try makeDevice(key: key)
        let first = try mac.vault.add(VaultEdit(sites: ["a.example"], password: "1"))
        try await mac.sync.sync()

        server.expireTokens = true
        let second = try mac.vault.add(VaultEdit(sites: ["b.example"], password: "2"))
        try await mac.sync.sync()
        XCTAssertEqual(Set(server.records.keys), [first.id, second.id])

        server.wipe()
        let report = try await mac.sync.sync()
        XCTAssertEqual(report.uploaded, 2, "after a reset, everything goes back up")
        XCTAssertEqual(Set(server.records.keys), [first.id, second.id])
        XCTAssertEqual(mac.vault.entries.count, 2)
    }

    func testItemsUnderAnotherKeyAreLeftAloneAndCounted() async throws {
        let mac = try makeDevice(key: .generate())
        let foreign = try SealedItem.seal(VaultItem(title: "elsewhere"), with: .generate())
        server.records[foreign.id] = .init(sealed: foreign, version: 1)
        server.record(foreign.id, deleted: false)
        let report = try await mac.sync.sync()
        XCTAssertEqual(report.unreadable, 1)
        XCTAssertEqual(mac.vault.entries, [])
        XCTAssertEqual(server.records[foreign.id]?.sealed, foreign)
    }

    func testDeleteNowSurvivesRelaunchBeforeNextSync() async throws {
        let key = VaultKey.generate()
        let mac = try makeDevice(key: key)
        let entry = try mac.vault.add(VaultEdit(title: "fixture"))
        try await mac.sync.sync()
        try mac.vault.moveToRecentlyDeleted(entry.id)
        try await mac.sync.sync()
        try mac.vault.deletePermanently(entry.id)
        XCTAssertNil(mac.vault.entry(entry.id))
        let reopened = try makeDevice(key: key, directory: mac.directory)
        try await reopened.sync.sync()
        XCTAssertFalse(server.records.keys.contains(entry.id), "The next sync should finish the cloud deletion")
        XCTAssertNil(reopened.vault.entry(entry.id), "The previous upload should stay out of Recently Deleted")
    }

    func testDeleteNowSurvivesAQuitBeforeSync() async throws {
        let key = VaultKey.generate()
        let mac = try makeDevice(key: key)
        let vault = mac.vault, sync = mac.sync
        let entry = try vault.add(VaultEdit(sites: ["example.com"], password: "gone"))
        try vault.moveToRecentlyDeleted(entry.id)
        try await sync.sync()
        try vault.deletePermanently(entry.id)
        let again = try makeDevice(key: key, directory: mac.directory).sync
        try await again.sync()
        XCTAssertNil(server.records[entry.id], "iCloud still has the deleted password")
    }

    func testDeleteAllAndPurgeSurviveLockFailedDeleteAndRestart() async throws {
        let key = VaultKey.generate()
        let mac = try makeDevice(key: key)
        let expired = try mac.vault.add(VaultEdit(title: "expired"))
        try mac.vault.moveToRecentlyDeleted(expired.id)
        let other = try mac.vault.add(VaultEdit(title: "other"))
        try await mac.sync.sync()
        clock.advance(Vault.recentlyDeletedLifetime)
        XCTAssertEqual(try mac.vault.purgeExpired(), 1)
        try mac.vault.moveToRecentlyDeleted(other.id)
        XCTAssertEqual(try mac.vault.emptyRecentlyDeleted(), 1)
        mac.vault.lock()
        try mac.vault.unlock(with: key)
        server.failDeletes = true
        do { try await mac.sync.sync(); XCTFail("expected failed deletion") }
        catch { XCTAssertEqual(error as? VaultSyncError, .noAccount) }
        XCTAssertEqual(server.records.count, 2)
        let reopened = try makeDevice(key: key, directory: mac.directory)
        XCTAssertEqual(reopened.vault.removedSinceSync, [expired.id, other.id])
        server.failDeletes = false
        let report = try await reopened.sync.sync()
        XCTAssertEqual(report.removed, 2)
        XCTAssertTrue(server.records.isEmpty)
        let confirmed = try makeDevice(key: key, directory: mac.directory)
        XCTAssertTrue(confirmed.vault.removedSinceSync.isEmpty)
    }

    func testUnreadableRemovalListDoesNotDeleteOrOverwriteAnything() async throws {
        let key = VaultKey.generate()
        let mac = try makeDevice(key: key)
        let entry = try mac.vault.add(VaultEdit(title: "keep"))
        try mac.vault.moveToRecentlyDeleted(entry.id)
        try await mac.sync.sync()
        let url = mac.directory.appendingPathComponent("Items").appendingPathComponent(DirectoryVaultStorage.removalsFile)
        let damaged = Data("[\"\(entry.id)\",\"invalid\"]".utf8)
        try damaged.write(to: url)
        let reopened = try makeDevice(key: key, directory: mac.directory)
        try await reopened.sync.sync()
        XCTAssertNotNil(reopened.vault.entry(entry.id))
        XCTAssertNotNil(server.records[entry.id])
        XCTAssertThrowsError(try reopened.vault.deletePermanently(entry.id))
        XCTAssertEqual(try Data(contentsOf: url), damaged)
    }

    func testLockingDuringSyncStopsIt() async throws {
        let mac = try makeDevice(key: .generate())
        try mac.vault.add(VaultEdit(sites: ["example.com"], password: "x"))
        mac.vault.lock()
        do { try await mac.sync.sync(); XCTFail("expected locked") }
        catch { XCTAssertEqual(error as? VaultError, .locked) }
        XCTAssertTrue(server.records.isEmpty)
    }
}

@MainActor final class VaultKeyManagerTests: XCTestCase {
    func testFirstDeviceCreatesTheKeyAndShowsTheRecoveryKeyOnce() async throws {
        let server = FakeVaultServer()
        let macKeychain = MemoryVaultKeychain()
        guard case .ready(let key, let recovery?) = try await VaultKeyManager(keychain: macKeychain, cloud: FakeVaultTransport(server)).prepare() else {
            return XCTFail("a new vault shows its recovery key")
        }
        XCTAssertEqual(try macKeychain.load()?.identifier, key.identifier)
        XCTAssertEqual(server.key?.identifier, key.identifier)
        XCTAssertEqual(try recovery.unwrap(XCTUnwrap(server.recovery)).identifier, key.identifier)

        guard case .ready(let again, nil) = try await VaultKeyManager(keychain: macKeychain, cloud: FakeVaultTransport(server)).prepare() else {
            return XCTFail("relaunching doesn't show it again")
        }
        XCTAssertEqual(again.identifier, key.identifier)

        let phoneKeychain = MemoryVaultKeychain()
        guard case .ready(let phoneKey, nil) = try await VaultKeyManager(keychain: phoneKeychain, cloud: FakeVaultTransport(server)).prepare() else {
            return XCTFail("a second device gets the key from iCloud")
        }
        XCTAssertEqual(phoneKey.identifier, key.identifier)
        XCTAssertEqual(try phoneKeychain.load()?.identifier, key.identifier)
    }

    func testADeviceThatLosesTheSetupRaceAdoptsTheWinningKey() async throws {
        let server = FakeVaultServer()
        let winner = VaultKey.generate()
        server.key = winner
        let manager = VaultKeyManager(keychain: MemoryVaultKeychain(), cloud: FakeVaultTransport(server))
        guard case .ready(let key, let recovery?) = try await manager.prepare() else { return XCTFail() }
        XCTAssertEqual(key.identifier, winner.identifier)
        XCTAssertEqual(try recovery.unwrap(XCTUnwrap(server.recovery)).identifier, winner.identifier)
    }

    func testAfterAnICloudEncryptionResetTheRecoveryKeyBringsTheVaultBack() async throws {
        let server = FakeVaultServer()
        guard case .ready(let key, let recovery?) = try await VaultKeyManager(keychain: MemoryVaultKeychain(), cloud: FakeVaultTransport(server)).prepare() else {
            return XCTFail()
        }
        server.key = nil   // the end-to-end encrypted zone is gone; items and recovery remain

        let newPhone = VaultKeyManager(keychain: MemoryVaultKeychain(), cloud: FakeVaultTransport(server))
        guard case .needsRecoveryKey = try await newPhone.prepare() else { return XCTFail("must not create a second key") }
        XCTAssertNil(server.key)
        do { _ = try await newPhone.recover(with: .generate()); XCTFail("a wrong code must fail") }
        catch { XCTAssertEqual(error as? VaultCryptoError, .wrongKey) }
        let recovered = try await newPhone.recover(with: XCTUnwrap(RecoveryKey(recovery.displayString)))
        XCTAssertEqual(recovered.identifier, key.identifier)
        XCTAssertEqual(server.key?.identifier, key.identifier, "the key is back for other devices")
    }

    func testADeviceWithTheKeyRestoresItToICloudAfterAReset() async throws {
        let server = FakeVaultServer()
        let keychain = MemoryVaultKeychain()
        guard case .ready(let key, _) = try await VaultKeyManager(keychain: keychain, cloud: FakeVaultTransport(server)).prepare() else { return XCTFail() }
        server.key = nil
        guard case .ready(let same, nil) = try await VaultKeyManager(keychain: keychain, cloud: FakeVaultTransport(server)).prepare() else { return XCTFail() }
        XCTAssertEqual(same.identifier, key.identifier)
        XCTAssertEqual(server.key?.identifier, key.identifier)
    }

    func testDifferentKeysOnDeviceAndInICloudAreReportedNotMixed() async throws {
        let server = FakeVaultServer()
        server.key = .generate()
        let manager = VaultKeyManager(keychain: MemoryVaultKeychain(.generate()), cloud: FakeVaultTransport(server))
        do { _ = try await manager.prepare(); XCTFail("expected keyMismatch") }
        catch { XCTAssertEqual(error as? VaultSyncError, .keyMismatch) }
    }

    func testWithoutICloudTheVaultStaysOnThisDevice() async throws {
        let keychain = MemoryVaultKeychain()
        guard case .ready(let key, nil) = try await VaultKeyManager(keychain: keychain, cloud: nil).prepare() else { return XCTFail() }
        XCTAssertEqual(try keychain.load()?.identifier, key.identifier)
    }
}

@MainActor final class VaultBackupTests: XCTestCase {
    func testDailyBackupsKeepTheNewestSevenAndRestoreLostItems() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("OrivVaultBackup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let items = root.appendingPathComponent("Items")
        let backups = root.appendingPathComponent("Backups")
        let key = VaultKey.generate()
        let vault = Vault(storage: DirectoryVaultStorage(directory: items))
        try vault.unlock(with: key)
        let entry = try vault.add(VaultEdit(sites: ["example.com"], password: "keep me"))

        var day = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let first = try XCTUnwrap(VaultBackup.snapshotIfNeeded(items: items, backups: backups, now: day))
        XCTAssertNil(try VaultBackup.snapshotIfNeeded(items: items, backups: backups, now: day.addingTimeInterval(60)), "one per day")
        for _ in 0..<9 {
            day += 24 * 60 * 60
            try VaultBackup.snapshotIfNeeded(items: items, backups: backups, now: day)
        }
        let snapshots = VaultBackup.snapshots(in: backups)
        XCTAssertEqual(snapshots.count, VaultBackup.keepCount)
        XCTAssertEqual(snapshots.first?.lastPathComponent, VaultBackup.folderName(for: day))
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))

        try vault.moveToRecentlyDeleted(entry.id)
        try vault.deletePermanently(entry.id)
        XCTAssertEqual(try vault.restoreMissingItems(from: XCTUnwrap(snapshots.first)), 1)
        XCTAssertEqual(try vault.reveal(entry.id, for: .person(PresenceProof(verifiedAt: .now))), "keep me")
        XCTAssertEqual(try vault.restoreMissingItems(from: XCTUnwrap(snapshots.first)), 0, "items still present stay as they are")
    }

    func testMissingFileRepairDoesNotBringBackWhatWasDeletedForGood() async throws {
        let key = VaultKey.generate(), place = FileManager.default.temporaryDirectory.appendingPathComponent("Backup-\(UUID())")
        defer { try? FileManager.default.removeItem(at: place) }
        let items = place.appendingPathComponent("Items"), backups = place.appendingPathComponent("Backups")
        let vault = Vault(storage: DirectoryVaultStorage(directory: items))
        let sync = VaultSync(vault: vault, transport: FakeVaultTransport(FakeVaultServer()), stateURL: nil)
        try vault.unlock(with: key)
        let entry = try vault.add(VaultEdit(sites: ["example.com"], password: "gone"))
        let snapshot = try XCTUnwrap(VaultBackup.snapshotIfNeeded(items: items, backups: backups))
        try vault.moveToRecentlyDeleted(entry.id)
        try vault.deletePermanently(entry.id)
        XCTAssertEqual(try vault.restoreMissingItems(from: snapshot, includingPendingRemovals: false), 0)
        XCTAssertTrue(vault.removedSinceSync.contains(entry.id))
        XCTAssertEqual(try vault.restoreMissingItems(from: snapshot), 1)
        XCTAssertTrue(vault.removedSinceSync.isEmpty)
        let report = try await sync.sync()
        XCTAssertEqual(report.removed, 0)
        XCTAssertEqual(report.uploaded, 1)
    }
}
