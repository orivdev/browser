import BrowserCore
import BrowserEngine
import WebKit
import XCTest
#if os(macOS)
@testable import PersonalBrowser
#else
@testable import OrivMobile
#endif

/// When a page may ask to open another app. Nothing here opens one: the tests only note what would be asked.
@MainActor final class AppLinkTests: XCTestCase {
    private let server = "http://127.0.0.1:8768"
    private var session: BrowserSession!
    private var asked: [String] = []
    private var delegates: [any SessionWebUIDelegate] = []
    private var detach: [() -> Void] = []

    override func setUp() async throws {
        session = BrowserSession(dataStore: .nonPersistent(), adBlocker: AdBlocker(defaults: nil), settings: BrowserSettings(defaults: nil))
        asked = []
        session.handleExternalURL = { [weak self] url, _ in self?.asked.append(url.absoluteString) }
        session.configureWebView = { [weak self] view, tab in
            guard let self, let session else { return }
            #if os(macOS)
            let delegate = MacWebUIDelegate(session: session, tab: tab)
            #else
            let delegate = MobileWebDelegate(session: session, tab: tab)
            #endif
            view.uiDelegate = delegate
            delegates.append(delegate)
        }
    }
    override func tearDown() async throws {
        detach.forEach { $0() }; detach = []
        session.shutdown(); session = nil; delegates = []
    }

    private func open(_ path: String, select: Bool = true) async throws -> BrowserTab {
        let tab = session.addTab(url: try XCTUnwrap(URL(string: server + path)), select: select, load: false)
        detach.append(try mountWebFixture(tab))
        tab.navigate(to: try XCTUnwrap(tab.url))
        try await waitForFixtureCondition("the page", timeout: 25) { tab.title == "App links" && !tab.isLoading }
        return tab
    }
    private func click(_ id: String, in tab: BrowserTab) async throws {
        #if os(iOS)
        tab.personTapped()
        #endif
        _ = try? await tab.webView.evaluateJavaScript("document.getElementById('\(id)').click(); 0")
    }
    private func arrives(_ links: [String], file: StaticString = #filePath, line: UInt = #line) async throws {
        try await waitForFixtureCondition("\(links)", timeout: 15, file: file, line: line) { self.asked == links }
    }
    /// Long enough for every script in the fixture to have tried more than once.
    private func nothingMore(_ links: [String] = [], file: StaticString = #filePath, line: UInt = #line) async throws {
        try await Task.sleep(for: .milliseconds(1_200))
        XCTAssertEqual(asked, links, file: file, line: line)
    }

    func testEveryKindOfClickAsks() async throws {
        let tab = try await open("/app-links"), tabs = session.tabs.count
        var links: [String] = []
        for (id, link) in [("link", "example-app://link"), ("blank", "example-app://blank"), ("mail", "mailto:ana@example.test"),
                           ("button", "example-app://button"), ("window", "example-app://window"), ("link", "example-app://link")] {
            try await click(id, in: tab)
            links.append(link)
            try await arrives(links)
        }
        XCTAssertEqual(tab.appLinkSite?.host, "127.0.0.1")
        XCTAssertEqual(session.tabs.count, tabs, "No empty tab is left behind")
        XCTAssertEqual(tab.title, "App links", "The page stays")
        XCTAssertNil(tab.errorMessage)
    }

    func testASignInCanReturnToItsApp() async throws {
        let address = try XCTUnwrap(URL(string: server + "/app-return"))
        let tab = session.addTab(url: address, load: false)
        detach.append(try mountWebFixture(tab))
        tab.navigate(to: address)
        try await arrives(["example-app://signed-in?code=1"])
        XCTAssertEqual(tab.appLinkSite?.host, "127.0.0.1")
        try await waitForFixtureCondition("loading ends", timeout: 10) { !tab.isLoading }
        // There's no page to go back to, so the tab says why it's empty, and trying again asks again.
        XCTAssertEqual(tab.errorMessage, BrowserTab.opensAppMessage)
        XCTAssertEqual(tab.url, address)
        tab.reload()
        try await arrives(Array(repeating: "example-app://signed-in?code=1", count: 2))
        // Also from a page the person is already on, and for a link opened from another app.
        let page = try await open("/app-links")
        _ = try await page.webView.evaluateJavaScript("location.href = 'http://localhost:8768/app-return'; 0")
        try await arrives(Array(repeating: "example-app://signed-in?code=1", count: 3))
        XCTAssertEqual(page.title, "App links")
        try await waitForFixtureCondition("the page stays", timeout: 10) { page.url?.path == "/app-links" && !page.isLoading }
        XCTAssertNil(page.errorMessage)
        XCTAssertEqual(page.appLinkSite?.host, "localhost", "The site that answered with the app's link")
        detach.append(try mountWebFixture(session.openPrivateLink(address, in: UUID())))
        try await arrives(Array(repeating: "example-app://signed-in?code=1", count: 4))
    }

    func testAPageAsksOnceUntilTheNextClick() async throws {
        let tab = try await open("/app-links?run=loop")
        try await arrives(["example-app://loop"])
        try await nothingMore(["example-app://loop"])
        try await click("link", in: tab)
        try await waitForFixtureCondition("the click asks", timeout: 10) { self.asked.contains("example-app://link") || self.asked.count > 1 }
        let count = asked.count
        try await nothingMore(asked)
        XCTAssertEqual(count, 2)
    }

    func testReloadingItselfDoesNotLetAPageAskAgain() async throws {
        _ = try await open("/app-links?run=reload")
        try await arrives(["example-app://reload"])
        try await nothingMore(["example-app://reload"])
    }

    func testFramesBackgroundTabsAndUnsafeSchemesNeverAsk() async throws {
        _ = try await open("/app-links?run=frame")
        try await nothingMore()
        _ = try await open("/app-links?run=refused")
        try await nothingMore()
        let front = try XCTUnwrap(session.selectedTab)
        let hidden = try await open("/app-links?run=once", select: false)
        try await nothingMore()
        XCTAssertTrue(session.selectedTab === front)
        XCTAssertFalse(hidden.isLoading)
    }
    #if os(iOS)
    func testAScriptsClickOnACodeSetupLinkNeedsATap() async throws {
        let tab = try await open("/app-links"), link = "otpauth://totp/Example?secret=JBSWY3DPEHPK3PXP"
        let click = "{ const a = document.createElement('a'); a.href = '\(link)'; document.body.append(a); a.click(); } 0"
        _ = try await tab.webView.evaluateJavaScript(click)
        try await nothingMore()
        tab.personTapped()
        _ = try await tab.webView.evaluateJavaScript(click)
        try await arrives([link])
        _ = try await tab.webView.evaluateJavaScript(click)
        try await nothingMore([link])
    }
    #endif
    #if os(macOS)
    func testAnAgentsPageNeverAsks() async throws {
        let tab = session.addTab(load: false)
        tab.setAgent(.init(name: "Example", opened: true), allows: { $0.host == "127.0.0.1" })
        tab.agentNavigate(to: try XCTUnwrap(URL(string: server + "/app-links?run=once")))
        try await waitForFixtureCondition("the page", timeout: 25) { tab.title == "App links" && !tab.isLoading }
        try await nothingMore()
        tab.agentNavigate(to: try XCTUnwrap(URL(string: server + "/app-return")))
        try await nothingMore()
    }
    #endif
}
