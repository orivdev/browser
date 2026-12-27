import Foundation

public enum VaultKeySetup: Sendable {
    /// The vault can open. `newRecoveryKey` is set when the person must save a recovery key now:
    /// it's shown once and never stored in plaintext.
    case ready(VaultKey, newRecoveryKey: RecoveryKey?)
    /// iCloud has a vault but its key is gone; ask for the recovery key.
    case needsRecoveryKey
}

/// Remembers which recovery copies were made here and may open for nobody.
@MainActor protocol RecoveryCopies: AnyObject {
    func isUnconfirmed(_ copy: WrappedVaultKey) -> Bool
    /// Called before a copy made here is uploaded, because Oriv can quit at any moment from there until the
    /// person has its key.
    func willSave(_ copy: WrappedVaultKey) throws
    func confirmRecoveryKey(to copy: WrappedVaultKey) throws
}

/// Lets one setup or recovery at a time read and change keys. One from before Oriv Passwords was turned off
/// can still be waiting for iCloud when the next one starts.
@MainActor final class VaultKeyTurns {
    private var isTaken = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func begin() async {
        while isTaken { await withCheckedContinuation { waiting.append($0) } }
        isTaken = true
    }
    func end() {
        isTaken = false
        let next = waiting
        waiting = []
        next.forEach { $0.resume() }
    }
}

/// Finds or creates the vault key. This device's copy lives in its keychain; iCloud keeps a
/// copy in an end-to-end encrypted field for the person's other devices, and a copy wrapped by
/// the recovery key in case that field is ever lost.
@MainActor public final class VaultKeyManager {
    private let keychain: any VaultKeychain
    private let cloud: (any VaultCloudTransport)?
    private let copies: (any RecoveryCopies)?
    private let turns: VaultKeyTurns
    private let isWanted: () -> Bool
    /// The copy in iCloud that the new recovery key opens, for `VaultSync.confirmRecoveryKey`.
    public private(set) var newRecoveryCopy: WrappedVaultKey?

    /// Without `cloud` the vault stays on this device and has no recovery key.
    public convenience init(keychain: any VaultKeychain, cloud: (any VaultCloudTransport)?) {
        self.init(keychain: keychain, cloud: cloud, copies: nil, turns: VaultKeyTurns(), isWanted: { true })
    }

    init(keychain: any VaultKeychain, cloud: (any VaultCloudTransport)?, copies: (any RecoveryCopies)?,
         turns: VaultKeyTurns, isWanted: @escaping () -> Bool) {
        self.keychain = keychain
        self.cloud = cloud
        self.copies = copies
        self.turns = turns
        self.isWanted = isWanted
    }

    /// Asked before every change to a key: Oriv Passwords can be turned off during any wait.
    private func check() throws {
        try Task.checkCancellation()
        guard isWanted() else { throw CancellationError() }
    }

    public func prepare() async throws -> VaultKeySetup {
        await turns.begin()
        defer { turns.end() }
        try check()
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
            try check()
            try keychain.save(existing)
            return .ready(existing, newRecoveryKey: try await ensureRecovery(for: existing))
        }
        if try await cloud.fetchRecovery() != nil { return .needsRecoveryKey }
        try check()
        // Two devices setting up at once both try; the first key saved wins and the other adopts it.
        let key = try await cloud.saveKeyIfAbsent(.generate())
        try check()
        try keychain.save(key)
        return .ready(key, newRecoveryKey: try await ensureRecovery(for: key))
    }

    /// Opens the vault with the recovery key and puts the key back where the other devices find it.
    public func recover(with recoveryKey: RecoveryKey) async throws -> VaultKey {
        await turns.begin()
        defer { turns.end() }
        try check()
        guard let cloud, let wrapped = try await cloud.fetchRecovery() else { throw VaultSyncError.invalidData }
        let key = try recoveryKey.unwrap(wrapped)
        try check()
        let held = try await cloud.saveKeyIfAbsent(key)
        guard held.identifier == key.identifier else { throw VaultSyncError.keyMismatch }
        try check()
        // Whoever typed it has it.
        try copies?.confirmRecoveryKey(to: wrapped)
        try keychain.save(key)
        return key
    }

    /// Creates the recovery copy if iCloud has none for this key, or one that may open for nobody. Returns
    /// the code to show only when this device's copy is the one iCloud kept.
    private func ensureRecovery(for key: VaultKey) async throws -> RecoveryKey? {
        guard let cloud else { return nil }
        var existing = try await cloud.fetchRecovery()
        while true {
            if let existing {
                guard existing.keyID == key.identifier else { throw VaultSyncError.keyMismatch }
                guard copies?.isUnconfirmed(existing) == true else { return nil }
            }
            try check()
            let recovery = RecoveryKey.generate()
            let wrapped = try recovery.wrap(key)
            try copies?.willSave(wrapped)
            let held = if let existing { try await cloud.replaceRecovery(existing, with: wrapped) }
                else { try await cloud.saveRecoveryIfAbsent(wrapped) }
            if held == wrapped {
                newRecoveryCopy = wrapped
                return recovery
            }
            // Another device was first, or a request from before Oriv Passwords was turned off still arrived.
            existing = held
        }
    }
}
