import AppKit
import BrowserCore
import BrowserEngine
import XCTest
@testable import PersonalBrowser

/// Links from other apps that ask where to open, and those that don't.
@MainActor final class LinkQuestionTests: BackgroundUITestCase {
    private final class Window: BackgroundUIMode.Window {
        var minimized = false
        override var isMiniaturized: Bool { minimized }
    }
    private let signIn = URL(string: "http://127.0.0.1:8768/verify?token=secret-1")!
    private let invite = URL(string: "http://127.0.0.1:8768/invite?code=secret-2")!
    private let plain = URL(string: "http://127.0.0.1:8768/one")!
    private var profiles: BrowserProfiles!
    private var window: Window!
    private var home: BrowserProfile!, work: BrowserProfile!

    /// Called first in every test. The base class's own setup checks that no window reaches a display.
    private func start() throws {
        profiles = BrowserProfiles(testing: true)
        home = profiles.active
        work = try profiles.create(name: "Work", color: .ocean, symbol: .work)
        window = Window(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
                        styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        BackgroundUIMode.show(window)
        profiles.linkQuestionWindow = { [weak window] in window }
        addTeardownBlock { @MainActor [profiles, window] in profiles?.shutdown(); window?.close() }
    }

    private var session: BrowserSession { profiles.controller.session }
    private func addresses(_ controller: BrowserController? = nil) -> [URL] { (controller?.session ?? session).tabs.compactMap(\.url) }
    private func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    private func all<V: NSView>(_ type: V.Type) -> [V] { window.attachedSheet?.contentView.map(views)?.compactMap { $0 as? V } ?? [] }
    private func button(_ title: String) -> NSButton? { all(NSButton.self).first { $0.title == title } }
    private func question(from app: String? = nil, file: StaticString = #filePath, line: UInt = #line) async throws -> NSWindow {
        try await eventually("the question", file: file, line: line) {
            self.button("Private Tab") != nil && (app == nil || self.all(NSTextField.self).contains { $0.stringValue.contains("It comes from \(app!).") })
        }
        return try XCTUnwrap(window.attachedSheet)
    }
    private func answer(_ title: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        let sheet = try await question(file: file, line: line)
        try XCTUnwrap(button(title), title, file: file, line: line).performClick(nil)
        try await eventually("the question goes", file: file, line: line) { self.window.attachedSheet !== sheet }
    }
    private func key(_ text: String, _ modifiers: NSEvent.ModifierFlags = [], code: UInt16 = 0) throws {
        let sheet = try XCTUnwrap(window.attachedSheet)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: sheet.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
        XCTAssertTrue(sheet.performKeyEquivalent(with: event), text)
    }
    /// Time for a question that shouldn't come to appear.
    private func noQuestion(file: StaticString = #filePath, line: UInt = #line) async throws {
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertNil(window.attachedSheet, file: file, line: line)
    }

    func testAOneTimeLinkLoadsNothingUntilTheAnswer() async throws {
        try start()
        profiles.handleIncomingURL(signIn, sourceName: "Mail")
        _ = try await question()
        XCTAssertEqual(addresses(), []); XCTAssertEqual(session.tabs.count, 1)
        let shown = all(NSTextField.self).map(\.stringValue)
        XCTAssertTrue(shown.contains("Where should the link to http://127.0.0.1:8768 open?"), "\(shown)")
        XCTAssertTrue(shown.contains { $0.hasPrefix("It comes from Mail.") })
        XCTAssertFalse(shown.contains { $0.contains("secret") || $0.contains("verify") }, "The address can hold the sign-in")
        XCTAssertFalse(String(data: try JSONEncoder().encode(session.snapshot()), encoding: .utf8)?.contains("secret") ?? true)
        XCTAssertTrue(window.attachedSheet?.defaultButtonCell?.controlView === button("Open in Personal"), "Return chooses the current profile")

        try await answer("Open in Personal")
        try await eventually("it opens") { self.addresses() == [self.signIn] }
        XCTAssertEqual(session.selectedTab?.isPrivate, false); XCTAssertNil(session.selectedTab?.privateLink)
        XCTAssertEqual(profiles.linkQuestions.waiting, [])
    }

    func testPrivateTabAndCancelWithTheKeyboard() async throws {
        try start()
        profiles.handleIncomingURL(signIn, sourceName: "Mail")
        _ = try await question()
        try key("p", .command)
        try await eventually("it opens privately") { self.session.selectedTab?.url == self.signIn }
        XCTAssertEqual(session.selectedTab?.isPrivate, true); XCTAssertEqual(session.selectedTab?.privateLink?.sourceName, "Mail")

        profiles.handleIncomingURL(invite)
        _ = try await question()
        try key("\u{1b}", code: 53)
        try await eventually("the question goes") { self.window.attachedSheet == nil && self.profiles.linkQuestions.waiting.isEmpty }
        XCTAssertEqual(addresses(), [signIn], "Nothing opens")
    }

    func testAnotherProfile() async throws {
        try start()
        profiles.handleIncomingURL(signIn)
        _ = try await question()
        let menu = try XCTUnwrap(all(NSPopUpButton.self).first)
        XCTAssertEqual(menu.itemTitles, ["Personal", "Work"]); XCTAssertEqual(menu.titleOfSelectedItem, "Personal")
        XCTAssertEqual(menu.accessibilityLabel(), "Profile")
        try key("2", .command)
        XCTAssertEqual(menu.titleOfSelectedItem, "Work")
        try await answer("Open in Work")
        try await eventually("it opens in Work") { self.profiles.active.id == self.work.id }
        XCTAssertEqual(addresses(), [signIn])
        XCTAssertEqual(addresses(profiles.loadedController(home.id)), [])
    }

    func testSeveralLinksAskInTurnAndARepeatAsksOnce() async throws {
        try start()
        for (url, app) in [(signIn, "Mail"), (signIn, "Notes"), (plain, "Mail"), (invite, "Chat"), (signIn, "Mail")] {
            profiles.handleIncomingURL(url, sourceName: app)
        }
        XCTAssertEqual(addresses(), [plain], "A plain link doesn't wait for the others")
        XCTAssertEqual(profiles.linkQuestions.waiting.map(\.url), [signIn, invite])
        _ = try await question(from: "Mail")
        try await answer("Open in Personal")
        _ = try await question(from: "Chat")
        XCTAssertEqual(addresses(), [plain, signIn])
        try await answer("Private Tab")
        try await eventually("both are open, once") { self.addresses() == [self.plain, self.signIn, self.invite] }
        try await noQuestion()
        // Once it's answered, the same link is a new one.
        profiles.handleIncomingURL(signIn)
        try await answer("Cancel")
    }

    func testRulesTheSettingAndHandoffNeverAsk() async throws {
        try start()
        let chat = LinkSource(id: "com.example.chat", name: "Chat")
        profiles.linkRules = [LinkRule(source: chat, destination: .privately)]
        profiles.handleIncomingURL(signIn, sourceName: chat.name, sourceID: chat.id)
        XCTAssertEqual(addresses(), [signIn]); XCTAssertEqual(session.selectedTab?.isPrivate, true)
        profiles.openExternalLinksPrivately = false
        profiles.handleIncomingURL(invite)
        XCTAssertEqual(addresses(), [signIn, invite]); XCTAssertEqual(session.selectedTab?.isPrivate, false)
        profiles.openExternalLinksPrivately = true
        let page = try XCTUnwrap(ContinuityPage(url: invite, title: "Invitation", profile: home, isPrivate: false))
        profiles.receiveHandoff(page, ready: { true }, waits: { false })
        try await eventually("the handed-off page opens") { self.addresses().count == 3 }
        try await noQuestion()
        XCTAssertEqual(profiles.linkQuestions.waiting, [])
        XCTAssertEqual(LinkRulesGroup.answer(signIn.absoluteString, from: nil, profiles: profiles),
                       "No rule matches, and it may sign you in or work only once, so Oriv asks first.")
    }

    func testTheQuestionWaitsForTheWindow() async throws {
        try start()
        // A launch: the link comes before the window.
        var isOpen = false
        profiles.linkQuestionWindow = { [weak window] in isOpen ? window : nil }
        profiles.handleIncomingURL(signIn)
        try await noQuestion()
        isOpen = true
        try await answer("Cancel")
        try await eventually("it's answered") { self.profiles.linkQuestions.waiting.isEmpty }

        window.orderOut(nil)
        profiles.handleIncomingURL(signIn)
        try await noQuestion()
        window.minimized = true
        BackgroundUIMode.show(window)
        try await noQuestion()
        // Another sheet is being used.
        window.minimized = false
        BackgroundUIMode.show(window)
        let sheet = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false; defer { sheet.close() }
        window.beginSheet(sheet) { _ in }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(window.attachedSheet === sheet); XCTAssertNil(button("Private Tab"))
        XCTAssertEqual(addresses(), [])
        window.endSheet(sheet)
        XCTAssertTrue(window.isVisible)
        try await answer("Private Tab")
        try await eventually("it opens") { self.addresses() == [self.signIn] }
    }

    func testAQuestionThatGoesWithoutAnAnswerComesBack() async throws {
        try start()
        profiles.handleIncomingURL(signIn)
        let first = try await question()
        window.endSheet(first, returnCode: .stop)
        try await eventually("it comes back") { self.button("Private Tab") != nil && self.window.attachedSheet !== first }
        XCTAssertEqual(addresses(), [])
        try await answer("Private Tab")
        try await eventually("it opens") { self.addresses() == [self.signIn] }
    }

    func testAProfileThatGoesMeanwhileTakesNoLink() async throws {
        try start()
        profiles.handleIncomingURL(signIn)
        _ = try await question()
        try key("2", .command)
        try profiles.archive(work.id)
        try await answer("Open in Work")
        try await eventually("a notice says so") { self.profiles.controller.pageNotice?.message == OrivStrings.linkProfileGone }
        XCTAssertEqual(addresses(), []); XCTAssertEqual(profiles.active.id, home.id)
    }

    func testASmallWindowFollowsTheAnswer() async throws {
        try start()
        profiles.opensLinksInSmallWindow = true
        profiles.handleIncomingURL(signIn, sourceName: "Mail")
        _ = try await question()
        XCTAssertTrue(profiles.smallWindows.open.isEmpty)
        try await answer("Open in Personal")
        try await eventually("the small window opens") { self.profiles.smallWindows.open.count == 1 }
        XCTAssertEqual(profiles.smallWindows.open.first?.tab.isPrivate, false)
        XCTAssertEqual(profiles.smallWindows.open.first?.controller.profile?.id, home.id)
        profiles.handleIncomingURL(invite, sourceName: "Mail")
        try await answer("Private Tab")
        try await eventually("a private one opens") { self.profiles.smallWindows.open.contains { $0.tab.isPrivate } }
        XCTAssertEqual(addresses(), [])
    }

    func testQuittingDropsTheQuestions() async throws {
        try start()
        profiles.handleIncomingURL(signIn); profiles.handleIncomingURL(invite)
        let sheet = try await question()
        XCTAssertFalse(sheet.preventsApplicationTerminationWhenModal)
        profiles.shutdown()
        try await eventually("the question goes") { self.window.attachedSheet == nil }
        try await noQuestion()
        XCTAssertEqual(profiles.linkQuestions.waiting, []); XCTAssertEqual(addresses(), [])
    }

    func testAUserNameInTheAddressIsLeftOut() throws {
        try start()
        profiles.handleIncomingURL(try XCTUnwrap(URL(string: "http://name:word@127.0.0.1:8768/one")))
        XCTAssertEqual(addresses(), [plain])
        profiles.handleIncomingURL(try XCTUnwrap(URL(string: "http://name@/")))
        XCTAssertEqual(addresses(), [plain])
        XCTAssertEqual(profiles.controller.pageNotice?.message, OrivStrings.linkAddressProblem)
    }
}
