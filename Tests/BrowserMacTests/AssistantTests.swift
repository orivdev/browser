import AppKit
import BrowserEngine
import SwiftUI
import Synchronization
import WebKit
import XCTest
@testable import PersonalBrowser

@MainActor final class AssistantTests: BackgroundUITestCase {
    private final class Service: AssistantAnswering, AssistantKeeping {
        typealias Stream = AsyncThrowingStream<AssistantEvent, any Error>
        private let requests = Mutex<[([AssistantMessage], Stream.Continuation)]>([])
        private let saved = Mutex<Set<AssistantService>>([])
        var calls: [[AssistantMessage]] { requests.withLock { $0.map(\.0) } }
        var last: Stream.Continuation? { requests.withLock { $0.last?.1 } }
        func answer(_ conversation: [AssistantMessage], model: AssistantModel) -> Stream {
            let (stream, continuation) = Stream.makeStream()
            requests.withLock { $0.append((conversation, continuation)) }
            return stream
        }
        func hasKey(for service: AssistantService) -> Bool { saved.withLock { $0.contains(service) } }
        func save(_ key: String, for service: AssistantService) throws {
            guard key == "fixture" else { throw AssistantProblem.keyRefused }
            saved.withLock { _ = $0.insert(service) }
        }
        func removeKey(for service: AssistantService) throws { saved.withLock { _ = $0.remove(service) } }
    }

    private func preferences(_ service: Service) -> AssistantPreferences {
        let base = AssistantServices.make()
        let preferences = AssistantPreferences(services: AssistantServices(answering: service, keeping: service, models: base.models,
                                                                           defaultModel: base.defaultModel, onDeviceAvailable: true))
        preferences.enabled = true
        return preferences
    }

    private func load(_ tab: BrowserTab, title: String, body: String, address: String = "https://example.test/") async throws {
        tab.webView.loadHTMLString("<!doctype html><title>\(title)</title><body>\(body)", baseURL: URL(string: address))
        try await eventually("fixture loaded", scaleForWebKit: true) { !tab.isLoading && tab.title == title }
    }

    func testWaitingThinkingAnsweringStopEditRetryAndClear() async throws {
        let controller = BrowserController(testing: true), service = Service()
        defer { controller.shutdown() }
        controller.assistantPreferences = preferences(service)
        controller.toggleAssistant { XCTFail() }
        let tab = try XCTUnwrap(controller.session.selectedTab)
        let conversation = try XCTUnwrap(controller.conversation(for: tab))
        conversation.remove(tab.id)
        XCTAssertEqual(conversation.state, .empty)
        conversation.draft = "Question"
        conversation.send()
        XCTAssertEqual(conversation.state, .waiting)
        try await eventually("request") { service.calls.count == 1 }
        service.last?.yield(.thinking)
        try await eventually("thinking") { conversation.state == .thinking }
        service.last?.yield(.text("First"))
        try await eventually("answering") { conversation.state == .answering }
        XCTAssertTrue(controller.stopAssistant())
        service.last?.yield(.text("late"))
        service.last?.finish()
        await Task.yield()
        XCTAssertEqual(conversation.turns.last?.answer.text, "First")
        XCTAssertEqual(conversation.state, .stopped)
        conversation.edit()
        XCTAssertEqual(conversation.draft, "Question")
        conversation.draft = "Second"
        conversation.send()
        try await eventually("resend") { service.calls.count == 2 }
        service.last?.finish(throwing: AssistantProblem.offline)
        try await eventually("offline") { conversation.state == .failed("You’re offline. Check your connection.") }
        conversation.retry()
        try await eventually("retry") { service.calls.count == 3 }
        XCTAssertEqual(service.calls.last?.map(\.text), ["Second"])
        service.last?.yield(.text("OK"))
        service.last?.finish()
        try await eventually("done") { conversation.state == .done }
        XCTAssertEqual(conversation.turns.count, 1)
        conversation.clear()
        XCTAssertEqual(conversation.state, .empty)
        XCTAssertEqual(conversation.attached, [tab.id])
        XCTAssertFalse(controller.stopAssistant())
    }

