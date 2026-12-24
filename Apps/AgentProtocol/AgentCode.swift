import Foundation
import Security

enum AgentCode {
    static func guest(_ attributes: [String: Any]) -> SecCode? {
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes as CFDictionary, [], &code) == errSecSuccess else { return nil }
        return code
    }

    static func matches(_ code: SecCode, _ expression: String) -> Bool {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(expression as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    static func info(_ code: SecStaticCode) -> [String: Any]? {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
        return info as? [String: Any]
    }

    static func info(_ code: SecCode) -> [String: Any]? {
        var disk: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &disk) == errSecSuccess, let disk else { return nil }
        return info(disk)
    }
}
