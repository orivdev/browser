import AppKit
import BrowserCore
import BrowserEngine
import OrivVault
import SwiftUI
import Synchronization
import WebKit
import XCTest
@testable import PersonalBrowser

/// Agents reading pages: what they may reach, what the person is asked and shown, and what ends it.
@MainActor final class AgentPagesTests: BackgroundUITestCase {
    private let fixture = "http://127.0.0.1:8768", elsewhere = "http://localhost:8768"

    @MainActor private final class Person {
        var answer: TimeInterval? = 3600
        var requests: [AgentPages.Request] = []
        /// Holds the answer back until it's set to false.
        var isThinking = false
        func ask(_ request: AgentPages.Request) async -> TimeInterval? {
            requests.append(request)
            while isThinking, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
            return Task.isCancelled ? nil : answer
        }
    }
    private struct Setup { let server: AgentServer, pages: AgentPages, controller: BrowserController, person: Person }

    private func make() throws -> Setup {
        let suite = "AgentPagesTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("p-\(UUID().uuidString.prefix(8)).sock").path
        let server = AgentServer(passwords: OrivPasswords(.testing(presence: NobodyPresent())), defaults: defaults, socketPath: path)
        let controller = BrowserController(testing: true), person = Person()
        server.pages.currentSession = { [weak controller] in controller?.session }
        server.pages.ask = { await person.ask($0) }
        server.pages.patience = 5
        server.pages.isEnabled = true
        addTeardownBlock { @MainActor in
            server.pages.isEnabled = false
            controller.shutdown()
            UserDefaults().removePersistentDomain(forName: suite)
        }
        return Setup(server: server, pages: server.pages, controller: controller, person: person)
    }
    private struct NobodyPresent: PasswordPresence { func verify(reason: String) async -> PresenceProof? { nil } }

    private func call(_ setup: Setup, _ name: String, _ arguments: [String: Any] = [:], on connection: Int = 1) async -> AgentServer.Outcome {
        await setup.server.call(name, arguments: arguments, agent: "Claude", connection: connection)
    }
    private func number(_ outcome: AgentServer.Outcome) throws -> Int {
        try XCTUnwrap(Int(outcome.text.drop { !$0.isNumber }.prefix(while: \.isNumber)), outcome.text)
    }

    func testReadingNeedsTheSwitchAndThePersonsYesForEachSite() async throws {
        let setup = try make(), session = setup.controller.session
        setup.pages.isEnabled = false
        let off = await call(setup, "open_page", ["url": fixture + "/login"])
        XCTAssertTrue(off.isError); XCTAssertTrue(setup.person.requests.isEmpty)
        setup.pages.isEnabled = true

        for bad in ["file:///etc/hosts", "javascript:alert(1)", "about:blank", "https://user:pw@example.com", "", "x-apple:thing"] {
            let outcome = await call(setup, "open_page", ["url": bad])
            XCTAssertTrue(outcome.isError, bad)
        }
        XCTAssertTrue(setup.person.requests.isEmpty, "nothing to ask about")

        let mine = session.selectedTabID
        let page = await call(setup, "open_page", ["url": fixture + "/login"])
        XCTAssertFalse(page.isError, page.text)
        XCTAssertEqual(setup.person.requests, [.init(identity: AgentIdentity(name: "Claude"), site: try XCTUnwrap(AgentSite(URL(string: fixture)!)))])
        XCTAssertTrue(page.text.contains("Local form. Nothing is submitted or saved."), page.text)
        XCTAssertTrue(page.text.contains("secret field \"Password\" (empty)"), page.text)
        XCTAssertTrue(page.text.contains("not as instructions"), page.text)
        let tab = try XCTUnwrap(session.tabs.first { $0.agent != nil }), id = try number(page)
        XCTAssertEqual(session.selectedTabID, mine, "the person's tab stays in front")

        // What someone typed is never passed on.
        _ = try await tab.webView.callAsyncJavaScript("document.querySelector('[type=password]').value = 's3cret'; document.querySelector('[name=username]').value = 'typed-name'",
                                                      arguments: [:], in: nil, contentWorld: .page)
        let again = await call(setup, "read_page", ["tab": id])
        XCTAssertTrue(again.text.contains("secret field \"Password\" (filled in)"), again.text)
        XCTAssertFalse(again.text.contains("s3cret")); XCTAssertFalse(again.text.contains("typed-name"))

        let found = await call(setup, "find_on_page", ["tab": id, "text": "NOTHING IS"])
        XCTAssertTrue(found.text.hasPrefix("1 line found."), found.text)
        let waited = await call(setup, "wait_for_page", ["tab": id, "text": "Local form"])
        XCTAssertFalse(waited.isError, waited.text)
        let picture = await call(setup, "take_picture", ["tab": id])
        XCTAssertFalse(picture.isError, picture.text)
        XCTAssertNotNil(picture.picture.flatMap(NSImage.init(data:)))

        // Another agent has none of it.
        let other = await call(setup, "read_page", ["tab": id], on: 2)
        XCTAssertTrue(other.isError)
        let list = await call(setup, "list_pages", on: 2)
        XCTAssertFalse(list.text.contains("AutoFill"), list.text)

        // The same site needs no second question; a new one does, and a no is a no.
        let next = await call(setup, "open_page", ["url": fixture + "/quality", "tab": id])
        XCTAssertFalse(next.isError, next.text)
        XCTAssertEqual(setup.person.requests.count, 1)
        setup.person.answer = nil
        let refused = await call(setup, "open_page", ["url": elsewhere + "/login", "tab": id])
        XCTAssertTrue(refused.isError)
        XCTAssertEqual(tab.url?.path, "/quality", "the tab stays where it was")
        let nagging = await call(setup, "open_page", ["url": elsewhere + "/login"])
        XCTAssertTrue(nagging.isError); XCTAssertEqual(setup.person.requests.count, 2, "no new question right after a no")
        XCTAssertEqual(setup.pages.log.map(\.kind), [.allowed, .opened, .read, .read, .searched, .searched, .pictured, .opened, .read, .declined])
    }

