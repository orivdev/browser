import AppKit
import BrowserCore
import BrowserEngine
import XCTest
@testable import PersonalBrowser

@MainActor final class CommandBarTests: XCTestCase {
    private var settingsOpened = 0
    private var privateWindowsOpened = 0

    private func commands(_ controller: BrowserController, profiles: BrowserProfiles? = nil) -> [OrivCommand] {
        OrivCommandRegistry.commands(OrivCommandContext(controller: controller, profiles: profiles,
                                                        openPrivateWindow: { [weak self] in self?.privateWindowsOpened += 1 },
                                                        openSettings: { [weak self] in self?.settingsOpened += 1 }))
    }

    private func update(_ model: CommandBarModel, _ controller: BrowserController, query: String) async {
        model.query = query
        await model.update(session: controller.session, commands: commands(controller), isPrivate: controller.commandBarIsPrivate)
    }

    /// Commands run on the next main-queue turn, after the bar closes.
    private func drainMain() async {
        let done = expectation(description: "main queue")
        DispatchQueue.main.async { done.fulfill() }
        await fulfillment(of: [done], timeout: 2)
    }

    func testClosingAPrivateWindowReleasesCommandActions() async throws {
        let profiles = BrowserProfiles(testing: true); defer { profiles.shutdown() }
        let id = profiles.createPrivateWindow()
        weak var closed: BrowserController?
        do {
            let controller = try XCTUnwrap(profiles.privateWindows[id])
            closed = controller
            controller.showCommandBar()
            await update(controller.commandBar, controller, query: "")
            XCTAssertFalse(controller.commandBar.rows.isEmpty)
            profiles.endPrivateWindow(id)
        }
        await drainMain()
        XCTAssertNil(closed)
    }

    func testDeferredNewTabDoesNotRunInTheProfileJustLeft() async throws {
        let profiles = BrowserProfiles(testing: true); defer { profiles.shutdown() }
        let home = profiles.controller
        let work = try profiles.create(name: "Work", color: .ocean, symbol: .work)
        home.showCommandBar()
        await update(home.commandBar, home, query: "")
        let row = try XCTUnwrap(home.commandBar.rows.first { $0.id == "command-new-private-tab" })
        home.runCommandBarRow(row, background: false)
        try profiles.select(work.id)
        await drainMain()
        XCTAssertFalse(home.session.tabs.contains(where: \.isPrivate))
    }

    func testEscapeClosesTheBarWithoutMakingATab() {
        let controller = BrowserController(testing: true)
        let count = controller.session.tabs.count
        controller.showCommandBar()
        XCTAssertTrue(controller.commandBarPresented)
        controller.dismissCommandBar()
        XCTAssertFalse(controller.commandBarPresented)
        XCTAssertEqual(controller.session.tabs.count, count, "⌘T then Esc leaves no tab behind")
    }

    func testEmptyBarListsRecentTabsNewestFirstThenSuggestedCommands() async throws {
        let controller = BrowserController(testing: true)
        let session = controller.session
        let a = session.addTab(url: URL(string: "https://a.example/"), select: false, load: false)
        let b = session.addTab(url: URL(string: "https://b.example/"), select: false, load: false)
        let c = session.addTab(url: URL(string: "https://c.example/"), select: false, load: false)
        for tab in [a, c, b] { session.selectTab(tab.id) }
        let model = CommandBarModel()
        await update(model, controller, query: "")
        let tabIDs = model.rows.compactMap { row -> UUID? in if case .tab(let id, _) = row.kind { id } else { nil } }
        XCTAssertEqual(tabIDs, [c.id, a.id], "Most recent first, leaving out the tab you're on")
        XCTAssertTrue(model.rows.prefix(2).allSatisfy { $0.group == .recentTabs })
        XCTAssertTrue(model.rows.dropFirst(2).allSatisfy { $0.group == .suggested })
        XCTAssertTrue(model.rows.contains { $0.id == "command-new-private-tab" })
        XCTAssertEqual(model.selected, 0)
    }

