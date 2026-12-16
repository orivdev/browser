import Foundation
import Testing
@testable import OrivVault

@Suite struct VaultRelocationTests {
    let root: URL
    let legacy: URL
    let shared: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("relocation-\(UUID().uuidString)")
        legacy = root.appendingPathComponent("app/Passwords")
        shared = root.appendingPathComponent("group/Oriv Passwords")
        try FileManager.default.createDirectory(at: legacy.appendingPathComponent("Items"), withIntermediateDirectories: true)
    }

    private func write(_ text: String, _ path: String, in base: URL) throws {
        let url = base.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func read(_ path: String, in base: URL) -> String? {
        (try? Data(contentsOf: base.appendingPathComponent(path))).map { String(decoding: $0, as: UTF8.self) }
    }

    @Test func movesFilesAndKey() throws {
        let key = VaultKey.generate()
        let oldKeychain = MemoryVaultKeychain(key), newKeychain = MemoryVaultKeychain()
        try write("a", "Items/a.vaultitem", in: legacy)
        try write("b", "Backups/2026-12-16.zip", in: legacy)
        try write("state", "sync-state.json", in: legacy)

        let report = VaultRelocation.run(legacyDirectory: legacy, sharedDirectory: shared,
                                         legacyKeychain: oldKeychain, sharedKeychain: newKeychain)

        #expect(report.failures.isEmpty)
        #expect(report.movedKey)
        #expect(try newKeychain.load()?.identifier == key.identifier)
        #expect(try oldKeychain.load() == nil)
        #expect(read("Items/a.vaultitem", in: shared) == "a")
        #expect(read("Backups/2026-12-16.zip", in: shared) == "b")
        #expect(read("sync-state.json", in: shared) == "state")
        #expect(!FileManager.default.fileExists(atPath: legacy.path))
    }

    @Test func repeatingAfterAPartialMoveKeepsSharedFiles() throws {
        let key = VaultKey.generate()
        let oldKeychain = MemoryVaultKeychain(key), newKeychain = MemoryVaultKeychain(key)
        try write("old a", "Items/a.vaultitem", in: legacy)
        try write("b", "Items/b.vaultitem", in: legacy)
        try write("new a", "Items/a.vaultitem", in: shared)

        let report = VaultRelocation.run(legacyDirectory: legacy, sharedDirectory: shared,
                                         legacyKeychain: oldKeychain, sharedKeychain: newKeychain)

        #expect(report.failures.isEmpty)
        #expect(try oldKeychain.load() == nil)
        #expect(read("Items/a.vaultitem", in: shared) == "new a")
        #expect(read("Items/b.vaultitem", in: shared) == "b")
        #expect(!FileManager.default.fileExists(atPath: legacy.path))
    }

    @Test func aDifferentSharedKeyLeavesEverythingInPlace() throws {
        let oldKeychain = MemoryVaultKeychain(VaultKey.generate()), newKeychain = MemoryVaultKeychain(VaultKey.generate())
        try write("a", "Items/a.vaultitem", in: legacy)

        let report = VaultRelocation.run(legacyDirectory: legacy, sharedDirectory: shared,
                                         legacyKeychain: oldKeychain, sharedKeychain: newKeychain)

        #expect(!report.failures.isEmpty)
        #expect(try oldKeychain.load() != nil)
        #expect(read("Items/a.vaultitem", in: legacy) == "a")
        #expect(read("Items/a.vaultitem", in: shared) == nil)
    }

    @Test func aKeyThatCantBeSavedLeavesFilesWithIt() throws {
        let oldKeychain = MemoryVaultKeychain(VaultKey.generate())
        try write("a", "Items/a.vaultitem", in: legacy)

        let report = VaultRelocation.run(legacyDirectory: legacy, sharedDirectory: shared,
                                         legacyKeychain: oldKeychain, sharedKeychain: FailingKeychain())

        #expect(!report.failures.isEmpty)
        #expect(try oldKeychain.load() != nil)
        #expect(read("Items/a.vaultitem", in: legacy) == "a")
    }

    @Test func nothingToMove() throws {
        try FileManager.default.removeItem(at: legacy)
        let report = VaultRelocation.run(legacyDirectory: legacy, sharedDirectory: shared,
                                         legacyKeychain: MemoryVaultKeychain(), sharedKeychain: MemoryVaultKeychain())
        #expect(report == VaultRelocation.Report())
        #expect(!FileManager.default.fileExists(atPath: shared.path))
    }
}

private final class FailingKeychain: VaultKeychain {
    func load() throws -> VaultKey? { nil }
    func save(_ key: VaultKey) throws { throw VaultKeychainError.status(-34018) }
    func delete() throws {}
}
