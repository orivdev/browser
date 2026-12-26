import Foundation

public enum VaultSyncError: Error, Equatable, Sendable {
    /// iCloud isn't signed in or isn't available.
    case noAccount
    /// A different Apple account is signed in than the one this vault syncs with. Sync stops
    /// rather than copy passwords into another person's iCloud.
    case accountChanged
    /// The server forgot the change position; fetch everything again.
    case tokenExpired
    /// The vault's iCloud data was deleted or reset; upload everything again.
    case remoteReset
    /// iCloud holds a vault encrypted with a different key than this device's.
    case keyMismatch
    /// iCloud holds a vault, but its key is gone (for example after an iCloud encryption reset).
    case needsRecoveryKey
    case invalidData
}

/// A sealed item as iCloud stores it, with an opaque tag that lets the next upload detect
/// changes made elsewhere in the meantime.
public struct VaultCloudItem: Sendable, Equatable {
    public let sealed: SealedItem
    public let tag: Data?

    public init(sealed: SealedItem, tag: Data?) {
        self.sealed = sealed
        self.tag = tag
    }
}

public enum VaultPushOutcome: Sendable, Equatable {
    case saved(tag: Data?)
    /// Another device changed the item first; this is its version.
    case conflict(VaultCloudItem)
    /// The server reported a conflict but its record couldn't be decoded.
    case unreadable
}

public struct VaultCloudChanges: Sendable, Equatable {
    public var changed: [VaultCloudItem]
    public var deleted: [UUID]
    public var token: Data?
    public var unreadable = 0
    var unreadableIDs: Set<UUID> = []

    public init(changed: [VaultCloudItem], deleted: [UUID], token: Data?) {
        self.changed = changed
        self.deleted = deleted
        self.token = token
    }
}

/// Keep fetching later pages, but resume at the first incomplete page next time.
struct VaultChangeCheckpoint {
    var token: Data?
    private(set) var needsRetry = false

    mutating func finishPage(token: Data, failed: Bool) {
        if failed { needsRetry = true }
        if !needsRetry { self.token = token }
    }
}

/// The iCloud side of the vault. `VaultCloudKitTransport` is the real one; tests use a fake.
///
/// Items and the recovery-wrapped key live in a zone with no end-to-end encrypted fields, so
/// an iCloud encryption reset can't delete them. The vault key itself lives in a separate
/// zone in an end-to-end encrypted field, readable only by the person's own devices.
@MainActor public protocol VaultCloudTransport: AnyObject {
    func accountIdentifier() async throws -> String
    /// Changes since `token`, all pages. Throws `tokenExpired` or `remoteReset` when the engine
    /// must start over.
    func fetchChanges(since token: Data?) async throws -> VaultCloudChanges
    func push(_ items: [VaultCloudItem]) async throws -> [UUID: VaultPushOutcome]
    func delete(_ ids: [UUID]) async throws
    func fetchKey() async throws -> VaultKey?
    /// Saves `key` unless iCloud already has one, and returns the key iCloud holds afterward.
    func saveKeyIfAbsent(_ key: VaultKey) async throws -> VaultKey
    func fetchRecovery() async throws -> WrappedVaultKey?
    /// Saves `wrapped` unless iCloud already has one, and returns what iCloud holds afterward.
    func saveRecoveryIfAbsent(_ wrapped: WrappedVaultKey) async throws -> WrappedVaultKey
    /// Saves `wrapped` in place of `old`, unless iCloud has another one by now, and returns what iCloud holds afterward.
    func replaceRecovery(_ old: WrappedVaultKey, with wrapped: WrappedVaultKey) async throws -> WrappedVaultKey
}
