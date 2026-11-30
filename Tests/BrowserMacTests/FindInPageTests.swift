import AppKit
import BrowserEngine
import WebKit
import XCTest
@testable import PersonalBrowser

@MainActor final class FindInPageTests: BackgroundUITestCase {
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

    private func until(_ label: String, _ condition: () async throws -> Bool) async throws {
        let deadline = Date.now.addingTimeInterval(10)
        while Date.now < deadline {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Timed out: \(label)")
    }
}
