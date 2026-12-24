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
        XCTAssertEqual([CommandExit.ok, .usage, .unavailable, .denied, .failed, .waiting].map(\.rawValue), [0, 1, 2, 3, 4, 5])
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
        XCTAssertTrue(AgentServer.label(caller).contains("unverified"))
        var signed = caller
        signed.identifier = "example.reader"
        signed.validSignature = true
        signed.signer = "Example"
        XCTAssertEqual(AgentServer.label(signed), "example.reader, signed by Example")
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
}
