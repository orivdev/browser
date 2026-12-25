import Foundation

/// Moves a vault from the app's own storage to storage it shares with its AutoFill extension:
/// the item files and backups into the app group container, and this device's key into the
/// shared keychain group. Runs before the vault opens. Every step is safe to repeat, so a move
/// cut short finishes on the next launch, and nothing already in the shared place is replaced.
public enum VaultRelocation {
    public struct Report: Equatable, Sendable {
        public var movedEntries = 0
        public var movedKey = false
        public var failures: [String] = []
    }

    /// - Parameters:
    ///   - legacyDirectory: the vault's directory in the app's own container.
    ///   - sharedDirectory: the vault's directory in the app group container.
    @discardableResult
    public static func run(legacyDirectory: URL, sharedDirectory: URL,
                           legacyKeychain: any VaultKeychain, sharedKeychain: any VaultKeychain,
                           fileManager: FileManager = .default) -> Report {
        var report = Report()
        moveKey(from: legacyKeychain, to: sharedKeychain, report: &report)
        // Files without their key can't be opened: leave them where the key is.
        guard report.failures.isEmpty else { return report }
        moveContents(of: legacyDirectory, into: sharedDirectory, fileManager: fileManager, report: &report)
        return report
    }

    /// Copies the key into the shared group first and deletes the old copy only after the shared
    /// one reads back, so a failure at any point leaves at least one copy.
    private static func moveKey(from legacy: any VaultKeychain, to shared: any VaultKeychain, report: inout Report) {
        do {
            guard let old = try legacy.load() else { return }
            if let current = try shared.load() {
                // Already copied: finish by removing the old copy. A different key there can't
                // open these files, so leave everything as it is.
                guard current.identifier == old.identifier else {
                    report.failures.append("key: the shared place holds a different key")
                    return
                }
                try legacy.delete()
                report.movedKey = true
                return
            }
            try shared.save(old)
            guard try shared.load()?.identifier == old.identifier else {
                report.failures.append("key: shared copy didn't read back")
                return
            }
            try legacy.delete()
            report.movedKey = true
        } catch {
            report.failures.append("key: \(error)")
        }
    }

    /// Moves each top-level entry (`Items`, `Backups`, `sync-state.json`). A folder that already
    /// exists in the shared place gets the missing files only; existing files there win.
    private static func moveContents(of source: URL, into destination: URL, fileManager: FileManager, report: inout Report) {
        guard let entries = try? fileManager.contentsOfDirectory(at: source, includingPropertiesForKeys: [.isDirectoryKey]),
              !entries.isEmpty else { return }
        do { try fileManager.createDirectory(at: destination, withIntermediateDirectories: true) }
        catch { report.failures.append("folder: \(error)"); return }
        for entry in entries {
            move(entry, to: destination.appendingPathComponent(entry.lastPathComponent), fileManager: fileManager, report: &report)
        }
        if (try? fileManager.contentsOfDirectory(atPath: source.path))?.isEmpty == true {
            try? fileManager.removeItem(at: source)
        }
    }

    private static func move(_ source: URL, to target: URL, fileManager: FileManager, report: inout Report) {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: target.path, isDirectory: &isDirectory) else {
            do { try fileManager.moveItem(at: source, to: target); report.movedEntries += 1 }
            catch { report.failures.append("\(source.lastPathComponent): \(error)") }
            return
        }
        let sourceIsDirectory = (try? source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        if sourceIsDirectory && isDirectory.boolValue {
            moveContents(of: source, into: target, fileManager: fileManager, report: &report)
        } else if source.lastPathComponent == DirectoryVaultStorage.removalsFile {
            // A move interrupted while both vaults were in use may have removals on either side.
            let old = DirectoryVaultStorage(directory: source.deletingLastPathComponent())
            let shared = DirectoryVaultStorage(directory: target.deletingLastPathComponent())
            do {
                let ids = try old.pendingRemovals().union(shared.pendingRemovals())
                try shared.savePendingRemovals(ids)
                try fileManager.removeItem(at: source)
            } catch { report.failures.append("\(source.lastPathComponent): \(error)") }
        } else {
            // The shared copy is newer or the same; drop the old one.
            try? fileManager.removeItem(at: source)
        }
    }
}
