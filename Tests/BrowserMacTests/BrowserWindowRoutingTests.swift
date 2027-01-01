import AppKit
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
