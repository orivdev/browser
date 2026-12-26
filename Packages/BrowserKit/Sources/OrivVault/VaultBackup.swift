import Foundation
import Synchronization

/// Daily copies of the vault's sealed files on this device, the newest seven kept. They're as
/// encrypted as the vault itself, and they're the last line of defense if a sync bug or a
/// mistaken import damages items.
public enum VaultBackup {
    public static let keepCount = 7

    enum Failure: Error { case alreadyRunning, nothingToCopy }

    /// One process keeps one set of backups. Putting one in place and removing old ones never
    /// happens while another is read.
    static let folders = Mutex(())

    /// Copies `items` into a folder named for today's date (UTC) unless one exists, then prunes
    /// older copies. Returns the new folder, or nil if today's copy already existed.
    @discardableResult
    public static func snapshotIfNeeded(items: URL, backups: URL, now: Date = .now, keep: Int = keepCount) throws -> URL? {
        do { return try begin(DirectoryVaultStorage(directory: items), backups: backups, now: now, keep: keep)?.finish() }
        catch Failure.nothingToCopy { return nil }
    }

    /// Settles what today's backup holds: every item in `storage` as it is now. That's quick, so it
    /// can happen between two changes. `finish` does the copying, on any thread, while the vault is
    /// used, locked or changed through `storage`. Nil if today's backup exists. An empty vault throws: it may
    /// still be filled today, by the first sync for example, and that is to be backed up.
    public static func begin(_ storage: DirectoryVaultStorage, backups: URL, now: Date = .now, keep: Int = keepCount) throws -> Copy? {
        let manager = FileManager.default
        try manager.createDirectory(at: backups, withIntermediateDirectories: true)
        let destination = backups.appendingPathComponent(folderName(for: now), isDirectory: true)
        guard !manager.fileExists(atPath: destination.path) else { return nil }
        // Copy into a hidden folder first so a half-written backup never looks complete.
        let partial = backups.appendingPathComponent(partialPrefix + UUID().uuidString, isDirectory: true)
        guard try storage.beginBackup(into: partial) > 0 else { throw Failure.nothingToCopy }
        return Copy(storage: storage, partial: partial, destination: destination, keep: keep)
    }

    /// A backup that has begun. It isn't there until `finish` returns.
    public struct Copy: Sendable {
        let storage: DirectoryVaultStorage
        let partial: URL
        let destination: URL
        let keep: Int

        @discardableResult
        public func finish() throws -> URL {
            let manager = FileManager.default, backups = destination.deletingLastPathComponent()
            do {
                defer { storage.endBackup() }
                while try storage.copyNextForBackup() {}
            } catch {
                try? manager.removeItem(at: partial)
                throw error
            }
            let old = try VaultBackup.folders.withLock { _ in
                do { try manager.moveItem(at: partial, to: destination) }
                catch {
                    try? manager.removeItem(at: partial)
                    throw error
                }
                // Hidden first, so that one can never be found half deleted.
                return snapshots(in: backups).dropFirst(keep).compactMap { old in
                    let hidden = backups.appendingPathComponent(oldPrefix + UUID().uuidString, isDirectory: true)
                    return (try? manager.moveItem(at: old, to: hidden)).map { hidden }
                }
            }
            for folder in old { try? manager.removeItem(at: folder) }
            return destination
        }
    }

    private static let partialPrefix = ".partial-", oldPrefix = ".old-"

    /// Hidden folders that an earlier launch left: a copy that never became whole, or an old backup not
    /// quite deleted. Only right before the first copy of a launch, as later ones are in use.
    public static func leftovers(in backups: URL) -> [URL] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)) ?? []
        return folders.filter { $0.lastPathComponent.hasPrefix(partialPrefix) || $0.lastPathComponent.hasPrefix(oldPrefix) }
    }

    /// Backup folders, newest first.
    public static func snapshots(in backups: URL) -> [URL] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)) ?? []
        return folders.filter { !$0.lastPathComponent.hasPrefix(".") && date(of: $0) != nil }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    public static func folderName(for date: Date) -> String {
        let components = Calendar(identifier: .gregorian).dateComponents(in: TimeZone(identifier: "UTC")!, from: date)
        return String(format: "%04d-%02d-%02d", components.year!, components.month!, components.day!)
    }

    private static func date(of folder: URL) -> Date? {
        let parts = folder.lastPathComponent.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, folder.lastPathComponent.count == 10 else { return nil }
        return Calendar(identifier: .gregorian).date(from: DateComponents(timeZone: TimeZone(identifier: "UTC"), year: parts[0], month: parts[1], day: parts[2]))
    }
}

public extension Vault {
    /// Brings back items from a backup that this vault no longer has. Items it still has stay
    /// as they are. For missing-file repair, exclude items waiting for deletion in iCloud.
    @discardableResult
    func restoreMissingItems(from backup: URL, includingPendingRemovals: Bool = true) throws -> Int {
        guard !isLocked else { throw VaultError.locked }
        var restored = 0
        let sealed = try VaultBackup.folders.withLock { _ in try DirectoryVaultStorage(directory: backup).loadAll() }
        for sealed in sealed where item(sealed.id) == nil {
            guard includingPendingRemovals || !removedSinceSync.contains(sealed.id),
                  (try? open(sealed)) != nil else { continue }
            try receive(sealed)
            try cancelRemovals([sealed.id])
            restored += 1
        }
        return restored
    }
}
