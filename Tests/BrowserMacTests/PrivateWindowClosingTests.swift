import AppKit
import BrowserEngine
import SwiftUI
import WebKit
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

    func testMovingLastPrivateWindowTabAsksOnceAndPresentsRegularDestination() throws {
        let profiles = BrowserProfiles(testing: true); defer { profiles.shutdown() }
        let (_, context) = try open(profiles)
        let item = download(in: context)
        let url = try XCTUnwrap(URL(string: "https://example.test/move"))
        let first = try XCTUnwrap(context.session.selectedTabID)
        let tab = context.session.addTab(url: url, load: false)
        context.session.closeTab(first)
        var shown = 0
        profiles.showRegularWindow = { shown += 1 }
        try profiles.movePrivateTab(tab, from: context, to: profiles.active.id)
        XCTAssertTrue(context.session.selectedTab === tab)
        XCTAssertEqual(shown, 0)
        XCTAssertEqual(questions.map(\.informativeText), ["Private downloads will stop."])
        answer = .alertSecondButtonReturn
        try profiles.movePrivateTab(tab, from: context, to: profiles.active.id)
        XCTAssertTrue(context.session.tabs.isEmpty)
        XCTAssertTrue(context.confirmEndingSession())
        XCTAssertEqual(questions.count, 2)
        XCTAssertEqual(shown, 1)
        XCTAssertEqual(profiles.controller.session.selectedTab?.url, url)
        XCTAssertEqual(profiles.controller.session.selectedTab?.isPrivate, false)
        item.isFinished = true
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
        XCTAssertEqual(questions.map(\.informativeText), ["Private downloads will stop."])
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
        XCTAssertEqual(questions.last?.informativeText, "Private downloads will stop.")
        XCTAssertEqual(questions.count, 2); XCTAssertEqual(profiles.smallWindows.open.count, 1)
        item.isFinished = true
        alone.requestClose()
        XCTAssertEqual(questions.count, 2); XCTAssertTrue(profiles.smallWindows.open.isEmpty)
    }

    func testAPausedOrUnsavedPrivateDownloadCounts() throws {
        let profiles = BrowserProfiles(testing: true); defer { profiles.shutdown() }
        let (_, context) = try open(profiles), message = "Private downloads that aren’t saved yet will be deleted."
        for state in [\DownloadItem.isPaused, \.needsSaveLocation] {
            questions = []
            let item = download(in: context)
            item.isFinished = true; item[keyPath: state] = true
            XCTAssertFalse(context.confirmEndingSession())
            XCTAssertEqual(questions.map(\.informativeText), [message])
            let quitting = UnfinishedWork(in: profiles.allControllers)
            XCTAssertFalse(quitting.isEmpty); XCTAssertEqual(quitting.message(quitting: true), message)
            item[keyPath: state] = false
            XCTAssertTrue(context.confirmEndingSession())

            // Oriv keeps a regular one for the next launch.
            let kept = DownloadItem(); kept.isFinished = true; kept[keyPath: state] = true
            profiles.controller.downloads.items.append(kept)
            XCTAssertTrue(UnfinishedWork(in: profiles.allControllers).isEmpty)
            kept[keyPath: state] = false
        }
        let small = try openAlone(profiles)
        questions = []
        let item = download(in: small.controller)
        item.isFinished = true; item.needsSaveLocation = true
        small.requestClose()
        XCTAssertEqual(questions.map(\.informativeText), [message])
        XCTAssertEqual(profiles.smallWindows.open.count, 1)
        item.needsSaveLocation = false
        small.requestClose()
        XCTAssertTrue(profiles.smallWindows.open.isEmpty)
    }

    /// A small window with a private session of its own.
    private func openAlone(_ profiles: BrowserProfiles) throws -> SmallWindow {
        profiles.openExternalLinksPrivately = true; profiles.opensLinksInSmallWindow = true
        profiles.handleIncomingURL(URL(string: "http://127.0.0.1:8768/tab-switch")!)
        let small = try XCTUnwrap(profiles.smallWindows.open.last)
        small.controller.askBeforeClosing = { [unowned self] in questions.append($0); return answer }
        return small
    }
    private func closeItself(_ tab: BrowserTab) {
        let view = tab.webView
        view.uiDelegate?.webViewDidClose?(view)
    }

    func testAPageThatClosesItselfLeavesTheDownloadRunning() async throws {
        let profiles = BrowserProfiles(testing: true); defer { profiles.shutdown() }
        let (_, context) = try open(profiles)
        let popup = try XCTUnwrap(context.session.selectedTab), item = download(in: context)
        closeItself(popup)
        let left = try XCTUnwrap(context.session.selectedTab)
        XCTAssertFalse(left === popup); XCTAssertNil(left.url); XCTAssertTrue(left.isPrivate)
        XCTAssertEqual(context.session.tabs.count, 1); XCTAssertTrue(questions.isEmpty)
        context.requestCloseTab(left.id)
        XCTAssertEqual(questions.count, 1, "Closing what's left asks")
        item.isFinished = true
        closeItself(left)
        XCTAssertTrue(context.session.tabs.isEmpty, "With nothing to lose, the window goes with its page")

        // A small window goes with its page, so its session moves to a full window.
        let small = try openAlone(profiles), running = download(in: small.controller), windows = profiles.privateWindows.count
        try await eventually("the link loads", timeout: 15) { !small.tab.isLoading && small.tab.hasRenderedContent }
        closeItself(small.tab)
        try await eventually("the small window closes") { profiles.smallWindows.open.isEmpty }
        XCTAssertEqual(profiles.privateWindows.count, windows + 1)
        XCTAssertTrue(profiles.privateWindows.values.contains { $0 === small.controller })
        XCTAssertEqual(small.controller.session.tabs.count, 1); XCTAssertFalse(running.isFinished)

        let idle = try openAlone(profiles)
        try await eventually("the link loads", timeout: 15) { !idle.tab.isLoading && idle.tab.hasRenderedContent }
        closeItself(idle.tab)
        try await eventually("the small window closes") { profiles.smallWindows.open.isEmpty }
        XCTAssertEqual(profiles.privateWindows.count, windows + 1, "Nothing to keep")
        running.isFinished = true
    }

    /// Starts a real download from the local server in a page, which then closes itself. Returns the page's store.
    private func begin(_ path: String, in tab: BrowserTab, of context: BrowserController, stopped: @escaping (DownloadItem) -> Bool) async throws -> (DownloadItem, WKWebsiteDataStore) {
        let count = context.downloads.items.count, store = tab.webView.configuration.websiteDataStore
        let url = URL(string: "http://127.0.0.1:8768/\(path)?id=\(UUID().uuidString)")!
        tab.webView.startDownload(using: URLRequest(url: url)) { [weak tab] in tab?.onDownload?($0) }
        try await eventually("the download begins", timeout: 15) { context.downloads.items.count > count && context.downloads.items[0].bytesReceived > 0 }
        let item = context.downloads.items[0]
        XCTAssertTrue(item.isPrivate)
        if path == "large-download" { context.downloads.pause(item) }
        try await eventually("the download stops", timeout: 15) { stopped(item) }
        closeItself(tab)
        try await eventually("the page has gone") { item.sourceView == nil }
        return (item, store)
    }

    func testAPrivateDownloadGoesOnAfterItsPageHasGone() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let profiles = BrowserProfiles(testing: true); defer { profiles.shutdown() }
        let (id, context) = try open(profiles), downloads = context.downloads
        var saved = 0
        let choose: (String) async -> URL? = { _ in saved += 1; return folder.appendingPathComponent("\(saved).bin") }
        downloads.chooseDestination = choose
        downloads.autoResumeDelay = { _ in .seconds(600) }  // Tried by hand below, so the page is gone first.

        // Paused by hand, in the window's only page.
        var (item, store) = try await begin("large-download", in: XCTUnwrap(context.session.selectedTab), of: context) { $0.isPaused }
        XCTAssertFalse(context.session.selectedTab?.webView.configuration.websiteDataStore === store, "The empty tab has storage of its own")
        downloads.resume(item)
        try await eventually("the paused download is saved", timeout: 30) { item.isFinished && !item.isPaused }
        XCTAssertEqual(item.status, "Completed")
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(item.destination)), Data(repeating: 81, count: 8 * 1024 * 1024))
        XCTAssertNil(context.session.makeDownloadHost(for: store), "Let go once it's saved")

        // Cut off by the network, which comes back.
        (item, store) = try await begin("drop-resumable-download", in: XCTUnwrap(context.session.selectedTab), of: context) { $0.autoResume != nil }
        item.autoResume?.cancel(); item.autoResume = nil; item.isWaitingForNetwork = true
        downloads.networkChanged(true)
        try await eventually("the interrupted download is saved", timeout: 30) { item.isFinished && !item.isPaused }
        XCTAssertEqual(item.status, "Completed")
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(item.destination)), Data(repeating: 68, count: 1024 * 1024))

        // Cancelled, it leaves nothing.
        (item, store) = try await begin("large-download", in: XCTUnwrap(context.session.selectedTab), of: context) { $0.isPaused }
        let partial = try XCTUnwrap(item.temporaryURL)
        XCTAssertNotNil(context.session.makeDownloadHost(for: store))
        downloads.cancel(item)
        XCTAssertNil(context.session.makeDownloadHost(for: store)); XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))

        // A small window's session moves to a full one.
        let small = try openAlone(profiles)
        small.controller.downloads.chooseDestination = choose
        try await eventually("the link loads", timeout: 15) { !small.tab.isLoading && small.tab.hasRenderedContent }
        (item, store) = try await begin("large-download", in: small.tab, of: small.controller) { $0.isPaused }
        try await eventually("the small window closes") { profiles.smallWindows.open.isEmpty }
        small.controller.downloads.resume(item)
        try await eventually("the small window's download is saved", timeout: 30) { item.isFinished && !item.isPaused }
        XCTAssertEqual(item.status, "Completed")

        // And the session takes it along when it ends.
        (item, store) = try await begin("large-download", in: XCTUnwrap(context.session.selectedTab), of: context) { $0.isPaused }
        let last = try XCTUnwrap(item.temporaryURL)
        profiles.endPrivateWindow(id)
        XCTAssertNil(context.session.makeDownloadHost(for: store)); XCTAssertFalse(FileManager.default.fileExists(atPath: last.path))
    }

    /// A regular window's controller, where private tabs sit beside regular ones.
    private func regular(_ profiles: BrowserProfiles, saving folder: URL) -> BrowserController {
        let context = profiles.controller
        context.askBeforeClosing = { [unowned self] in questions.append($0); return answer }
        context.downloads.chooseDestination = { _ in folder.appendingPathComponent("\(UUID().uuidString).bin") }
        context.downloads.autoResumeDelay = { _ in .seconds(600) }
        return context
    }
    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    func testClosingTheLastPrivateTabStopsADownloadGoingOnWithoutItsPage() async throws {
        let folder = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: folder) }
        let profiles = BrowserProfiles(testing: true); defer { profiles.shutdown() }
        let context = regular(profiles, saving: folder), session = context.session, downloads = context.downloads
        for isRunning in [true, false] {
            let other = session.addTab(isPrivate: true, load: false), source = session.addTab(isPrivate: true, load: false)
            let item = try await begin("large-download", in: source, of: context) { $0.isPaused }.0
            let partial = try XCTUnwrap(item.temporaryURL), received = item.bytesReceived
            downloads.resume(item)
            weak let host = item.host
            weak let store = item.dataStore
            XCTAssertNotNil(host); XCTAssertNotNil(store)
            if isRunning { try await eventually("it goes on without its page", timeout: 15) { item.bytesReceived > received } }
            else { XCTAssertNil(item.download, "WebKit hasn't handed it over yet") }

            session.closeTab(other.id)
            XCTAssertFalse(session.tabs.contains(where: \.isPrivate))
            try await eventually("the download stops") { item.isFinished && !item.isCancelling }
            XCTAssertEqual(item.status, "Cancelled"); XCTAssertFalse(item.isPaused); XCTAssertFalse(item.canRetry)
            XCTAssertNil(item.host)
            try await eventually("its page and storage are let go") { host == nil && store == nil }
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(item.status, "Cancelled", "Nothing late brings it back")
            XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
        }

        // Closed while a pause is on its way: nothing is kept to resume.
        let last = session.addTab(isPrivate: true, load: false), count = downloads.items.count
        last.webView.startDownload(using: URLRequest(url: URL(string: "http://127.0.0.1:8768/large-download")!)) { [weak last] in last?.onDownload?($0) }
        try await eventually("the download begins", timeout: 15) { downloads.items.count > count && downloads.items[0].bytesReceived > 0 }
        let item = downloads.items[0], partial = try XCTUnwrap(item.temporaryURL)
        downloads.pause(item)
        XCTAssertTrue(item.isCancelling)
        session.closeTab(last.id)
        try await eventually("the download stops") { item.isFinished }
        XCTAssertEqual(item.status, "Cancelled"); XCTAssertFalse(item.isPaused); XCTAssertNil(item.resumeData)
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
    }

    func testClosingTheLastPrivateTabOfARegularWindowAsksAboutItsDownloads() throws {
        let folder = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: folder) }
        let profiles = BrowserProfiles(testing: true); defer { profiles.shutdown() }
        let context = regular(profiles, saving: folder), session = context.session
        let first = session.addTab(isPrivate: true, load: false), last = session.addTab(isPrivate: true, load: false)
        let item = download(in: context), ordinary = DownloadItem()
        context.downloads.items.append(ordinary)
        context.requestCloseTab(first.id)
        XCTAssertTrue(questions.isEmpty, "Another private tab is open")
        context.requestCloseTab(last.id)
        XCTAssertEqual(questions.map(\.messageText), ["Close your last private tab?"])
        XCTAssertEqual(questions.first?.informativeText, "Private downloads that haven’t finished will stop.")
        XCTAssertTrue(session.tabs.contains { $0 === last }); XCTAssertFalse(item.isFinished)

        // The page closes itself: an empty private tab stays in its place.
        closeItself(last)
        let left = try XCTUnwrap(session.tabs.first(where: \.isPrivate))
        XCTAssertFalse(left === last); XCTAssertEqual(session.selectedTabID, left.id); XCTAssertFalse(item.isFinished)

        answer = .alertSecondButtonReturn
        context.requestCloseTab(left.id)
        XCTAssertEqual(questions.count, 2)
        XCTAssertFalse(session.tabs.contains(where: \.isPrivate))
        XCTAssertEqual(item.status, "Cancelled"); XCTAssertTrue(item.isFinished)
        XCTAssertFalse(ordinary.isFinished, "Only private downloads stop")
        ordinary.isFinished = true

        // A whole file that still needs a place to be saved stays, as before, and nobody is asked.
        let whole = download(in: context), file = folder.appendingPathComponent("whole")
        try Data("whole".utf8).write(to: file)
        whole.isFinished = true; whole.needsSaveLocation = true; whole.temporaryURL = file
        context.requestCloseTab(session.addTab(isPrivate: true, load: false).id)
        XCTAssertEqual(questions.count, 2)
        XCTAssertTrue(whole.needsSaveLocation); XCTAssertEqual(whole.temporaryURL, file)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    func testCancellingWhileAResumeStartsLetsItsStorageGo() async throws {
        let folder = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: folder) }
        let profiles = BrowserProfiles(testing: true); defer { profiles.shutdown() }
        let context = regular(profiles, saving: folder), session = context.session, downloads = context.downloads
        session.addTab(isPrivate: true, load: false)
        for ending in [downloads.cancel, { _ in downloads.shutdown() }] {
            let source = session.addTab(isPrivate: true, load: false)
            let item = try await begin("drop-resumable-download", in: source, of: context) { $0.autoResume != nil }.0
            let partial = try XCTUnwrap(item.temporaryURL)
            weak let store = item.dataStore
            downloads.resume(item)
            weak let host = item.host
            XCTAssertNotNil(host); XCTAssertNotNil(store); XCTAssertNil(item.download, "WebKit hasn't handed it over yet")
            ending(item)
            XCTAssertNil(item.host); XCTAssertNil(item.sourceView)
            XCTAssertTrue(item.isFinished); XCTAssertFalse(item.canResume); XCTAssertFalse(item.canRetry)
            try await eventually("its page and storage are let go") { host == nil && store == nil }
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertTrue(item.isFinished, "Nothing late brings it back"); XCTAssertNil(item.download)
            XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
        }
    }
}
