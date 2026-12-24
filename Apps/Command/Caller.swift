import Darwin
import Foundation
import Security
#if ORIV_COMMAND_TESTS
@testable import PersonalBrowser
#endif

extension AgentCaller {
    private static let shells = ["sh", "bash", "zsh", "fish", "ksh", "tcsh", "csh", "dash"]
    private static let interpreters = ["node", "python", "ruby", "perl", "php", "bun", "deno", "java", "swift", "osascript",
                                       "lua", "tclsh", "pwsh", "rscript", "dotnet", "jsc", "js", "tsx", "pypy", "awk"]

    struct Ancestor {
        let parent: pid_t
        // Only a root login may lack a readable start time. It never owns permission.
        var program: AgentCaller?
        var app = false
        var apple = false
    }

    static func discover() -> Self? {
        let parent = getppid()
        guard let current = Process.lookup(getpid()) else { return nil }
        let session = current.hasTerminal ? getsid(0) : -1
        var youngest = current.process.start
        let caller = select(parent: parent, session: session) { pid in
            guard let (process, parent, _) = Process.lookup(pid) else {
                guard errno == EPERM || errno == EACCES else { return nil }
                var info = proc_bsdshortinfo()
                let size = Int32(MemoryLayout.size(ofValue: info))
                guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size, info.pbsi_uid == 0 else { return nil }
                let name = withUnsafeBytes(of: info.pbsi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                guard name == "login" else { return nil }
                return Ancestor(parent: pid_t(info.pbsi_ppid))
            }
            guard process.start <= youngest else { return nil }
            youngest = process.start
            var bytes = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
            guard proc_pidpath(pid, &bytes, UInt32(bytes.count)) > 0 else { return nil }
            let path = String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            var program = Self(process: process, name: (path as NSString).lastPathComponent)
            let apple = program.identify()
            guard Process.lookup(pid)?.process == process else { return nil }
            return Ancestor(parent: parent, program: program, app: path.contains(".app/Contents/MacOS/"), apple: apple)
        }
        guard parent == getppid(), let caller, Process.lookup(caller.process.pid)?.process == caller.process else { return nil }
        return caller
    }

    /// A pty can belong to a terminal window or to an agent that creates one for every command.
    static func select(parent: pid_t, session: pid_t, lookup: (pid_t) -> Ancestor?) -> Self? {
        var pid = parent
        var shell: Self?, caller: Self?
        var throughLogin = false
        for _ in 0..<32 {
            guard pid > 1, let node = lookup(pid) else { break }
            defer { pid = node.parent }
            guard let program = node.program else {
                throughLogin = true
                continue
            }
            // Never skip a program just because its filename resembles a system shell.
            if node.apple, program.identifier == "com.apple." + program.name {
                if program.name == "login" { throughLogin = true; continue }
                if program.name == "sudo" || program.name == "env" { continue }
                if shells.contains(program.name) {
                    if caller == nil, session > 0, shell?.process.pid != session, !throughLogin { shell = program }
                    continue
                }
            }
            if caller == nil {
                // Never fall back to the entire terminal app when login has no identifiable shell.
                if throughLogin && shell == nil { return nil }
                if var shell, throughLogin || (shell.process.pid == session && (node.app || node.parent == 1)) {
                    shell.isSession = true
                    shell.terminal = program.name
                    return shell
                }
                caller = program
            } else if node.app || node.parent == 1 || throughLogin {
                caller?.terminal = program.name
                break
            }
        }
        if let caller { return caller }
        guard var shell, throughLogin || shell.process.pid == session else { return nil }
        shell.isSession = true
        return shell
    }

    private mutating func identify() -> Bool {
        guard let code = AgentCode.guest([kSecGuestAttributePid as String: process.pid]),
              let info = AgentCode.info(code) else { return false }
        identifier = info[kSecCodeInfoIdentifier as String] as? String
        team = info[kSecCodeInfoTeamIdentifier as String] as? String
        codeHash = info[kSecCodeInfoUnique as String] as? Data
        guard let identifier, let codeHash, !codeHash.isEmpty else { return false }
        let apple = AgentCode.matches(code, "anchor apple")
        validSignature = apple || (team != nil && AgentCode.matches(code, "anchor apple generic"))
        // An interpreter's signature says nothing about the script running inside it.
        let names = [name.lowercased()] + identifier.lowercased().split(separator: ".").map(String.init)
        guard validSignature, !names.contains(where: { part in Self.interpreters.contains { part.hasPrefix($0) } }) else { return false }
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
        return apple
    }
}
