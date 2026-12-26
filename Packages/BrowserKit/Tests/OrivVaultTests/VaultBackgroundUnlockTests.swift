import Foundation
@testable import OrivVault
import Synchronization
import XCTest

/// Holds each read of all items until the test lets it go on.
private final class HeldStorage: VaultStorage {
    let items = MemoryVaultStorage()
    let isHolding = Mutex(false)
    let started = DispatchSemaphore(value: 0), goOn = DispatchSemaphore(value: 0)
    let readOnMain = Mutex<[Bool]>([])

    func loadAll() throws -> [SealedItem] {
        readOnMain.withLock { $0.append(Thread.isMainThread) }
        let read = try items.loadAll()
        if isHolding.withLock({ $0 }) {
            started.signal()
            if !Thread.isMainThread { goOn.wait() }  // there the test itself would stop
        }
        return read
    }
    func hasStarted() -> Bool { started.wait(timeout: .now()) == .success }
    func save(_ item: SealedItem) throws { try items.save(item) }
    func remove(id: UUID) throws { try items.remove(id: id) }
}

/// The vault may be locked, opened or changed while a background read is under way.
@MainActor final class VaultBackgroundUnlockTests: XCTestCase {
    private let key = VaultKey.generate()
    private let storage = HeldStorage()

    /// Starts opening, runs `change` while the read waits, and returns what opening answered.
    private func open(_ vault: Vault, during change: () throws -> Void) async throws -> Bool {
        storage.isHolding.withLock { $0 = true }
        let opening = Task { try await vault.unlockInBackground(with: key) }
        while !storage.hasStarted() { try await Task.sleep(for: .milliseconds(5)) }
        storage.isHolding.withLock { $0 = false }
        let changed = Result { try change() }
        storage.goOn.signal()
        try changed.get()
        return try await opening.value
    }

    private func vaultWithOneItem() throws -> Vault {
        try storage.save(SealedItem.seal(VaultItem(title: "First"), with: key))
        return Vault(storage: storage)
    }

    func testItReadsOffTheMainThreadAndOpensTheSameItems() async throws {
        let vault = try vaultWithOneItem()
        try storage.save(SealedItem.seal(VaultItem(title: "Other key"), with: .generate()))
        let opened = try await vault.unlockInBackground(with: key)
        XCTAssertTrue(opened)
        XCTAssertEqual(storage.readOnMain.withLock { $0 }, [false])
        XCTAssertFalse(vault.isLocked)
        XCTAssertEqual(vault.entries.map(\.title), ["First"])
        XCTAssertEqual(vault.unreadableCount, 1)
    }

    func testAWrongKeyLeavesTheVaultLocked() async throws {
        let vault = try vaultWithOneItem()
        do { _ = try await vault.unlockInBackground(with: .generate()); XCTFail("Opened with another key") }
        catch { XCTAssertEqual(error as? VaultError, .wrongKey) }
        XCTAssertTrue(vault.isLocked)
    }

    func testLockingDuringTheReadKeepsItLocked() async throws {
        let vault = try vaultWithOneItem()
        let opened = try await open(vault) { vault.lock() }
        XCTAssertFalse(opened)
        XCTAssertTrue(vault.isLocked)
        XCTAssertTrue(vault.entries.isEmpty)
    }

    /// The key must not go on being used for a vault that was locked.
    func testLockingStopsTheReadBeforeItDecryptsTheRest() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("VaultStop-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = DirectoryVaultStorage(directory: root)
        for index in 0..<20 { try disk.save(SealedItem.seal(VaultItem(title: "Item \(index)"), with: key)) }
        let reads = Mutex<[Bool]>([]), hasStarted = Mutex(false), goOn = DispatchSemaphore(value: 0)
        DirectoryVaultStorage.onLoad.withLock { $0 = { url in
            guard url == root, !Thread.isMainThread else { return }
            hasStarted.withLock { $0 = true }
            goOn.wait()
            reads.withLock { $0.append(Task.isCancelled) }
        } }
        defer { DirectoryVaultStorage.onLoad.withLock { $0 = nil } }
        let vault = Vault(storage: disk)
        let opening = Task { try await vault.unlockInBackground(with: key) }
        while !hasStarted.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
        vault.lock()
        goOn.signal()
        let opened = try await opening.value
        XCTAssertFalse(opened)
        XCTAssertEqual(reads.withLock { $0 }, [true], "The read went on after locking")
        let stopped = Task { try disk.loadAll() }
        stopped.cancel()
        do { _ = try await stopped.value; XCTFail("A stopped read returned items") } catch { XCTAssertTrue(error is CancellationError) }
    }

    /// The held read has the items from before the change, and must not put them back.
    func testAnItemSavedAfterAnotherOpeningSurvives() async throws {
        let vault = try vaultWithOneItem()
        let opened = try await open(vault) {
            try vault.unlock(with: key)
            try vault.add(VaultEdit(title: "Second"))
        }
        XCTAssertFalse(opened)
        XCTAssertEqual(vault.entries.map(\.title), ["First", "Second"])
    }

    func testAnItemSavedBeforeLockingAgainIsNotLost() async throws {
        let vault = try vaultWithOneItem()
        let opened = try await open(vault) {
            try vault.unlock(with: key)
            try vault.add(VaultEdit(title: "Second"))
            vault.lock()
        }
        XCTAssertFalse(opened)
        XCTAssertTrue(vault.isLocked)
        let again = try await vault.unlockInBackground(with: key)
        XCTAssertTrue(again)
        XCTAssertEqual(vault.entries.map(\.title), ["First", "Second"])
    }
}
