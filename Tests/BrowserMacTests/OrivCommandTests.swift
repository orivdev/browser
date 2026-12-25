import Darwin
import Foundation
import XCTest
@testable import PersonalBrowser

@MainActor final class OrivCommandTests: XCTestCase {
    func testCommandsOnlyMapToReadingTools() throws {
        XCTAssertEqual(Set(Options.tools.values).subtracting(["status"]), AgentPages.toolNames)
        XCTAssertEqual(try Options(["open", "example.com", "--tab", "2"]).page, PageCommand(tool: "open_page", tab: 2, url: "example.com"))
        XCTAssertEqual(try Options(["read", "--part", "2"]).page, PageCommand(tool: "read_page", part: 2))
        XCTAssertEqual(try Options(["--json", "follow", "1"]).page, PageCommand(tool: "follow_link", link: 1))
        XCTAssertEqual(try Options(["find", "--", "--json"]).page?.text, "--json")
        XCTAssertEqual(try Options(["wait", "3", "--seconds", "30", "--text", "a b"]).page,
                       PageCommand(tool: "wait_for_page", tab: 3, text: "a b", seconds: 30))
        let picture = try Options(["picture", "--near", "6", "--output", "out.jpg", "--json"])
        XCTAssertEqual(picture.page?.near, 6)
        XCTAssertEqual(picture.path, "out.jpg")
        XCTAssertTrue(picture.json)
        for args in [["close"], ["read", "0"], ["wait", "--seconds", "31"], ["open", "a", "--new", "--tab", "1"],
                     ["mcp", "--json"], ["skill", "delete"], ["fill_login"], ["status", "1"], ["read", "--part"], ["tabs", "--to", "dir"]] {
            XCTAssertThrowsError(try Options(args)) { XCTAssertEqual(($0 as? CommandProblem)?.code, .usage) }
        }
        XCTAssertThrowsError(try Options(["read", "--part"])) {
            XCTAssertEqual(($0 as? CommandProblem)?.message, "Give a value after --part.\nUsage: oriv read [N] [--part P]")
        }
        XCTAssertEqual([CommandExit.ok, .usage, .unavailable, .denied, .failed, .waiting].map(\.rawValue), [0, 1, 2, 3, 4, 5])
    }

    func testTabSelectionWaitAndLocalCommands() throws {
        XCTAssertEqual(try Options(["open", "example.test", "--new"]).page,
                       PageCommand(tool: "open_page", newTab: true, url: "example.test"))
        XCTAssertEqual(try Options(["tabs"]).page, PageCommand(tool: "list_pages"))
        XCTAssertEqual(try Options(["close", "3"]).page, PageCommand(tool: "close_page", tab: 3))
        XCTAssertEqual(try Options(["front"]).page, PageCommand(tool: "ask_to_read_front_tab"))
        XCTAssertEqual(try Options(["status"]).page, PageCommand(tool: "status"))
        XCTAssertEqual(try Options(["wait", "--seconds", "1"]).page, PageCommand(tool: "wait_for_page", seconds: 1))
        XCTAssertThrowsError(try Options(["wait", "--seconds", "0"]))
        XCTAssertEqual(try Options(["install", "--to", "bin"]).path, "bin")
        XCTAssertTrue(try Options(["help", "read"]).help.hasPrefix("oriv read [N] [--part P]"))
        for args in [["help"], ["--version"], ["install"], ["skill"], ["skill", "install"], ["mcp"]] {
            XCTAssertNil(try Options(args).page)
        }
    }

    func testPictureReplacesAnExistingRegularFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = folder.appendingPathComponent("picture.jpg")
        let old = Data("previous image".utf8), replacement = Data("new image".utf8)
        try old.write(to: target)
        let reader = try FileHandle(forReadingFrom: target)
        defer { try? reader.close() }
        XCTAssertEqual(try CommandFiles.picture(replacement, output: target.path), target.path)
        XCTAssertEqual(try Data(contentsOf: target), replacement)
        XCTAssertEqual(try reader.readToEnd(), old)
    }

    func testTerminalControlsAndBidiAreRemoved() {
        XCTAssertEqual(terminalText("\u{1b}[1;32mgreen\u{1b}[0m\u{1b}]0;title\u{7}"), "green")
        XCTAssertEqual(terminalText("a\u{1b}\u{0}\u{7}\r\u{7f}\u{9b}\u{202e}\u{2069}b\t\n東京"), "ab\t\n東京")
    }

    func testOnlyTheFirstFrameFromTheHelperCanNameAnyone() throws {
        let process = try XCTUnwrap(AgentCaller.Process.lookup(getpid())).process
        let other = AgentCaller.Process(pid: process.pid, start: process.start + 1)
        XCTAssertNotEqual(process, other)
        XCTAssertTrue(other.hasExited)
        let caller = AgentCaller(process: process, name: "Example")
        XCTAssertFalse(AgentServer.identity(caller).isVerified)
        var signed = caller
        signed.identifier = "example.reader"
        signed.validSignature = true
        signed.signer = "Example"
        XCTAssertEqual(AgentServer.identity(signed), AgentIdentity(name: "Example", detail: "Signed by Example.", isVerified: true, recipient: .program, signInSigner: "Example"))
        let line = String(decoding: try AgentHello(caller: caller, command: nil).line().dropLast(), as: UTF8.self)
        var raw = AgentSocket.Handshake()
        XCTAssertThrowsError(try raw.receive(line, verified: false))
        var late = AgentSocket.Handshake()
        _ = try late.receive("{}", verified: true)
        XCTAssertThrowsError(try late.receive(line, verified: true))
        var bridge = AgentSocket.Handshake()
        XCTAssertNil(try bridge.receive(line, verified: true))
        guard case .mcp(_, let seen) = try bridge.receive(#"{"method":"initialize","caller":"Fake"}"#, verified: true) else {
            return XCTFail("Expected an MCP frame")
        }
        XCTAssertEqual(seen, caller)
        XCTAssertThrowsError(try bridge.receive(line, verified: true))
        var command = AgentSocket.Handshake()
        let request = try AgentHello(caller: caller, command: PageCommand(tool: "list_pages")).line()
        _ = try command.receive(String(decoding: request.dropLast(), as: UTF8.self), verified: true)
        XCTAssertThrowsError(try command.receive("{}", verified: true))
    }

    func testFilesStayPrivateAndInstallNeverOverwrites() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }
        let helper = home.appendingPathComponent("helper"), original = Data("mine".utf8)
        try original.write(to: helper)
        let link = home.appendingPathComponent(".local/bin/oriv")
        func install() throws -> String { try CommandFiles.install(helper: helper, home: home, to: nil, path: "/bin") }
        XCTAssertTrue(try install().contains("PATH"))
        XCTAssertNoThrow(try install())
        try fm.removeItem(at: link)
        try original.write(to: link)
        XCTAssertThrowsError(try install())
        XCTAssertEqual(try Data(contentsOf: link), original)
        try fm.removeItem(at: link)
        try fm.createSymbolicLink(at: link, withDestinationURL: home.appendingPathComponent("missing"))
        XCTAssertThrowsError(try install())
        XCTAssertThrowsError(try CommandFiles.picture(original, output: link.path))
        XCTAssertFalse(fm.fileExists(atPath: home.appendingPathComponent("missing").path))
        let picture = try CommandFiles.picture(original, output: nil, temporary: home)
        var info = stat()
        XCTAssertEqual(lstat(picture, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
        try CommandFiles.installSkill(home: home)
        try CommandFiles.installSkill(home: home)
        for root in [".agents", ".claude"] {
            let file = home.appendingPathComponent(root + "/skills/oriv/SKILL.md")
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), CommandFiles.skill)
            try original.write(to: file)
            XCTAssertThrowsError(try CommandFiles.installSkill(home: home))
            XCTAssertEqual(try Data(contentsOf: file), original)
            try Data(CommandFiles.skill.utf8).write(to: file)
        }
    }

    func testProcessEndsWhenAChildExits() throws {
        let child = Process(), input = Pipe()
        child.executableURL = URL(fileURLWithPath: "/bin/cat")
        child.standardInput = input
        child.standardOutput = FileHandle.nullDevice
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        let pid = child.processIdentifier
        let caller = try XCTUnwrap(AgentCaller.Process.lookup(pid)).process
        XCTAssertFalse(caller.hasExited)
        try input.fileHandleForWriting.close()
        child.waitUntilExit()
        XCTAssertTrue(caller.hasExited)
        XCTAssertNil(AgentCaller.Process.lookup(pid))
        XCTAssertEqual(errno, ESRCH)
    }

    func testTerminalAndAgentProcessTrees() throws {
        typealias Node = AgentCaller.Ancestor
        func node(_ pid: pid_t, _ parent: pid_t, _ name: String, apple: Bool = false, app: Bool = false) -> Node {
            let caller = AgentCaller(process: .init(pid: pid, start: UInt64(pid)), name: name,
                                     identifier: apple ? "com.apple." + name : nil, validSignature: apple, signer: apple ? "Apple" : nil)
            return Node(parent: parent, program: caller, app: app, apple: apple)
        }
        func select(_ tree: [pid_t: Node], _ parent: pid_t, session: pid_t) throws -> AgentCaller {
            try XCTUnwrap(AgentCaller.select(parent: parent, session: session) { tree[$0] })
        }
        var tree: [pid_t: Node] = [2: node(2, 1, "Terminal", app: true), 3: Node(parent: 2), 4: node(4, 3, "zsh", apple: true),
                    5: node(5, 4, "bash", apple: true), 6: Node(parent: 2), 7: node(7, 6, "zsh", apple: true)]
        let first = try select(tree, 4, session: 3)
        XCTAssertEqual(first.process.pid, 4)
        XCTAssertEqual(first.terminal, "Terminal")
        XCTAssertTrue(first.isSession)
        XCTAssertEqual(try select(tree, 5, session: 3), first)
        XCTAssertNotEqual(try select(tree, 7, session: 6), first)
        let session = AgentServer.identity(first)
        XCTAssertEqual(session.name, "Terminal session")
        XCTAssertEqual(session.detail, "Commands typed in a Terminal window.")

        tree[2] = node(2, 1, "iTermServer")
        let iterm = try select(tree, 4, session: 3)
        XCTAssertTrue(iterm.isSession)
        XCTAssertEqual(iterm.terminal, "iTermServer")
        tree[2] = node(2, 1, "Terminal", app: true)
        tree[3] = node(3, 2, "Code Helper", app: true)
        let code = try select(tree, 4, session: 4)
        XCTAssertTrue(code.isSession)
        XCTAssertEqual(code.terminal, "Code Helper")
        tree[3] = node(3, 1, "tmux")
        let tmux = try select(tree, 4, session: 4)
        XCTAssertTrue(tmux.isSession)
        XCTAssertEqual(tmux.terminal, "tmux")

        tree[3] = Node(parent: 2)
        tree[8] = node(8, 4, "codex")
        tree[9] = node(9, 8, "zsh", apple: true)
        tree[10] = node(10, 8, "zsh", apple: true)
        let codex = try select(tree, 9, session: 9)
        XCTAssertEqual(codex.process.pid, 8)
        XCTAssertFalse(codex.isSession)
        XCTAssertEqual(codex.terminal, "Terminal")
        XCTAssertEqual(try select(tree, 10, session: 10), codex)
        tree[8] = node(8, 4, "claude")
        XCTAssertEqual(try select(tree, 9, session: 4).name, "claude")
        tree[9] = node(9, 8, "zsh")
        let fake = try select(tree, 9, session: 9)
        XCTAssertEqual(fake.process.pid, 9)
        XCTAssertFalse(fake.isSession)
        XCTAssertFalse(AgentServer.identity(fake).isVerified)
    }

    func testSignInIdentifiesTheSignerOfOtherVerifiedPrograms() {
        let process = AgentCaller.Process(pid: 2, start: 42)
        var tool = AgentCaller(process: process, name: "Tool", identifier: "codex", validSignature: true, signer: "Example Inc.")
        let name = AgentServer.identity(tool, claimed: "Codex", mcp: true).signInName
        XCTAssertEqual(name, "Tool (signed by Example Inc.)")
        tool.terminal = "Terminal"
        XCTAssertEqual(AgentServer.identity(tool, claimed: "Another name", mcp: true).signInName, name)
        tool.signer = "OpenAI OpCo, LLC"
        XCTAssertEqual(AgentServer.identity(tool).signInName, "Codex")
        tool.isSession = true
        XCTAssertEqual(AgentServer.identity(tool).signInName, "Terminal session")
        let long = String(repeating: "x", count: 100)
        let other = AgentCaller(process: process, name: long, identifier: "tool", validSignature: true, signer: long)
        let label = AgentServer.identity(other).signInName
        XCTAssertLessThanOrEqual(label.count, 64)
        XCTAssertTrue(label.contains("(signed by x"))
    }

    func testConfirmedAndClaimedNames() throws {
        let process = AgentCaller.Process(pid: 2, start: 42)
        var program = AgentCaller(process: process, name: "claude", identifier: "com.anthropic.claude-code",
                                  validSignature: true, signer: "Anthropic PBC", terminal: "Terminal")
        let claude = AgentServer.identity(program, claimed: "Impostor", mcp: true)
        XCTAssertEqual(claude.name, "Claude Code")
        XCTAssertEqual(claude.detail, "Signed by Anthropic PBC, running in Terminal.")
        XCTAssertEqual(claude.signInName, "Claude Code")
        program.identifier = "codex"
        program.signer = "OpenAI OpCo, LLC"
        XCTAssertEqual(AgentServer.identity(program).name, "Codex")
        program.signer = "Example"
        XCTAssertEqual(AgentServer.identity(program).name, "claude")
        let node = AgentCaller(process: process, name: "node", validSignature: true)
        let script = AgentServer.identity(node, claimed: "Example Reader", mcp: true)
        XCTAssertEqual(script.name, "Example Reader")
        XCTAssertFalse(script.isVerified)
        XCTAssertEqual(script.detail, "Oriv can’t confirm this name. It was started by node.")
        XCTAssertEqual(script.signInName, "Example Reader (not confirmed)")
        XCTAssertEqual(AgentServer.identity(node).name, "node")
        XCTAssertEqual(AgentServer.identity(nil, claimed: "Reader", mcp: true).signInName, "Reader (not confirmed)")
    }

    func testInstallUpdatesOnlyAnOrivLinkAndAnUneditedSkill() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }
        let link = home.appendingPathComponent("oriv")
        let helper = home.appendingPathComponent("Oriv.app/Contents/Helpers/oriv")
        func install(_ source: URL) throws {
            _ = try CommandFiles.install(helper: source, home: home, to: home.path, path: home.path)
        }
        for path in ["/Volumes/Oriv/Oriv.app/Contents/Helpers/oriv", "/tmp/AppTranslocation/Oriv.app/Contents/Helpers/oriv"] {
            XCTAssertThrowsError(try install(URL(fileURLWithPath: path))) {
                XCTAssertEqual(($0 as? CommandProblem)?.message, "Move Oriv to Applications first.")
            }
        }
        try fm.createSymbolicLink(at: link, withDestinationURL: home.appendingPathComponent("Oriv-Old.app/Contents/Helpers/oriv"))
        try install(helper)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: link.path), helper.path)
        try fm.removeItem(at: link)
        try fm.createSymbolicLink(at: link, withDestinationURL: home.appendingPathComponent("Else.app/Contents/Helpers/oriv"))
        XCTAssertThrowsError(try install(helper))

        try CommandFiles.installSkill(home: home)
        let skill = home.appendingPathComponent(".agents/skills/oriv/SKILL.md")
        let old = CommandFiles.markedSkill("An older guide.\n")
        try Data(old.utf8).write(to: skill)
        try CommandFiles.installSkill(home: home)
        XCTAssertEqual(try String(contentsOf: skill, encoding: .utf8), CommandFiles.skill)
        let edited = "My changes\n" + old
        try Data(edited.utf8).write(to: skill)
        XCTAssertThrowsError(try CommandFiles.installSkill(home: home))
        XCTAssertEqual(try String(contentsOf: skill, encoding: .utf8), edited)
    }
}
