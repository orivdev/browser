import Foundation
import Synchronization

/// Where sealed items live on this device. Storage only ever sees ciphertext.
public protocol VaultStorage: Sendable {
    func loadAll() throws -> [SealedItem]
    /// Reads all items, but gives up when `check` throws.
    func loadAll(checking check: () throws -> Void) throws -> [SealedItem]
    func save(_ item: SealedItem) throws
    func remove(id: UUID) throws
}

public extension VaultStorage {
    func loadAll(checking check: () throws -> Void) throws -> [SealedItem] {
        let items = try loadAll()
        try check()
        return items
    }
}

/// Only the app that syncs the vault needs to remember permanent deletions.
protocol VaultRemovalStorage: Sendable {
    func pendingRemovals() throws -> Set<UUID>
    func savePendingRemovals(_ ids: Set<UUID>) throws
}

/// One small file per item, written atomically. A file that can't be read is left in place,
/// never deleted, so a bug or a newer format can't destroy a password.
public final class DirectoryVaultStorage: VaultStorage, VaultRemovalStorage {
    static let removalsFile = "pending-removals.json"
    static let fileExtension = "vaultitem"
    public let directory: URL
    #if DEBUG
    /// Called by every read of a whole folder, on its thread, for tests.
    public static let onLoad = Mutex<(@Sendable (URL) -> Void)?>(nil)
    /// Called before each step of a backup, on its thread, for tests.
    public static let onBackupCopy = Mutex<(@Sendable (URL) -> Void)?>(nil)
    #endif

    /// A backup under way: the item files it still has to copy, as they were when it began.
    private struct Backup {
        let folder: URL
        var waiting: Set<String>
        var failure: (any Error)?

        mutating func copy(_ name: String, from directory: URL) throws {
            try FileManager.default.copyItem(at: directory.appendingPathComponent(name), to: folder.appendingPathComponent(name))
            waiting.remove(name)
        }
    }
    private let backup = Mutex<Backup?>(nil)

    public init(directory: URL) { self.directory = directory }

    public func loadAll() throws -> [SealedItem] { try loadAll {} }

    public func loadAll(checking check: () throws -> Void) throws -> [SealedItem] {
        #if DEBUG
        Self.onLoad.withLock { $0 }?(directory)
        #endif
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let decoder = JSONDecoder()
        return try files.filter { $0.pathExtension == Self.fileExtension }.compactMap { file in
            try check()
            guard let data = try? Data(contentsOf: file),
                  let item = try? decoder.decode(SealedItem.self, from: data),
                  file.deletingPathExtension().lastPathComponent == item.id.uuidString else { return nil }
            return item
        }
    }

    public func save(_ item: SealedItem) throws {
        let data = try JSONEncoder().encode(item), file = file(for: item.id)
        keepForBackup(file)
        try write(data, to: file)
    }

    func pendingRemovals() throws -> Set<UUID> {
        let url = directory.appendingPathComponent(Self.removalsFile)
        do { return try JSONDecoder().decode(Set<UUID>.self, from: Data(contentsOf: url)) }
        catch CocoaError.fileReadNoSuchFile { return [] }
    }

    func savePendingRemovals(_ ids: Set<UUID>) throws {
        try write(JSONEncoder().encode(ids), to: directory.appendingPathComponent(Self.removalsFile))
    }

    private func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var options: Data.WritingOptions = [.atomic]
        #if os(iOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        try data.write(to: url, options: options)
    }

    public func remove(id: UUID) throws {
        let file = file(for: id)
        keepForBackup(file)
        do { try FileManager.default.removeItem(at: file) }
        catch CocoaError.fileNoSuchFile {}
    }

    // MARK: Backup

    /// Begins copying the items as they are now into `folder`, and returns how many there are. Until
    /// `endBackup`, whatever changes or removes one through this storage first puts its file there.
    func beginBackup(into folder: URL) throws -> Int {
        try backup.withLock { backup in
            guard backup == nil else { throw VaultBackup.Failure.alreadyRunning }
            let names: [String]
            do { names = try FileManager.default.contentsOfDirectory(atPath: directory.path) }
            catch CocoaError.fileReadNoSuchFile { return 0 }
            let waiting = Set(names.filter { $0.hasSuffix("." + Self.fileExtension) })
            guard !waiting.isEmpty else { return 0 }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            backup = Backup(folder: folder, waiting: waiting)
            return waiting.count
        }
    }

    /// Copies one more file. False once all are copied. Saving a password waits for one file at most.
    func copyNextForBackup() throws -> Bool {
        #if DEBUG
        Self.onBackupCopy.withLock { $0 }?(directory)
        #endif
        return try backup.withLock { backup in
            if let failure = backup?.failure { throw failure }
            guard let name = backup?.waiting.first else { return false }
            try backup?.copy(name, from: directory)
            return true
        }
    }

    func endBackup() { backup.withLock { $0 = nil } }

    /// A backup that can't be made mustn't stop a password from being saved. It fails by itself instead.
    private func keepForBackup(_ file: URL) {
        backup.withLock { backup in
            guard backup?.waiting.contains(file.lastPathComponent) == true, backup?.failure == nil else { return }
            do { try backup?.copy(file.lastPathComponent, from: directory) }
            catch { backup?.failure = error }
        }
    }

    private func file(for id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString).appendingPathExtension(Self.fileExtension)
    }
}

/// Keeps sealed items in memory, for tests and previews.
public final class MemoryVaultStorage: VaultStorage, VaultRemovalStorage {
    private let removals = Mutex<Set<UUID>>([])
    private let items = Mutex<[UUID: SealedItem]>([:])

    public init(_ initial: [SealedItem] = []) {
        items.withLock { stored in for item in initial { stored[item.id] = item } }
    }

    func pendingRemovals() -> Set<UUID> { removals.withLock { $0 } }
    func savePendingRemovals(_ ids: Set<UUID>) { removals.withLock { $0 = ids } }
    public func loadAll() throws -> [SealedItem] { items.withLock { Array($0.values) } }
    public func save(_ item: SealedItem) throws { items.withLock { $0[item.id] = item } }
    public func remove(id: UUID) throws { _ = items.withLock { $0.removeValue(forKey: id) } }
}
