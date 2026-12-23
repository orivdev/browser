import XCTest

/// Photographs Oriv's screens for the App Store page, as the simulator shows them.
/// Run through `scripts/capture-store-screens.sh`.
@MainActor final class StoreScreensTests: XCTestCase {
    func testStoreScreens() throws {
        for (index, scene) in ["page", "tabs", "privacy", "passwords", "start", "dark", "private"].enumerated() {
            let ready = XCTDarwinNotificationExpectation(notificationName: "dev.oriv.store.ready")
            let app = XCUIApplication()
            app.launchArguments = ["--oriv-glass-fixture", "store-\(scene)"]
            app.launchEnvironment["BROWSER_TESTING"] = "1"
            app.launch()
            XCTAssertEqual(XCTWaiter().wait(for: [ready], timeout: 300), .completed, "\(scene) finishes drawing")
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot(), quality: .original)
            shot.name = "\(index + 1)-\(scene)"; shot.lifetime = .keepAlways
            add(shot)
            app.terminate()
        }
    }
}
