import Foundation
@testable import BrowserEngine
import WebKit
import XCTest

@MainActor final class DeveloperToolsTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suite = "DeveloperToolsTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    func testReleaseBuildsStartWithInspectionOffAndRememberTheChoice() {
        let tools = DeveloperTools(defaults: defaults, defaultValue: false)
        XCTAssertFalse(tools.allowsWebInspector)
        XCTAssertFalse(tools.allowsInspection(isPrivate: false))
        tools.allowsWebInspector = true
        XCTAssertTrue(DeveloperTools(defaults: defaults, defaultValue: false).allowsWebInspector)
        tools.allowsWebInspector = false
        XCTAssertFalse(DeveloperTools(defaults: defaults, defaultValue: true).allowsWebInspector,
                       "A saved choice wins over the build's default")
    }

    func testPrivateTabsAreNeverInspectable() {
        let tools = DeveloperTools(defaults: nil, defaultValue: true)
        XCTAssertTrue(tools.allowsInspection(isPrivate: false))
        XCTAssertFalse(tools.allowsInspection(isPrivate: true))
    }

    func testTheSwitchAppliesToOpenTabsAndNewOnes() {
        let tools = DeveloperTools(defaults: nil, defaultValue: false)
        let settings = BrowserSettings(defaults: nil, developerTools: tools)
        let regular = BrowserTab(dataStore: .nonPersistent(), settings: settings)
        let incognito = BrowserTab(isPrivate: true, dataStore: .nonPersistent(), settings: settings)
        defer { regular.close(); incognito.close() }
        XCTAssertFalse(regular.webView.isInspectable)
        XCTAssertFalse(incognito.webView.isInspectable)

        tools.allowsWebInspector = true
        XCTAssertTrue(regular.webView.isInspectable, "Turning it on reaches a page already open")
        XCTAssertFalse(incognito.webView.isInspectable)
        let opened = BrowserTab(dataStore: .nonPersistent(), settings: settings)
        defer { opened.close() }
        XCTAssertTrue(opened.webView.isInspectable)

        tools.allowsWebInspector = false
        XCTAssertFalse(regular.webView.isInspectable, "Turning it off reaches a page already open")
        XCTAssertFalse(opened.webView.isInspectable)
    }

    func testATabFollowsOnlyItsOwnSettings() {
        let tools = DeveloperTools(defaults: nil, defaultValue: false)
        let tab = BrowserTab(dataStore: .nonPersistent(), settings: BrowserSettings(defaults: nil, developerTools: tools))
        defer { tab.close() }
        _ = tab.webView
        DeveloperTools(defaults: nil, defaultValue: false).allowsWebInspector = true
        XCTAssertFalse(tab.webView.isInspectable)
    }

    #if os(macOS)
    /// Fails when a macOS update removes a private inspector call Oriv uses. The app then hides
    /// Develop's Web Inspector items instead of calling it; update `WebInspector` before release.
    func testThisMacOSStillHasEveryWebInspectorCall() {
        XCTAssertEqual(WebInspector.missingCalls, [])
        XCTAssertTrue(WebInspector.isAvailable)
    }

    func testOnlyRegularTabsWithTheSettingGetTheInspector() {
        let tools = DeveloperTools(defaults: nil, defaultValue: false)
        let settings = BrowserSettings(defaults: nil, developerTools: tools)
        let regular = BrowserTab(dataStore: .nonPersistent(), settings: settings)
        let incognito = BrowserTab(isPrivate: true, dataStore: .nonPersistent(), settings: settings)
        defer { regular.close(); incognito.close() }
        XCTAssertFalse(WebInspector.isEnabled(for: regular.webView))
        XCTAssertFalse(regular.canUseWebInspector)

        tools.allowsWebInspector = true
        XCTAssertTrue(WebInspector.isEnabled(for: regular.webView), "Turning it on reaches a page already open")
        XCTAssertTrue(regular.canUseWebInspector)
        XCTAssertFalse(WebInspector.isEnabled(for: incognito.webView))
        XCTAssertFalse(incognito.canUseWebInspector)
        incognito.showWebInspector(); incognito.toggleElementSelection()
        XCTAssertFalse(incognito.isWebInspectorOpen)

        tools.allowsWebInspector = false
        XCTAssertFalse(WebInspector.isEnabled(for: regular.webView))
        XCTAssertFalse(regular.canUseWebInspector)
    }

    func testEachTabHasItsOwnInspectorSetting() {
        let tools = DeveloperTools(defaults: nil, defaultValue: true)
        let settings = BrowserSettings(defaults: nil, developerTools: tools)
        let regular = BrowserTab(dataStore: .nonPersistent(), settings: settings)
        let incognito = BrowserTab(isPrivate: true, dataStore: .nonPersistent(), settings: settings)
        defer { regular.close(); incognito.close() }
        XCTAssertFalse(regular.webView.configuration.preferences === incognito.webView.configuration.preferences)
        XCTAssertTrue(WebInspector.isEnabled(for: regular.webView))
        XCTAssertFalse(WebInspector.isEnabled(for: incognito.webView))
    }
    #endif
}