    func testSendOnlyRedactionReuseChangeAndRemoval() async throws {
        let controller = BrowserController(testing: true), service = Service()
        defer { controller.shutdown() }
        let session = controller.session, tab = try XCTUnwrap(session.selectedTab)
        try await load(tab, title: "First", body: """
            <p>Visible text</p><span hidden>hidden-value</span><span style="opacity:0">faded-value</span>
            <input type="password" value="password-value"><input autocomplete="one-time-code" value="code-value">
            <input type="text" value="input-value"><select><option>option-value</option></select>
            <textarea>area-value</textarea><div contenteditable>editable-value</div>
            <div role="textbox">custom-value</div><a href="/info"><input value="inside-value">More</a>
            <iframe srcdoc="<p>frame-value</p>" sandbox></iframe>
            """)
        var reads = 0
        let conversation = AssistantConversation(tab: tab, session: session, preferences: preferences(service)) { target in
            reads += 1
            return await target.readForAssistant()
        }
        conversation.draft = "First question"
        XCTAssertEqual(reads, 0)
        XCTAssertTrue(service.calls.isEmpty)
        for index in 1...4 {
            if index == 3 {
                try await load(tab, title: "Changed", body: "Updated page")
                XCTAssertTrue(conversation.changed(tab))
            }
            if index == 4 { conversation.remove(tab.id) }
            conversation.draft = "Question \(index)"
            conversation.send()
            try await eventually("answer or failure") { service.calls.count == index || !conversation.state.busy }
            let sent = try XCTUnwrap(service.calls.last?.last, "\(conversation.state)")
            XCTAssertEqual(service.calls.count, index)
            XCTAssertEqual(sent.pages, conversation.turns.last?.pages)
            XCTAssertEqual(reads, index <= 2 ? 1 : 2)
            if index <= 2 {
                let page = try XCTUnwrap(sent.pages.first)
                XCTAssertTrue(page.text.contains("Visible text"))
                XCTAssertFalse(page.text.contains("-value"), page.text)
                XCTAssertNil(tab.agent)
            } else if index == 3 {
                XCTAssertEqual(sent.pages.first?.text, "Updated page")
                XCTAssertTrue(conversation.turns.last?.changed == true)
            } else {
                XCTAssertTrue(service.calls.last?.flatMap(\.pages).isEmpty == true)
            }
            service.last?.yield(.text("OK"))
            service.last?.finish()
            try await eventually("done") { conversation.state == .done }
        }
    }

    func testNavigationDuringReadAndWrongOriginDoNotSend() async throws {
        let controller = BrowserController(testing: true), service = Service()
        defer { controller.shutdown() }
        let session = controller.session, tab = try XCTUnwrap(session.selectedTab)
        let other = session.addTab(select: false, load: false)
        try await load(tab, title: "Mine", body: "Original")
        try await load(other, title: "Other", body: "Different", address: "https://other.test/")
        let mismatch = AssistantConversation(tab: tab, session: session, preferences: preferences(service)) { _ in
            await other.readForAssistant()
        }
        mismatch.draft = "Which site?"
        mismatch.send()
        try await eventually("wrong site") { !mismatch.state.busy }
        guard case .failed = mismatch.state else { return XCTFail("Unexpected \(mismatch.state)") }
        let moved = AssistantConversation(tab: tab, session: session, preferences: preferences(service)) { source in
            let page = await source.readForAssistant()
            if source === other { try? await self.load(tab, title: "Moved", body: "Changed") }
            return page
        }
        moved.attach(other)
        moved.draft = "Read both"
        moved.send()
        try await eventually("moved while reading", scaleForWebKit: true) { !moved.state.busy }
        guard case .failed(let message) = moved.state else { return XCTFail() }
        XCTAssertTrue(message.contains("Nothing was sent"))
        XCTAssertTrue(service.calls.isEmpty)
    }

