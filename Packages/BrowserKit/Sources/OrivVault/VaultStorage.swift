import Foundation
import Synchronization

/// Where sealed items live on this device. Storage only ever sees ciphertext.
public protocol VaultStorage: Sendable {
    func loadAll() throws -> [SealedItem]
    func save(_ item: SealedItem) throws
    func remove(id: UUID) throws
}

/// One small file per item, written atomically. A file that can't be read is left in place,
/// never deleted, so a bug or a newer format can't destroy a password.
public final class DirectoryVaultStorage: VaultStorage {
    static let fileExtension = "vaultitem"
    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    public func loadAll() throws -> [SealedItem] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let decoder = JSONDecoder()
        return files.filter { $0.pathExtension == Self.fileExtension }.compactMap { file in
            guard let data = try? Data(contentsOf: file),
                  let item = try? decoder.decode(SealedItem.self, from: data),
                  file.deletingPathExtension().lastPathComponent == item.id.uuidString else { return nil }
            return item
        }
    }

    public func save(_ item: SealedItem) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var options: Data.WritingOptions = [.atomic]
        #if os(iOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        try JSONEncoder().encode(item).write(to: file(for: item.id), options: options)
    }

    public func remove(id: UUID) throws {
        do { try FileManager.default.removeItem(at: file(for: id)) }
        catch CocoaError.fileNoSuchFile {}
    }

    private func file(for id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString).appendingPathExtension(Self.fileExtension)
    }
}

/// Keeps sealed items in memory, for tests and previews.
public final class MemoryVaultStorage: VaultStorage {
    private let items = Mutex<[UUID: SealedItem]>([:])

    public init(_ initial: [SealedItem] = []) {
        items.withLock { stored in for item in initial { stored[item.id] = item } }
    }

    public func loadAll() throws -> [SealedItem] { items.withLock { Array($0.values) } }
    public func save(_ item: SealedItem) throws { items.withLock { $0[item.id] = item } }
    public func remove(id: UUID) throws { _ = items.withLock { $0.removeValue(forKey: id) } }
}