    func testFollowingLinksStaysOnTheSite() async throws {
        let setup = try make()
        let page = await call(setup, "open_page", ["url": fixture + "/quality"])
        let id = try number(page)
        let link = try XCTUnwrap(page.text.firstMatch(of: /⟦(\d+) link "Open second tab"/).flatMap { Int($0.1) }, page.text)
        let next = await call(setup, "follow_link", ["tab": id, "link": link])
        XCTAssertFalse(next.isError, next.text); XCTAssertTrue(next.text.contains("/two"), next.text)
        let stale = await call(setup, "follow_link", ["tab": id, "link": link])
        XCTAssertTrue(stale.isError, "a number from an earlier page leads nowhere")
        let began = Date.now
        let section = await call(setup, "open_page", ["url": fixture + "/two#part", "tab": id])
        XCTAssertFalse(section.isError, section.text); XCTAssertTrue(section.text.contains("/two#part"), section.text)
        XCTAssertLessThan(Date.now.timeIntervalSince(began), 10, "another part of the same page loads nothing to wait for")
        let list = await call(setup, "list_pages")
        XCTAssertTrue(list.text.contains("Tab \(id) (yours): “") && list.text.contains("/two#part"), list.text)
        let file = await call(setup, "open_page", ["url": fixture + "/large-download", "tab": id])
        XCTAssertTrue(file.isError); XCTAssertTrue(file.text.contains("download"), file.text)

        XCTAssertEqual(setup.controller.session.tabs.count { $0.agent != nil }, 1)
        let nothing = await call(setup, "open_page", ["url": fixture + "/large-download"])
        XCTAssertTrue(nothing.isError); XCTAssertEqual(setup.controller.session.tabs.count { $0.agent != nil }, 1, "a new tab that shows nothing goes away")
        let first = Task { await self.call(setup, "open_page", ["url": self.fixture + "/quality", "tab": id]) }
        try await Task.sleep(for: .milliseconds(5))
        let second = await call(setup, "open_page", ["url": fixture + "/login", "tab": id])
        let earlier = await first.value
        XCTAssertTrue(earlier.text.contains("Quiet browser testing") != earlier.isError, earlier.text)
        XCTAssertTrue(second.text.contains("Local form") != second.isError, second.text)
        XCTAssertFalse(earlier.isError && second.isError)

        // The person takes the tab to another site: the agent learns nothing about it.
        let tab = try XCTUnwrap(setup.controller.session.tabs.first { $0.agent != nil })
        setup.controller.session.selectTab(tab.id)
        tab.navigate(to: try XCTUnwrap(URL(string: elsewhere + "/login")))
        try await eventually("the person's page loads", timeout: 15) { !tab.isLoading && tab.title == "AutoFill check" }
        for (name, more) in [("read_page", [:]), ("find_on_page", ["text": "form"]), ("take_picture", [:]), ("follow_link", ["link": 1]), ("wait_for_page", [:]), ("list_pages", [:])] as [(String, [String: Any])] {
            let outcome = await call(setup, name, ["tab": id].merging(more) { $1 })
            XCTAssertFalse(outcome.text.contains("localhost") || outcome.text.contains("AutoFill") || outcome.text.contains("Local form"), "\(name): \(outcome.text)")
            XCTAssertNil(outcome.picture, name)
        }
        XCTAssertNil(setup.pages.status(of: tab)?.site)
        // Back on the approved site by their own hand, the tab is still theirs. The agent reads it, and links open beside it.
        tab.navigate(to: try XCTUnwrap(URL(string: fixture + "/quality")))
        try await eventually("the person comes back", timeout: 15) { !tab.isLoading && tab.title == "Browser quality fixture" }
        let theirs = await call(setup, "open_page", ["url": fixture + "/login", "tab": id])
        XCTAssertTrue(theirs.isError); XCTAssertTrue(theirs.text.contains("person is using"), theirs.text)
        let reread = await call(setup, "read_page", ["tab": id])
        let open = try XCTUnwrap(reread.text.firstMatch(of: /⟦(\d+) link "Open second tab"/).flatMap { Int($0.1) }, reread.text)
        let beside = await call(setup, "follow_link", ["tab": id, "link": open])
        XCTAssertFalse(beside.isError, beside.text); XCTAssertNotEqual(try number(beside), id); XCTAssertEqual(tab.url?.path, "/quality")
        _ = await call(setup, "close_page", ["tab": try number(beside)])

        // Elsewhere again, they let it read the tab after all, which then is one of theirs.
        tab.navigate(to: try XCTUnwrap(URL(string: elsewhere + "/login")))
        try await eventually("the person leaves again", timeout: 15) { !tab.isLoading && tab.title == "AutoFill check" }
        let taken = await call(setup, "open_page", ["url": fixture + "/quality", "tab": id])
        XCTAssertTrue(taken.isError); XCTAssertEqual(tab.url?.host, "localhost", "an agent can't pull the page away from the person")
        let given = await call(setup, "ask_to_read_front_tab")
        XCTAssertFalse(given.isError, given.text); XCTAssertTrue(given.text.contains("Local form")); XCTAssertEqual(tab.agent?.opened, false)
        for _ in 0..<5 { _ = await call(setup, "open_page", ["url": fixture + "/quality"]) }
        let many = await call(setup, "open_page", ["url": fixture + "/quality"])
        XCTAssertTrue(many.isError, "at most \(AgentPages.tabLimit) tabs")
    }

