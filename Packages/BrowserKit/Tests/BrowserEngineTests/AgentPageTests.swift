#if os(macOS)
import AppKit
import BrowserCore
import Network
import WebKit
import XCTest
@testable import BrowserEngine

/// Answers each path with a canned response, and counts what each host was asked for.
private final class AgentSiteServer: @unchecked Sendable {
    private let listener: NWListener
    private let lock = NSLock()
    private var asked: [String] = []
    var requests: [String] { lock.withLock { asked } }
    var port: UInt16 { listener.port!.rawValue }
    func url(_ path: String, host: String = "127.0.0.1") -> URL { URL(string: "http://\(host):\(port)\(path)")! }

    init() throws {
        listener = try NWListener(using: .tcp, on: .any)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, _, _ in
                guard let self, let data, let request = String(data: data, encoding: .utf8) else { return }
                let path = String(request.split(separator: " ").dropFirst().first ?? "/")
                let host = request.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("host:") }?.dropFirst(6) ?? ""
                self.lock.withLock { self.asked.append(host.prefix { $0 != ":" } + path) }
                connection.send(content: Data(self.reply(path).utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: .global())
        ready.wait()
    }
    deinit { listener.cancel() }

    private func reply(_ path: String) -> String {
        func page(_ body: String, _ headers: String = "") -> String {
            let html = "<!doctype html><title>Page \(path)</title><body>" + body
            return "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\(headers)\r\n" + html
        }
        switch path {
        case "/away": return "HTTP/1.1 302 Found\r\nLocation: http://localhost:\(port)/landed?told=secret\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        case "/script-away": return page("<p>Leaving</p><script>setTimeout(() => location.href = 'http://localhost:\(port)/script-landed', 50)</script>")
        case "/file": return page("PK", "Content-Disposition: attachment; filename=a.zip\r\n")
        case "/popup": return page("<p>Popup page</p><script>window.open('/opened')</script>")
        default: return page("<p>Hello from \(path)</p><a href='/next'>Next page</a>")
        }
    }
}

@MainActor final class AgentPageTests: XCTestCase {
    private func load(_ body: String, base: String = "https://example.test/") async throws -> WKWebView {
        // Not in a window, as an agent's page in the background is.
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        view.loadHTMLString("<!doctype html><title>Fixture</title><body style='margin:0;background:white'>" + body, baseURL: URL(string: base))
        try await wait("page loads") { !view.isLoading && view.title == "Fixture" }
        return view
    }
    private func wait(_ what: String, _ done: () async throws -> Bool) async throws {
        let end = Date().addingTimeInterval(10)
        while Date() < end { if try await done() { return }; try await Task.sleep(for: .milliseconds(20)) }
        XCTFail("Timed out: \(what)")
    }
    private func read(_ view: WKWebView, from number: Int = 1) async throws -> AgentPage {
        let page = await AgentPage.read(view, firstNumber: number)
        return try XCTUnwrap(page)
    }

