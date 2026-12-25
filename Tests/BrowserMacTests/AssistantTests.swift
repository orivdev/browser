import AppKit
@testable import BrowserEngine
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
        let preferences = AssistantPreferences(services: .init(answering: service, keeping: service, availability: { .ready }))
        preferences.enabled = true
        return preferences
    }

    private func load(_ tab: BrowserTab, title: String, body: String, address: String = "https://example.test/") async throws {
        tab.webView.loadHTMLString("<!doctype html><title>\(title)</title><body>\(body)", baseURL: URL(string: address))
        try await eventually("fixture loaded", scaleForWebKit: true) { !tab.isLoading && tab.title == title }
    }

    func testTestingControllerNeverUsesTheEngineOrItsKeychain() {
        let controller = BrowserController(testing: true)
        defer { controller.shutdown() }
        for preferences in [controller.assistantPreferences, AssistantPreferences.shared] {
            XCTAssertTrue(preferences.services.answering is AssistantServices.TestService)
            XCTAssertTrue(preferences.services.keeping is AssistantServices.TestService)
            XCTAssertEqual(preferences.availability, .unsupported)
            XCTAssertTrue(preferences.usable.isEmpty)
        }
    }

    @MainActor @Observable final class Device { var state = PageSummary.Availability.off }

    func testAvailabilityAndServiceDefaultsFollowLiveChanges() throws {
        let device = Device(), service = Service()
        let preferences = AssistantPreferences(services: .init(answering: service, keeping: service, availability: { device.state }))
        XCTAssertTrue(preferences.deviceDetail.contains("turned off"))
        XCTAssertNil(preferences.defaultModel)
        device.state = .preparing
        XCTAssertTrue(preferences.deviceDetail.contains("downloading"))
        try preferences.save("fixture", for: .openAI)
        XCTAssertEqual(preferences.defaultModel, AssistantEngine.defaultModel(for: .openAI))
        try preferences.save("fixture", for: .anthropic)
        XCTAssertEqual(preferences.defaultModel, AssistantEngine.defaultModel(for: .anthropic))
        device.state = .ready
        XCTAssertEqual(preferences.defaultModel, AssistantEngine.defaultModel(for: .onDevice))
        let controller = BrowserController(testing: true)
        defer { controller.shutdown() }
        preferences.enabled = true
        let tab = try XCTUnwrap(controller.session.selectedTab)
        let conversation = AssistantConversation(tab: tab, session: controller.session, preferences: preferences)
        conversation.remove(tab.id)
        conversation.draft = "Local question"
        device.state = .unsupported
        XCTAssertTrue(preferences.deviceDetail.contains("can’t use"))
        XCTAssertFalse(preferences.usable.contains { $0.service == .onDevice })
        XCTAssertEqual(conversation.model?.service, .onDevice)
        XCTAssertFalse(conversation.modelAvailable)
        conversation.send()
        XCTAssertTrue(conversation.turns.isEmpty)
        XCTAssertEqual(conversation.draft, "Local question")
        device.state = .ready
        XCTAssertTrue(conversation.modelAvailable)
    }

    func testFollowUpMessagePlacementAndProviderPrefixes() async throws {
        enum Change: CaseIterable { case same, add, remove, replace, closed, failed, declined }
        for change in Change.allCases {
            let controller = BrowserController(testing: true), service = Service()
            defer { controller.shutdown() }
            let session = controller.session, tab = try XCTUnwrap(session.selectedTab)
            controller.assistantPreferences = preferences(service)
            let conversation = try XCTUnwrap(controller.conversation(for: tab))
            try await load(tab, title: "Ferry", body: "First page")
            let extra = session.addTab(select: false, load: false)
            if change == .add || change == .closed {
                try await load(extra, title: "Train", body: "Second page", address: "https://other.test/")
            }
            if change == .closed { conversation.attach(extra) }
            func ask(_ question: String, count: Int) async throws -> AssistantConversation.Turn {
                conversation.draft = question
                conversation.send()
                try await eventually("request \(count) for \(change)") { service.calls.count == count }
                return try XCTUnwrap(conversation.turns.last)
            }
            let first = try await ask("When?", count: 1)
            let page = try XCTUnwrap(first.pages.first)
            let initial = AssistantMessage(id: first.id, role: .person, text: "When?", pages: first.pages)
            XCTAssertEqual(service.calls[0], [initial])
            if change == .declined {
                service.last?.yield(.text("Provisional"))
                try await eventually("provisional text") { first.answer.text == "Provisional" }
                service.last?.finish(throwing: AssistantProblem.declined)
            } else if change == .failed {
                service.last?.finish(throwing: AssistantProblem.offline)
            } else {
                service.last?.yield(.text("Noon"))
                service.last?.finish()
            }
            try await eventually("first answer") { !conversation.state.busy }
            switch change {
            case .add: conversation.attach(extra)
            case .remove: conversation.remove(tab.id)
            case .replace: try await load(tab, title: "New ferry", body: "Changed page")
            case .closed: session.closeTab(extra.id)
            case .failed, .declined: XCTAssertTrue(first.answer.text.isEmpty)
            case .same: break
            }
            let next = try await ask("Where?", count: 2)
            let answer = AssistantMessage(id: first.answerID, role: .assistant, text: "Noon")
            var question = AssistantMessage(id: next.id, role: .person, text: "Where?")
            var previous = initial
            switch change {
            case .same, .add:
                if change == .add {
                    let added = try XCTUnwrap(next.pages.last)
                    XCTAssertEqual(added.text, "Second page")
                    question.pages = [added]
                }
                try checkProviderPrefix(service.calls[0], service.calls[1])
            case .remove, .replace:
                previous.pages = []
                if change == .replace {
                    let changed = try XCTUnwrap(next.pages.first)
                    XCTAssertNotEqual(changed.id, page.id)
                    XCTAssertEqual(changed.text, "Changed page")
                    question.pages = [changed]
                }
            case .closed:
                XCTAssertEqual(initial.pages.count, 2)
                previous.pages = [page]
            case .failed, .declined:
                question.pages = [page]
            }
            XCTAssertEqual(service.calls[1], change == .failed || change == .declined ? [question] : [previous, answer, question])
            XCTAssertEqual(first.pages, initial.pages, "Changing attachments must leave the original chips intact.")
            if change == .remove {
                service.last?.yield(.text("Pier"))
                service.last?.finish()
                try await eventually("answer in the gap") { !conversation.state.busy }
                conversation.attach(tab)
                let third = try await ask("Again?", count: 3)
                XCTAssertEqual(service.calls[2], [previous, answer, question,
                    .init(id: next.answerID, role: .assistant, text: "Pier"),
                    .init(id: third.id, role: .person, text: "Again?", pages: [page])])
            }
            conversation.stop()
        }
    }

    private func checkProviderPrefix(_ initial: [AssistantMessage], _ next: [AssistantMessage]) throws {
        for provider in [AssistantService.anthropic, .openAI] {
            func body(_ messages: [AssistantMessage]) throws -> Data {
                let request = try AssistantRequest.make(messages, model: AssistantEngine.defaultModel(for: provider),
                                                        credential: AssistantCredential(key: "fixture"))
                return try XCTUnwrap(request.httpBody)
            }
            let first = try body(initial)
            let nextField = provider == .anthropic ? "model" : "instructions"
            let end = try XCTUnwrap(first.range(of: Data("],\"\(nextField)\":".utf8))).lowerBound
            XCTAssertTrue(try body(next).starts(with: first[..<end]))
        }
    }

    func testServiceProblemsAndLiteralEmphasisMarkers() {
        func reason(_ error: AssistantProblem, _ service: AssistantService) -> String {
            AssistantConversation.reason(error, service: service)
        }
        XCTAssertTrue(reason(.notAvailable, .onDevice).contains("Apple Intelligence"))
        XCTAssertTrue(reason(.notAvailable, .openAI).contains("keychain"))
        XCTAssertTrue(reason(.busy(retryAfter: 12), .anthropic).contains("12 seconds"))
        XCTAssertTrue(reason(.busy(retryAfter: 90), .anthropic).contains("2 minutes"))
        XCTAssertTrue(reason(.busy(retryAfter: nil), .anthropic).contains("moment"))
        let line = AssistantMarkdown().inline("foo_bar_baz and 2*3*4. _Yes_ and *also* **bold**.")
        XCTAssertEqual(String(line.characters), "foo_bar_baz and 2*3*4. Yes and also bold.")
        XCTAssertEqual(line.runs.filter { $0.inlinePresentationIntent == .emphasized }.count, 2)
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

    func testExcerptNoteBelongsToTheLocalAnswer() async throws {
        let controller = BrowserController(testing: true), service = Service()
        defer { controller.shutdown() }
        controller.assistantPreferences = preferences(service)
        let session = controller.session, tab = try XCTUnwrap(session.selectedTab)
        try await load(tab, title: "The coastal path", body: "The last ferry leaves the old quay at four.")
        let conversation = AssistantConversation(tab: tab, session: session, preferences: controller.assistantPreferences)
        conversation.draft = "When should I catch the ferry back?"
        conversation.send()
        try await eventually("request") { service.calls.count == 1 }
        let turn = try XCTUnwrap(conversation.turns.first)
        XCTAssertNil(turn.readingNote)
        service.last?.yield(.readExcerpts)
        service.last?.yield(.text("The last ferry leaves the old quay at **4 pm**."))
        service.last?.finish()
        try await eventually("answer") { conversation.state == .done }
        XCTAssertEqual(turn.readingNote, "Apple Intelligence read parts of this page. Check important details.")
        if ProcessInfo.processInfo.environment["ORIV_CAPTURE_ASSISTANT"] == "1" {
            for appearance in [BrowserAppearance.light, .dark] {
                let panel = AssistantPanel(controller: controller, conversation: conversation)
                    .frame(width: 390, height: 520).background(appearance.theme.surface).browserAppearance(appearance)
                let host = NSHostingController(rootView: panel)
                let window = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 390, height: 520),
                                                     styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentViewController = host
                window.appearance = NSAppearance(named: appearance == .light ? .aqua : .darkAqua)
                BackgroundUIMode.show(window, key: false)
                defer { window.close() }
                try await Task.sleep(for: .milliseconds(300))
                host.view.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(host.view.bitmapImageRepForCachingDisplay(in: host.view.bounds))
                host.view.cacheDisplay(in: host.view.bounds, to: bitmap)
                let shot = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])), uniformTypeIdentifier: "public.png")
                shot.name = appearance == .light ? "excerpt-light" : "excerpt-dark"
                shot.lifetime = .keepAlways
                add(shot)
            }
        }
        let page = try XCTUnwrap(turn.pages.first)
        turn.pages.append(page)
        XCTAssertEqual(turn.readingNote, "Apple Intelligence read parts of these pages. Check important details.")
        for provider in [AssistantService.anthropic, .openAI] {
            let cloud = AssistantConversation.Turn(question: "Question", model: AssistantEngine.defaultModel(for: provider), attachments: [])
            cloud.pages = [page]
            cloud.readExcerpts = true
            XCTAssertNil(cloud.readingNote)
        }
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
            let sentPages = try XCTUnwrap(service.calls.last).flatMap(\.pages)
            XCTAssertEqual(sentPages, conversation.turns.last?.pages)
            if index == 2 { XCTAssertTrue(sent.pages.isEmpty) }
            XCTAssertEqual(reads, index <= 2 ? 1 : 2)
            if index <= 2 {
                let page = try XCTUnwrap(sentPages.first)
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

    func testChatGPTCallbackInTheMacSandbox() async throws {
        let attempt = ChatGPTAttempt(host: "local", client: "issued", consent: false)
        let listener = ChatGPTLoopback(attempt)
        let callback = try await listener.wait(timeout: .seconds(3)) { url in
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            guard let uri = items?.first(where: { $0.name == "redirect_uri" })?.value,
                  let local = URL(string: uri + "?code=example&state=" + attempt.state),
                  local.host == "127.0.0.1", local.scheme == "http", local.path == "/auth/callback" else {
                throw AssistantProblem.planRegistration
            }
            Task {
                let session = URLSession(configuration: .ephemeral)
                defer { session.invalidateAndCancel() }
                _ = try? await session.data(from: local)
            }
        }
        XCTAssertTrue(callback.client == "issued" && callback.code == "example")
    }

    func testPlanAndKeyDefaultsStaySeparate() throws {
        let service = Service()
        let suite = "AssistantTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let services = AssistantServices(answering: service, keeping: service, availability: { .ready })
        defaults.set("gpt-6.2-sol", forKey: "assistantModel")
        let preferences = AssistantPreferences(services: services, defaults: defaults)
        try preferences.save("fixture", for: .openAI)
        XCTAssertEqual(preferences.defaultModel, AssistantEngine.defaultModel(for: .openAI))
        let choice = AssistantModel(service: .openAI, id: "chatgpt:fixture:gpt-6.2-sol", name: "Sol · ChatGPT")
        preferences.model = choice
        let reopened = AssistantPreferences(services: services, defaults: defaults)
        XCTAssertEqual(reopened.defaultModel?.id, choice.id)
        XCTAssertTrue(reopened.saved.contains(.openAI))
        XCTAssertFalse(reopened.usable.contains(choice))
        XCTAssertNil(reopened.services.plan)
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