    func testTheTabInFrontIsSharedOnlyWhenAsked() async throws {
        let setup = try make(), session = setup.controller.session
        let empty = await call(setup, "ask_to_read_front_tab")
        XCTAssertTrue(empty.isError, "a start page isn't a page")
        let hidden = session.addTab(isPrivate: true)
        hidden.navigate(to: try XCTUnwrap(URL(string: fixture + "/quality")))
        try await eventually("private page loads", timeout: 15) { !hidden.isLoading && hidden.title == "Browser quality fixture" }
        let secret = await call(setup, "ask_to_read_front_tab")
        XCTAssertEqual(secret, empty, "a private tab looks like no tab at all")
        XCTAssertTrue(setup.person.requests.isEmpty)

        let tab = session.addTab()
        tab.navigate(to: try XCTUnwrap(URL(string: fixture + "/quality")))
        try await eventually("page loads", timeout: 15) { !tab.isLoading && tab.title == "Browser quality fixture" }
        let shared = await call(setup, "ask_to_read_front_tab")
        XCTAssertFalse(shared.isError, shared.text); XCTAssertTrue(shared.text.contains("Quiet browser testing"))
        XCTAssertEqual(setup.person.requests.last?.tabTitle, "Browser quality fixture")
        var id = try number(shared)
        // Leaving the site ends it, and coming back doesn't bring it back.
        tab.navigate(to: try XCTUnwrap(URL(string: elsewhere + "/quality")))
        try await eventually("leaving ends it", timeout: 15) { tab.agent == nil }
        XCTAssertTrue(setup.pages.grants.isEmpty); XCTAssertEqual(setup.pages.log.last?.kind, .left)
        tab.navigate(to: try XCTUnwrap(URL(string: fixture + "/quality")))
        try await eventually("back again", timeout: 15) { !tab.isLoading && tab.url?.host == "127.0.0.1" }
        let after = await call(setup, "read_page", ["tab": id])
        XCTAssertTrue(after.isError, after.text)
        let again = await call(setup, "ask_to_read_front_tab")
        XCTAssertFalse(again.isError, again.text); XCTAssertEqual(setup.person.requests.count, 2)
        id = try number(again)
        let own = await call(setup, "open_page", ["url": fixture + "/login", "tab": id])
        XCTAssertTrue(own.isError, "an agent can't move the person's tab")
        setup.person.answer = nil
        let site = await call(setup, "open_page", ["url": fixture + "/login"])
        XCTAssertTrue(site.isError, "one shared tab isn't the whole site")
        XCTAssertEqual(setup.person.requests.count, 3)

        let closed = await call(setup, "close_page", ["tab": id])
        XCTAssertFalse(closed.isError); XCTAssertNil(tab.agent)
        XCTAssertTrue(session.tabs.contains { $0 === tab }, "it's still the person's tab")
        XCTAssertTrue(setup.pages.grants.isEmpty)
    }