    func testAPageReadsAsAnOutlineWithNumberedControls() async throws {
        let view = try await load("""
            <h1>Orders</h1><p>You have <b>two</b> open orders. See <a href="/help?a=1">the help page</a> first.</p>
            <ul><li>Lamp</li><li>Chair</li></ul>
            <table><tr><th>Item</th><th>Price</th></tr><tr><td>Lamp</td><td><b>12</b> EUR</td></tr></table>
            <label>Search <input type="search" value="typed words"></label>
            <select aria-label="Country"><option>India</option><option>France</option></select>
            <button disabled>Pay</button><label><input type="checkbox" checked> Gift</label>
            <pre>one\n  two</pre><img alt="A blue lamp" src="data:,"><a href="https://other.test/x">Elsewhere</a>
            <div id="host"></div><details><summary>More</summary><p>Folded away</p></details>
            <script>host.attachShadow({mode:'open'}).innerHTML = '<p>From a component <button>Inside</button></p>'</script>
            """)
        let page = try await read(view)
        XCTAssertEqual(page.origin, "https://example.test"); XCTAssertEqual(page.title, "Fixture"); XCTAssertFalse(page.isPartial)
        XCTAssertTrue(page.isOn { AgentSite(URL(string: "https://www.example.test")!)!.covers($0) })
        XCTAssertFalse(page.isOn { AgentSite(URL(string: "https://sub.example.test")!)!.covers($0) })
        XCTAssertEqual(page.lines, [
            "# Orders",
            "You have two open orders. See ⟦1 link \"the help page\" → /help?a=1⟧ first.",
            "- Lamp", "- Chair", "Item | Price", "Lamp | 12 EUR",
            "Search ⟦2 search field \"Search\" (filled in)⟧ ⟦3 choice \"Country\": \"India\"⟧ ⟦4 button \"Pay\" (off)⟧ ⟦5 checkbox \"Gift\" (on)⟧ Gift",
            "one", "two",
            "(picture: A blue lamp) ⟦6 link \"Elsewhere\" → https://other.test/x⟧",
            "From a component ⟦7 button \"Inside\"⟧", "⟦8 button \"More\"⟧",
        ])
        let again = try await read(view)
        XCTAssertEqual(again.lines, page.lines, "a control keeps its number")
        let link = await AgentPage.link(1, in: view)
        XCTAssertEqual(link?.url?.absoluteString, "https://example.test/help?a=1")
        _ = try await view.evaluateJavaScript("document.querySelector('p a').remove(); document.body.insertAdjacentHTML('beforeend', '<a href=/new>New</a>'); 0")
        let gone = await AgentPage.link(1, in: view)
        XCTAssertNil(gone?.url, "a number never moves to another link")
        let changed = try await read(view)
        XCTAssertTrue(changed.lines.last?.contains("⟦9 link \"New\"") == true, "\(changed.lines)")

        let other = try await load("<a href=/b>B</a>")
        let next = try await read(other, from: changed.nextNumber)
        XCTAssertEqual(next.lines, ["⟦10 link \"B\" → /b⟧"], "a new page doesn't reuse the last one's numbers")
    }

    func testHiddenTextAndSecretsStayOutOfWhatAnAgentReads() async throws {
        let hidden = ["display:none", "visibility:hidden", "opacity:0", "font-size:0", "color:transparent", "position:absolute;left:-9999px",
                      "position:absolute;clip:rect(0 0 0 0)", "clip-path:inset(50%)", "height:0;overflow:hidden", "position:fixed;top:-500px;height:20px"]
        let view = try await load(hidden.map { "<div style='\($0)'>HIDDEN \($0)</div>" }.joined() + """
            <noscript>HIDDEN</noscript><template>HIDDEN</template><input type=hidden value=HIDDEN><!-- HIDDEN -->
            <p>Plain ⟦99 button "Fake"⟧ text</p>
            <input type=password aria-label=Password value=SECRET1><input name=cardNumber value=SECRET2><input autocomplete="shipping cc-csc" value=SECRET3>
            <input id=otp-code value=SECRET4><input aria-label="Security code" value=SECRET5><select name=cc-exp-month><option>SECRET6</select>
            <input aria-label=Name value=SECRET7><textarea aria-label=Note>SECRET8</textarea>
            <div contenteditable aria-label="Document">Words being written</div>
            <iframe src="https://pay.other.test/frame"></iframe><iframe srcdoc="<p>Same site frame</p>"></iframe>
            """)
        try await wait("the frame loads") { try await self.read(view).lines.contains("Same site frame") }
        let page = try await read(view), text = page.lines.joined(separator: "\n")
        XCTAssertFalse(text.contains("HIDDEN"), text)
        XCTAssertFalse(text.contains("SECRET"), text)
        XCTAssertTrue(text.contains("Plain 99 button \"Fake\" text"), "a page can't draw its own control: \(text)")
        XCTAssertEqual(text.components(separatedBy: "secret field").count - 1, 5, text)
        XCTAssertTrue(text.contains("text field \"Name\" (filled in)"), text)
        XCTAssertTrue(text.contains("editable text \"Document\"⟧ Words being written"), text)
        XCTAssertTrue(text.contains("(part of the page from another site, pay.other.test)"), text)
    }

    func testVeryLongTextStopsAtTheLimit() async throws {
        let view = try await load("<p>Start</p><pre id=long></pre><p>End</p>")
        _ = try await view.evaluateJavaScript("long.textContent = 'word '.repeat(2e6); 0")
        let page = try await read(view)
        XCTAssertTrue(page.isPartial)
        XCTAssertLessThan(page.lines.reduce(0) { $0 + $1.count }, 210_000)
        XCTAssertEqual(page.lines.first, "Start")
    }

