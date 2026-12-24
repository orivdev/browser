import Darwin
import Foundation
import Security

enum AgentPeer {
    static let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/oriv")

    static func verified(_ fd: Int32) -> Bool {
        var token = audit_token_t()
        var size = socklen_t(MemoryLayout.size(ofValue: token))
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0, size == MemoryLayout<audit_token_t>.size,
              let peer = AgentCode.guest([kSecGuestAttributeAudit as String: Data(bytes: &token, count: Int(size))]),
              let requirement else { return false }
        return AgentCode.matches(peer, requirement)
    }

    private static let requirement: String? = {
        var app: SecCode?
        guard SecCodeCopySelf([], &app) == errSecSuccess, let app, let own = AgentCode.info(app) else { return nil }
        if let team = own[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty {
            return #"anchor apple generic and identifier "dev.oriv.command" and certificate leaf[subject.OU] = "\#(team)""#
        }
        // Ad-hoc test builds have no team. Pin the running guest to the bundled code directory.
        var bundled: SecStaticCode?
        guard SecStaticCodeCreateWithPath(helper as CFURL, [], &bundled) == errSecSuccess, let bundled,
              let hash = AgentCode.info(bundled)?[kSecCodeInfoUnique as String] as? Data, !hash.isEmpty else { return nil }
        return "cdhash H\"" + hash.map { String(format: "%02x", $0) }.joined() + "\""
    }()
}
