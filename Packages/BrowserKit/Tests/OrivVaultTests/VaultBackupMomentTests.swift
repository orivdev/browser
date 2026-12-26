import Foundation
@testable import OrivVault
import XCTest

/// A backup copies in the background while passwords change, lock or fail to save.
@MainActor final class VaultBackupMomentTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("VaultBackupMoment-\(UUID())")
    private let key = VaultKey.generate()
    private let day = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private var backups: URL { root.appendingPathComponent("Backups") }
    private lazy var storage = DirectoryVaultStorage(directory: root.appendingPathComponent("Items"))

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func openVault(items: Int) throws -> Vault {
        for index in 0..<items { try storage.save(SealedItem.seal(VaultItem(title: "Item \(index)"), with: key)) }
        let vault = Vault(storage: storage)
        try vault.unlock(with: key)
        return vault
    }

    private func files(_ folder: URL) throws -> [String: Data] {
        try Dictionary(uniqueKeysWithValues: FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
    }

    private func hidden() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: backups.path).filter { $0.hasPrefix(".") }
    }

    func testChangesPartWayStayOutOfTheBackup() throws {
        let vault = try openVault(items: 6), before = try files(storage.directory)
        let copy = try XCTUnwrap(VaultBackup.begin(storage, backups: backups, now: day))
        for _ in 0..<3 { XCTAssertTrue(try storage.copyNextForBackup()) }
        // Every item changes, so some were copied before that and some weren't.
        let entries = vault.entries
        for entry in entries.prefix(3) { try vault.update(entry.id, with: VaultEdit(title: "changed")) }
        for entry in entries.dropFirst(3) { try vault.moveToRecentlyDeleted(entry.id); try vault.deletePermanently(entry.id) }
        try vault.add(VaultEdit(title: "new"))
        XCTAssertEqual(try files(copy.finish()), before)
        XCTAssertEqual(vault.entries.map(\.title).sorted(), ["changed", "changed", "changed", "new"])
        XCTAssertEqual(try storage.loadAll().count, 4)
    }

    func testChangesFromAnotherThreadThanTheCopyStayOutToo() async throws {
        let vault = try openVault(items: 200), before = try files(storage.directory)
        let copy = try XCTUnwrap(VaultBackup.begin(storage, backups: backups, now: day))
        let copying = Task.detached { try copy.finish() }
        for entry in vault.entries.shuffled() {
            try vault.update(entry.id, with: VaultEdit(title: "changed"))
            await Task.yield()
        }
        let made = try await copying.value
        XCTAssertEqual(try files(made), before)
        XCTAssertTrue(vault.entries.allSatisfy { $0.title == "changed" })
    }

    func testLockingPartWayDoesNotSpoilIt() throws {
        let vault = try openVault(items: 4), before = try files(storage.directory)
        let copy = try XCTUnwrap(VaultBackup.begin(storage, backups: backups, now: day))
        XCTAssertTrue(try storage.copyNextForBackup())
        vault.lock()
        XCTAssertEqual(try files(copy.finish()), before)
        XCTAssertTrue(vault.isLocked)
    }

    func testStoppingPartWayLeavesYesterdaysAndTheDayUndone() throws {
        _ = try openVault(items: 4)
        let yesterday = try XCTUnwrap(VaultBackup.begin(storage, backups: backups, now: day)).finish(), saved = try files(yesterday)
        let today = day.addingTimeInterval(86400)
        _ = try XCTUnwrap(VaultBackup.begin(storage, backups: backups, now: today))
        XCTAssertTrue(try storage.copyNextForBackup())
        // Oriv quits here. The next launch has a storage of its own.
        XCTAssertEqual(VaultBackup.snapshots(in: backups).map(\.lastPathComponent), [yesterday.lastPathComponent])
        XCTAssertEqual(try files(yesterday), saved)
        let abandoned = try XCTUnwrap(hidden().first)
        try FileManager.default.setAttributes([.creationDate: Date.now.addingTimeInterval(-2 * 60 * 60)],
                                              ofItemAtPath: backups.appendingPathComponent(abandoned).path)
        let recent = backups.appendingPathComponent(".partial-recent")
        try FileManager.default.createDirectory(at: recent, withIntermediateDirectories: true)
        let relaunched = DirectoryVaultStorage(directory: storage.directory)
        let made = try XCTUnwrap(VaultBackup.begin(relaunched, backups: backups, now: today)).finish()
        XCTAssertEqual(try files(made), saved)
        XCTAssertEqual(VaultBackup.snapshots(in: backups).count, 2)
        XCTAssertEqual(try hidden(), [recent.lastPathComponent], "What an earlier launch left is removed")
    }

    func testOnlyOneRunsAtATime() throws {
        _ = try openVault(items: 2)
        let copy = try XCTUnwrap(VaultBackup.begin(storage, backups: backups, now: day))
        XCTAssertThrowsError(try VaultBackup.begin(storage, backups: backups, now: day))
        XCTAssertEqual(try hidden().count, 1)
        try copy.finish()
        XCTAssertNil(try VaultBackup.begin(storage, backups: backups, now: day))
        XCTAssertNotNil(try VaultBackup.begin(storage, backups: backups, now: day.addingTimeInterval(86400)))
    }

    func testABackupThatFailsDoesNotStopASave() throws {
        let vault = try openVault(items: 3)
        let copy = try XCTUnwrap(VaultBackup.begin(storage, backups: backups, now: day))
        try FileManager.default.removeItem(at: copy.partial)  // like a full disk, nothing can be copied there
        let entry = try XCTUnwrap(vault.entries.first)
        try vault.update(entry.id, with: VaultEdit(title: "saved anyway"))
        XCTAssertEqual(vault.entry(entry.id)?.title, "saved anyway")
        XCTAssertThrowsError(try copy.finish())
        XCTAssertTrue(VaultBackup.snapshots(in: backups).isEmpty)
        let now = try files(storage.directory)
        XCTAssertEqual(try files(XCTUnwrap(VaultBackup.begin(storage, backups: backups, now: day)).finish()), now, "The next try works")
    }
}
