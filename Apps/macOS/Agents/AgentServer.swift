import BrowserEngine
import Darwin
import Foundation
import Observation
import OrivVault

struct AgentIdentity: Equatable {
    enum Recipient { case agent, terminal, program }
    let name: String
    var detail = "Oriv can’t confirm this name."
    var isVerified = false
    var recipient = Recipient.agent

    var signInSigner: String?

    var signInName: String {
        guard isVerified else { return "\(name) (not confirmed)" }
        guard let signInSigner else { return name }
        return "\(name.prefix(24)) (signed by \(signInSigner.prefix(27)))"
    }
}

/// A small MCP server for AI agents on this Mac. It offers two separate things, each off until the
/// person turns it on: reading pages on sites they approve (`AgentPages`), and signing in. For signing
/// in, agents never get a password or code: they ask Oriv to fill the login field focused in the front
/// tab, and only on a site the person allowed with Touch ID for a while.
@MainActor @Observable final class AgentServer {
    static let shared = AgentServer(passwords: .shared)
    static let enabledKey = "OrivPasswordsAgentAccess"

    @ObservationIgnored let passwords: OrivPasswords
    let pages: AgentPages
    /// The tab agents work in: the front browser window's selected tab. Set by the app.
    @ObservationIgnored var frontTab: () -> BrowserTab? = { nil }
    @ObservationIgnored private var socket: AgentSocket?
    // MCP holders are connection numbers. Commands use negative numbers that outlive the socket.
    @MainActor private final class Holder {
        let id: Int
        private(set) var active = false
        private var queue: [(id: UUID, turn: CheckedContinuation<Bool, Never>)] = []

        init(_ id: Int) { self.id = id }

        func begin() async -> Bool {
            if !active { active = true; return true }
            let id = UUID()
            return await withTaskCancellationHandler {
                await withCheckedContinuation { queue.append((id, $0)) }
            } onCancel: {
                Task { @MainActor in
                    if let index = self.queue.firstIndex(where: { $0.id == id }) {
                        self.queue.remove(at: index).turn.resume(returning: false)
                    }
                }
            }
        }

        func finish() {
            if queue.isEmpty { active = false }
            else { queue.removeFirst().turn.resume(returning: true) }
        }

        func cancelWaiting() {
            for item in queue { item.turn.resume(returning: false) }
            queue.removeAll()
        }
    }
    @ObservationIgnored private var holders: [AgentCaller: Holder] = [:]
    @ObservationIgnored private var nextHolder = 0
    @ObservationIgnored private var cleanup: Task<Void, Never>?
    @ObservationIgnored private var verifiedCallers: [Int: AgentCaller] = [:]
    @ObservationIgnored private var agents: [Int: String] = [:]
    /// What the person allowed each connection. Any program can take another agent's name, so a
    /// permission belongs to the connection it was given to and ends with it.
    @ObservationIgnored private var grants: [Int: Set<UUID>] = [:]
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored let asking = AgentAsking()
    private(set) var failure: String?

