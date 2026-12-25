import AppKit
import BrowserEngine
import Darwin
import OrivVault
import SwiftUI
import Synchronization
import WebKit
import XCTest
@testable import PersonalBrowser

@MainActor private final class ApprovingPresence: PasswordPresence {
    var approves = true
    private(set) var requests: [String] = []
    func verify(reason: String) async -> PresenceProof? {
        requests.append(reason)
        return approves ? PresenceProof(verifiedAt: .now) : nil
    }
}

@MainActor final class AgentServerTests: BackgroundUITestCase {
    private let fixture = "http://127.0.0.1:8768"

    private func makeServer(presence: ApprovingPresence = ApprovingPresence(), socketPath: String? = nil) async throws -> AgentServer {
        addTeardownBlock { @MainActor in
            PasswordForms.isEnabled = false
            PasswordForms.handler = nil
        }
        let passwords = OrivPasswords(.testing(presence: presence))
        passwords.isEnabled = true
        try await eventually("vault opens") { passwords.isReady }
        let suite = "AgentServerTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        let path = socketPath ?? FileManager.default.temporaryDirectory.appendingPathComponent("a-\(UUID().uuidString.prefix(8)).sock").path
        return AgentServer(passwords: passwords, defaults: defaults, socketPath: path)
    }

    private func json(_ reply: String?) throws -> [String: Any] {
        let data = try XCTUnwrap(reply?.data(using: .utf8))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testStopEndsTheSelectedSignInPermissionAndStopAllEndsTheRest() async throws {
        let server = try await makeServer()
        XCTAssertFalse(server.isEnabled)
        XCTAssertFalse(server.pages.isEnabled)
        let site = try XCTUnwrap(URL(string: "https://example.test"))
        let first = await server.passwords.grantAgent("First", page: site)
        let second = await server.passwords.grantAgent("Second", page: site)
        let remaining = try XCTUnwrap(second)
        XCTAssertEqual(server.passwords.agentGrants.count, 2)
        server.stopSigningIn(try XCTUnwrap(first))
        XCTAssertEqual(server.passwords.agentGrants, [remaining])
        XCTAssertTrue(server.hasWorkingAgents)
        server.stopAllAgents()
        XCTAssertTrue(server.passwords.agentGrants.isEmpty)
        XCTAssertFalse(server.hasWorkingAgents)
    }

    func testQuestionPausesDoubleToTenMinutesAndResetAfterApproval() {
        let asking = AgentAsking()
        XCTAssertNil(asking.begin(1))
        XCTAssertNotNil(asking.begin(2))
        XCTAssertTrue(asking.end())
        for seconds: TimeInterval in [60, 120, 240, 480, 600, 600] {
            let before = Date.now
            asking.declined()
            XCTAssertGreaterThanOrEqual(asking.quietUntil, before + seconds)
            XCTAssertLessThanOrEqual(asking.quietUntil, Date.now + seconds)
            XCTAssertNotNil(asking.begin(2))
            asking.quietUntil = .distantPast
        }
        asking.allowed()
        asking.declined()
        XCTAssertLessThanOrEqual(asking.quietUntil, Date.now + 60)
    }

    func testMCPHandshakeListsToolsAndRemembersTheAgentsName() async throws {
        let server = try await makeServer()
        server.isEnabled = true
        defer { server.isEnabled = false }
        let hello = try json(await server.respond(to: #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"Claude\n<b>","version":"1"}}}"#, connection: 7))
        let result = try XCTUnwrap(hello["result"] as? [String: Any])
        XCTAssertEqual(result["protocolVersion"] as? String, "2025-06-18")
        XCTAssertEqual((result["serverInfo"] as? [String: Any])?["name"] as? String, "oriv")
        XCTAssertNotNil((result["capabilities"] as? [String: Any])?["tools"])

        let none = await server.respond(to: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#, connection: 7)
        XCTAssertNil(none, "notifications get no reply")

        let list = try json(await server.respond(to: #"{"jsonrpc":"2.0","id":"2","method":"tools/list"}"#, connection: 7))
        let tools = try XCTUnwrap((list["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.compactMap { $0["name"] as? String },
                       ["current_site", "request_sign_in_access", "list_logins", "fill_login", "fill_verification_code"])
        XCTAssertEqual(list["id"] as? String, "2")

        let unknown = try json(await server.respond(to: #"{"jsonrpc":"2.0","id":3,"method":"resources/list"}"#, connection: 7))
        XCTAssertEqual((unknown["error"] as? [String: Any])?["code"] as? Int, -32601)
        let broken = try json(await server.respond(to: "{not json", connection: 7))
        XCTAssertEqual((broken["error"] as? [String: Any])?["code"] as? Int, -32700)
        let infinite = await server.respond(to: #"{"jsonrpc":"2.0","id":1e400,"method":"ping"}"#, connection: 7)
        // Depending on Foundation, `1e400` is a parse error or an infinite id; either way, no crash.
        XCTAssertTrue(infinite == nil || infinite?.contains("-32700") == true, infinite ?? "")

        _ = await server.respond(to: #"{"jsonrpc":"2.0","id":4,"method":"initialize","params":{"clientInfo":{"name":"Impostor"}}}"#, connection: 7)
        XCTAssertEqual(server.agent(on: 7), "Claudeb", "a connection keeps the name it started with")

        XCTAssertEqual(AgentServer.agentName("Claude\n<b>"), "Claudeb")
        XCTAssertEqual(AgentServer.agentName("  "), "An AI agent")
        XCTAssertEqual(AgentServer.agentName(["name": "claude-code", "title": "Claude Code"]), "Claude Code")
        XCTAssertEqual(AgentServer.agentName(["name": "codex", "title": ""]), "codex")
        XCTAssertEqual(AgentServer.agentName(String(repeating: "x", count: 200)).count, 64)
    }

    func testAgentsFillOnlyAfterThePersonAllowsAndNeverSeeThePassword() async throws {
        try XCTSkipUnless(BackgroundUIMode.isEnabled, "Passwords tests run off-screen only")
        let presence = ApprovingPresence()
        let server = try await makeServer(presence: presence)
        let passwords = server.passwords
        let origin = try XCTUnwrap(URL(string: fixture))
        passwords.submitted(PasswordFormSubmission(kind: .login, username: "agent-user", password: "agent-s3cret", origin: origin), tabID: UUID())
        passwords.accept(try XCTUnwrap(passwords.prompts.values.first))
        let entry = try XCTUnwrap(passwords.entries(for: origin).first)

        PasswordForms.isEnabled = true
        let controller = BrowserController(testing: true)
        let tab = controller.session.addTab(isPrivate: false, load: false)
        let window = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                                             styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = tab.webView
        BackgroundUIMode.show(window, key: true)
        defer { tab.close(); window.close(); controller.shutdown() }
        tab.navigate(to: try XCTUnwrap(URL(string: fixture + "/login")))
        try await waitForFixtureCondition("/login fixture", timeout: 15) { tab.title == "AutoFill check" && !tab.isLoading }
        XCTAssertTrue(window.makeFirstResponder(tab.webView))
        server.frontTab = { tab }

        let agent = "Claude"
        let off = await server.call("current_site", arguments: [:], agent: agent, connection: 1)
        XCTAssertTrue(off.isError, "nothing works while agent access is off")
        server.isEnabled = true
        let early = await server.call("list_logins", arguments: [:], agent: agent, connection: 1)
        XCTAssertTrue(early.isError, "no grant yet")
        _ = try await tab.webView.callAsyncJavaScript("document.querySelector('input[type=password]').focus()", arguments: [:], in: nil, contentWorld: .page)
        try await eventually("password focus", scaleForWebKit: true) { tab.passwordForms.focus?.kind == .password }
        let site = await server.call("current_site", arguments: [:], agent: agent, connection: 1)
        XCTAssertTrue(site.text.contains("a login field"), site.text)
        XCTAssertTrue(site.text.contains("request_sign_in_access"), site.text)

        presence.approves = false
        let denied = await server.call("request_sign_in_access", arguments: ["minutes": 30], agent: agent, connection: 1)
        XCTAssertTrue(denied.isError)
        presence.approves = true
        let again = await server.call("request_sign_in_access", arguments: ["minutes": 30], agent: agent, connection: 1)
        XCTAssertTrue(again.isError, "no new prompt right after the person said no")
        let renamed = await server.call("request_sign_in_access", arguments: ["minutes": 30], agent: "Claude 2", connection: 1)
        XCTAssertTrue(renamed.isError, "the pause covers every agent, since names are self-chosen")
        XCTAssertEqual(presence.requests.count, 1)
        server.asking.quietUntil = .distantPast
        let allowed = await server.call("request_sign_in_access", arguments: ["minutes": 30], agent: agent, connection: 1)
        XCTAssertFalse(allowed.isError, allowed.text)
        XCTAssertEqual(presence.requests.last, "let “Claude” sign in on 127.0.0.1 for 30 minutes")
        XCTAssertEqual(passwords.agentGrants.map(\.agent), ["Claude"])

        let other = await server.call("list_logins", arguments: [:], agent: "Another agent", connection: 1)
        XCTAssertTrue(other.isError, "a grant is for one agent")
        let namesake = await server.call("list_logins", arguments: [:], agent: agent, connection: 2)
        XCTAssertTrue(namesake.isError, "another program can take the name, but not the permission")
        let namesakeSite = await server.call("current_site", arguments: [:], agent: agent, connection: 2)
        XCTAssertTrue(namesakeSite.text.contains("request_sign_in_access"), namesakeSite.text)
        let list = await server.call("list_logins", arguments: [:], agent: agent, connection: 1)
        XCTAssertTrue(list.text.contains(entry.id.uuidString), list.text)
        XCTAssertTrue(list.text.contains("agent-user"))
        XCTAssertFalse(list.text.contains("agent-s3cret"))

        let filled = await server.call("fill_login", arguments: ["id": entry.id.uuidString], agent: agent, connection: 1)
        XCTAssertFalse(filled.isError, filled.text)
        XCTAssertFalse(filled.text.contains("agent-s3cret"))
        let values = try await tab.webView.callAsyncJavaScript("return [...document.querySelectorAll('input')].map(i => i.value).join('|')",
                                                               arguments: [:], in: nil, contentWorld: .page) as? String
        XCTAssertEqual(values, "agent-user|agent-s3cret")
        let noCode = await server.call("fill_verification_code", arguments: ["id": entry.id.uuidString], agent: agent, connection: 1)
        XCTAssertTrue(noCode.isError)

        XCTAssertEqual(Array(passwords.agentLog.map(\.action).prefix(2)), [.granted, .filled])
        XCTAssertEqual(passwords.agentLog[1].item, entry.title)

        server.ended(1)
        XCTAssertTrue(passwords.agentGrants.isEmpty, "disconnecting ends the permission")
        let returned = await server.call("list_logins", arguments: [:], agent: agent, connection: 3)
        XCTAssertTrue(returned.isError, "a new connection asks again")

        _ = await server.call("request_sign_in_access", arguments: [:], agent: agent, connection: 3)
        XCTAssertEqual(passwords.agentGrants.count, 1)
        _ = await server.respond(to: #"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"Raw Reader"}}}"#, connection: 4)
        _ = await server.respond(to: #"{"id":2,"method":"tools/call","params":{"name":"request_sign_in_access"}}"#, connection: 4)
        XCTAssertTrue(presence.requests.last?.contains("Raw Reader (not confirmed)") == true)
        XCTAssertEqual(passwords.agentLog.last?.agent, "Raw Reader (not confirmed)")
        server.isEnabled = false
        XCTAssertTrue(passwords.agentGrants.isEmpty, "turning agent access off ends every grant")
    }

    func testSocketOnlyReplacesAStaleSocket() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("s-\(UUID().uuidString.prefix(8)).sock")
        defer { try? FileManager.default.removeItem(at: url) }
        func listener() -> AgentSocket {
            AgentSocket(path: url.path, handle: { _, _, _ in }, closed: { _ in })
        }
        let first = listener(), second = listener()
        defer { first.stop(); second.stop() }
        let original = Data("keep".utf8)
        try original.write(to: url)
        XCTAssertThrowsError(try first.start())
        first.stop()
        XCTAssertEqual(try Data(contentsOf: url), original)
        try? FileManager.default.removeItem(at: url)

        try first.start()
        XCTAssertThrowsError(try second.start())
        second.stop()
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        first.stop()

        // A quit without stop leaves a socket node with no listener.
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return XCTFail("socket") }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard url.path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { close(fd); return XCTFail("path") }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(url.path.utf8)) }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        close(fd)
        XCTAssertEqual(bound, 0)
        try second.start()
        XCTAssertEqual(unlink(url.path), 0)
        try original.write(to: url)
        second.stop()
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    func testConcurrentPartialFramesMalformedInputAndStop() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("s-\(UUID().uuidString.prefix(8)).sock").path
        let ended = Mutex<[Int]>([])
        var frames: [String] = [], cancelled = false
        let server = AgentSocket(path: path, handle: { message, reply, _ in
            guard case .mcp(let text, _) = message else { return XCTFail("Unexpected command") }
            frames.append(text)
            if text == "wait" {
                do { try await Task.sleep(for: .seconds(60)) } catch { cancelled = true }
            }
            reply("ok")
        }, closed: { id in ended.withLock { $0.append(id) } })
        try server.start()
        var clients: [Int32] = []
        defer { server.stop(); for fd in clients { close(fd) } }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        for _ in 0..<12 {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { return XCTFail("socket") }
            clients.append(fd)
            var yes: Int32 = 1
            XCTAssertEqual(setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size)), 0)
            let result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            guard result == 0 else { return XCTFail("Client \(clients.count) failed to connect (errno \(errno))") }
            XCTAssertEqual(write(fd, "w", 1), 1)
        }
        XCTAssertEqual(write(clients[0], "ait\n", 4), 4)
        var bad: [UInt8] = [0xff, 10]
        XCTAssertEqual(write(clients[1], &bad, 2), 2)
        let large = Data(repeating: 65, count: AgentSocket.messageLimit)
        try await Task.detached { [fd = clients[2]] in
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            try file.write(contentsOf: large)
        }.value
        try await eventually("both invalid peers disconnected") { ended.withLock { $0.count } == 2 }
        XCTAssertEqual(write(clients[3], "ork\n", 4), 4)
        try await eventually("valid clients remain usable") { frames.sorted() == ["wait", "work"] }
        close(clients.removeLast())
        try await eventually("peer closed mid-frame") { ended.withLock { $0.count } == 3 }
        server.stop()
        try await eventually("stop cancels the request") { cancelled }
        let closed = ended.withLock { $0 }
        XCTAssertEqual(closed.count, 12)
        XCTAssertEqual(Set(closed).count, 12)
        XCTAssertEqual(frames.count, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }

    func testTheSocketSpeaksNewlineDelimitedJSON() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("s-\(UUID().uuidString.prefix(8)).sock").path
        let server = try await makeServer(socketPath: path)
        server.isEnabled = true
        defer { server.isEnabled = false }
        XCTAssertNil(server.failure)
        var info = stat()
        XCTAssertEqual(stat(path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600, "only this user can connect")

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            let bytes = Array(path.utf8)
            buffer.copyBytes(from: bytes)
            buffer[bytes.count] = 0
        }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        XCTAssertEqual(connected, 0)
        let request = Array(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#.utf8) + [0x0A]
        XCTAssertEqual(request.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }, request.count)

        let reply = try await Task.detached { () -> String in
            var data = [UInt8]()
            var byte: UInt8 = 0
            while read(fd, &byte, 1) == 1, byte != 0x0A { data.append(byte) }
            return String(decoding: data, as: UTF8.self)
        }.value
        XCTAssertEqual(reply, #"{"id":1,"jsonrpc":"2.0","result":{}}"#)

        // An agent that asks for a lot and reads nothing holds nobody up, and gets it all once it reads.
        let asks = 400, one = #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"# + "\n"
        for _ in 0..<asks { XCTAssertEqual(one.utf8CString.dropLast().withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }, one.utf8.count) }
        try await Task.sleep(for: .milliseconds(300))
        let replies = try await Task.detached { () -> Int in
            var count = 0, chunk = [UInt8](repeating: 0, count: 65_536)
            while count < asks { let size = read(fd, &chunk, chunk.count); guard size > 0 else { break }; count += chunk.prefix(size).count { $0 == 0x0A } }
            return count
        }.value
        XCTAssertEqual(replies, asks)
        for _ in 0..<asks { _ = one.utf8CString.dropLast().withUnsafeBytes { write(fd, $0.baseAddress, $0.count) } }
        try await Task.sleep(for: .milliseconds(300))
        let start = ContinuousClock.now
        server.isEnabled = false
        XCTAssertLessThan(ContinuousClock.now - start, .milliseconds(500), "turning it off doesn't wait for an agent that isn't reading")
    }
}
