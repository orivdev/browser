import Foundation

public enum VaultKeySetup: Sendable {
    /// The vault can open. `newRecoveryKey` is set while iCloud has no recovery copy. The key is never stored
    /// and opens nothing until the person has saved it: see `saveRecovery`.
    case ready(VaultKey, newRecoveryKey: RecoveryKey?)
    /// iCloud has a vault but its key is gone; ask for the recovery key.
    case needsRecoveryKey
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
    private let turns: VaultKeyTurns
    private let isWanted: () -> Bool
    /// Without `cloud` the vault stays on this device and has no recovery key.
    public convenience init(keychain: any VaultKeychain, cloud: (any VaultCloudTransport)?) {
        self.init(keychain: keychain, cloud: cloud, turns: VaultKeyTurns(), isWanted: { true })
    }

    init(keychain: any VaultKeychain, cloud: (any VaultCloudTransport)?, turns: VaultKeyTurns,
         isWanted: @escaping () -> Bool) {
        self.keychain = keychain
        self.cloud = cloud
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
        let local = try keychain.load()
        guard let cloud else {
            let key = local ?? .generate()
            if local == nil { try keychain.save(key) }
            return .ready(key, newRecoveryKey: nil)
        }
        // A key that can't open what iCloud holds must not get there: the one that can would no longer be let in.
        let copy = try await cloud.fetchRecovery()
        let key: VaultKey
        if let local {
            guard copy == nil || copy?.keyID == local.identifier else { throw VaultSyncError.keyMismatch }
            if copy == nil, try await cloud.fetchKey() == nil {
                let items = try await itemKeys(cloud)
                guard items.isEmpty || items.contains(local.identifier) else { throw VaultSyncError.keyMismatch }
            }
            try check()
            key = try await cloud.saveKeyIfAbsent(local)
            guard key.identifier == local.identifier else { throw VaultSyncError.keyMismatch }
        } else {
            if let existing = try await cloud.fetchKey() {
                guard copy == nil || copy?.keyID == existing.identifier else { throw VaultSyncError.keyMismatch }
                key = existing
            } else {
                guard copy == nil else { return .needsRecoveryKey }
                guard try await itemKeys(cloud).isEmpty else { throw VaultSyncError.keyUnavailable }
                try check()
                // Two devices setting up at once both try; the first key saved wins and the other adopts it.
                key = try await cloud.saveKeyIfAbsent(.generate())
            }
            try check()
            try keychain.save(key)
        }
        return .ready(key, newRecoveryKey: copy == nil ? .generate() : nil)
    }

    /// The keys that iCloud's items are sealed with. An item that can't be read counts as another key's.
    private func itemKeys(_ cloud: any VaultCloudTransport) async throws -> Set<String> {
        let found = try await cloud.fetchChanges(since: nil)
        guard !found.isIncomplete else { throw VaultSyncError.invalidData }
        return Set(found.changed.map(\.sealed.keyID)).union(found.unreadable > 0 ? [""] : [])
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
        try keychain.save(key)
        return key
    }

    /// The person has saved this recovery key, so iCloud gets the copy it opens. False if another device's
    /// copy got there first: that one stays, and this key opens nothing.
    public func saveRecovery(_ recoveryKey: RecoveryKey) async throws -> Bool {
        await turns.begin()
        defer { turns.end() }
        try check()
        guard let cloud, let key = try keychain.load() else { throw VaultSyncError.invalidData }
        if let held = try await cloud.fetchKey(), held.identifier != key.identifier { throw VaultSyncError.keyMismatch }
        try check()
        let held = try await cloud.saveRecoveryIfAbsent(recoveryKey.wrap(key))
        guard held.keyID == key.identifier else { throw VaultSyncError.keyMismatch }
        // Also true when an earlier try got through and only its answer was lost.
        return (try? recoveryKey.unwrap(held)) != nil
    }
}
