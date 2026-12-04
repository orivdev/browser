import XCTest
import BrowserCore
import BrowserEngine
import WebKit

/// The Develop menu's public tools against the local fixture, on Mac and iPhone.
@MainActor final class DeveloperToolsIntegrationTests: XCTestCase {
    private let url = URL(string: "http://127.0.0.1:8768/develop")!

    private func loadedTab(_ configure: (BrowserTab) -> Void = { _ in }) async throws -> (BrowserTab, () -> Void) {
        let tab = BrowserTab(dataStore: .nonPersistent(), settings: BrowserSettings(defaults: nil))
        configure(tab)
        let detach = try mountWebFixture(tab)
        // A tab's first page also starts its web content process, so it gets the cold-start allowance.
        try await waitForWebFixture(tab, at: url, timeout: 30) { tab.navigate(to: url) }
        try await waitForFixtureCondition("develop fixture title", timeout: 20) { tab.title == "Develop fixture" && !tab.isLoading }
        return (tab, { detach(); tab.close() })
    }

    private func reloaded(_ tab: BrowserTab, _ change: () -> Void) async throws {
        try await waitForWebFixture(tab, at: url) { change() }
        try await waitForFixtureCondition("develop fixture reload", timeout: 20) { !tab.isLoading }
    }

    private func text(_ id: String, in tab: BrowserTab) async throws -> String? {
        try await tab.webView.evaluateJavaScript("document.getElementById('\(id)')?.textContent ?? null",
                                                 in: nil, contentWorld: .defaultClient) as? String
    }

    func testPageSourceIsTheCurrentDocumentWithItsDoctype() async throws {
        let (tab, cleanUp) = try await loadedTab()
        defer { cleanUp() }
        let source = try await PageSourceService.source(of: tab)
        XCTAssertEqual(source.url, url)
        XCTAssertEqual(source.title, "Develop fixture")
        XCTAssertTrue(source.markup.hasPrefix("<!DOCTYPE html>"), String(source.markup.prefix(40)))
        XCTAssertTrue(source.markup.contains(#"<p id="static">Written by the server</p>"#))
        XCTAssertTrue(source.markup.contains(#"<p id="added">Added by script</p>"#), "Shows changes made by scripts")
        XCTAssertTrue(source.markup.contains(#"data-ran="yes""#))
        XCTAssertFalse(source.isTruncated)
    }

    func testDisablingJavaScriptStopsPageScriptsUntilTurnedBackOn() async throws {
        let (tab, cleanUp) = try await loadedTab()
        defer { cleanUp() }
        let added = try await text("added", in: tab)
        XCTAssertEqual(added, "Added by script")
        try await reloaded(tab) { tab.setAllowsJavaScript(false) }
        XCTAssertFalse(tab.allowsJavaScript)
        let staticText = try await text("static", in: tab)
        let withoutScripts = try await text("added", in: tab)
        XCTAssertEqual(staticText, "Written by the server")
        XCTAssertNil(withoutScripts, "The page's script must not run")
        let source = try await PageSourceService.source(of: tab)
        XCTAssertFalse(source.markup.contains("data-ran"), "Oriv's isolated scripts still work with page scripts off")
        try await reloaded(tab) { tab.setAllowsJavaScript(true) }
        let restored = try await text("added", in: tab)
        XCTAssertEqual(restored, "Added by script")
    }

    func testUserAgentReachesTheServerAndThePage() async throws {
        let (tab, cleanUp) = try await loadedTab()
        defer { cleanUp() }
        let agent = DeveloperUserAgent.firefoxMac
        try await reloaded(tab) { tab.setUserAgent(agent) }
        let received = try await text("agent", in: tab)
        let reported = try await tab.webView.evaluateJavaScript("navigator.userAgent") as? String
        XCTAssertEqual(received, agent.value)
        XCTAssertEqual(reported, agent.value)
        XCTAssertEqual(tab.webView.customUserAgent, agent.value)
        try await reloaded(tab) { tab.setUserAgent(.standard) }
        let standard = try await text("agent", in: tab)
        XCTAssertNotEqual(standard, agent.value)
        XCTAssertTrue(standard?.contains("AppleWebKit") == true, standard ?? "nil")
    }

    func testDevelopOverridesBelongToOneTab() async throws {
        let (first, cleanUpFirst) = try await loadedTab()
        defer { cleanUpFirst() }
        try await reloaded(first) { first.setUserAgent(.chromeWindows) }
        first.setAllowsJavaScript(false)
        let (second, cleanUpSecond) = try await loadedTab()
        defer { cleanUpSecond() }
        XCTAssertTrue(second.allowsJavaScript)
        XCTAssertEqual(second.userAgent, .standard)
        let added = try await text("added", in: second)
        XCTAssertEqual(added, "Added by script")
        let agent = try await text("agent", in: second)
        XCTAssertNotEqual(agent, DeveloperUserAgent.chromeWindows.value)
    }

    #if os(iOS)
    func testRequestDesktopWebsiteAsksForTheDesktopLayout() async throws {
        let (tab, cleanUp) = try await loadedTab()
        defer { cleanUp() }
        let mobile = try await text("agent", in: tab)
        XCTAssertTrue(mobile?.contains("iPhone") == true, mobile ?? "nil")
        try await reloaded(tab) { tab.setPrefersDesktopSite(true) }
        let desktop = try await text("agent", in: tab)
        XCTAssertTrue(desktop?.contains("Macintosh") == true, desktop ?? "nil")
        try await reloaded(tab) { tab.setPrefersDesktopSite(false) }
        let again = try await text("agent", in: tab)
        XCTAssertTrue(again?.contains("iPhone") == true, again ?? "nil")
    }
    #endif
}
