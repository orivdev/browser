import Foundation
@preconcurrency import CloudKit

/// Oriv Passwords in the person's private iCloud database.
///
/// - `OrivVaultV1` holds items (`OrivVaultItemV1`, field `sealed`: already AES-GCM ciphertext) and
///   the recovery-wrapped key (`OrivVaultRecoveryV1`). It has no end-to-end encrypted fields, so
///   an iCloud encryption reset, which deletes zones that do, leaves it intact.
/// - `OrivVaultKeyV1` holds only the vault key, in an end-to-end encrypted field that Apple
///   can't read.
@MainActor public final class VaultCloudKitTransport: VaultCloudTransport {
    static let itemsZoneName = "OrivVaultV1"
    static let keyZoneName = "OrivVaultKeyV1"
    static let itemType = "OrivVaultItemV1"
    static let keyType = "OrivVaultKeyV1"
    static let recoveryType = "OrivVaultRecoveryV1"
    static let maximumFieldSize = 200_000

    private let container: CKContainer
    private let itemsZone = CKRecordZone.ID(zoneName: itemsZoneName, ownerName: CKCurrentUserDefaultName)
    private let keyZone = CKRecordZone.ID(zoneName: keyZoneName, ownerName: CKCurrentUserDefaultName)
    private var verifiedZones: Set<CKRecordZone.ID> = []
    private var account: String?

    public init(containerIdentifier: String) { container = CKContainer(identifier: containerIdentifier) }

    private var database: CKDatabase { container.privateCloudDatabase }
    private var keyRecordID: CKRecord.ID { CKRecord.ID(recordName: "vault-key", zoneID: keyZone) }
    private var recoveryRecordID: CKRecord.ID { CKRecord.ID(recordName: "vault-recovery", zoneID: itemsZone) }

    public func accountIdentifier() async throws -> String {
        guard try await container.accountStatus() == .available else { throw VaultSyncError.noAccount }
        let identifier = try await container.userRecordID().recordName
        if let account, account != identifier { verifiedZones = [] }
        account = identifier
        return identifier
    }

