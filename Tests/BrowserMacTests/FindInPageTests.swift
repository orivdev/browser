import AppKit
import BrowserEngine
import SwiftUI
import WebKit
import XCTest
@testable import PersonalBrowser

@MainActor final class FindInPageTests: BackgroundUITestCase {
    func testSelectionCannotOverwriteALaterFindQueryOrFollowATabChange() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let tab = try XCTUnwrap(controller.session.selectedTab)
        tab.webView.loadHTMLString("<title>Selection</title><p>Selected words</p>", baseURL: URL(string: "https://example.test"))
        try await eventually("page loaded") { tab.title == "Selection" && !tab.isLoading }
        _ = try await tab.webView.evaluateJavaScript("getSelection().selectAllChildren(document.querySelector('p'))")
        let first = controller.useSelectionForFind()
        controller.profileUI.findText = "New query"
        await first?.value
        XCTAssertEqual(controller.profileUI.findText, "New query")
        let second = controller.useSelectionForFind()
        controller.session.addTab()
        await second?.value
        XCTAssertEqual(controller.profileUI.findText, "New query")
        controller.session.selectTab(tab.id)
        await controller.useSelectionForFind()?.value
        XCTAssertEqual(controller.profileUI.findText, "Selected words")
    }

    func testEndingFindRemovesTheMatchHighlightButKeepsTheUsersSelection() async throws {
        let tab = BrowserTab(dataStore: .nonPersistent())
        defer { tab.close() }
        let window = BackgroundUIMode.Window(contentRect: NSRect(x: 40, y: 40, width: 800, height: 600),
                                             styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = tab.webView
        BackgroundUIMode.show(window, key: false)
        defer { window.close() }
        tab.webView.loadHTMLString("<p>Alpha Beta gamma</p><p id='own'>Delta</p>", baseURL: nil)
        try await until("page loaded") { !tab.webView.isLoading && tab.webView.url != nil }
        func selection() async throws -> String {
            try await tab.webView.evaluateJavaScript("getSelection().toString()") as? String ?? ""
        }

        tab.find("beta")
        try await until("match found") { tab.findResult == true }
        let match = try await selection()
        XCTAssertEqual(match, "Beta", "WebKit marks the match by selecting it")
        tab.clearFind()
        try await until("match highlight removed") { try await selection().isEmpty }
        XCTAssertNil(tab.findResult)

        tab.find("gamma")
        try await until("second match found") { tab.findResult == true }
        tab.find("no such words")
        try await until("miss reported") { tab.findResult == false }
        try await until("a miss leaves no stale match selected") { try await selection().isEmpty }

        tab.find("gamma")
        try await until("third match found") { tab.findResult == true }
        _ = try await tab.webView.evaluateJavaScript("""
            const range = document.createRange(); range.selectNodeContents(document.getElementById('own'));
            getSelection().removeAllRanges(); getSelection().addRange(range); true
            """)
        tab.clearFind()
        try await Task.sleep(for: .milliseconds(300))
        let own = try await selection()
        XCTAssertEqual(own, "Delta", "Closing find never clears a selection the user made")
    }

    func testFindHighlightsEveryMatchAndCountsThem() async throws {
        XCTAssertTrue(PageFind.isAvailable, "This macOS still has WebKit's find calls")
        let tab = BrowserTab(dataStore: .nonPersistent())
        defer { tab.close() }
        let window = BackgroundUIMode.Window(contentRect: NSRect(x: 40, y: 40, width: 800, height: 600),
                                             styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = tab.webView
        BackgroundUIMode.show(window)
        defer { window.close() }
        // Test windows sit off screen, where WebKit paints rarely, and a find reports back only
        // after the next paint. Treat this page as visible, as it is in a real window.
        let occlusion = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        if tab.webView.responds(to: occlusion) {
            typealias Set = @convention(c) (AnyObject, Selector, ObjCBool) -> Void
            unsafeBitCast(tab.webView.method(for: occlusion), to: Set.self)(tab.webView, occlusion, false)
        }
        tab.webView.loadHTMLString("""
            <body style="font: 40px sans-serif; background: white; color: black">
            <p>beta one</p><p>Beta two</p><p>beta three</p></body>
            """, baseURL: nil)
        try await until("page loaded") { !tab.webView.isLoading && tab.webView.url != nil }
        func yellowPixels() async throws -> Int {
            let image = try await tab.webView.takeSnapshot(configuration: nil)
            let bitmap = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil).map(NSBitmapImageRep.init))
            var count = 0
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
                for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    if color.redComponent > 0.85, color.greenComponent > 0.7, color.blueComponent < 0.5 { count += 1 }
                }
            }
            return count
        }
        let before = try await yellowPixels()
        XCTAssertEqual(before, 0)

        tab.find("beta")
        try await until("first match") { tab.findMatchCount == 3 && tab.findMatchIndex == 0 }
        XCTAssertEqual(tab.findResult, true)
        try await until("every match highlighted") { try await yellowPixels() > 200 }
        tab.find("beta")
        try await until("next match \(String(describing: tab.findMatchIndex)) of \(String(describing: tab.findMatchCount))") { tab.findMatchIndex == 1 }
        tab.find("beta", backwards: true)
        try await until("previous match") { tab.findMatchIndex == 0 }
        tab.find("beta", backwards: true)
        try await until("previous wraps to the last match") { tab.findMatchIndex == 2 }

        tab.find("Beta", caseSensitive: true)
        try await until("match case counts one") { tab.findMatchCount == 1 && tab.findMatchIndex == 0 }
        tab.find("BETA", caseSensitive: true)
        try await until("no match") { tab.findResult == false && tab.findMatchCount == 0 }

        // Typing a word letter by letter stays on the current match while it still matches.
        tab.find("be")
        try await until("typing again matches") { tab.findMatchCount == 3 && tab.findMatchIndex == 0 }
        tab.find("be")
        try await until("second match") { tab.findMatchIndex == 1 }
        func current() async throws -> String {
            try await tab.webView.evaluateJavaScript("getSelection().toString() + ' in ' + getSelection().anchorNode.parentElement.textContent") as? String ?? ""
        }
        tab.find("bet")
        try await until("a longer query keeps the second match") { try await current() == "Bet in Beta two" }
        try await until("second of three") { tab.findMatchCount == 3 && tab.findMatchIndex == 1 }
        tab.find("beta")
        try await until("and so does the whole word") { try await current() == "Beta in Beta two" }
        try await until("still second of three") { tab.findMatchCount == 3 && tab.findMatchIndex == 1 }

        tab.clearFind()
        XCTAssertNil(tab.findResult); XCTAssertNil(tab.findMatchCount); XCTAssertNil(tab.findMatchIndex)
        try await until("highlights removed") { try await yellowPixels() == 0 }
        try await until("the match is no longer selected") {
            return try await tab.webView.evaluateJavaScript("getSelection().toString()") as? String == ""
        }
    }

    /// The match number comes from Oriv's count of the page text, so it must agree with WebKit's
    /// matches: a word split across tags counts once, and hidden text not at all.
    func testMatchNumberAgreesWithWebKitAcrossTagsAndHiddenText() async throws {
        let tab = BrowserTab(dataStore: .nonPersistent())
        defer { tab.close() }
        let window = BackgroundUIMode.Window(contentRect: NSRect(x: 40, y: 40, width: 800, height: 600),
                                             styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = tab.webView
        BackgroundUIMode.show(window)
        defer { window.close() }
        let occlusion = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        if tab.webView.responds(to: occlusion) {
            typealias Set = @convention(c) (AnyObject, Selector, ObjCBool) -> Void
            unsafeBitCast(tab.webView.method(for: occlusion), to: Set.self)(tab.webView, occlusion, false)
        }
        tab.webView.loadHTMLString("""
            <p>be<b>ta</b> split</p><p hidden>beta hidden</p><div>be</div><div>ta apart</div>
            <p>Résumé beta</p><p>beta last</p>
            """, baseURL: nil)
        try await until("page loaded") { !tab.webView.isLoading && tab.webView.url != nil }
        tab.find("beta")
        try await until("first of three") { tab.findMatchCount == 3 && tab.findMatchIndex == 0 }
        tab.find("beta")
        try await until("second of three") { tab.findMatchIndex == 1 }
        tab.find("beta")
        try await until("third of three") { tab.findMatchIndex == 2 }
        tab.find("resume")
        try await until("accents are ignored, as in WebKit") { tab.findMatchCount == 1 && tab.findMatchIndex == 0 }
    }

    /// The find bar with the keyboard, as in Safari and Chrome: matches as you type, Return and
    /// Shift-Return move between them, and Escape closes the bar and its highlights from the
    /// field or from the page, returning keys to the page.
    func testFindBarKeyboard() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let window = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 760),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: BrowserWindow(controller: controller))
        window.setContentSize(NSSize(width: 1000, height: 760))
        BackgroundUIMode.show(window)
        defer { window.close() }
        let tab = try XCTUnwrap(controller.session.selectedTab)
        tab.webView.loadHTMLString("""
            <p>Alpha beta gamma beta</p><p>beta again</p>
            <script>addEventListener('keydown', event => { if (event.key === 'Escape' && window.keepEscape) event.preventDefault() })</script>
            """, baseURL: URL(string: "https://fixture.example/find"))
        try await until("page loaded") { tab.url != nil && !tab.webView.isLoading }
        func key(_ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags = []) {
            NSApp.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!)
        }
        func fieldEditor() -> NSTextView? { window.firstResponder as? NSTextView }
        var pageHasFocus: Bool { (window.firstResponder as? NSView)?.isDescendant(of: tab.webView) == true }
        let ui = controller.profileUI

        controller.findRequest += 1
        // The address field has the keys until the find bar takes them.
        try await until("find field focused") {
            ui.showFind && fieldEditor().map { !($0.delegate is FocusAwareAddressField) } == true
        }
        fieldEditor()?.insertText("beta", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await until("matches while typing, before Return") { tab.findMatchCount == 3 && tab.findMatchIndex == 0 }
        key(36, "\r")
        try await until("Return finds the next match") { tab.findMatchIndex == 1 }
        key(36, "\r", .shift)
        try await until("Shift-Return finds the previous match") { tab.findMatchIndex == 0 }

        fieldEditor()?.setSelectedRange(NSRange(location: 4, length: 0))
        controller.findRequest += 1
        try await until("⌘F again selects the query") { fieldEditor()?.selectedRange() == NSRange(location: 0, length: 4) }
        key(53, "\u{1b}")
        try await until("Escape in the field closes find") { !ui.showFind && tab.findResult == nil }
        try await until("keys go back to the page") { pageHasFocus }

        controller.findRequest += 1
        try await until("reopening shows the last query's matches") { ui.showFind && tab.findMatchCount == 3 }
        XCTAssertEqual(fieldEditor()?.selectedRange(), NSRange(location: 0, length: 4), "Typing replaces the last query")
        window.makeFirstResponder(tab.webView)
        try await until("page focused") { pageHasFocus }
        _ = try await tab.webView.evaluateJavaScript("window.keepEscape = true")
        key(53, "\u{1b}")
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(ui.showFind, "Escape the page uses is the page's")
        _ = try await tab.webView.evaluateJavaScript("window.keepEscape = false")
        key(53, "\u{1b}")
        try await until("Escape in the page closes find") { !ui.showFind && tab.findResult == nil }
        XCTAssertTrue(pageHasFocus)
    }

    private func until(_ label: String, _ condition: () async throws -> Bool) async throws {
        let deadline = Date.now.addingTimeInterval(10)
        while Date.now < deadline {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Timed out: \(label)")
    }
}