    func testTypedAddressComesFirstAndOpensInANewTabOrBehind() async throws {
        let controller = BrowserController(testing: true)
        let session = controller.session
        let original = try XCTUnwrap(session.selectedTabID)
        let model = CommandBarModel()
        await update(model, controller, query: "example.test/page")
        let top = try XCTUnwrap(model.rows.first)
        guard case .open(let url) = top.kind else { return XCTFail("Expected the typed address first, got \(top.kind)") }
        XCTAssertEqual(url.absoluteString, "https://example.test/page")
        XCTAssertEqual(top.title, "Open example.test/page")
        XCTAssertEqual(model.rows.last?.group, .search, "Searching what was typed stays available last")

        controller.showCommandBar()
        let count = session.tabs.count
        controller.runCommandBarRow(top, background: true)
        XCTAssertFalse(controller.commandBarPresented)
        XCTAssertEqual(session.tabs.count, count + 1)
        XCTAssertEqual(session.selectedTabID, original, "⌘Return opens it behind the current tab")
        XCTAssertEqual(session.tabs.last?.url, url)

        controller.showCommandBar()
        controller.runCommandBarRow(top, background: false)
        XCTAssertEqual(session.tabs.count, count + 2)
        XCTAssertNotEqual(session.selectedTabID, original, "Return opens and selects a new tab")
        XCTAssertFalse(session.selectedTab?.isPrivate ?? true)
    }

    func testPartlyTypedSiteOpensANewTabEvenWhenATabAlreadyShowsIt() async throws {
        let controller = BrowserController(testing: true)
        let session = controller.session
        let open = session.addTab(url: URL(string: "https://chat.example/c/first-chat"), select: false, load: false)
        let model = CommandBarModel()
        await update(model, controller, query: "chat.ex")
        let top = try XCTUnwrap(model.rows.first)
        guard case .open(let url) = top.kind else { return XCTFail("Expected the completed site first, got \(top.kind)") }
        XCTAssertEqual(url.absoluteString, "https://chat.example/")
        XCTAssertEqual(top.title, "Open chat.example")
        XCTAssertEqual(top.verb, "Open in new tab")
        let second = try XCTUnwrap(model.rows.dropFirst().first)
        guard case .tab(let id, _) = second.kind else { return XCTFail("The open tab follows, got \(second.kind)") }
        XCTAssertEqual(id, open.id)

        controller.showCommandBar()
        let count = session.tabs.count
        controller.runCommandBarRow(top, background: false)
        XCTAssertEqual(session.tabs.count, count + 1, "Return opens a fresh tab instead of switching")
        XCTAssertNotEqual(session.selectedTabID, open.id)
    }

    func testAPageCannotTakeTheKeyboardWhileTheBarIsOpen() throws {
        let controller = BrowserController(testing: true)
        defer { controller.shutdown() }
        let page = try XCTUnwrap(controller.session.addTab(url: URL(string: "https://chat.example/"), load: false).webView
                                 as? PasswordContextWebView)
        let window = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
                                             backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; defer { window.close() }
        window.contentView = page
        controller.showCommandBar()
        window.makeFirstResponder(nil)
        window.makeFirstResponder(page)
        XCTAssertFalse(window.firstResponder === page, "A page focusing itself as it loads leaves the bar's field alone")
        controller.dismissCommandBar(restoreFocus: false)
        XCTAssertTrue(window.makeFirstResponder(page))
    }

    func testOrdinaryWordsSearchFirstSoReturnNeverOpensAnUnrelatedPage() async throws {
        let controller = BrowserController(testing: true)
        let model = CommandBarModel()
        await update(model, controller, query: "quiet mountain lakes")
        let first = try XCTUnwrap(model.rows.first)
        guard case .search(let url, let provider, nil) = first.kind else { return XCTFail("Expected search first") }
        XCTAssertEqual(provider, controller.session.settings.searchEngine.rawValue)
        XCTAssertEqual(url, controller.session.settings.searchEngine.searchURL("quiet mountain lakes"))
        XCTAssertEqual(model.selectedRow?.id, first.id)
    }

    func testStrongCommandMatchIsTheTopHitAndRunsAfterTheBarCloses() async throws {
        let controller = BrowserController(testing: true)
        let model = CommandBarModel()
        await update(model, controller, query: "settings")
        let top = try XCTUnwrap(model.rows.first)
        XCTAssertEqual(top.group, .topHit)
        XCTAssertEqual(top.id, "command-settings")
        XCTAssertFalse(model.rows.dropFirst().contains { $0.id == "command-settings" }, "Not listed twice")

        controller.showCommandBar()
        let count = controller.session.tabs.count
        controller.runCommandBarRow(top, background: true)
        XCTAssertFalse(controller.commandBarPresented)
        XCTAssertEqual(settingsOpened, 0, "Commands wait until the bar has closed")
        await drainMain()
        XCTAssertEqual(settingsOpened, 1)
        XCTAssertEqual(controller.session.tabs.count, count, "Commands never make a tab of their own")
    }