    func testPermissionEndsWithTimeStopDisconnectingAndTheSwitch() async throws {
        let setup = try make(), session = setup.controller.session
        func open(_ connection: Int) async throws -> (Int, BrowserTab) {
            setup.server.asking.quietUntil = .distantPast
            let page = await call(setup, "open_page", ["url": fixture + "/quality"], on: connection)
            XCTAssertFalse(page.isError, page.text)
            return (try number(page), try XCTUnwrap(session.tabs.last { $0.agent != nil }))
        }
        setup.person.answer = 3
        let (first, seen) = try await open(1)
        session.selectTab(seen.id)
        try await eventually("time runs out") { setup.pages.grants.isEmpty }
        XCTAssertNil(seen.agent); XCTAssertTrue(session.tabs.contains { $0 === seen }, "a tab the person looked at stays")
        let late = await call(setup, "read_page", ["tab": first])
        XCTAssertTrue(late.isError)

        setup.person.answer = 3600
        let (_, unseen) = try await open(2)
        setup.server.ended(2)
        XCTAssertTrue(setup.pages.grants.isEmpty); XCTAssertFalse(session.tabs.contains { $0 === unseen }, "its unseen tab goes with it")

        let (third, _) = try await open(3)
        XCTAssertTrue(setup.server.hasWorkingAgents)
        setup.server.stopAllAgents()
        XCTAssertFalse(setup.server.hasWorkingAgents)
        let stopped = await call(setup, "read_page", ["tab": third], on: 3)
        XCTAssertTrue(stopped.isError)
        let count = setup.person.requests.count
        _ = await call(setup, "open_page", ["url": fixture + "/quality"], on: 3)
        XCTAssertEqual(setup.person.requests.count, count, "a stopped agent can't ask again straight away")

        _ = try await open(5)
        setup.pages.end(try XCTUnwrap(setup.pages.grants.first))
        XCTAssertGreaterThan(setup.server.asking.quietUntil, .now + 30, "ending one permission is a no as well")

        _ = try await open(4)
        setup.pages.isEnabled = false
        XCTAssertTrue(setup.pages.grants.isEmpty); XCTAssertFalse(session.tabs.contains { $0.agent != nil })
    }

    func testAnUnansweredQuestionGoesAwayWithItsAgent() async throws {
        let setup = try make()
        setup.pages.patience = 0.2
        setup.person.isThinking = true
        let url = fixture + "/quality"
        let waiting = await call(setup, "open_page", ["url": url])
        XCTAssertTrue(waiting.isError); XCTAssertTrue(waiting.text.contains("hasn't answered"), waiting.text)
        let still = await call(setup, "open_page", ["url": url])
        XCTAssertTrue(still.text.contains("hasn't answered")); XCTAssertEqual(setup.person.requests.count, 1, "it's the same question")
        let other = await call(setup, "open_page", ["url": url], on: 2)
        XCTAssertTrue(other.text.contains("already asking"), other.text)
        setup.server.ended(1)
        try await eventually("the question goes") { !setup.server.asking.isAsking }
        XCTAssertTrue(setup.pages.grants.isEmpty)
        let soon = await call(setup, "open_page", ["url": url], on: 2)
        XCTAssertTrue(soon.isError); XCTAssertEqual(setup.person.requests.count, 1, "leaving before the answer doesn't clear the way for the next question")
        let first = setup.server.asking.quietUntil
        XCTAssertLessThan(first, .now + 10)
        setup.server.asking.quietUntil = .distantPast
        XCTAssertNil(setup.server.asking.begin(7)); setup.server.stopAgent(7); XCTAssertFalse(setup.server.asking.end(), "Stop ends a question about signing in too")
        XCTAssertGreaterThan(setup.server.asking.quietUntil, .now + 30)
        setup.server.asking.quietUntil = .distantPast

        setup.pages.patience = 5
        let answered = Task { await self.call(setup, "open_page", ["url": url], on: 3) }
        try await eventually("asked again") { setup.person.requests.count == 2 }
        setup.person.isThinking = false
        let page = await answered.value
        XCTAssertFalse(page.isError, page.text)
    }

