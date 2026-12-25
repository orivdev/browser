import Foundation

/// Daily copies of the vault's sealed files on this device, the newest seven kept. They're as
/// encrypted as the vault itself, and they're the last line of defense if a sync bug or a
/// mistaken import damages items.
public enum VaultBackup {
    public static let keepCount = 7

    /// Copies `items` into a folder named for today's date (UTC) unless one exists, then prunes
    /// older copies. Returns the new folder, or nil if today's copy already existed.
    @discardableResult
    public static func snapshotIfNeeded(items: URL, backups: URL, now: Date = .now, keep: Int = keepCount) throws -> URL? {
        let manager = FileManager.default
        try manager.createDirectory(at: backups, withIntermediateDirectories: true)
        let destination = backups.appendingPathComponent(folderName(for: now), isDirectory: true)
        guard !manager.fileExists(atPath: destination.path) else { return nil }
        let files = (try? manager.contentsOfDirectory(at: items, includingPropertiesForKeys: nil)) ?? []
        let sealed = files.filter { $0.pathExtension == DirectoryVaultStorage.fileExtension }
        guard !sealed.isEmpty else { return nil }
        // Copy into a hidden folder first so a half-written backup never looks complete.
        let partial = backups.appendingPathComponent(".partial-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: partial, withIntermediateDirectories: true)
        do {
            for file in sealed { try manager.copyItem(at: file, to: partial.appendingPathComponent(file.lastPathComponent)) }
            try manager.moveItem(at: partial, to: destination)
        } catch {
            try? manager.removeItem(at: partial)
            throw error
        }
        for old in snapshots(in: backups).dropFirst(keep) { try manager.removeItem(at: old) }
        return destination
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
        for sealed in try DirectoryVaultStorage(directory: backup).loadAll() where item(sealed.id) == nil {
            guard includingPendingRemovals || !removedSinceSync.contains(sealed.id),
                  (try? open(sealed)) != nil else { continue }
            try receive(sealed)
            try cancelRemovals([sealed.id])
            restored += 1
        }
        return restored
    }
}