    func testIsolationCloseAndFiveTabLimit() async throws {
        let controller = BrowserController(testing: true), other = BrowserController(testing: true)
        defer { controller.shutdown(); other.shutdown() }
        let session = controller.session, tab = try XCTUnwrap(session.selectedTab)
        let first = try XCTUnwrap(controller.conversation(for: tab))
        first.draft = "Only here"
        let secret = session.addTab(isPrivate: true, select: false, load: false)
        let foreign = try XCTUnwrap(other.session.selectedTab)
        for invalid in [secret, foreign] {
            first.attach(invalid)
            XCTAssertFalse(first.available.contains { $0 === invalid })
        }
        XCTAssertEqual(first.attached, [tab.id])
        for _ in 0..<6 { first.attach(session.addTab(select: false, load: false)) }
        XCTAssertEqual(first.attached.count, 5)
        let second = session.addTab()
        XCTAssertEqual(controller.conversation(for: second)?.draft, "")
        session.selectTab(tab.id)
        XCTAssertTrue(controller.conversation(for: tab) === first)
        session.selectTab(secret.id)
        XCTAssertFalse(controller.canAsk)
        XCTAssertNil(controller.conversation(for: secret))
        let privateRead = await secret.readForAssistant()
        XCTAssertNil(privateRead)
        session.closeTab(tab.id)
        XCTAssertNil(controller.conversations[tab.id])
        XCTAssertTrue(first.draft.isEmpty)
    }

    func testUnreadablePagesStayLocal() async throws {
        let controller = BrowserController(testing: true), service = Service()
        defer { controller.shutdown() }
        let tab = try XCTUnwrap(controller.session.selectedTab)
        let conversation = AssistantConversation(tab: tab, session: controller.session, preferences: preferences(service))
        for kind in ["internal", "empty", "pdf"] {
            if kind != "internal" { try await load(tab, title: kind, body: "<input>", address: "https://example.test/a.\(kind)") }
            conversation.draft = "Read"
            conversation.send()
            try await eventually("not readable") { !conversation.state.busy }
            guard case .failed(let reason) = conversation.state else { return XCTFail() }
            XCTAssertTrue(reason.contains(kind == "pdf" ? "PDF" : kind == "empty" ? "no readable text" : "internal"), reason)
        }
        XCTAssertTrue(service.calls.isEmpty)
    }

    func testStreamingEverySplitAndSafeLinks() {
        let page = AssistantPage(title: "Page", url: URL(string: "https://example.test/"), text: "Read https://example.test/a?q=1 here", isPartial: false)
        let sources = [AssistantMessage(role: .person, text: "See https://other.test/guide", pages: [page]),
                       AssistantMessage(role: .assistant, text: "https://generated.test/")]
        let whole = AssistantMarkdown(sources: sources)
        let markdown = """
            # Title
            **Bold** and *emphasis* with `code`
            > A quote
            1. One
            - Two

            | Name | Count |
            | :--- | ---: |
            | Tea | 2 |

            ```swift
            print("hello")
            ```
            [Allowed](https://example.test/a?q=1) ![No image](https://image.test/)
            """
        whole.append(markdown)
        XCTAssertTrue(whole.blocks.contains(.table([["Name", "Count"], ["Tea", "2"]])))
        XCTAssertTrue(whole.blocks.contains(.heading("Title")))
        XCTAssertTrue(whole.blocks.contains(.code("print(\"hello\")")))
        for split in markdown.indices {
            let streamed = AssistantMarkdown(sources: sources)
            streamed.append(String(markdown[..<split]))
            _ = streamed.blocks
            streamed.append(String(markdown[split...]))
            XCTAssertEqual(streamed.blocks, whole.blocks)
        }
        XCTAssertEqual(AssistantMarkdown.clean("a\u{202e}\u{2066}\u{200f}\u{0}\t\nB"), "a\nB")
        XCTAssertNotNil(whole.permitted("https://other.test/guide"))
        XCTAssertNotNil(whole.permitted("https://example.test/"))
        for bad in ["javascript:alert(1)", "file:///tmp/a", "https://generated.test/", "https://example.test/a", "https://example.test/a?q=12"] {
            XCTAssertNil(whole.permitted(bad))
        }
        let result = whole.inline("[Site](https://example.test/a?q=1) [Bad](https://generated.test/) ![Image](https://example.test/) <img src=x>")
        XCTAssertEqual(result.runs.compactMap { $0.link?.absoluteString }, ["https://example.test/a?q=1"])
        XCTAssertTrue(result.runs.allSatisfy { $0.imageURL == nil })
    }