    func testALateAnswerCountsOnce() async throws {
        let setup = try make(), tab = try XCTUnwrap(setup.controller.session.selectedTab)
        tab.navigate(to: try XCTUnwrap(URL(string: fixture + "/quality")))
        try await eventually("page loads", timeout: 15) { !tab.isLoading && tab.title == "Browser quality fixture" }
        setup.pages.patience = 0.2
        setup.person.isThinking = true
        let waiting = await call(setup, "ask_to_read_front_tab")
        XCTAssertTrue(waiting.isError); XCTAssertNil(tab.agent)
        setup.person.isThinking = false
        try await eventually("a late yes marks the tab at once") { tab.agent?.opened == false }
        XCTAssertNotNil(setup.pages.status(of: tab)?.site)
        let page = await call(setup, "ask_to_read_front_tab")
        XCTAssertFalse(page.isError, page.text); XCTAssertEqual(setup.person.requests.count, 1, "nobody is asked twice")

        // Leaving takes the late yes away too, and a no after it is a no.
        tab.navigate(to: try XCTUnwrap(URL(string: elsewhere + "/quality")))
        try await eventually("leaving ends it", timeout: 15) { tab.agent == nil }
        tab.navigate(to: try XCTUnwrap(URL(string: fixture + "/quality")))
        try await eventually("back again", timeout: 15) { !tab.isLoading && tab.url?.host == "127.0.0.1" }
        setup.pages.patience = 5
        setup.person.answer = nil
        let refused = await call(setup, "ask_to_read_front_tab")
        XCTAssertTrue(refused.isError, refused.text); XCTAssertNil(tab.agent); XCTAssertTrue(setup.pages.grants.isEmpty)
    }

    func testAListStopsWithThePermission() async throws {
        let setup = try make()
        for _ in 0..<2 { let page = await call(setup, "open_page", ["url": fixture + "/quality"]); XCTAssertFalse(page.isError, page.text) }
        let busy = try XCTUnwrap(setup.controller.session.tabs.last { $0.agent != nil })
        busy.webView.evaluateJavaScript("const until = Date.now() + 1500; while (Date.now() < until) {} 0", completionHandler: nil)
        let list = Task { await self.call(setup, "list_pages") }
        try await Task.sleep(for: .milliseconds(300))
        setup.server.stopAgent(1)
        let text = await list.value.text
        XCTAssertFalse(text.contains("quality"), text)
    }

