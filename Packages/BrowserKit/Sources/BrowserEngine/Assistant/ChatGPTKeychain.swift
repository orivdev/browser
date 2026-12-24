#if os(macOS)
import Foundation
import Security

struct ChatGPTSession: Codable, ChatGPTPrivate {
    let access, nonce: String
    let refresh: String?
    let expires: Date
    let scopes: Set<String>
    var enabled: Bool { ChatGPTAPI.planScopes.isSubset(of: scopes) && refresh != nil }
}

struct ChatGPTRecord: Codable, ChatGPTPrivate {
    let id: UUID
    let client, subject: String
    let label: String
    var session: ChatGPTSession?
}

struct ChatGPTStore: Codable, ChatGPTPrivate {
    let host: String
    var records: [ChatGPTRecord] = []
    var active: UUID?
    var welcomed = false
    var pendingClient: String?
}

/// All registrations in one atomic update. Never default to the first group
/// (shared with AutoFill) or fall back to the legacy file-based keychain.
struct ChatGPTKeychain: Sendable {
    var read: @Sendable () throws -> ChatGPTStore? = {
        var query = try ChatGPTKeychain.query()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let store = try? JSONDecoder().decode(ChatGPTStore.self, from: data) else { throw AssistantProblem.planStorage }
        return store
    }

    var write: @Sendable (ChatGPTStore) throws -> Void = { store in
        let query = try ChatGPTKeychain.query()
        guard let data = try? JSONEncoder().encode(store) else { throw AssistantProblem.planStorage }
        let values: [String: Any] = [kSecValueData as String: data,
                                     kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(values) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw AssistantProblem.planStorage }
    }

    // Hold across a refresh, including the write, if another instance is running.
    var lock: @Sendable () throws -> FileHandle? = {
        let url = URL.applicationSupportDirectory.appending(path: "Oriv-ChatGPT.lock")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw AssistantProblem.planStorage }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw AssistantProblem.planPending }
        return file
    }

    private static func query() throws -> [String: Any] {
        guard let task = SecTaskCreateFromSelf(nil),
              let group = SecTaskCopyValueForEntitlement(task, "com.apple.application-identifier" as CFString, nil) as? String,
              !group.isEmpty else { throw AssistantProblem.planStorage }
        return [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "dev.oriv.assistant.chatgpt",
                kSecAttrAccount as String: "registrations", kSecAttrSynchronizable as String: false,
                kSecUseDataProtectionKeychain as String: true, kSecAttrAccessGroup as String: group]
    }
}
#endif