    func testSettingsAndCommandAreOffByDefault() throws {
        let controller = BrowserController(testing: true), service = Service()
        defer { controller.shutdown(); SettingsNavigation.main.show(.general) }
        let preferences = preferences(service)
        XCTAssertFalse(controller.assistantPreferences.enabled)
        var opened = false
        controller.toggleAssistant { opened = true }
        XCTAssertTrue(opened)
        XCTAssertEqual(SettingsNavigation.main.pane, .assistant)
        XCTAssertFalse(controller.assistantVisible)
        XCTAssertTrue(controller.conversations.isEmpty)
        XCTAssertThrowsError(try preferences.save(" ", for: .openAI))
        try preferences.save(" fixture\n", for: .openAI)
        XCTAssertEqual(preferences.saved, [.openAI])
        XCTAssertTrue(preferences.usable.contains { $0.service == .openAI })
        XCTAssertFalse(String(reflecting: preferences.saved).contains("fixture"))
        try preferences.remove(.openAI)
        XCTAssertTrue(preferences.saved.isEmpty)
        XCTAssertFalse(service.hasKey(for: .openAI))
    }

    func testRealWindowReservesWidthAndOverlaysASplitWhenNarrow() async throws {
        let controller = BrowserController(testing: true)
        defer { controller.shutdown() }
        controller.assistantPreferences = preferences(Service())
        controller.toggleAssistant { XCTFail() }
        controller.splitWithNewTab()
        let host = NSHostingController(rootView: BrowserWindow(controller: controller).browserAppearance(.light))
        host.sizingOptions = []
        let window = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 720),
            styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = host
        BackgroundUIMode.show(window, key: false)
        defer { window.close() }
        func find(_ name: String, in view: NSView) -> CGRect? {
            if view.identifier?.rawValue == name { return view.convert(view.bounds, to: nil) }
            for child in view.subviews { if let rect = find(name, in: child) { return rect } }
            return nil
        }
        for width: CGFloat in [1440, 1080, 1360] {
            window.setContentSize(CGSize(width: width, height: 720))
            try await eventually("panel beside or over both panes at \(width)") {
                host.view.layoutSubtreeIfNeeded()
                guard let card = find("browserPageCardGeometry", in: host.view),
                      let panel = find("assistantGeometry", in: host.view), controller.splitPanesShown else { return false }
                return abs(panel.maxX - width + MacBrowserLayout.windowInset) < 2 && panel.width >= 320 &&
                    (width == 1080 ? card.intersects(panel) : card.maxX < panel.minX)
            }
        }
        controller.closeAssistant()
        try await eventually("panel removed") { find("assistantGeometry", in: host.view) == nil }
    }

    func testSavedServiceReplacesTheSecureFieldWithoutRevealingItsValue() async throws {
        let preferences = preferences(Service())
        let host = NSHostingController(rootView: SettingsForm { AssistantSettings(preferences: preferences) }.browserAppearance(.light))
        let window = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 800, height: 760),
                                             styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = host
        BackgroundUIMode.show(window, key: false)
        defer { window.close() }
        func fields(_ view: NSView) -> [NSTextField] {
            ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(fields)
        }
        try await eventually("both key inputs are secure") { fields(host.view).filter { $0 is NSSecureTextField }.count == 2 }
        try preferences.save("fixture", for: .openAI)
        try await eventually("only the unsaved service has a key input") {
            fields(host.view).filter { $0 is NSSecureTextField }.count == 1
        }
        XCTAssertFalse(fields(host.view).contains { $0.stringValue.contains("fixture") })
        try preferences.remove(.openAI)
        try await eventually("removed inputs are empty") {
            let inputs = fields(host.view).compactMap { $0 as? NSSecureTextField }
            return inputs.count == 2 && inputs.allSatisfy { $0.stringValue.isEmpty }
        }
    }

    func testDockOverlayAndSplitBudget() {
        for sidebar in [MacBrowserLayout.railReservation, MacBrowserLayout.expandedReservation(), 0] {
            for window in [780, 1000, 1250, 1440, 1920] {
                let room = CGFloat(window) - sidebar - MacBrowserLayout.windowInset
                for split in [false, true] {
                    let layout = AssistantLayout(available: room, requested: 420, split: split)
                    XCTAssertLessThanOrEqual(layout.width, room)
                    XCTAssertTrue(AssistantLayout.range.contains(layout.width))
                    if layout.reservation > 0 {
                        XCTAssertGreaterThanOrEqual(room - layout.reservation, split ? 640 : 570)
                    } else { XCTAssertLessThan(room, (split ? 640 : 570) + 320 + MacBrowserLayout.sidebarCardGap) }
                }
            }
        }
    }
}
