import CryptoKit
import Foundation

public enum VaultCryptoError: Error, Equatable, Sendable {
    case invalidKey
    case wrongKey
    case unsupportedFormat(Int)
    case damaged
}

/// The 256-bit key that encrypts every item. It never leaves the device except inside iCloud
/// Keychain or wrapped by the recovery key.
public struct VaultKey: Sendable {
    let key: SymmetricKey

    public static func generate() -> VaultKey { VaultKey(key: SymmetricKey(size: .bits256)) }

    public init(rawRepresentation: Data) throws {
        guard rawRepresentation.count == 32 else { throw VaultCryptoError.invalidKey }
        key = SymmetricKey(data: rawRepresentation)
    }

    init(key: SymmetricKey) { self.key = key }

    /// For storing the key in the keychain.
    public var rawRepresentation: Data { key.withUnsafeBytes { Data($0) } }

    /// A short public fingerprint, so a sealed item can tell which key it needs without trying it.
    public var identifier: String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data("oriv.vault.key-id".utf8), using: key)
        return Data(mac).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}

extension VaultKey: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "VaultKey(\(identifier))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["identifier": identifier], displayStyle: .struct) }
}

/// An item as storage and iCloud see it: an ID, the key fingerprint and ciphertext. Titles,
/// sites, dates and even approximate lengths stay inside the ciphertext.
public struct SealedItem: Codable, Sendable, Equatable, Identifiable {
    public static let currentFormat = 1
    /// Plaintext is padded to a multiple of this, so ciphertext size hides password length.
    static let paddingBlock = 256

    public let id: UUID
    public let format: Int
    public let keyID: String
    public let ciphertext: Data

    public init(id: UUID, format: Int, keyID: String, ciphertext: Data) {
        self.id = id
        self.format = format
        self.keyID = keyID
        self.ciphertext = ciphertext
    }

    public static func seal(_ item: VaultItem, with key: VaultKey) throws -> SealedItem {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var plaintext = try encoder.encode(item)
        // JSON never contains a NUL byte, so zero padding strips cleanly.
        let padded = (plaintext.count / paddingBlock + 1) * paddingBlock
        plaintext.append(Data(count: padded - plaintext.count))
        let keyID = key.identifier
        let box = try AES.GCM.seal(plaintext, using: key.key, authenticating: associatedData(id: item.id, format: currentFormat, keyID: keyID))
        guard let combined = box.combined else { throw VaultCryptoError.damaged }
        return SealedItem(id: item.id, format: currentFormat, keyID: keyID, ciphertext: combined)
    }

    public func open(with key: VaultKey) throws -> VaultItem {
        guard format == Self.currentFormat else { throw VaultCryptoError.unsupportedFormat(format) }
        guard keyID == key.identifier else { throw VaultCryptoError.wrongKey }
        let plaintext: Data
        do {
            let box = try AES.GCM.SealedBox(combined: ciphertext)
            plaintext = try AES.GCM.open(box, using: key.key, authenticating: Self.associatedData(id: id, format: format, keyID: keyID))
        } catch { throw VaultCryptoError.damaged }
        let json = plaintext.prefix { $0 != 0 }
        guard let item = try? JSONDecoder().decode(VaultItem.self, from: Data(json)), item.id == id else {
            throw VaultCryptoError.damaged
        }
        return item
    }

    /// Binds the ciphertext to its ID, so a record copied onto another ID fails to open.
    private static func associatedData(id: UUID, format: Int, keyID: String) -> Data {
        Data("oriv.vault.item|\(format)|\(id.uuidString)|\(keyID)".utf8)
    }
}