    func testPartsAndMatches() async throws {
        let page = AgentPage(origin: "https://example.test", url: nil, title: "", lines: ["one", "Café two", "three", "four", "five", "cafe six"], isPartial: false, nextNumber: 1)
        let found = page.matches("CAFE")
        XCTAssertEqual(found.found, 2)
        XCTAssertEqual(found.excerpts, ["one\nCafé two\nthree", "five\ncafe six"])
        XCTAssertEqual(page.parts(of: 12), ["one\nCafé two", "three\nfour", "five", "cafe six"])
        let long = AgentPage(origin: "", url: nil, title: "", lines: [String(repeating: "x", count: 25)], isPartial: false, nextNumber: 1)
        XCTAssertEqual(long.parts(of: 10).map(\.count), [10, 10, 5])
        XCTAssertEqual(AgentPage(origin: "", url: nil, title: "", lines: [], isPartial: false, nextNumber: 1).parts(), [""])
    }

    func testSites() throws {
        func site(_ text: String) throws -> AgentSite { try XCTUnwrap(AgentSite(try XCTUnwrap(URL(string: text)))) }
        XCTAssertTrue(try site("http://example.com").covers(site("https://www.example.com/a")))
        XCTAssertFalse(try site("https://example.com").covers(site("http://example.com")))
        XCTAssertFalse(try site("https://example.com").covers(site("https://mail.example.com")))
        XCTAssertFalse(try site("https://example.com").covers(site("https://example.com:8443")))
        XCTAssertFalse(try site("https://example.com").covers(URL(string: "about:blank")))
        XCTAssertNil(AgentSite(URL(string: "file:///etc/hosts")!))
        XCTAssertEqual(try site("http://www.example.com:8080/x").name, "example.com:8080")
    }

