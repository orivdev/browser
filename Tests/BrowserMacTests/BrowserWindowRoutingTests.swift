import AppKit
import XCTest
@testable import PersonalBrowser

@MainActor final class BrowserWindowRoutingTests: BackgroundUITestCase {
    private final class Window: BackgroundUIMode.Window {
        var minimized = false
        override var isMiniaturized: Bool { minimized }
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
        for id in ["browser", "private-browser", "external-private", "small-browser"] {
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

    func testLinkReachesPrivateSessionWithoutSwiftUIOpeningTheSuppressedMainScene() throws {
        try XCTSkipUnless(BackgroundUIMode.isEnabled, "Requires the test host's suppressed launch window.")
        let profiles = try XCTUnwrap(PersonalBrowserApp.testProfiles)
        let previous = profiles.showExternalWindow
        defer {
            profiles.showExternalWindow = previous
            profiles.endExternalPrivate()
        }
        var requests = 0
        profiles.showExternalWindow = { requests += 1 }
        let link = try XCTUnwrap(URL(string: "http://127.0.0.1:8768/tab-switch"))
        NSApp.delegate?.application?(NSApp, open: [link])
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(profiles.externalPrivate?.session.selectedTab?.url, link)
        XCTAssertFalse(NSApp.windows.contains { $0.identifier?.rawValue == "browser" && $0.isVisible })
    }
}
