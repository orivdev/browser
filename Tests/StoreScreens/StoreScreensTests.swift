import XCTest

/// Photographs Oriv's screens for the App Store page, as the simulator shows them.
/// Run through `scripts/capture-store-screens.sh`. `TEST_RUNNER_ORIV_STORE_SCENES="tabs privacy tabs-dark"`
/// photographs only those.
@MainActor final class StoreScreensTests: XCTestCase {
    func testStoreScreens() throws {
        let chosen = ProcessInfo.processInfo.environment["ORIV_STORE_SCENES"]?.split(separator: " ").map(String.init)
        for (index, scene) in (chosen ?? ["page", "tabs", "privacy", "passwords", "start", "dark", "private"]).enumerated() {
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
