import AppKit
import BrowserCore
import XCTest
@testable import PersonalBrowser

@MainActor final class BrowserWindowRoutingTests: BackgroundUITestCase {
    private final class Window: BackgroundUIMode.Window {
        var minimized = false
        override var isMiniaturized: Bool { minimized }
        var restoreCalls = 0
        override func deminiaturize(_ sender: Any?) { restoreCalls += 1 }
    }

    func testReopenIgnoresAuxiliaryWindowsAndRecoversAnExistingBrowserBeforeOpeningOne() {
        let window = Window(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        BackgroundUIMode.show(window)
        // Treat the off-screen test window's own frame as a display.
        let screens = [window.frame]
        window.identifier = .init("settings")
        XCTAssertEqual(DockReopen.decide(windows: [window], screens: screens), .openRegular)
        XCTAssertEqual(DockReopen.decide(windows: [], screens: screens), .openRegular)
        for id in ["browser", "private-browser", "small-browser"] {
            window.identifier = .init(id)
            XCTAssertEqual(DockReopen.decide(windows: [window], screens: screens), .standard)
            XCTAssertEqual(DockReopen.decide(windows: [window], screens: [window.frame.offsetBy(dx: 2000, dy: 0)]), .restore(window))
            window.minimized = true
            XCTAssertEqual(DockReopen.decide(windows: [window], screens: screens), .restore(window))
            window.minimized = false
        }
        window.identifier = .init("browser")
        window.orderOut(nil)
        XCTAssertEqual(DockReopen.decide(windows: [window], screens: screens), .openRegular, "Its scene opens a closed window")
        BackgroundUIMode.show(window)
        XCTAssertFalse(AppDelegate().applicationShouldHandleReopen(NSApp, hasVisibleWindows: true))
        XCTAssertTrue(window.isVisible)
    }

    func testColdAndWarmPrivateLinksUseTheSameMainWindowWithoutActivatingInBackground() throws {
        try XCTSkipUnless(BackgroundUIMode.isEnabled, "Requires background presentation.")
        let profiles = BrowserProfiles(testing: true)
        let window = Window(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                            styleMask: [.titled, .miniaturizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.identifier = .init("browser")
        defer { window.close(); profiles.shutdown() }
        let session = profiles.controller.session
        profiles.handleIncomingURL(try XCTUnwrap(URL(string: "https://example.test/first")))
        XCTAssertEqual(session.selectedTab?.url?.path, "/first")
        BackgroundUIMode.show(window)
        window.orderOut(nil)
        profiles.showRegularWindow = { BackgroundUIMode.restoreBrowserWindow(window) }
        profiles.handleIncomingURL(try XCTUnwrap(URL(string: "https://example.test/second")))
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(session.selectedTab?.url?.path, "/second")
        XCTAssertEqual(session.tabs.filter(\.isPrivate).count, 2)
        window.minimized = true
        let restores = window.restoreCalls
        profiles.handleIncomingURL(try XCTUnwrap(URL(string: "https://example.test/third")))
        XCTAssertEqual(session.selectedTab?.url?.path, "/third")
        XCTAssertEqual(window.restoreCalls, restores)
        XCTAssertTrue(BackgroundUIMode.isOutsideAllScreens(window.frame))
        XCTAssertFalse(NSApp.isActive)
    }

    func testALinkThatLaunchesOrivOpensTheMainWindowOnceSwiftUICan() async throws {
        let profiles = BrowserProfiles(testing: true)
        defer { profiles.shutdown() }
        profiles.handleIncomingURL(try XCTUnwrap(URL(string: "https://example.test/first")))
        var opened = 0
        profiles.showRegularWindow = { opened += 1 }
        try await eventually("the window opens") { opened == 1 }
        profiles.showRegularWindow = { opened += 1 }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(opened, 1, "Only a launch has to wait for it")
    }

    func testAHandedOffPageOpensWithoutAWindowAndWaitsForTheAccount() async throws {
        let profiles = BrowserProfiles(testing: true)
        defer { profiles.shutdown() }
        var windows = 0
        profiles.showRegularWindow = { windows += 1 }
        let session = profiles.controller.session
        func page(_ name: String) throws -> ContinuityPage {
            try XCTUnwrap(ContinuityPage(url: URL(string: "https://example.test/\(name)"), title: name, profile: .personal, isPrivate: false))
        }
        func open() -> [String] { session.tabs.compactMap { $0.url?.lastPathComponent } }
        profiles.receiveHandoff(try page("now"), ready: { true }, waits: { false })
        XCTAssertGreaterThan(windows, 0)
        try await eventually("the page opens") { open() == ["now"] }
        profiles.receiveHandoff(try page("off"), ready: { false }, waits: { false })
        var ready = false
        profiles.receiveHandoff(try page("later"), ready: { ready }, waits: { !ready })
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(open(), ["now"])
        ready = true
        try await eventually("the page that waited opens") { open() == ["now", "later"] }
        let activity = NSUserActivity(activityType: profiles.continuity.activityType)
        activity.userInfo = try page("delegate").userInfo
        let delegate = AppDelegate()
        delegate.profiles = profiles
        XCTAssertTrue(delegate.application(NSApp, continue: activity, restorationHandler: { _ in }))
        XCTAssertEqual(open(), ["now", "later"], "Handoff is off in this profile set")
    }

    func testLinkRequestsMainWindowWithoutSwiftUIOpeningSuppressedScene() throws {
        try XCTSkipUnless(BackgroundUIMode.isEnabled, "Requires the test host's suppressed launch window.")
        let profiles = try XCTUnwrap(PersonalBrowserApp.testProfiles)
        let previous = profiles.showRegularWindow
        defer {
            profiles.showRegularWindow = previous
            if let tab = profiles.controller.session.selectedTab, tab.privateLink != nil { profiles.controller.session.closeTab(tab.id) }
        }
        var requests = 0
        profiles.showRegularWindow = { requests += 1 }
        let link = try XCTUnwrap(URL(string: "http://127.0.0.1:8768/tab-switch"))
        NSApp.delegate?.application?(NSApp, open: [link])
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(profiles.controller.session.selectedTab?.url, link)
        XCTAssertTrue(profiles.controller.session.selectedTab?.isPrivate == true)
        XCTAssertFalse(NSApp.windows.contains { $0.identifier?.rawValue == "browser" && $0.isVisible })
    }
}
