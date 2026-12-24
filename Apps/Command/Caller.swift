import Darwin
import Foundation
import Security

extension AgentCaller {
    private static let shells = ["sh", "bash", "zsh", "fish", "ksh", "tcsh", "csh", "dash", "env", "sudo", "login"]
    private static let interpreters = ["node", "python", "ruby", "perl", "php", "bun", "deno", "java", "swift", "osascript",
                                       "lua", "tclsh", "pwsh", "rscript", "dotnet", "jsc", "js", "tsx", "pypy", "awk"]

    static func discover() -> Self? {
        let session = getsid(0)
        let parentPID = getppid()
        var pid = parentPID
        let current = Process.lookup(getpid())
        var child = current?.process
        var caller: Self?
        for _ in 0..<32 {
            guard pid > 1 else { break }
            guard let (process, parent, _) = Process.lookup(pid) else { break }
            if let child, process.start > child.start { return nil }
            var bytes = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
            let length = proc_pidpath(pid, &bytes, UInt32(bytes.count))
            guard length > 0 else { break }
            let path = String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            let name = (path as NSString).lastPathComponent
            if caller == nil {
                var found = Self(process: process, name: name)
                found.identify()
                // An arbitrary executable renamed to a shell must never inherit its parent's grants.
                let wrapper = shells.contains(name) && found.signer == "Apple" && found.identifier == "com.apple." + name
                // A detached shell started by an agent can also be a session leader.
                let terminal = pid == session && current?.hasTerminal == true
                if !wrapper || terminal {
                    found.isSession = wrapper && terminal
                    caller = found
                }
            } else if path.contains(".app/Contents/MacOS/") {
                caller?.terminal = name
                break
            }
            guard Process.lookup(pid)?.process == process else { return nil }
            child = process
            pid = parent
        }
        guard getppid() == parentPID, let caller, Process.lookup(caller.process.pid)?.process == caller.process else { return nil }
        return caller
    }

    private mutating func identify() {
        guard let code = AgentCode.guest([kSecGuestAttributePid as String: process.pid]),
              let info = AgentCode.info(code) else { return }
        identifier = info[kSecCodeInfoIdentifier as String] as? String
        team = info[kSecCodeInfoTeamIdentifier as String] as? String
        codeHash = info[kSecCodeInfoUnique as String] as? Data
        guard let identifier, let codeHash, !codeHash.isEmpty else { return }
        let apple = AgentCode.matches(code, "anchor apple")
        validSignature = apple || (team != nil && AgentCode.matches(code, "anchor apple generic"))
        // An interpreter's signature says nothing about the script running inside it.
        let names = [name.lowercased()] + identifier.lowercased().split(separator: ".").map(String.init)
        guard validSignature, !names.contains(where: { part in Self.interpreters.contains { part.hasPrefix($0) } }) else { return }
        if apple {
            signer = "Apple"
        } else if let leaf = (info[kSecCodeInfoCertificates as String] as? [SecCertificate])?.first {
            let subject = kSecOIDX509V1SubjectName as String
            let values = SecCertificateCopyValues(leaf, [subject] as CFArray, nil) as? [String: Any]
            let fields = (values?[subject] as? [String: Any])?[kSecPropertyKeyValue as String] as? [[String: Any]]
            let organization = fields?.first { $0[kSecPropertyKeyLabel as String] as? String == kSecOIDOrganizationName as String }
            signer = organization?[kSecPropertyKeyValue as String] as? String
            if signer == nil, let team {
                var common: CFString?
                if SecCertificateCopyCommonName(leaf, &common) == errSecSuccess, let common {
                    let name = common as String
                    let prefix = "Developer ID Application: ", suffix = " (" + team + ")"
                    if name.hasPrefix(prefix), name.hasSuffix(suffix) {
                        signer = String(name.dropFirst(prefix.count).dropLast(suffix.count))
                    }
                }
            }
        }
    }
}
