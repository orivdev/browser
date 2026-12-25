import Foundation
@testable import OrivVault
import XCTest

/// A write stopped before committing. Reads still go to the previous on-disk snapshot.
private struct InterruptedWrite: VaultStorage {
    let disk: DirectoryVaultStorage
    func loadAll() throws -> [SealedItem] { try disk.loadAll() }
    func save(_ item: SealedItem) throws { throw CocoaError(.fileWriteOutOfSpace) }
    func remove(id: UUID) throws { try disk.remove(id: id) }
}

private struct MissingReadback: VaultKeychain {
    func load() throws -> VaultKey? { nil }
    func save(_ key: VaultKey) throws {}
    func delete() throws {}
}

@MainActor final class VaultPersistenceTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("VaultPersistence-\(UUID())")
    private let key = VaultKey.generate()
    private var items: URL { root.appendingPathComponent("Items") }
    private var backups: URL { root.appendingPathComponent("Backups") }

    override func tearDown() async throws {
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }

    func testSealedFileSchemaAndPaddingAcrossBlockBoundaries() throws {
        XCTAssertEqual(key.rawRepresentation.count, 32)
        for count in [0, 1, 255, 256, 257, 1024] {
            let item = VaultItem(kind: .note, notes: String(repeating: "a", count: count))
            let sealed = try SealedItem.seal(item, with: key)
            let data = try JSONEncoder().encode(sealed)
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(Set(fields.keys), ["id", "format", "keyID", "ciphertext"])
            // Combined AES-GCM includes a 12-byte nonce and a 16-byte tag.
            XCTAssertEqual((sealed.ciphertext.count - 28) % 256, 0)
            XCTAssertEqual(try JSONDecoder().decode(SealedItem.self, from: data).open(with: key), item)
        }
    }

    func testInterruptedEditKeepsLastCommittedValueInMemoryAndOnDisk() throws {
        let disk = DirectoryVaultStorage(directory: items)
        let original = VaultItem(title: "original")
        let sealed = try SealedItem.seal(original, with: key)
        try disk.save(sealed)
        let vault = Vault(storage: InterruptedWrite(disk: disk))
        try vault.unlock(with: key)
        XCTAssertThrowsError(try vault.update(original.id, with: VaultEdit(title: "edited"))) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteOutOfSpace)
        }
        XCTAssertEqual(vault.item(original.id), original)
        XCTAssertEqual(try disk.loadAll(), [sealed])
    }

    func testInterruptedBackupIsNotListedAndRetryCopiesOnlySealedFiles() throws {
        XCTAssertNil(try VaultBackup.snapshotIfNeeded(items: items, backups: backups))
        let partial = backups.appendingPathComponent(".partial-\(UUID())")
        try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
        XCTAssertTrue(VaultBackup.snapshots(in: backups).isEmpty)
        let sealed = try SealedItem.seal(VaultItem(title: "fixture"), with: key)
        try DirectoryVaultStorage(directory: items).save(sealed)
        try Data([1]).write(to: items.appendingPathComponent("unrelated.txt"))
        let complete = try XCTUnwrap(VaultBackup.snapshotIfNeeded(items: items, backups: backups))
        XCTAssertEqual(VaultBackup.snapshots(in: backups).map(\.lastPathComponent), [complete.lastPathComponent])
        let file = "\(sealed.id.uuidString).vaultitem"
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: complete.path), [file])
        XCTAssertEqual(try Data(contentsOf: complete.appendingPathComponent(file)),
                       try Data(contentsOf: items.appendingPathComponent(file)))
    }

    func testRestoreAfterMissingFileSkipsDamagedBackupAndPreservesNewerEdit() throws {
        let disk = DirectoryVaultStorage(directory: items)
        let vault = Vault(storage: disk)
        try vault.unlock(with: key)
        let missing = try vault.add(VaultEdit(title: "missing"))
        let damaged = try vault.add(VaultEdit(title: "damaged"))
        let edited = try vault.add(VaultEdit(title: "original"))
        let snapshot = try XCTUnwrap(VaultBackup.snapshotIfNeeded(items: items, backups: backups))
        let file = snapshot.appendingPathComponent("\(damaged.id.uuidString).vaultitem")
        let truncated = Data(try Data(contentsOf: file).prefix(12))
        try truncated.write(to: file)
        try vault.update(edited.id, with: VaultEdit(title: "edited"))
        vault.lock()
        try disk.remove(id: missing.id)
        try disk.remove(id: damaged.id)
        try vault.unlock(with: key)
        XCTAssertEqual(try vault.restoreMissingItems(from: snapshot), 1)
        XCTAssertEqual(vault.entry(missing.id)?.title, "missing")
        XCTAssertNil(vault.entry(damaged.id))
        XCTAssertEqual(vault.entry(edited.id)?.title, "edited")
        XCTAssertEqual(try Data(contentsOf: file), truncated)
    }

    func testSharedKeyMustReadBackBeforeFilesMoveAndRetrySucceeds() throws {
        let shared = root.appendingPathComponent("shared")
        let legacy = root.appendingPathComponent("legacy")
        let old = MemoryVaultKeychain(key)
        let sealed = try SealedItem.seal(VaultItem(title: "move"), with: key)
        let source = DirectoryVaultStorage(directory: legacy.appendingPathComponent("Items"))
        try source.save(sealed)
        func move(to destination: any VaultKeychain) -> VaultRelocation.Report {
            VaultRelocation.run(legacyDirectory: legacy, sharedDirectory: shared,
                                legacyKeychain: old, sharedKeychain: destination)
        }
        XCTAssertFalse(move(to: MissingReadback()).failures.isEmpty)
        XCTAssertEqual(try old.load()?.identifier, key.identifier)
        XCTAssertEqual(try source.loadAll(), [sealed])
        XCTAssertFalse(FileManager.default.fileExists(atPath: shared.path))
        let destination = MemoryVaultKeychain()
        XCTAssertTrue(move(to: destination).failures.isEmpty)
        XCTAssertNil(try old.load())
        XCTAssertEqual(try destination.load()?.identifier, key.identifier)
        XCTAssertEqual(try DirectoryVaultStorage(directory: shared.appendingPathComponent("Items")).loadAll(), [sealed])
    }

    func testInterruptedRemovalFinishesAtUnlockAndIsExcludedFromBackups() throws {
        let disk = DirectoryVaultStorage(directory: items)
        var deleted = VaultItem(title: "deleted")
        deleted.setDeleted(true, at: .now)
        let kept = VaultItem(title: "kept")
        try disk.save(SealedItem.seal(deleted, with: key))
        try disk.save(SealedItem.seal(kept, with: key))
        try disk.savePendingRemovals([deleted.id])
        let reader = Vault(storage: disk)
        try reader.unlock(with: key, readOnly: true)
        XCTAssertEqual(try disk.loadAll().count, 2)
        let vault = Vault(storage: disk)
        try vault.unlock(with: key)
        XCTAssertNil(vault.entry(deleted.id))
        XCTAssertEqual(try disk.loadAll().map(\.id), [kept.id])
        XCTAssertEqual(try disk.pendingRemovals(), [deleted.id])
        let backup = try XCTUnwrap(VaultBackup.snapshotIfNeeded(items: items, backups: backups))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: backup.path), ["\(kept.id).vaultitem"])
    }

    func testPartialRelocationPreservesBothListsOfPendingRemovals() throws {
        let legacy = root.appendingPathComponent("legacy")
        let old = DirectoryVaultStorage(directory: legacy.appendingPathComponent("Items"))
        let shared = DirectoryVaultStorage(directory: items)
        let first = UUID(), second = UUID()
        try old.savePendingRemovals([first])
        try shared.savePendingRemovals([second])
        let report = VaultRelocation.run(legacyDirectory: legacy, sharedDirectory: root,
                                         legacyKeychain: MemoryVaultKeychain(key), sharedKeychain: MemoryVaultKeychain(key))
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertEqual(try shared.pendingRemovals(), [first, second])
    }

    func testCloudSchemaNames() {
        XCTAssertEqual(VaultCloudKitTransport.itemsZoneName, "OrivVaultV1")
        XCTAssertEqual(VaultCloudKitTransport.keyZoneName, "OrivVaultKeyV1")
        XCTAssertEqual(VaultCloudKitTransport.itemType, "OrivVaultItemV1")
        XCTAssertEqual(VaultCloudKitTransport.keyType, "OrivVaultKeyV1")
        XCTAssertEqual(VaultCloudKitTransport.recoveryType, "OrivVaultRecoveryV1")
    }
}