    public func fetchChanges(since token: Data?) async throws -> VaultCloudChanges {
        let created = try await ensureZone(itemsZone)
        // A zone that vanished after a sync means the data was deleted or reset.
        if created && token != nil { throw VaultSyncError.remoteReset }
        var serverToken = try token.flatMap {
            try NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0)
        }
        var checkpoint = VaultChangeCheckpoint(token: token)
        var changes = VaultCloudChanges(changed: [], deleted: [], token: token)
        do {
            while true {
                let page = try await database.recordZoneChanges(inZoneWith: itemsZone, since: serverToken, resultsLimit: 200)
                var failed = false
                for (_, result) in page.modificationResultsByID {
                    guard let record = try? result.get().record else { failed = true; continue }
                    guard record.recordType == Self.itemType else { continue }
                    guard let item = Self.decode(record) else {
                        changes.unreadable += 1
                        if let id = UUID(uuidString: record.recordID.recordName) { changes.unreadableIDs.insert(id) }
                        continue
                    }
                    changes.changed.append(item)
                }
                for deletion in page.deletions where deletion.recordType == Self.itemType {
                    if let id = UUID(uuidString: deletion.recordID.recordName) { changes.deleted.append(id) }
                }
                serverToken = page.changeToken
                let next = try NSKeyedArchiver.archivedData(withRootObject: page.changeToken, requiringSecureCoding: true)
                checkpoint.finishPage(token: next, failed: failed)
                if !page.moreComing { break }
            }
        } catch let error as CKError {
            throw translate(error)
        }
        changes.token = checkpoint.token
        return changes
    }

    public func push(_ items: [VaultCloudItem]) async throws -> [UUID: VaultPushOutcome] {
        _ = try await ensureZone(itemsZone)
        var outcomes: [UUID: VaultPushOutcome] = [:]
        for start in stride(from: 0, to: items.count, by: 100) {
            let batch = items[start..<min(start + 100, items.count)]
            var records: [CKRecord.ID: (UUID, CKRecord)] = [:]
            for item in batch {
                let record = item.tag.flatMap(Self.record(fromTag:)) ??
                    CKRecord(recordType: Self.itemType, recordID: CKRecord.ID(recordName: item.sealed.id.uuidString, zoneID: itemsZone))
                let data = try JSONEncoder().encode(item.sealed)
                guard data.count < Self.maximumFieldSize else { throw VaultSyncError.invalidData }
                record["sealed"] = data
                records[record.recordID] = (item.sealed.id, record)
            }
            let result: (saveResults: [CKRecord.ID: Result<CKRecord, any Error>], deleteResults: [CKRecord.ID: Result<Void, any Error>])
            do {
                result = try await database.modifyRecords(saving: records.values.map(\.1), deleting: [],
                                                          savePolicy: .ifServerRecordUnchanged, atomically: false)
            } catch let error as CKError { throw translate(error) }
            for (recordID, (id, _)) in records {
                switch result.saveResults[recordID] {
                case .success(let saved): outcomes[id] = .saved(tag: Self.tag(of: saved))
                case .failure(let error as CKError) where error.code == .serverRecordChanged:
                    if let current = error.serverRecord, let item = Self.decode(current) {
                        outcomes[id] = .conflict(item)
                    } else {
                        outcomes[id] = .unreadable
                    }
                case .failure(let error as CKError): throw translate(error)
                case .failure(let error): throw error
                case nil: throw VaultSyncError.invalidData
                }
            }
        }
        return outcomes
    }

    public func delete(_ ids: [UUID]) async throws {
        for start in stride(from: 0, to: ids.count, by: 100) {
            let batch = ids[start..<min(start + 100, ids.count)].map { CKRecord.ID(recordName: $0.uuidString, zoneID: itemsZone) }
            do {
                let result = try await database.modifyRecords(saving: [], deleting: batch, savePolicy: .ifServerRecordUnchanged, atomically: false)
                for id in batch {
                    switch result.deleteResults[id] {
                    case .success: continue
                    case .failure(let error as CKError) where error.code == .unknownItem: continue
                    case .failure(let error): throw error
                    case nil: throw VaultSyncError.invalidData
                    }
                }
            } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone {
                return
            } catch let error as CKError { throw translate(error) }
        }
    }

    public func fetchKey() async throws -> VaultKey? {
        guard let record = try await existingRecord(keyRecordID),
              let raw = record.encryptedValues["key"] as? Data else { return nil }
        return try VaultKey(rawRepresentation: raw)
    }

    public func saveKeyIfAbsent(_ key: VaultKey) async throws -> VaultKey {
        _ = try await ensureZone(keyZone)
        let record = CKRecord(recordType: Self.keyType, recordID: keyRecordID)
        record.encryptedValues["key"] = key.rawRepresentation
        record["keyID"] = key.identifier
        if let current = try await saveIfUnchanged(record) {
            guard let raw = current.encryptedValues["key"] as? Data else { throw VaultSyncError.needsRecoveryKey }
            return try VaultKey(rawRepresentation: raw)
        }
        return key
    }

    public func fetchRecovery() async throws -> WrappedVaultKey? {
        guard let record = try await existingRecord(recoveryRecordID) else { return nil }
        return try Self.wrappedKey(from: record)
    }

    public func saveRecoveryIfAbsent(_ wrapped: WrappedVaultKey) async throws -> WrappedVaultKey {
        _ = try await ensureZone(itemsZone)
        let record = CKRecord(recordType: Self.recoveryType, recordID: recoveryRecordID)
        record["wrapped"] = try JSONEncoder().encode(wrapped)
        if let current = try await saveIfUnchanged(record) { return try Self.wrappedKey(from: current) }
        return wrapped
    }

    public func replaceRecovery(_ old: WrappedVaultKey, with wrapped: WrappedVaultKey) async throws -> WrappedVaultKey {
        guard let record = try await existingRecord(recoveryRecordID) else { return try await saveRecoveryIfAbsent(wrapped) }
        let held = try Self.wrappedKey(from: record)
        guard held == old else { return held }
        record["wrapped"] = try JSONEncoder().encode(wrapped)
        if let current = try await saveIfUnchanged(record) { return try Self.wrappedKey(from: current) }
        return wrapped
    }

    // MARK: Private

    /// Returns true if the zone had to be created.
    private func ensureZone(_ zone: CKRecordZone.ID) async throws -> Bool {
        guard !verifiedZones.contains(zone) else { return false }
        var created = false
        do { _ = try await database.recordZone(for: zone) }
        catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone {
            _ = try await database.save(CKRecordZone(zoneID: zone))
            created = true
        }
        verifiedZones.insert(zone)
        return created
    }

    private func existingRecord(_ id: CKRecord.ID) async throws -> CKRecord? {
        do { return try await database.record(for: id) }
        catch let error as CKError where error.code == .unknownItem || error.code == .zoneNotFound || error.code == .userDeletedZone {
            verifiedZones.remove(id.zoneID)
            return nil
        }
    }

    /// Saves a new record, or one just fetched. Returns the one in iCloud if that is another by now.
    private func saveIfUnchanged(_ record: CKRecord) async throws -> CKRecord? {
        let result = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: true)
        switch result.saveResults[record.recordID] {
        case .success: return nil
        case .failure(let error as CKError) where error.code == .serverRecordChanged:
            guard let current = error.serverRecord else { throw VaultSyncError.invalidData }
            return current
        case .failure(let error): throw error
        case nil: throw VaultSyncError.invalidData
        }
    }

    private func translate(_ error: CKError) -> any Error {
        switch error.code {
        case .changeTokenExpired: return VaultSyncError.tokenExpired
        case .zoneNotFound, .userDeletedZone:
            verifiedZones.remove(itemsZone)
            return VaultSyncError.remoteReset
        case .notAuthenticated: return VaultSyncError.noAccount
        default: return error
        }
    }

    private static func decode(_ record: CKRecord) -> VaultCloudItem? {
        guard let data = record["sealed"] as? Data, data.count < maximumFieldSize,
              let sealed = try? JSONDecoder().decode(SealedItem.self, from: data),
              sealed.id.uuidString == record.recordID.recordName else { return nil }
        return VaultCloudItem(sealed: sealed, tag: tag(of: record))
    }

    private static func wrappedKey(from record: CKRecord) throws -> WrappedVaultKey {
        guard let data = record["wrapped"] as? Data else { throw VaultSyncError.invalidData }
        return try JSONDecoder().decode(WrappedVaultKey.self, from: data)
    }

    private static func tag(of record: CKRecord) -> Data {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: coder)
        coder.finishEncoding()
        return coder.encodedData
    }

    private static func record(fromTag tag: Data) -> CKRecord? {
        guard let coder = try? NSKeyedUnarchiver(forReadingFrom: tag) else { return nil }
        coder.requiresSecureCoding = true
        defer { coder.finishDecoding() }
        return CKRecord(coder: coder)
    }
}
