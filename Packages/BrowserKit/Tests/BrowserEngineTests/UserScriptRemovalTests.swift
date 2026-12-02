#if os(macOS)
import WebKit
import XCTest
@testable import BrowserEngine

/// `WKUserContentController.userScripts` can be a live view of WebKit's list. Oriv 0.30.4 and 0.30.5
/// read it after `removeAllUserScripts()` and crashed while deciding a navigation (issue #24).
@MainActor final class UserScriptRemovalTests: XCTestCase {
    private let otherSource = "/* unrelated page script */ void 0;"

    private func controllerWithOtherScripts() -> WKUserContentController {
        let controller = WKUserContentController()
        for time in [WKUserScriptInjectionTime.atDocumentStart, .atDocumentEnd] {
            controller.addUserScript(WKUserScript(source: otherSource, injectionTime: time, forMainFrameOnly: false))
        }
        return controller
    }

    func testRemovingKeepsTheOtherScriptsInOrder() {
        let controller = controllerWithOtherScripts()
        controller.addUserScript(WKUserScript(source: "drop me", injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        controller.addUserScript(WKUserScript(source: "keep me", injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        XCTAssertEqual(controller.removeUserScripts { $0.source == "drop me" }, 1)
        XCTAssertEqual(controller.userScripts.map(\.source), [otherSource, otherSource, "keep me"])
        XCTAssertEqual(controller.removeUserScripts { $0.source == "absent" }, 0)
        XCTAssertEqual(controller.userScripts.count, 3)
    }

    func testCookieConsentTogglesWithoutLosingOtherScripts() {
        try? XCTSkipUnless(CookieConsent.isAvailable)
        let controller = controllerWithOtherScripts()
        CookieConsent.update(controller, enabled: true)
        let installed = controller.userScripts.count
        CookieConsent.update(controller, enabled: false)
        XCTAssertEqual(controller.userScripts.map(\.source), [otherSource, otherSource])
        CookieConsent.update(controller, enabled: true)
        CookieConsent.update(controller, enabled: true)
        XCTAssertEqual(controller.userScripts.count, installed, "Re-enabling must not duplicate scripts")
    }

    func testYouTubeProtectionReplacesOnlyItsOwnScript() {
        let controller = controllerWithOtherScripts()
        YouTubeProtection.update(controller, source: "// Oriv YouTube policy\n" + "void 1;")
        XCTAssertEqual(controller.userScripts.count, 3)
        YouTubeProtection.update(controller, source: "// Oriv YouTube policy\n" + "void 2;")
        XCTAssertEqual(controller.userScripts.count, 3)
        YouTubeProtection.update(controller, source: nil)
        XCTAssertEqual(controller.userScripts.map(\.source), [otherSource, otherSource])
    }

    func testCookieBannerRestorationTogglesWithoutLosingOtherScripts() {
        let controller = controllerWithOtherScripts()
        CookieBannerRestoration.update(controller, enabled: true)
        XCTAssertEqual(controller.userScripts.count, 3)
        CookieBannerRestoration.update(controller, enabled: false)
        XCTAssertEqual(controller.userScripts.map(\.source), [otherSource, otherSource])
    }
}
#endif
