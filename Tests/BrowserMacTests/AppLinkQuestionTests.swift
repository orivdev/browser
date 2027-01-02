import AppKit
import BrowserCore
import BrowserEngine
import XCTest
@testable import PersonalBrowser

/// What the Mac asks before a page's link opens another app. No app is ever opened here.
@MainActor final class AppLinkQuestionTests: BackgroundUITestCase {
    private let calculator = URL(fileURLWithPath: "/System/Applications/Calculator.app")
    private var controller: BrowserController!
    private var window: NSWindow!
    private var opened: [String] = []

    /// Called first in every test. The base class's own setup checks that no window reaches a display.
    private func start() throws {
        controller = BrowserController(testing: true)
        opened = []
        controller.openLinkInApp = { [weak self] url, app in self?.opened.append("\(url.absoluteString) in \(app.lastPathComponent)") }
        controller.appForLink = { [calculator] _ in calculator }
        window = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        addTeardownBlock { @MainActor [controller, window] in controller?.shutdown(); window?.close() }
    }

    private func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    private var texts: [String] { window.attachedSheet?.contentView.map(views)?.compactMap { ($0 as? NSTextField)?.stringValue } ?? [] }
    private func button(_ title: String) -> NSButton? {
        window.attachedSheet?.contentView.map(views)?.compactMap { $0 as? NSButton }.first { $0.title == title }
    }
    private func openPage(isPrivate: Bool = false) async throws -> BrowserTab {
        let tab = controller.session.addTab(isPrivate: isPrivate, load: false)
        window.contentView = tab.webView
        BackgroundUIMode.show(window)
        tab.navigate(to: try XCTUnwrap(URL(string: "http://127.0.0.1:8768/app-links")))
        try await waitForFixtureCondition("the page", timeout: 25) { tab.title == "App links" && !tab.isLoading }
        return tab
    }
    private func click(_ id: String, in tab: BrowserTab) async throws {
        _ = try? await tab.webView.evaluateJavaScript("document.getElementById('\(id)').click(); 0")
    }

    func testItOpensOnlyAfterTheAnswer() async throws {
        try start()
        let tab = try await openPage()
        try await click("link", in: tab)
        try await eventually("the question", timeout: 10) { self.button("Open Calculator") != nil }
        XCTAssertTrue(texts.contains("Open in another app?"), "\(texts)")
        XCTAssertTrue(texts.contains("http://127.0.0.1:8768 wants to open Calculator."), "\(texts)")
        XCTAssertEqual(opened, [])
        button("Cancel")?.performClick(nil)
        try await eventually("the question goes") { self.window.attachedSheet == nil }
        XCTAssertEqual(opened, [])

        try await click("mail", in: tab)
        try await eventually("the question", timeout: 10) { self.button("Open Calculator")?.isEnabled == true }
        XCTAssertTrue(texts.contains("http://127.0.0.1:8768 wants to use Calculator: Email ana@example.test."), "\(texts)")
        button("Open Calculator")?.performClick(nil)
        try await eventually("it opens") { self.opened == ["mailto:ana@example.test in Calculator.app"] }
    }

    func testAPrivateTabSaysTheOtherAppWillKnow() async throws {
        try start()
        let tab = try await openPage(isPrivate: true)
        try await click("link", in: tab)
        try await eventually("the question", timeout: 10) { self.button("Open Calculator") != nil }
        XCTAssertTrue(texts.contains { $0.hasSuffix("This tab is private, but Calculator will know about the link.") }, "\(texts)")
        controller.session.closeTab(tab.id)
        try await eventually("the question goes with its page") { self.window.attachedSheet == nil }
        XCTAssertEqual(opened, [])
    }

    func testNoAppAndAppsThatRunFilesOrScripts() async throws {
        try start()
        let tab = try await openPage()
        controller.appForLink = { _ in nil }
        try await click("link", in: tab)
        try await eventually("a notice says so", timeout: 10) { self.controller.pageNotice?.message == ExternalAppText.nothingOpensIt }
        XCTAssertNil(window.attachedSheet)
        controller.pageNotice = nil
        var looked = 0
        for path in ["/System/Applications/Utilities/Terminal.app", "/System/Library/CoreServices/Finder.app",
                     "/System/Applications/Utilities/Script Editor.app", "/System/Applications/Shortcuts.app", Bundle.main.bundlePath] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: path), path)
            XCTAssertTrue(BrowserController.runsFilesOrScripts(URL(fileURLWithPath: path)), path)
            controller.appForLink = { _ in looked += 1; return URL(fileURLWithPath: path) }
            let before = looked
            try await click("link", in: tab)
            try await eventually("the click arrives", timeout: 10) { looked > before }
            XCTAssertNil(window.attachedSheet); XCTAssertNil(controller.pageNotice)
        }
        XCTAssertFalse(BrowserController.runsFilesOrScripts(calculator))
        XCTAssertEqual(opened, [])
    }
}
