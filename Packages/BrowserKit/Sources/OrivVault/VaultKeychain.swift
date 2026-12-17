import Foundation
import Security
import Synchronization

public enum VaultKeychainError: Error, Equatable, Sendable {
    case status(OSStatus)
}

/// Where this device keeps its copy of the vault key.
public protocol VaultKeychain: Sendable {
    func load() throws -> VaultKey?
    func save(_ key: VaultKey) throws
    func delete() throws
}

/// The device keychain. The item never syncs and is readable only after the device has been
/// unlocked once. Touch ID or Face ID guards each reveal and fill instead of the key itself,
/// the way AutoFill does, so opening Oriv doesn't ask twice.
public final class DeviceVaultKeychain: VaultKeychain {
    private let service: String
    private let accessGroup: String?
    private let account = "vault-key"

    /// - Parameter accessGroup: a keychain group shared with Oriv's AutoFill extension, or nil
    ///   for the app's own group.
    public init(service: String = "dev.oriv.vault", accessGroup: String? = nil) {
        self.service = service
        self.accessGroup = accessGroup
    }

    public func load() throws -> VaultKey? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = run(query) { SecItemCopyMatching($0, &result) }
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw VaultKeychainError.status(status) }
        return try VaultKey(rawRepresentation: data)
    }

    /// Updates in place rather than delete-then-add, so a failed write never leaves no key.
    public func save(_ key: VaultKey) throws {
        let attributes: [String: Any] = [kSecValueData as String: key.rawRepresentation,
                                         kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = run(baseQuery) { SecItemUpdate($0, attributes as CFDictionary) }
        if status == errSecItemNotFound {
            let query = baseQuery.merging(attributes) { $1 }
            status = run(query) { SecItemAdd($0, nil) }
        }
        guard status == errSecSuccess else { throw VaultKeychainError.status(status) }
    }

    public func delete() throws {
        let status = run(baseQuery) { SecItemDelete($0) }
        guard status == errSecSuccess || status == errSecItemNotFound else { throw VaultKeychainError.status(status) }
    }

    private var baseQuery: [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account,
                                    kSecAttrSynchronizable as String: false]
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        return query
    }

    /// Uses the data protection keychain, or the login keychain on Mac builds signed without an
    /// application identifier, such as local development builds. Those can't add to the data
    /// protection keychain, yet a lookup there just finds nothing, so every operation has to
    /// pick the same keychain up front.
    private func run(_ query: [String: Any], _ operation: (CFDictionary) -> OSStatus) -> OSStatus {
        #if os(macOS)
        guard Self.hasApplicationIdentifier else { return operation(query as CFDictionary) }
        #endif
        var modern = query
        modern[kSecUseDataProtectionKeychain as String] = true
        let status = operation(modern as CFDictionary)
        #if os(macOS)
        if status == errSecMissingEntitlement { return operation(query as CFDictionary) }
        #endif
        return status
    }

    #if os(macOS)
    private static let hasApplicationIdentifier: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return SecTaskCopyValueForEntitlement(task, "com.apple.application-identifier" as CFString, nil) != nil
    }()
    #endif
}

/// Keeps the key in memory, for tests and previews.
public final class MemoryVaultKeychain: VaultKeychain {
    private let stored = Mutex<Data?>(nil)

    public init(_ key: VaultKey? = nil) { stored.withLock { $0 = key?.rawRepresentation } }

    public func load() throws -> VaultKey? { try stored.withLock { $0 }.map(VaultKey.init(rawRepresentation:)) }
    public func save(_ key: VaultKey) throws { stored.withLock { $0 = key.rawRepresentation } }
    public func delete() throws { stored.withLock { $0 = nil } }
}