    func testTabTurnsAKeywordIntoASiteSearch() async throws {
        let controller = BrowserController(testing: true)
        let model = CommandBarModel()
        await update(model, controller, query: "yt")
        XCTAssertEqual(model.siteMatch?.name, "YouTube")
        XCTAssertTrue(model.enterScope())
        XCTAssertEqual(model.scope?.name, "YouTube")
        XCTAssertEqual(model.query, "")
        XCTAssertNil(model.siteMatch, "No second hint inside a site search")
        await update(model, controller, query: "")
        XCTAssertTrue(model.rows.isEmpty)
        await update(model, controller, query: "lo-fi beats")
        XCTAssertEqual(model.rows.count, 1)
        XCTAssertEqual(model.rows.first?.url?.absoluteString, "https://www.youtube.com/results?search_query=lo-fi%20beats")
        model.leaveScope()
        XCTAssertNil(model.scope)
        await update(model, controller, query: "ordinary")
        XCTAssertFalse(model.enterScope(), "Tab does nothing without a site match")
    }

    func testPrivateTabsKeepTheBarPrivate() async throws {
        let controller = BrowserController(testing: true)
        let session = controller.session
        let privateTab = session.addTab(isPrivate: true)
        controller.showCommandBar()
        XCTAssertTrue(controller.commandBarIsPrivate)
        let model = CommandBarModel()
        await update(model, controller, query: "example.test")
        let top = try XCTUnwrap(model.rows.first)
        controller.runCommandBarRow(top, background: true)
        XCTAssertEqual(session.selectedTabID, privateTab.id)
        XCTAssertTrue(session.tabs.last?.isPrivate == true, "A private bar opens private tabs")
        XCTAssertTrue(model.rows.allSatisfy { $0.group != .history && $0.group != .bookmarks })
    }

    func testRegistryOnlyOffersCommandsThatCanRun() throws {
        let controller = BrowserController(testing: true)
        let blank = commands(controller).map(\.id)
        XCTAssertFalse(blank.contains("reload"), "No page, so nothing to reload")
        XCTAssertFalse(blank.contains("appearance-\(controller.appearance.rawValue)"), "The current appearance isn't offered")
        XCTAssertTrue(blank.contains("new-private-tab"))
        XCTAssertFalse(blank.contains("new-private-window"), "Needs the app's profiles")
        XCTAssertEqual(Set(blank).count, blank.count, "Command ids are unique")
        let session = controller.session
        session.selectTab(session.addTab(url: URL(string: "https://page.example/"), select: false, load: false).id)
        let page = commands(controller).map(\.id)
        XCTAssertTrue(page.contains("reload"))
        XCTAssertTrue(page.contains("copy-link"))
        XCTAssertEqual(Set(page).count, page.count)
    }

    func testFieldKeysMapToCommandBarActions() {
        typealias C = CommandBarField.Coordinator
        XCTAssertEqual(C.key(for: #selector(NSResponder.insertNewline(_:)), text: "x"), .submit(background: false))
        XCTAssertEqual(C.key(for: #selector(NSResponder.moveDown(_:)), text: ""), .move(1))
        XCTAssertEqual(C.key(for: #selector(NSResponder.moveUp(_:)), text: ""), .move(-1))
        XCTAssertEqual(C.key(for: #selector(NSResponder.insertTab(_:)), text: "yt"), .tab)
        XCTAssertEqual(C.key(for: #selector(NSResponder.deleteBackward(_:)), text: ""), .deleteWhenEmpty)
        XCTAssertNil(C.key(for: #selector(NSResponder.deleteBackward(_:)), text: "a"), "Ordinary Backspace edits text")
        XCTAssertEqual(C.key(for: #selector(NSResponder.cancelOperation(_:)), text: "a"), .cancel)
        XCTAssertNil(C.key(for: #selector(NSResponder.moveLeft(_:)), text: "a"))
    }
}