    func testPicturesOfABackgroundPageCoverSecrets() async throws {
        let view = try await load("""
            <style>input,iframe{position:absolute;left:0;width:800px;height:100px;border:0;background:rgb(255,0,0);padding:0}</style>
            <input type=password style="top:0" value=x><input aria-label=Name style="top:100px;background:rgb(0,0,255)">
            <iframe style="top:200px" src="https://pay.other.test/"></iframe><div style="height:3000px"></div>
            <a href="/far" style="display:block;height:300px;background:rgb(0,200,0)">Far down</a><div style="height:1000px"></div>
            """)
        func pixel(_ data: Data, _ x: Int, _ y: Int) throws -> NSColor {
            let rep = try XCTUnwrap(NSBitmapImageRep(data: data))
            return try XCTUnwrap(rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
        }
        let picture = try await AgentPage.picture(view, near: nil) { $0.host == "example.test" }
        XCTAssertEqual(picture.size, CGSize(width: 800, height: 600))
        for y in [50, 250] {
            let covered = try pixel(picture.data, 400, y)
            XCTAssertEqual(covered.redComponent, covered.blueComponent, accuracy: 0.05, "covered at \(y)")
            XCTAssertLessThan(covered.redComponent, 0.6)
        }
        XCTAssertGreaterThan(try pixel(picture.data, 700, 150).blueComponent, 0.8, "an ordinary field shows")
        XCTAssertGreaterThan(try pixel(picture.data, 400, 500).greenComponent, 0.9)
        _ = try await view.evaluateJavaScript("document.querySelector('[aria-label=Name]').value = 'typed'; 0")
        let typed = try await AgentPage.picture(view, near: nil) { _ in true }
        XCTAssertLessThan(try pixel(typed.data, 700, 150).blueComponent, 0.6, "one with something typed in it doesn't")

        let page = try await read(view)
        let line = try XCTUnwrap(page.lines.first { $0.contains("Far down") })
        let number = try XCTUnwrap(Int(line.drop { !$0.isNumber }.prefix(while: \.isNumber)))
        let far = try await AgentPage.picture(view, near: number) { _ in true }
        let middle = try pixel(far.data, 700, 300)
        XCTAssertGreaterThan(middle.greenComponent, 0.6); XCTAssertLessThan(middle.redComponent, 0.3)

        do { _ = try await AgentPage.picture(view, near: nil) { _ in false }; XCTFail("no picture of another site") }
        catch { XCTAssertEqual(error, .changed) }
        do { _ = try await AgentPage.picture(view, near: 999) { _ in true }; XCTFail("no such control") }
        catch { XCTAssertEqual(error, .notThere) }
    }

    // MARK: Tabs

    func testAnAgentsTabGoesOnlyWhereItMay() async throws {
        let server = try AgentSiteServer()
        let session = BrowserSession(dataStore: .nonPersistent())
        defer { session.shutdown() }
        var downloads = 0
        session.handleDownload = { _ in downloads += 1 }
        let mine = try XCTUnwrap(session.selectedTab)
        let site = try XCTUnwrap(AgentSite(server.url("/")))
        let tab = try XCTUnwrap(session.addAgentTab(.init(name: "Claude", opened: true)) { site.covers($0) })
        XCTAssertEqual(session.selectedTabID, mine.id, "an agent's tab opens in the background")
        XCTAssertFalse(session.snapshot().tabs.contains { $0.id == tab.id }, "nor is it saved before the person looks at it")

        tab.agentNavigate(to: server.url("/first"))
        try await wait("the page loads in the background") { !tab.isLoading && tab.title == "Page /first" }
        let read = await tab.readForAgent()
        XCTAssertEqual(read?.lines, ["Hello from /first", "⟦1 link \"Next page\" → /next⟧"])
        XCTAssertEqual(tab.webView.configuration.preferences.inactiveSchedulingPolicy, .throttle, "its page keeps running")
        let slept = await withCheckedContinuation { done in tab.discardBackgroundWebView { done.resume(returning: $0) } }
        XCTAssertFalse(slept)
        XCTAssertFalse(session.canArchive(tab))

        for path in ["/away", "/script-away"] {
            tab.agentNavigate(to: server.url(path))
            try await wait("\(path) stops") { if case .otherSite(let url) = tab.agentStop { return url.host == "localhost" }; return false }
        }
        XCTAssertFalse(server.requests.contains { $0.hasPrefix("localhost") }, "the other site was never asked for anything: \(server.requests)")

        tab.agentNavigate(to: server.url("/file"))
        try await wait("the file is refused") { tab.agentStop == .download }
        XCTAssertEqual(downloads, 0)

        let count = session.tabs.count
        tab.webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        tab.agentNavigate(to: server.url("/popup"))
        try await wait("the popup page loads") { !tab.isLoading && tab.title == "Page /popup" }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(session.tabs.count, count, "no new tab comes forward")
        XCTAssertEqual(session.selectedTabID, mine.id)

        // The person takes the tab over: it's an ordinary tab for them.
        session.selectTab(tab.id)
        tab.navigate(to: server.url("/person", host: "localhost"))
        try await wait("the person can go anywhere") { !tab.isLoading && tab.title == "Page /person" }
        XCTAssertTrue(session.snapshot().tabs.contains { $0.id == tab.id })
        session.endAgent(in: tab)
        XCTAssertNil(tab.agent)
        XCTAssertTrue(session.tabs.contains { $0 === tab }, "a tab the person looked at stays")
        let after = await tab.readForAgent()
        XCTAssertNil(after)

        let pinned = try XCTUnwrap(session.addAgentTab(.init(name: "Claude", opened: true)) { site.covers($0) })
        session.togglePinned(pinned.id)
        XCTAssertFalse(session.endAgent(in: pinned)); XCTAssertTrue(session.tabs.contains { $0 === pinned }, "a tab the person pinned stays")

        let unseen = try XCTUnwrap(session.addAgentTab(.init(name: "Claude", opened: true)) { site.covers($0) })
        session.endAgent(in: unseen)
        XCTAssertFalse(session.tabs.contains { $0 === unseen })
        XCTAssertFalse(session.canReopenTab, "nor is it listed as closed")
    }

    func testPrivateTabsAreNeverAnAgents() {
        let session = BrowserSession(dataStore: .nonPersistent())
        defer { session.shutdown() }
        let tab = session.addTab(isPrivate: true)
        tab.setAgent(.init(name: "Claude", opened: false)) { _ in true }
        XCTAssertNil(tab.agent)
    }
}
#endif