    /// Whether agents may ask to sign in.
    var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            defaults.set(isEnabled, forKey: Self.enabledKey)
            if !isEnabled { grants = [:]; asking.leftAll(); passwords.revokeAllAgentGrants() }
            update()
        }
    }
    /// The connection is open while agents may do anything at all.
    private var isOpen: Bool { isEnabled || pages.isEnabled }
    private func update() { if isOpen { start() } else { stop() } }

    /// The socket agents connect to. Inside Oriv's own container, so only this Mac's user reaches it.
    let socketPath: String

    init(passwords: OrivPasswords, defaults: UserDefaults = .standard,
         socketPath: String = FileManager.default.temporaryDirectory.appendingPathComponent("oriv-agents.sock").path) {
        self.passwords = passwords
        self.defaults = defaults
        self.socketPath = socketPath
        isEnabled = defaults.bool(forKey: Self.enabledKey)
        pages = AgentPages(defaults: defaults, asking: asking)
        pages.enabledChanged = { [weak self] in
            guard let self else { return }
            if !pages.isEnabled { clearHolders() }
            update()
        }
    }

    func launch() { update() }

    /// The bundled command works even before it has been linked on PATH.
    enum Setup: CaseIterable {
        case command, claude, codex, other
        var title: String {
            switch self {
            case .command: "Command line"
            case .claude: "Claude Code"
            case .codex: "Codex"
            case .other: "Other agents"
            }
        }
        var steps: String {
            switch self {
            case .command: "Paste this command into Terminal to install oriv for your account."
            case .claude, .codex: "Copy the command, paste it into Terminal once, then start \(title) again."
            case .other: "Copy the settings into the agent’s MCP configuration, then start it again."
            }
        }
    }
    func setup(_ kind: Setup) -> String {
        let helper = AgentPeer.helper.path
        let path = "'" + helper.replacing("'", with: "'\\''") + "'"
        return switch kind {
        case .command: "\(path) install"
        case .claude: "claude mcp add --scope user oriv -- \(path) mcp"
        case .codex: "codex mcp add oriv -- \(path) mcp"
        case .other: Self.encode(["mcpServers": ["oriv": ["command": helper, "args": ["mcp"]] as [String: Any]]], pretty: true) ?? ""
        }
    }

    private func start() {
        guard socket == nil else { return }
        let socket = AgentSocket(path: socketPath, handle: { [weak self] message, reply, connection in
            guard let self else { return }
            switch message {
            case .mcp(let line, let caller):
                if let caller { verifiedCallers[connection] = caller }
                reply(await respond(to: line, connection: connection))
            case .command(let command, let caller):
                await run(command, caller: caller, reply: reply)
            }
        }, closed: { [weak self] connection in
            Task { @MainActor in self?.ended(connection) }
        })
        do {
            try socket.start()
            self.socket = socket
            failure = nil
        } catch {
            failure = "Oriv couldn’t open the connection for agents."
        }
    }

    private func clearHolders() {
        for holder in holders.values { holder.cancelWaiting() }
        holders = [:]
        cleanup?.cancel()
        cleanup = nil
    }

    private func stop() {
        socket?.stop()
        socket = nil
        agents = [:]
        verifiedCallers = [:]
        clearHolders()
        grants = [:]
        asking.leftAll()
        pages.endAll()
    }

    /// The agent disconnected: what it was allowed ends now.
    func ended(_ connection: Int) {
        agents[connection] = nil
        verifiedCallers[connection] = nil
        asking.left(connection)
        pages.ended(connection)
        endSignIn(connection)
    }
    private func endSignIn(_ connection: Int) {
        for id in grants.removeValue(forKey: connection) ?? [] { passwords.revokeAgentGrant(id) }
    }

    /// The person stops one agent, or all of them. Everything it was allowed ends, a question it
    /// asked goes away, and it can't ask again straight away.
    func stopAgent(_ connection: Int) {
        endSignIn(connection)
        asking.left(connection)
        holders.values.first { $0.id == connection }?.cancelWaiting()
        pages.stop(connection)
    }
    func stopAllAgents() {
        grants = [:]
        passwords.revokeAllAgentGrants()
        clearHolders()
        pages.stopAll()
    }
    /// The person ends one permission to sign in.
    func stopSigningIn(_ grant: VaultAgentGrant) {
        passwords.revokeAgentGrant(grant.id)
        asking.declined()
    }
    var hasWorkingAgents: Bool { !pages.grants.isEmpty || !passwords.agentGrants.isEmpty }

    // MARK: Commands

    private func holder(for caller: AgentCaller) -> Holder {
        var key = caller
        // A single agent can use a fresh terminal for every command.
        key.terminal = nil
        if let existing = holders[key], existing.active || pages.grants.contains(where: { $0.holder == existing.id && $0.expiresAt > .now }) {
            return existing
        }
        nextHolder -= 1
        let holder = Holder(nextHolder)
        holders[key] = holder
        if cleanup == nil {
            cleanup = Task { [weak self] in
                while let count = self?.holders.count, count > 0 {
                    do { try await Task.sleep(for: .seconds(15), tolerance: .seconds(3)) } catch { return }
                    self?.reap()
                }
                self?.cleanup = nil
            }
        }
        return holder
    }

    func reap(now: Date = .now) {
        for (caller, holder) in holders {
            let finished = !holder.active && !pages.grants.contains { $0.holder == holder.id && $0.expiresAt > now }
            if finished || caller.process.hasExited {
                holders[caller] = nil
                holder.cancelWaiting()
                asking.left(holder.id)
                pages.ended(holder.id)
            }
        }
    }

    func run(_ command: PageCommand, caller: AgentCaller, reply: @escaping AgentSocket.Reply) async {
        func send(_ message: CommandReply) {
            if let data = try? JSONEncoder().encode(message) { reply(String(decoding: data, as: UTF8.self)) }
        }
        guard pages.isEnabled else {
            return send(.init(code: .unavailable, text: "Turn on page reading in Oriv under Settings > AI Agents."))
        }
        if command.tool == "status" { return send(.init(code: .ok, text: "Oriv is running and page reading is on.")) }
        guard AgentPages.toolNames.contains(command.tool), !caller.process.hasExited else {
            return send(.init(code: .denied, text: "Oriv couldn’t confirm this request."))
        }
        let holder = holder(for: caller)
        guard await holder.begin() else { return send(.init(code: .denied, text: "The request ended.")) }
        defer { pages.commandProgress[holder.id] = nil; holder.finish() }
        guard !Task.isCancelled, !caller.process.hasExited, holders.values.contains(where: { $0 === holder }) else {
            return send(.init(code: .denied, text: "The request ended."))
        }
        pages.commandProgress[holder.id] = { send(.init(code: .waiting, text: "Oriv is asking for permission…", asking: true)) }
        let outcome = await pages.command(command, identity: Self.identity(caller), holder: holder.id)
        send(.init(code: outcome.code, text: outcome.text, picture: outcome.picture))
    }

    static func identity(_ caller: AgentCaller?, claimed: String? = nil, mcp: Bool = false) -> AgentIdentity {
        guard let caller else { return AgentIdentity(name: claimed ?? "An AI agent") }
        let name = agentName(caller.name)
        let terminal = caller.terminal.map { agentName($0) }
        if caller.isSession {
            let window = if let terminal, terminal != "Terminal" { "a terminal window in \(terminal)" } else { "a Terminal window" }
            return AgentIdentity(name: "Terminal session", detail: "Commands typed in \(window).", isVerified: true, recipient: .terminal)
        }
        let recipient: AgentIdentity.Recipient = mcp ? .agent : .program
        if caller.validSignature, let signer = caller.signer, let identifier = caller.identifier {
            let recognized: String?
            switch (identifier, signer) {
            case ("com.anthropic.claude-code", "Anthropic PBC"): recognized = "Claude Code"
            case ("codex", "OpenAI OpCo, LLC"): recognized = "Codex"
            default: recognized = nil
            }
            let location = terminal.map { ", running in \($0)" } ?? ""
            let signedBy = agentName(signer)
            let detail = "Signed by \(signedBy)\(location)."
            return AgentIdentity(name: recognized ?? name, detail: detail, isVerified: true, recipient: recipient,
                                 signInSigner: recognized == nil ? signedBy : nil)
        }
        let started = claimed == nil ? "" : " It was started by \(name)."
        return AgentIdentity(name: claimed ?? name, detail: "Oriv can’t confirm this name." + started, recipient: recipient)
    }

    // MARK: MCP

    static let protocolVersion = "2025-06-18"

    /// Answers one JSON-RPC message, or nil for notifications.
    func respond(to line: String, connection: Int) async -> String? {
        guard let data = line.data(using: .utf8),
              let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let method = message["method"] as? String else {
            return Self.encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        }
        // Only ids that can be written back: a string, or a finite number (`1e400` parses as infinity).
        guard let id = message["id"], id is String || (id as? NSNumber).map({ $0.doubleValue.isFinite }) == true else { return nil }
        let params = message["params"] as? [String: Any] ?? [:]
        let result: Any
        switch method {
        case "initialize":
            // The name is fixed for the connection, so an agent can't take another name midway.
            if agents[connection] == nil {
                agents[connection] = Self.agentName(params["clientInfo"] as? [String: Any])
            }
            result = [
                "protocolVersion": params["protocolVersion"] as? String ?? Self.protocolVersion,
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "oriv", "title": "Oriv",
                               "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1"],
                "instructions": instructions,
            ] as [String: Any]
        case "ping":
            result = [String: Any]()
        case "tools/list":
            result = ["tools": tools]
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            let identity = Self.identity(verifiedCallers[connection], claimed: agents[connection], mcp: true)
            let outcome = await call(name, arguments: arguments, agent: identity.signInName, connection: connection, identity: identity)
            var content: [[String: Any]] = [["type": "text", "text": outcome.text]]
            if let picture = outcome.picture { content.append(["type": "image", "data": picture.base64EncodedString(), "mimeType": "image/jpeg"]) }
            result = ["content": content, "isError": outcome.isError] as [String: Any]
        default:
            return Self.encode(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found"]])
        }
        return Self.encode(["jsonrpc": "2.0", "id": id, "result": result])
    }

    /// The name an agent gave when it connected.
    func agent(on connection: Int) -> String? { agents[connection] }

    /// Newer agents give a name to show people, such as "Claude Code", beside the one for programs.
    static func agentName(_ client: [String: Any]?) -> String {
        let title = (client?["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return agentName(title ?? client?["name"] as? String)
    }
    static func agentName(_ name: String?) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " .-_"))
        let cleaned = String(String.UnicodeScalarView((name ?? "").unicodeScalars.filter(allowed.contains)))
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "An AI agent" : String(cleaned.prefix(64))
    }

    private static func encode(_ object: [String: Any], pretty: Bool = false) -> String? {
        guard JSONSerialization.isValidJSONObject(object) else { return nil }
        var options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
        if pretty { options.insert(.prettyPrinted) }
        return (try? JSONSerialization.data(withJSONObject: object, options: options))
            .flatMap { String(data: $0, encoding: .utf8) }
    }

    private var instructions: String {
        ((pages.isEnabled ? [AgentPages.instructions] : []) + (isEnabled ? [Self.instructions] : [])).joined(separator: "\n\n")
    }
    private var tools: [[String: Any]] { (pages.isEnabled ? AgentPages.tools : []) + (isEnabled ? Self.tools : []) }

    static let instructions = """
    Oriv Passwords signs in for you without showing you any password or code. Click the user name \
    or password field on the page in Oriv's front tab, call request_sign_in_access once per website \
    (the person approves it with Touch ID), then list_logins and fill_login. For a verification \
    code, click the code field and call fill_verification_code. Submit the form yourself.
    """

    static let tools: [[String: Any]] = [
        tool("current_site", "Shows the website in Oriv's front tab, the login field in focus, and whether you may sign in there.", [:]),
        tool("request_sign_in_access",
             "Asks the person to let you sign in on the front tab's website for a while. They approve with Touch ID.",
             ["minutes": ["type": "integer", "minimum": 5, "maximum": 480,
                          "description": "How long you need, 60 if left out. At most 8 hours."]]),
        tool("list_logins", "Lists the saved logins for the front tab's website: id, title and user name. Never passwords.", [:]),
        tool("fill_login", "Fills a saved login into the focused login form in the front tab.",
             ["id": ["type": "string", "description": "The login's id from list_logins."]], required: ["id"]),
        tool("fill_verification_code", "Fills the login's current verification code into the focused code field in the front tab.",
             ["id": ["type": "string", "description": "The login's id from list_logins."]], required: ["id"]),
    ]

    static func tool(_ name: String, _ description: String, _ properties: [String: Any],
                             required: [String] = []) -> [String: Any] {
        var schema: [String: Any] = ["type": "object", "properties": properties, "additionalProperties": false]
        if !required.isEmpty { schema["required"] = required }
        return ["name": name, "description": description, "inputSchema": schema]
    }

    // MARK: Tools

    struct Outcome: Equatable {
        let text: String
        var code: CommandExit = .ok
        var isError: Bool { code != .ok }
        /// A picture of the page, as a JPEG.
        var picture: Data?
        static func error(_ text: String, _ code: CommandExit = .failed) -> Outcome { Outcome(text: text, code: code) }
    }

    /// The front tab and the site to sign in on: the frame of the login field in focus, or the page.
    private func target() -> (tab: BrowserTab, site: URL, focus: PasswordFormFocus?)? {
        guard let tab = frontTab(), !tab.isPrivate else { return nil }
        let focus = tab.passwordForms.focus ?? tab.passwordForms.lastFocus
        guard let site = focus?.origin ?? tab.url, site.scheme == "https" || site.scheme == "http" else { return nil }
        return (tab, site, focus)
    }

    func call(_ name: String, arguments: [String: Any], agent: String, connection: Int, identity: AgentIdentity? = nil) async -> Outcome {
        if AgentPages.toolNames.contains(name) {
            return await pages.call(name, arguments: arguments, identity: identity ?? AgentIdentity(name: agent), holder: connection)
        }
        guard isEnabled else { return .error("Agent access is off in Oriv's settings.") }
        guard passwords.isEnabled, passwords.isReady else {
            return .error("Oriv Passwords is off or still locked. Ask the person to open Oriv.")
        }
        guard let target = target() else {
            return .error("Open the website in Oriv's front window first. Private windows can't be used.")
        }
        let host = target.site.host(percentEncoded: false) ?? target.site.absoluteString
        switch name {
        case "current_site":
            let grant = grant(agent, connection, on: target.site)
            let field = switch target.focus?.kind {
            case .username?, .password?: "a login field"
            case .newPassword?: "a new password field"
            case .code?: "a verification code field"
            case nil: "no login field yet; click one first"
            }
            let access = grant.map { "you may sign in here until \($0.expiresAt.formatted(date: .omitted, time: .shortened))" }
                ?? "you need request_sign_in_access first"
            return Outcome(text: "\(host): \(field); \(access).")
        case "request_sign_in_access":
            let minutes = min(max((arguments["minutes"] as? NSNumber)?.intValue ?? 60, 5), 480)
            if let refusal = asking.begin(connection) { return .error(refusal) }
            let granted = await passwords.grantAgent(agent, page: target.site, for: TimeInterval(minutes * 60))
            let isConnected = asking.end()
            // Agent access may have been turned off, or the agent gone, while Touch ID was showing.
            if let granted, !isConnected {
                passwords.revokeAgentGrant(granted.id)
                return .error("The question ended before the person answered.")
            }
            guard let grant = granted, isEnabled, passwords.isReady else {
                if let granted { passwords.revokeAgentGrant(granted.id) }
                asking.declined()
                return .error("The person didn't allow it.")
            }
            asking.allowed()
            grants[connection, default: []].insert(grant.id)
            return Outcome(text: "Allowed on \(host) until \(grant.expiresAt.formatted(date: .omitted, time: .shortened)).")
        case "list_logins":
            guard grant(agent, connection, on: target.site) != nil else { return refused(host) }
            let logins = passwords.agentEntries(agent, for: target.site)
            guard !logins.isEmpty else { return Outcome(text: "No saved logins for \(host).") }
            return Outcome(text: logins.map { entry in
                var line = "\(entry.id.uuidString)  \(entry.title)  \(entry.username.isEmpty ? "(no user name)" : entry.username)"
                if entry.hasOneTimeCode { line += "  (has verification codes)" }
                return line
            }.joined(separator: "\n"))
        case "fill_login", "fill_verification_code":
            guard let raw = arguments["id"] as? String, let id = UUID(uuidString: raw) else { return .error("Give an id from list_logins.") }
            guard grant(agent, connection, on: target.site) != nil else { return refused(host) }
            guard let focus = target.focus else { return .error("Click the field to fill on the page first.") }
            let forms = target.tab.passwordForms
            if name == "fill_login" {
                guard let credential = passwords.agentCredential(agent, entry: id, for: focus.origin) else {
                    return .error("That login isn't for \(host).")
                }
                guard let filled = await forms.fillLastField(username: credential.username, password: credential.password, origin: focus.origin) else {
                    return .error("The page changed before Oriv could fill it. Click the field and try again.")
                }
                if filled == .username {
                    return Outcome(text: "Filled the user name; this page has no password field. Continue to the next page, click its password field and call fill_login again.")
                }
                return Outcome(text: "Filled the login. Submit the form to sign in.")
            }
            guard let code = await passwords.agentOneTimeCode(agent, entry: id, for: focus.origin) else {
                return .error("That login has no verification codes for \(host).")
            }
            guard await forms.fillCode(code.code, origin: focus.origin, lastField: true) else {
                return .error("The page changed before Oriv could fill it. Click the code field and try again.")
            }
            return Outcome(text: "Filled the verification code. Submit the form to continue.")
        default:
            return .error("Unknown tool \(name).")
        }
    }

    /// This connection's own permission for a site, never one given to another with its name.
    private func grant(_ agent: String, _ connection: Int, on site: URL) -> VaultAgentGrant? {
        passwords.agentGrant(agent, for: site).flatMap { grants[connection]?.contains($0.id) == true ? $0 : nil }
    }

    private func refused(_ host: String) -> Outcome {
        .error("You may not sign in on \(host) yet. Call request_sign_in_access first.")
    }
}
