#if os(macOS)
import WebKit
import XCTest
@testable import BrowserEngine

/// `WKUserContentController.userScripts` can bridge WebKit's live list, so a
/// snapshot taken before `removeAllUserScripts()` must be materialised first.
@MainActor final class UserScriptRemovalTests: XCTestCase {
    private let otherSource = "/* unrelated page script */ void 0;"

    private func controllerWithOtherScripts() -> WKUserContentController {
        let controller = WKUserContentController()
        for time in [WKUserScriptInjectionTime.atDocumentStart, .atDocumentEnd] {
            controller.addUserScript(WKUserScript(source: otherSource, injectionTime: time, forMainFrameOnly: false))
        }
        return controller
    }

    func testCookieConsentRemovalKeepsOtherScripts() {
        let controller = controllerWithOtherScripts()
        CookieConsent.update(controller, enabled: true)
        XCTAssertEqual(controller.userScripts.count, 4, "Expected two consent scripts beside two others")
        CookieConsent.update(controller, enabled: false)
        XCTAssertEqual(controller.userScripts.map(\.source), [otherSource, otherSource])
        CookieConsent.update(controller, enabled: true)
        CookieConsent.update(controller, enabled: true)
        XCTAssertEqual(controller.userScripts.count, 4, "Re-enabling must not duplicate scripts")
    }

    func testYouTubeRemovalKeepsOtherScripts() {
        let controller = controllerWithOtherScripts()
        YouTubeProtection.update(controller, source: "// Oriv YouTube policy\nvoid 1;")
        XCTAssertEqual(controller.userScripts.count, 3)
        YouTubeProtection.update(controller, source: nil)
        XCTAssertEqual(controller.userScripts.map(\.source), [otherSource, otherSource])
    }
}
#endif