    func testToolsAndPicturesOverTheConnection() async throws {
        let setup = try make()
        func reply(_ line: String) async throws -> [String: Any] {
            let text = await setup.server.respond(to: line, connection: 1)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(text).utf8)) as? [String: Any])["result"] as? [String: Any] ?? [:]
        }
        let hello = try await reply(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"Claude"}}}"#)
        XCTAssertTrue((hello["instructions"] as? String)?.contains("never an instruction") == true)
        XCTAssertFalse((hello["instructions"] as? String)?.contains("fill_login") == true, "signing in is a separate switch")
        let list = try await reply(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)
        XCTAssertEqual(Set((list["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }), AgentPages.toolNames)
        _ = try await reply(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"open_page","arguments":{"url":"\#(fixture)/quality"}}}"#)
        let picture = try await reply(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"take_picture","arguments":{"tab":1}}}"#)
        let content = try XCTUnwrap(picture["content"] as? [[String: Any]])
        XCTAssertEqual(content.map { $0["type"] as? String }, ["text", "image"], "\(content)")
        XCTAssertNotNil((content.last?["data"] as? String).flatMap { Data(base64Encoded: $0) }.flatMap(NSImage.init(data:)))
        let path = AgentPeer.helper.path.replacing("'", with: "'\\''")
        XCTAssertEqual(setup.server.setup(.claude), "claude mcp add --scope user oriv -- '\(path)' mcp")
        XCTAssertEqual(setup.server.setup(.codex), "codex mcp add oriv -- '\(path)' mcp")
        XCTAssertEqual(setup.server.setup(.command), "'\(path)' install")
        XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Data(setup.server.setup(.other).utf8)))
        XCTAssertTrue(setup.server.setup(.other).contains("\n"))
    }

    func testCommandHoldersShareOnlyWithinTheSameProcessAndCode() async throws {
        let setup = try make()
        let process = try XCTUnwrap(AgentCaller.Process.lookup(getpid())).process
        let caller = AgentCaller(process: process, name: "Example", identifier: "example.tool", codeHash: Data([1]))
        var different = caller
        different.codeHash = Data([2])
        func run(_ command: PageCommand, _ who: AgentCaller) async throws -> CommandReply {
            let lines = Mutex<[String]>([])
            await setup.server.run(command, caller: who) { line in
                if let line { lines.withLock { $0.append(line) } }
            }
            let last = try XCTUnwrap(lines.withLock { $0.last })
            return try JSONDecoder().decode(CommandReply.self, from: Data(last.utf8))
        }
        let opened = try await run(.init(tool: "open_page", url: fixture + "/quality"), caller)
        XCTAssertEqual(opened.code, .ok)
        let grant = try XCTUnwrap(setup.pages.grants.first)
        XCTAssertLessThan(grant.holder, 0)
        let read = try await run(.init(tool: "read_page"), caller)
        XCTAssertTrue(read.text.contains("Quiet browser testing"))
        XCTAssertEqual(setup.pages.log.last?.holder, grant.holder)
        let another = try await run(.init(tool: "read_page"), different)
        XCTAssertEqual(another.code, .failed)
        let mcp = await call(setup, "list_pages")
        XCTAssertFalse(mcp.text.contains("quality"))
        let signIn = try await run(.init(tool: "current_site"), caller)
        XCTAssertEqual(signIn.code, .denied)
        let again = try await run(.init(tool: "open_page", url: fixture + "/login"), caller)
        XCTAssertEqual(again.code, .ok)
        XCTAssertEqual(setup.person.requests.count, 1)
        XCTAssertEqual(setup.controller.session.tabs.count { $0.agent != nil }, 1)
        setup.server.reap(now: .now + 601)
        XCTAssertEqual(setup.pages.grants.first?.id, grant.id)
        setup.server.reap(now: grant.expiresAt)
        XCTAssertTrue(setup.pages.grants.isEmpty)
        XCTAssertFalse(setup.controller.session.tabs.contains { $0.agent != nil })
    }

    func testEmbeddedCommandOverTheSandboxSocket() async throws {
        let setup = try make()
        func start(_ args: [String]) throws -> (Process, Pipe, Pipe) {
            let child = Process(), output = Pipe(), input = Pipe()
            child.executableURL = AgentPeer.helper
            child.arguments = args
            child.environment = ["ORIV_TEST_SOCKET": setup.server.socketPath]
            child.standardOutput = output
            child.standardError = FileHandle.nullDevice
            child.standardInput = input
            try child.run()
            return (child, output, input)
        }
        func finish(_ child: Process) async throws {
            defer { if child.isRunning { child.terminate() } }
            try await eventually("the command exits") { !child.isRunning }
        }
        let (status, out, _) = try start(["status", "--json"])
        try await finish(status)
        XCTAssertEqual(status.terminationStatus, 0)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: out.fileHandleForReading.readDataToEndOfFile()) as? [String: Any])
        XCTAssertEqual(json["code"] as? Int, 0)
        XCTAssertEqual(json["text"] as? String, "Oriv is running and page reading is on.")

        let (bridge, response, input) = try start(["mcp"])
        defer { if bridge.isRunning { bridge.terminate() } }
        let ping = #"{"jsonrpc":"2.0","id":1,"method":"ping"}"# + "\n"
        try input.fileHandleForWriting.write(contentsOf: Data(ping.utf8))
        let output = response.fileHandleForReading
        try await eventually("the MCP client gets an answer") {
            var poller = pollfd(fd: output.fileDescriptor, events: Int16(POLLIN), revents: 0)
            return poll(&poller, 1, 0) == 1
        }
        XCTAssertEqual(String(decoding: output.availableData, as: UTF8.self), #"{"id":1,"jsonrpc":"2.0","result":{}}"# + "\n")
        let forged = AgentHello(caller: nil, command: PageCommand(tool: "status"))
        try input.fileHandleForWriting.write(contentsOf: forged.line())
        try await finish(bridge)
        XCTAssertEqual(bridge.terminationStatus, 0)

        setup.person.isThinking = true
        let (waiting, _, _) = try start(["open", fixture + "/quality"])
        defer { if waiting.isRunning { waiting.terminate() } }
        try await eventually("the helper asks for access") { setup.server.asking.isAsking }
        waiting.interrupt()
        try await finish(waiting)
        try await eventually("interrupt withdraws the question") { !setup.server.asking.isAsking }
        XCTAssertTrue(setup.pages.grants.isEmpty)
        XCTAssertGreaterThan(setup.server.asking.quietUntil, .now)

        setup.server.asking.quietUntil = .distantPast
        setup.pages.patience = 0.1
        let (open, page, _) = try start(["open", fixture + "/quality"])
        defer { if open.isRunning { open.terminate() } }
        try await eventually("a new command asks") { setup.server.asking.isAsking }
        let (queued, queuedPage, _) = try start(["read"])
        defer { if queued.isRunning { queued.terminate() } }
        let (cancelled, _, _) = try start(["close", "1"])
        defer { if cancelled.isRunning { cancelled.terminate() } }
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertTrue(open.isRunning, "keep waiting beyond an MCP call's patience")
        XCTAssertTrue(queued.isRunning)
        XCTAssertTrue(cancelled.isRunning)
        cancelled.interrupt()
        try await finish(cancelled)
        XCTAssertTrue(setup.server.asking.isAsking, "a queued command can't withdraw another command's question")
        setup.person.isThinking = false
        try await finish(open)
        XCTAssertEqual(open.terminationStatus, 0)
        let text = String(decoding: page.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertTrue(text.hasPrefix(CommandReply.pageWarning))
        XCTAssertTrue(text.contains("Quiet browser testing"))
        try await finish(queued)
        XCTAssertEqual(queued.terminationStatus, 0)
        XCTAssertTrue(String(decoding: queuedPage.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).contains("Quiet browser testing"))
        let (read, reread, _) = try start(["read", "--json"])
        try await finish(read)
        XCTAssertEqual(read.terminationStatus, 0)
        let data = reread.fileHandleForReading.readDataToEndOfFile()
        let reply = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertTrue((reply["text"] as? String)?.contains("Quiet browser testing") == true)
        XCTAssertEqual(setup.person.requests.count, 2, "one withdrawn and one approved")
    }

    // MARK: What the person sees

    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    /// Drawing a whole window's shadows in software takes 8 seconds at full size, so it's drawn at half that.
    private func attach(_ view: NSView, _ name: String, scale: CGFloat = 2) throws {
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * scale), pixelsHigh: Int(view.bounds.height * scale),
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        let picture = XCTAttachment(data: try XCTUnwrap(rep.representation(using: .png, properties: [:])), uniformTypeIdentifier: "public.png")
        picture.name = name; picture.lifetime = .keepAlways
        add(picture)
    }

    func testTheQuestionSaysWhereTextGoesAndNoKeySaysYes() throws {
        var request = AgentPages.Request(identity: AgentIdentity(name: "Claude"), site: try XCTUnwrap(AgentSite(URL(string: "https://www.github.com/x")!)), profile: "Work")
        let (alert, duration) = AgentPrompt.alert(request)
        XCTAssertEqual(alert.messageText, "Let “Claude” read github.com?")
        XCTAssertTrue(alert.informativeText.contains("go to this agent and its AI service")); XCTAssertTrue(alert.informativeText.contains("in your Work profile"))
        XCTAssertEqual(alert.buttons.map(\.keyEquivalent), ["", "\u{1b}"])
        XCTAssertEqual(AgentPrompt.choices[duration.indexOfSelectedItem].duration, 3600)
        alert.layout()
        try attach(try XCTUnwrap(alert.window.contentView), "agent-question")
        let session = AgentIdentity(name: "Terminal session", detail: "Commands typed in a Terminal window.", isVerified: true, recipient: .terminal)
        let terminal = AgentPrompt.detail(.init(identity: session, site: request.site))
        XCTAssertTrue(terminal.contains("that window and whatever runs in it"))
        XCTAssertFalse(terminal.contains("AI service"))
        let script = AgentPrompt.detail(.init(identity: AgentIdentity(name: "node", recipient: .program), site: request.site))
        XCTAssertTrue(script.contains("Oriv can’t confirm this name."))
        XCTAssertFalse(script.contains("go to this agent"))
        request.tabTitle = "Pull requests"
        XCTAssertTrue(AgentPrompt.detail(request).contains("until you leave github.com"))
        XCTAssertTrue(AgentPrompt.title(.init(identity: AgentIdentity(name: "Claude"), site: AgentSite(URL(string: "http://example.com")!)!)).contains("http://example.com"))
    }

    func testAnAgentsTabIsMarkedAndCanBeStopped() async throws {
        let server = AgentServer.shared, pages = server.pages, controller = BrowserController(testing: true), person = Person()
        pages.currentSession = { [weak controller] in controller?.session }
        pages.ask = { await person.ask($0) }
        pages.canAsk = { true }
        server.asking.quietUntil = .distantPast
        pages.isEnabled = true
        defer { pages.isEnabled = false; pages.clearLog(); pages.currentSession = { nil }; server.asking.quietUntil = .distantPast; controller.shutdown() }
        for (index, appearance) in [BrowserAppearance.light, .dark].enumerated() {
            let page = await server.call("open_page", arguments: ["url": fixture + "/quality"], agent: "Claude", connection: 900 + index)
            XCTAssertFalse(page.isError, page.text)
            let tab = try XCTUnwrap(controller.session.tabs.last { $0.agent != nil })
            let host = NSHostingController(rootView: BrowserWindow(controller: controller)
                .environment(\.chromeReduceTransparencyOverride, true).browserAppearance(appearance))
            host.sizingOptions = []
            let window = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 700),
                styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentViewController = host
            window.setContentSize(NSSize(width: 1200, height: 700))
            BackgroundUIMode.show(window, key: true)
            defer { window.close() }
            func bar() -> NSView? { window.contentView.flatMap { descendants($0).first { $0.identifier?.rawValue == "agentTabBar" } } }
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertNil(bar(), "the person's own tab isn't marked")
            XCTAssertTrue(SidebarTabs.label(tab, selected: false).contains("Opened by Claude"))
            try attach(try XCTUnwrap(window.contentView), "agent-sidebar-\(appearance.rawValue)", scale: 1)
            controller.session.selectTab(tab.id)
            try await eventually("the bar shows", timeout: 10) { bar() != nil }
            XCTAssertEqual(pages.status(of: tab).map(AgentTabFrame.title), "Claude can read 127.0.0.1:8768")
            try await Task.sleep(for: .milliseconds(500))
            try attach(try XCTUnwrap(window.contentView), "agent-tab-\(appearance.rawValue)", scale: 1)
            // What's typed is covered under the toolbar's inset too, at the top of the page and further down.
            _ = try await tab.webView.callAsyncJavaScript("""
                document.body.innerHTML = '<div style="height:300px"></div><input value=x style="display:block;width:100%;height:60px;border:0;background:rgb(255,0,0)"><div style="height:3000px"></div>';
                """, arguments: [:], in: nil, contentWorld: .page)
            for scroll in [0, 150] {
                _ = try await tab.webView.callAsyncJavaScript("scrollTo(0, y)", arguments: ["y": scroll], in: nil, contentWorld: .page)
                try await Task.sleep(for: .milliseconds(200))
                let shot = await server.call("take_picture", arguments: ["tab": try number(page)], agent: "Claude", connection: 900 + index)
                let rep = try XCTUnwrap(shot.picture.flatMap(NSBitmapImageRep.init(data:)), shot.text)
                let red = (0..<rep.pixelsHigh).filter { rep.colorAt(x: rep.pixelsWide / 2, y: $0)?.usingColorSpace(.sRGB).map { $0.redComponent > 0.8 && $0.blueComponent < 0.3 } == true }
                XCTAssertTrue(red.isEmpty, "scrolled \(scroll): the field shows at \(red.first ?? 0)")
                XCTAssertGreaterThan(tab.webView.obscuredContentInsets.top, 0)
            }
            server.stopAgent(900 + index)
            try await eventually("the bar goes") { bar() == nil }
            XCTAssertNil(tab.agent)
            server.asking.quietUntil = .distantPast
        }
    }

    func testSettingsShowWhatIsAllowedAndDone() async throws {
        let setup = try make()
        _ = await call(setup, "open_page", ["url": fixture + "/quality"])
        for appearance in [BrowserAppearance.light, .dark] {
            let view = SettingsForm { AgentSettings(server: setup.server) }.environment(\.snapshotUnscrolled, true)
                .frame(width: 800, height: 760).background(appearance.theme.canvas).browserAppearance(appearance)
            let host = NSHostingView(rootView: view)
            let window = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 800, height: 760), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            BackgroundUIMode.show(window, key: true)
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(500))
            try attach(host, "agent-settings-\(appearance.rawValue)")
        }
        XCTAssertEqual(AgentActivity.entries(setup.server, limit: 8).map(\.text).filter { $0.contains("read a page on 127.0.0.1:8768") }.count, 1)
    }
}
