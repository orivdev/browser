import Foundation
import Security

/// Only the transport needs to turn a credential into a header.
enum AssistantCredential: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    case apiKey(String)
    case plan(String)

    var usesPlan: Bool {
        if case .plan = self { return true }
        return false
    }

    var description: String { "<credential>" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [:]) }

    init(key: String) throws {
        guard key.utf8.allSatisfy({ $0 == 9 || (32...126).contains($0) }) else { throw AssistantProblem.keyRefused }
        let trimmed = key.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.utf8.allSatisfy({ $0 > 32 }) else { throw AssistantProblem.keyRefused }
        self = .apiKey(trimmed)
    }

    func apply(to request: inout URLRequest, for service: AssistantService) {
        switch self {
        case .plan(let access):
            guard service == .openAI, request.url?.absoluteString == "https://api.openai.com/v1/responses" else { return }
            request.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        case .apiKey(let key):
            switch service {
            case .anthropic: request.setValue(key, forHTTPHeaderField: "x-api-key")
            case .openAI: request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            case .onDevice: break
            }
        }
    }
}

/// Separate from the vault and from the AutoFill extension’s access group.
public struct AssistantKeychain: AssistantKeeping {
    private let service: String
    public init(service: String = "dev.oriv.assistant") { self.service = service }

    public func hasKey(for service: AssistantService) -> Bool {
        guard let query = try? query(for: service) else { return false }
        return run(query) { SecItemCopyMatching($0, nil) } == errSecSuccess
    }

    func credential(for service: AssistantService) throws -> AssistantCredential {
        var query = try query(for: service)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = run(query) { SecItemCopyMatching($0, &result) }
        if status == errSecItemNotFound { throw AssistantProblem.noKey }
        guard status == errSecSuccess, let data = result as? Data,
              let key = String(data: data, encoding: .utf8) else { throw AssistantProblem.notAvailable }
        return try AssistantCredential(key: key)
    }

    public func save(_ key: String, for service: AssistantService) throws {
        let query = try query(for: service)
        let credential = try AssistantCredential(key: key)
        guard case .apiKey(let value) = credential else { throw AssistantProblem.keyRefused }
        let data = Data(value.utf8)
        let attributes: [String: Any] = [kSecValueData as String: data,
                                        kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = run(query) { SecItemUpdate($0, attributes as CFDictionary) }
        if status == errSecItemNotFound {
            status = run(query.merging(attributes) { $1 }) { SecItemAdd($0, nil) }
        }
        guard status == errSecSuccess else { throw AssistantProblem.notAvailable }
    }

    public func removeKey(for service: AssistantService) throws {
        let status = run(try query(for: service)) { SecItemDelete($0) }
        guard status == errSecSuccess || status == errSecItemNotFound else { throw AssistantProblem.notAvailable }
    }

    private func query(for provider: AssistantService) throws -> [String: Any] {
        guard provider != .onDevice else { throw AssistantProblem.notAvailable }
        return [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                kSecAttrAccount as String: provider.rawValue, kSecAttrSynchronizable as String: false]
    }

    /// As in DeviceVaultKeychain, a local Mac build must pick the login keychain before lookup.
    private func run(_ query: [String: Any], _ operation: (CFDictionary) -> OSStatus) -> OSStatus {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil),
              SecTaskCopyValueForEntitlement(task, "com.apple.application-identifier" as CFString, nil) != nil
        else { return operation(query as CFDictionary) }
        #endif
        var modern = query
        modern[kSecUseDataProtectionKeychain as String] = true
        let status = operation(modern as CFDictionary)
        #if os(macOS)
        if status == errSecMissingEntitlement { return operation(query as CFDictionary) }
        #endif
        return status
    }
}
