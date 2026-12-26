import Foundation

public enum VaultKeySetup: Sendable {
    /// The vault can open. `newRecoveryKey` is set when the person must save a recovery key now:
    /// it's shown once and never stored in plaintext.
    case ready(VaultKey, newRecoveryKey: RecoveryKey?)
    /// iCloud has a vault but its key is gone; ask for the recovery key.
    case needsRecoveryKey
}

/// Finds or creates the vault key. This device's copy lives in its keychain; iCloud keeps a
/// copy in an end-to-end encrypted field for the person's other devices, and a copy wrapped by
/// the recovery key in case that field is ever lost.
@MainActor public final class VaultKeyManager {
    private let keychain: any VaultKeychain
    private let cloud: (any VaultCloudTransport)?
    private let isUnconfirmed: (WrappedVaultKey) -> Bool
    private let willSave: (WrappedVaultKey) throws -> Void

    /// Without `cloud` the vault stays on this device and has no recovery key. `willSave` notes a recovery
    /// copy made here, and `isUnconfirmed` finds one whose key nobody has said they saved.
    public init(keychain: any VaultKeychain, cloud: (any VaultCloudTransport)?,
                isUnconfirmed: @escaping (WrappedVaultKey) -> Bool = { _ in false },
                willSave: @escaping (WrappedVaultKey) throws -> Void = { _ in }) {
        self.keychain = keychain
        self.cloud = cloud
        self.isUnconfirmed = isUnconfirmed
        self.willSave = willSave
    }

    public func prepare() async throws -> VaultKeySetup {
        if let local = try keychain.load() {
            guard let cloud else { return .ready(local, newRecoveryKey: nil) }
            let held = try await cloud.saveKeyIfAbsent(local)
            guard held.identifier == local.identifier else { throw VaultSyncError.keyMismatch }
            return .ready(local, newRecoveryKey: try await ensureRecovery(for: local))
        }
        guard let cloud else {
            let key = VaultKey.generate()
            try keychain.save(key)
            return .ready(key, newRecoveryKey: nil)
        }
        if let existing = try await cloud.fetchKey() {
            try keychain.save(existing)
            return .ready(existing, newRecoveryKey: try await ensureRecovery(for: existing))
        }
        if try await cloud.fetchRecovery() != nil { return .needsRecoveryKey }
        // Two devices setting up at once both try; the first key saved wins and the other adopts it.
        let key = try await cloud.saveKeyIfAbsent(.generate())
        try keychain.save(key)
        return .ready(key, newRecoveryKey: try await ensureRecovery(for: key))
    }

    /// Opens the vault with the recovery key and puts the key back where the other devices find it.
    public func recover(with recoveryKey: RecoveryKey) async throws -> VaultKey {
        guard let cloud, let wrapped = try await cloud.fetchRecovery() else { throw VaultSyncError.invalidData }
        let key = try recoveryKey.unwrap(wrapped)
        let held = try await cloud.saveKeyIfAbsent(key)
        guard held.identifier == key.identifier else { throw VaultSyncError.keyMismatch }
        try keychain.save(key)
        return key
    }

    /// Creates the recovery copy if iCloud has none for this key, or one that may open for nobody. Returns
    /// the code to show only when this device's copy is the one iCloud kept.
    private func ensureRecovery(for key: VaultKey) async throws -> RecoveryKey? {
        guard let cloud else { return nil }
        let existing = try await cloud.fetchRecovery()
        if let existing {
            guard existing.keyID == key.identifier else { throw VaultSyncError.keyMismatch }
            guard isUnconfirmed(existing) else { return nil }
        }
        let recovery = RecoveryKey.generate()
        let wrapped = try recovery.wrap(key)
        // First, because Oriv can quit at any moment from here until the person has the key.
        try willSave(wrapped)
        let held = if let existing { try await cloud.replaceRecovery(existing, with: wrapped) }
            else { try await cloud.saveRecoveryIfAbsent(wrapped) }
        guard held.keyID == key.identifier else { throw VaultSyncError.keyMismatch }
        return held == wrapped ? recovery : nil
    }
}
