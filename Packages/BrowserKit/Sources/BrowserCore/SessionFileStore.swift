import Foundation

public struct SessionLoadResult: Sendable {
    public var snapshot: BrowserSnapshot?
    public var recoveredFromBackup: Bool
}

/// A synchronous durability boundary, also usable by isolated counting/failing stores.
public protocol BrowserSessionStore {
    func load() throws -> SessionLoadResult
    /// Returns true only when the primary was written. Discard still removes the backup on a no-op.
    @discardableResult func save(_ snapshot: BrowserSnapshot, discardPrevious: Bool) throws -> Bool
}

public enum SessionFileError: LocalizedError {
    case unsupportedVersion(Int)
    case unreadable

    public var errorDescription: String? {
        switch self {
        case .unsupportedVersion(let version): "This session was saved by a newer app (format \(version)). It has been left unchanged."
        case .unreadable: "The saved session could not be read. Its files have been left unchanged."
        }
    }
}

/// Platform-independent storage. Only non-private records may be passed here.
public struct SessionFileStore: Sendable, BrowserSessionStore {
    public let fileURL: URL
    private let state = SessionFileState()
    public var backupURL: URL { fileURL.appendingPathExtension("backup") }

    public init(fileURL: URL) { self.fileURL = fileURL }

    public func load() throws -> SessionLoadResult {
        state.lock.lock(); defer { state.lock.unlock() }
        state.recoveredDamage = nil
        guard let primary = try contentsIfPresent(fileURL) else {
            let backup = try contentsIfPresent(backupURL).map(decode)
            return SessionLoadResult(snapshot: backup, recoveredFromBackup: backup != nil)
        }
        do {
            return SessionLoadResult(snapshot: try decode(primary), recoveredFromBackup: false)
        } catch let error as SessionFileError {
            throw error
        } catch {
            guard let data = try contentsIfPresent(backupURL), let backup = try? decode(data) else {
                throw SessionFileError.unreadable
            }
            // The caller reports this recovery. It doesn't authorize overwriting later damage.
            state.recoveredDamage = primary
            return SessionLoadResult(snapshot: backup, recoveredFromBackup: true)
        }
    }

    private func contentsIfPresent(_ url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    public static func encodedSnapshot(_ snapshot: BrowserSnapshot) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(snapshot.sanitized())
    }

    @discardableResult public func save(_ snapshot: BrowserSnapshot, discardPrevious: Bool = false) throws -> Bool {
        state.lock.lock(); defer { state.lock.unlock() }
        let snapshot = snapshot.sanitized()
        let oldData = try contentsIfPresent(fileURL)
        if state.snapshot == snapshot, oldData == state.data {
            if discardPrevious { try discardBackup(); state.backupMade = true }
            return false
        }
        let data = try Self.encodedSnapshot(snapshot)
        let recovered = oldData != nil && oldData == state.recoveredDamage
        if let oldData, oldData != state.data, !recovered {
            do { _ = try decode(oldData) }
            catch let error as SessionFileError { throw error }
            catch { throw SessionFileError.unreadable }
        }
        if oldData == data {
            if discardPrevious { try discardBackup(); state.backupMade = true }
            state.snapshot = snapshot; state.data = data
            return false
        }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Keep the last valid session; a damaged primary never replaces the backup.
        if !discardPrevious, !state.backupMade, !recovered, let oldData {
            let backup = try contentsIfPresent(backupURL)
            if backup == nil || backup.flatMap({ try? decode($0) }) != nil {
                try oldData.write(to: backupURL, options: [.atomic])
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backupURL.path)
            }
            state.backupMade = true
        }
        try data.write(to: fileURL, options: [.atomic])
        if recovered { state.backupMade = true; state.recoveredDamage = nil }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        if discardPrevious { try discardBackup(); state.backupMade = true }
        state.snapshot = snapshot; state.data = data
        return true
    }

    private func discardBackup() throws {
        if FileManager.default.fileExists(atPath: backupURL.path) { try FileManager.default.removeItem(at: backupURL) }
    }

    private func decode(_ data: Data) throws -> BrowserSnapshot {
        // Inspect the version before decoding destinations unknown to this build. A newer
        // valid session must not silently fall back to an older backup.
        struct Header: Decodable { let version: Int }
        let version = try JSONDecoder().decode(Header.self, from: data).version
        guard (1...3).contains(version) else { throw SessionFileError.unsupportedVersion(version) }
        let snapshot = try JSONDecoder().decode(BrowserSnapshot.self, from: data)
        return snapshot.sanitized()
    }
}

// Copies of a store share its per-launch backup policy and serialize direct callers too.
private final class SessionFileState: @unchecked Sendable {
    let lock = NSLock()
    var recoveredDamage: Data?
    var backupMade = false
    var snapshot: BrowserSnapshot?
    var data: Data?
}
