import AppKit
import BrowserEngine
import SwiftUI
import XCTest
@testable import PersonalBrowser

/// A private window ends its session when it closes, so it asks first when that would lose something.
@MainActor final class PrivateWindowClosingTests: BackgroundUITestCase {
    /// Stands in for SwiftUI's own window delegate.
    private final class SceneDelegate: NSObject, NSWindowDelegate {
        var asked = 0, closed = 0
        func windowShouldClose(_ sender: NSWindow) -> Bool { asked += 1; return true }
        func windowWillClose(_ notification: Notification) { closed += 1 }
    }
    private var questions: [NSAlert] = []
    private var answer = NSApplication.ModalResponse.alertFirstButtonReturn

    private func open(_ profiles: BrowserProfiles) throws -> (id: UUID, context: BrowserController) {
        let id = profiles.createPrivateWindow(), context = try XCTUnwrap(profiles.privateWindows[id])
        context.askBeforeClosing = { [unowned self] in questions.append($0); return answer }
        return (id, context)
    }
    private func show(_ context: BrowserController, delegate: SceneDelegate) -> NSWindow {
        let window = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.delegate = delegate
        window.contentViewController = NSHostingController(rootView: BrowserWindow(controller: context).background(PrivateWindowClosing(controller: context)))
        BackgroundUIMode.show(window, key: true)
        return window
    }
    private func type(_ text: String, in tab: BrowserTab) async throws {
        tab.webView.loadHTMLString("<title>Form</title><textarea></textarea>", baseURL: URL(string: "https://example.test/form"))
        try await eventually("the form loads", timeout: 15) { tab.title == "Form" && !tab.isLoading }
        _ = try await tab.webView.evaluateJavaScript("document.querySelector('textarea').focus(); document.execCommand('insertText', false, '\(text)')")
        try await eventually("typed text is noticed") { tab.hasEditedFields }
    }
    private func download(in context: BrowserController) -> DownloadItem {
        let item = DownloadItem(); item.isPrivate = true
        context.downloads.items.append(item)
        return item
    }

    func testTheRedButtonAsksOnceAndOnlyWhenSomethingWouldBeLost() async throws {
        let profiles = BrowserProfiles(testing: true); defer { profiles.shutdown() }
        let (_, context) = try open(profiles), scene = SceneDelegate()
        let window = show(context, delegate: scene); defer { window.close() }
        try await eventually("the window is watched") { window.delegate is PrivateWindowGuard }
        let tab = try XCTUnwrap(context.session.selectedTab)
        try await type("a draft", in: tab)

        window.performClose(nil)
        XCTAssertEqual(questions.count, 1)
        XCTAssertTrue(window.isVisible); XCTAssertTrue(context.session.selectedTab === tab); XCTAssertTrue(tab.hasEditedFields)
        let question = try XCTUnwrap(questions.first)
        XCTAssertEqual(question.messageText, "Close Private Window?")
        XCTAssertEqual(question.informativeText, "Some pages have text you typed that hasn’t been sent.")
        XCTAssertEqual(question.buttons.map(\.title), ["Keep Browsing", "Close Window"])

        answer = .alertSecondButtonReturn
        window.performClose(nil)
        XCTAssertEqual(questions.count, 2)
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(scene.asked, 2); XCTAssertEqual(scene.closed, 1, "SwiftUI still hears about its window")

        let (_, empty) = try open(profiles), other = show(empty, delegate: scene); defer { other.close() }
        try await eventually("the window is watched") { other.delegate is PrivateWindowGuard }
        other.performClose(nil)
        XCTAssertEqual(questions.count, 2, "Nothing would be lost")
        XCTAssertFalse(other.isVisible)
    }

    func testClosingTheLastTabAsksAboutARunningDownloadOnce() throws {
        let profiles = BrowserProfiles(testing: true); defer { profiles.shutdown() }
        let (_, context) = try open(profiles)
        let item = download(in: context)
        let first = try XCTUnwrap(context.session.selectedTab)
        let second = context.session.addTab(isPrivate: true, load: false)
        context.requestCloseTab(second.id)
        XCTAssertTrue(questions.isEmpty, "Another tab keeps the window, and the download with it")

        context.requestCloseTab(first.id)
        XCTAssertEqual(questions.map(\.informativeText), ["Private downloads will stop. "])
        XCTAssertTrue(context.session.tabs.contains { $0 === first })
        answer = .alertSecondButtonReturn
        context.requestCloseTab(first.id)
        XCTAssertEqual(questions.count, 2)
        XCTAssertTrue(context.session.tabs.isEmpty)
        XCTAssertTrue(context.confirmEndingSession(), "The window follows its last tab")
        XCTAssertEqual(questions.count, 2, "without asking again")

        let (_, finished) = try open(profiles)
        download(in: finished).isFinished = true
        XCTAssertTrue(finished.confirmEndingSession())
        XCTAssertEqual(questions.count, 2)
        item.isFinished = true
    }

    func testSmallPrivateWindowsCountWithTheirPrivateWindow() async throws {
        let profiles = BrowserProfiles(testing: true); defer { profiles.shutdown() }
        let (id, context) = try open(profiles)
        let small = try XCTUnwrap(profiles.smallWindows.show(URL(string: "http://127.0.0.1:8768/tab-switch")!, in: context, isPrivateSession: true))
        try await eventually("the link loads", timeout: 15) { !small.tab.isLoading && small.tab.hasRenderedContent }
        XCTAssertTrue(context.confirmEndingSession()); XCTAssertTrue(questions.isEmpty)
        try await type("a reply", in: small.tab)
        XCTAssertFalse(context.confirmEndingSession())
        XCTAssertEqual(questions.count, 1)

        // On its own, a small window is all its session has, so a download there would stop too.
        profiles.endPrivateWindow(id)
        profiles.openExternalLinksPrivately = true; profiles.opensLinksInSmallWindow = true
        profiles.handleIncomingURL(URL(string: "http://127.0.0.1:8768/tab-switch")!)
        let alone = try XCTUnwrap(profiles.smallWindows.open.last)
        alone.controller.askBeforeClosing = { [unowned self] in questions.append($0); return answer }
        let item = download(in: alone.controller)
        alone.requestClose()
        XCTAssertEqual(questions.last?.informativeText, "Private downloads will stop. ")
        XCTAssertEqual(questions.count, 2); XCTAssertEqual(profiles.smallWindows.open.count, 1)
        item.isFinished = true
        alone.requestClose()
        XCTAssertEqual(questions.count, 2); XCTAssertTrue(profiles.smallWindows.open.isEmpty)
    }
}
