import CryptoKit
import Foundation

public struct VaultSyncReport: Sendable, Equatable {
    public var received = 0
    public var uploaded = 0
    public var removed = 0
    /// Items in iCloud this device can't open, such as ones from a newer Oriv. They're left alone.
    public var unreadable = 0
    public var tooLarge = 0
}

/// What sync remembers between runs. It holds no plaintext: tags are CloudKit metadata and
/// fingerprints are keyed digests.
struct VaultSyncState: Codable, Equatable {
    var account: String?
    var token: Data?
    var tags: [UUID: Data] = [:]
    /// The fingerprint of each item as iCloud last had it. An item whose local fingerprint differs
    /// needs uploading, which survives a crash between saving and uploading.
    var uploaded: [UUID: String] = [:]
    /// Digests of the recovery copies made here whose key nobody has said they saved.
    /// Each is of ciphertext that iCloud has anyway. Missing in files from 1.7.6 or older.
    var unconfirmedRecovery: Set<Data>?
}

/// Keeps the vault and iCloud in step: downloads changes and merges them field by field, then
/// uploads what changed here. A remote deletion only removes items that are already in
/// Recently Deleted here; anything else is uploaded again, so no device can wipe another.
@MainActor public final class VaultSync: RecoveryCopies {
    static let maximumRounds = 3

    private let vault: Vault
    private let transport: any VaultCloudTransport
    private let stateURL: URL?
    private var state: VaultSyncState
    /// True from the start of a sync to its end, which can come late if it was cancelled during a wait.
    public private(set) var isRunning = false
    private let keyTurns = VaultKeyTurns()
    /// The backup under way, if any. What iCloud sends can replace the only old copy of a passkey, so it
    /// goes into the vault only once that copy is safe or the backup has failed. Nothing may wait between
    /// the last look at this and the change, or another backup could begin.
    public var backupUnderWay: (@MainActor () -> Task<Void, Never>?)?

