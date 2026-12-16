import CryptoKit
import Foundation

/// The code a person saves at setup, such as `7KQ2-…`, 28 characters in groups of four. It holds
/// 128 random bits plus a 10-bit check, and unlocks a copy of the vault key kept in iCloud. It's
/// the way back in if iCloud Keychain is ever reset. It's random, not chosen, so a fast key
/// derivation is enough.
public struct RecoveryKey: Sendable, Equatable {
    static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    private let entropy: Data

    public static func generate() -> RecoveryKey {
        var bytes = Data(count: 16)
        var generator = SystemRandomNumberGenerator()
        for index in bytes.indices { bytes[index] = UInt8.random(in: .min ... .max, using: &generator) }
        return RecoveryKey(entropy: bytes)
    }

    init(entropy: Data) { self.entropy = entropy }

    /// Reads a typed code. Case, spaces, dashes and the look-alikes O/0 and I/L/1 don't matter.
    public init?(_ text: String) {
        var symbols: [Int] = []
        for character in text.uppercased() {
            if character == "-" || character.isWhitespace { continue }
            let normalized: Character = switch character { case "O": "0"; case "I", "L": "1"; default: character }
            guard let value = Self.alphabet.firstIndex(of: normalized) else { return nil }
            symbols.append(value)
        }
        guard symbols.count == 28 else { return nil }
        var bits = symbols.prefix(26).flatMap { Self.bits(of: $0, count: 5) }
        guard !bits[128] && !bits[129] else { return nil }
        bits.removeLast(2)
        var bytes = Data(count: 16)
        for (index, bit) in bits.enumerated() where bit { bytes[index / 8] |= 0x80 >> UInt8(index % 8) }
        let key = RecoveryKey(entropy: bytes)
        guard Array(key.checkSymbols) == Array(symbols.suffix(2)) else { return nil }
        self = key
    }

    /// The code to show, in groups of four.
    public var displayString: String {
        var bits = entropy.flatMap { Self.bits(of: Int($0), count: 8) }
        bits += [false, false]
        var symbols = stride(from: 0, to: bits.count, by: 5).map { start in
            bits[start..<start + 5].reduce(0) { $0 << 1 | ($1 ? 1 : 0) }
        }
        symbols += checkSymbols
        let text = String(symbols.map { Self.alphabet[$0] })
        return stride(from: 0, to: text.count, by: 4).map { start in
            let lower = text.index(text.startIndex, offsetBy: start)
            return String(text[lower..<text.index(lower, offsetBy: 4)])
        }.joined(separator: "-")
    }

    public func wrap(_ vaultKey: VaultKey) throws -> WrappedVaultKey {
        let keyID = vaultKey.identifier
        let box = try AES.GCM.seal(vaultKey.rawRepresentation, using: wrappingKey, authenticating: Self.associatedData(keyID))
        guard let combined = box.combined else { throw VaultCryptoError.damaged }
        return WrappedVaultKey(format: WrappedVaultKey.currentFormat, keyID: keyID, ciphertext: combined)
    }

    public func unwrap(_ wrapped: WrappedVaultKey) throws -> VaultKey {
        guard wrapped.format == WrappedVaultKey.currentFormat else { throw VaultCryptoError.unsupportedFormat(wrapped.format) }
        let raw: Data
        do {
            let box = try AES.GCM.SealedBox(combined: wrapped.ciphertext)
            raw = try AES.GCM.open(box, using: wrappingKey, authenticating: Self.associatedData(wrapped.keyID))
        } catch { throw VaultCryptoError.wrongKey }
        let key = try VaultKey(rawRepresentation: raw)
        guard key.identifier == wrapped.keyID else { throw VaultCryptoError.damaged }
        return key
    }

    /// The `count` low bits of `value`, most significant first.
    private static func bits(of value: Int, count: Int) -> [Bool] {
        (0..<count).reversed().map { value >> $0 & 1 == 1 }
    }

    private var checkSymbols: [Int] {
        let digest = Array(SHA256.hash(data: Data("oriv.vault.recovery.check".utf8) + entropy))
        let value = Int(digest[0]) << 2 | Int(digest[1]) >> 6
        return [value >> 5, value & 31]
    }

    private var wrappingKey: SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: entropy),
                               salt: Data("oriv.vault.recovery.v1".utf8),
                               info: Data("wrap vault key".utf8), outputByteCount: 32)
    }

    private static func associatedData(_ keyID: String) -> Data { Data("oriv.vault.recovery|1|\(keyID)".utf8) }
}

extension RecoveryKey: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "RecoveryKey(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// The vault key sealed by a recovery key, safe to store in iCloud next to the items.
public struct WrappedVaultKey: Codable, Sendable, Equatable {
    public static let currentFormat = 1
    public let format: Int
    public let keyID: String
    public let ciphertext: Data

    public init(format: Int, keyID: String, ciphertext: Data) {
        self.format = format
        self.keyID = keyID
        self.ciphertext = ciphertext
    }
}