    /// `stateURL` keeps sync progress between launches; nil keeps it in memory.
    public init(vault: Vault, transport: any VaultCloudTransport, stateURL: URL?) {
        self.vault = vault
        vault.tracksRemovals = true
        self.transport = transport
        self.stateURL = stateURL
        state = stateURL.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(VaultSyncState.self, from: $0) } ?? VaultSyncState()
    }

    /// The Apple account this vault syncs with, once it has synced.
    public var accountIdentifier: String? { state.account }

    /// Setup and recovery can read or write keys before the vault is unlocked. They change no key once
    /// `isWanted` says no or their task is cancelled.
    public func checkedKeyManager(keychain: any VaultKeychain, isWanted: @escaping @MainActor () -> Bool = { true }) async throws -> VaultKeyManager {
        _ = try await checkedAccount()
        return VaultKeyManager(keychain: keychain, cloud: transport, copies: self, turns: keyTurns, isWanted: isWanted)
    }

    func isUnconfirmed(_ copy: WrappedVaultKey) -> Bool { state.unconfirmedRecovery?.contains(Self.digest(copy)) == true }

    func willSave(_ copy: WrappedVaultKey) throws {
        var next = state
        next.unconfirmedRecovery = (state.unconfirmedRecovery ?? []).union([Self.digest(copy)])
        try save(next)
    }

    private static func digest(_ wrapped: WrappedVaultKey) -> Data { Data(SHA256.hash(data: wrapped.ciphertext)) }

    /// The recovery key made last isn't the first one the person could have seen.
    public var replacesRecoveryKey: Bool { (state.unconfirmedRecovery?.count ?? 0) > 1 }

    /// The person has the key to this copy, so it stays. If that can't be saved, the copy still counts as unconfirmed.
    public func confirmRecoveryKey(to copy: WrappedVaultKey) throws {
        guard isUnconfirmed(copy) else { return }
        var next = state
        next.unconfirmedRecovery?.remove(Self.digest(copy))
        try save(next)
    }

    private func checkedAccount() async throws -> String {
        let account = try await transport.accountIdentifier()
        if let previous = state.account, previous != account { throw VaultSyncError.accountChanged }
        return account
    }

    /// Forgets the sync position and account, so the next sync starts over. Used after the person
    /// confirms what to do about an account change.
    public func reset() throws {
        state = VaultSyncState(unconfirmedRecovery: state.unconfirmedRecovery)
        try saveState()
    }

    @discardableResult
    public func sync() async throws -> VaultSyncReport {
        guard !isRunning else { return VaultSyncReport() }
        isRunning = true
        defer { isRunning = false }
        guard let keyID = vault.keyIdentifier else { throw VaultError.locked }
        let account = try await checkedAccount()
        if state.account == nil {
            state.account = account
            try saveState()
        }

        var report = VaultSyncReport()
        let unreadable: Set<UUID>
        do { unreadable = try await pull(keyID, &report) }
        catch VaultSyncError.remoteReset {
            state = VaultSyncState(account: account, unconfirmedRecovery: state.unconfirmedRecovery)
            try saveState()
            unreadable = try await pull(keyID, &report)
        }
        // A purge that can't be noted down waits; it mustn't stop everything else from syncing.
        _ = try? vault.purgeExpiredIDs()
        try await push(keyID, &report, excluding: unreadable)
        // Items removed for good here, by Delete Now or after 30 days in Recently Deleted.
        let removed = vault.removedSinceSync.subtracting(vault.itemIDs)
        if !removed.isEmpty {
            try await transport.delete(removed.sorted { $0.uuidString < $1.uuidString })
            try requireKey(keyID)
            for id in removed { state.tags[id] = nil; state.uploaded[id] = nil }
            report.removed += removed.count
            try saveState()
            try vault.cancelRemovals(removed)
        }
        return report
    }

    private func pull(_ keyID: String, _ report: inout VaultSyncReport) async throws -> Set<UUID> {
        let changes: VaultCloudChanges
        do { changes = try await transport.fetchChanges(since: state.token) }
        catch VaultSyncError.tokenExpired {
            state.token = nil
            changes = try await transport.fetchChanges(since: nil)
        }
        while let backup = backupUnderWay?() { await backup.value }
        try requireKey(keyID)
        report.unreadable += changes.unreadable
        var unreadable = changes.unreadableIDs
        for cloud in changes.changed {
            let id = cloud.sealed.id
            // Removed for good here and about to be deleted from iCloud; don't bring it back.
            if vault.removedSinceSync.contains(id) { continue }
            guard cloud.sealed.keyID == keyID, let incoming = try? vault.open(cloud.sealed) else {
                unreadable.insert(id)
                report.unreadable += 1
                continue
            }
            try vault.receive(cloud.sealed)
            state.tags[id] = cloud.tag
            state.uploaded[id] = vault.fingerprint(of: incoming)
            report.received += 1
        }
        for id in changes.deleted {
            state.tags[id] = nil
            state.uploaded[id] = nil
            if let local = vault.item(id), local.isDeleted {
                try vault.removeLocally(id)
                report.removed += 1
            }
        }
        state.token = changes.token
        try saveState()
        return unreadable
    }

    private func push(_ keyID: String, _ report: inout VaultSyncReport, excluding unreadable: Set<UUID>) async throws {
        var skipped = unreadable.union(vault.removedSinceSync)
        for _ in 0..<Self.maximumRounds {
            var uploads: [VaultCloudItem] = []
            var fingerprints: [UUID: String] = [:]
            for id in vault.itemIDs.subtracting(skipped).sorted(by: { $0.uuidString < $1.uuidString }) {
                guard let item = vault.item(id), let fingerprint = vault.fingerprint(of: item),
                      fingerprint != state.uploaded[id] else { continue }
                let sealed = try vault.sealed(id)
                guard try JSONEncoder().encode(sealed).count < VaultCloudKitTransport.maximumFieldSize else {
                    skipped.insert(id)
                    report.tooLarge += 1
                    continue
                }
                uploads.append(VaultCloudItem(sealed: sealed, tag: state.tags[id]))
                fingerprints[id] = fingerprint
            }
            guard !uploads.isEmpty else { return }
            let outcomes = try await transport.push(uploads)
            while let backup = backupUnderWay?() { await backup.value }
            try requireKey(keyID)
            for upload in uploads {
                let id = upload.sealed.id
                switch outcomes[id] {
                case .saved(let tag):
                    state.tags[id] = tag
                    state.uploaded[id] = fingerprints[id]
                    report.uploaded += 1
                case .conflict(let current):
                    guard !vault.removedSinceSync.contains(id) else { continue }
                    guard current.sealed.id == id, let incoming = try? vault.open(current.sealed) else {
                        skipped.insert(id)
                        report.unreadable += 1
                        continue
                    }
                    try vault.receive(current.sealed)
                    state.tags[id] = current.tag
                    state.uploaded[id] = vault.fingerprint(of: incoming)
                case .unreadable:
                    skipped.insert(id)
                    report.unreadable += 1
                case nil:
                    throw VaultSyncError.invalidData
                }
            }
            try saveState()
        }
    }

    /// The vault may lock, or sync be turned off, during a wait; stop rather than mix keys.
    private func requireKey(_ keyID: String) throws {
        try Task.checkCancellation()
        guard vault.keyIdentifier == keyID else { throw VaultError.locked }
    }

    private func saveState() throws { try save(state) }
    private func save(_ next: VaultSyncState) throws {
        guard let stateURL else { state = next; return }
        try FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: stateURL, options: .atomic)
        state = next
    }
}
