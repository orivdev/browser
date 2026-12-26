import AppKit
import BrowserCore
import BrowserEngine
import CoreLocation
import SwiftUI
import WebKit
import XCTest
@testable import PersonalBrowser

/// Pages asking for the person's location, with a made-up position so macOS is never asked.
@MainActor final class PageLocationTests: BackgroundUITestCase {
    private final class FakeLocation: LocationSource {
        var onPosition: ((CLLocation) -> Void)?
        var onFailure: (() -> Void)?
        var isRefused = false, fails = false
        private(set) var starts = 0, stops = 0
        func start() {
            starts += 1
            if fails { onFailure?() }
            else { onPosition?(CLLocation(coordinate: .init(latitude: 12.5, longitude: 80.25), altitude: 7, horizontalAccuracy: 30, verticalAccuracy: -1, timestamp: .now)) }
        }
        func stop() { stops += 1 }
        func setHighAccuracy(_ on: Bool) {}
    }
    private lazy var fake = FakeLocation()
    private let ask = """
        <script>window.answers = []; window.locate = () => navigator.geolocation.getCurrentPosition(
            p => answers.push(p.coords.latitude + ',' + p.coords.longitude + ',' + p.coords.accuracy + ',' + p.coords.altitude),
            e => answers.push('error ' + e.code), {timeout: 5000})</script>
        """

    private func open(_ controller: BrowserController) async throws -> (BrowserTab, NSWindow) {
        let real = PageLocation.shared.source
        PageLocation.shared.source = fake
        addTeardownBlock { @MainActor in PageLocation.shared.source = real }
        let host = NSHostingController(rootView: BrowserWindow(controller: controller).browserAppearance(.light))
        host.sizingOptions = []
        let window = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = host; window.setContentSize(NSSize(width: 1100, height: 700))
        BackgroundUIMode.show(window, key: true)
        let tab = try XCTUnwrap(controller.session.selectedTab)
        // WebKit keeps a page's question until the page can be seen, and test windows are off screen.
        let occlusion = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        XCTAssertTrue(tab.webView.responds(to: occlusion))
        typealias Set = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(tab.webView.method(for: occlusion), to: Set.self)(tab.webView, occlusion, false)
        try await load(tab, ask)
        try await eventually("page is in the window") { tab.webView.window === window }
        let visibility = try await tab.webView.evaluateJavaScript("document.visibilityState") as? String
        XCTAssertEqual(visibility, "visible")
        return (tab, window)
    }
    private func load(_ tab: BrowserTab, _ body: String, at address: String = "https://maps.example.test/") async throws {
        let title = "Map \(UUID().uuidString)"
        tab.webView.loadHTMLString("<title>\(title)</title>" + body, baseURL: URL(string: address))
        try await eventually("page loads", timeout: 15) { tab.title == title && !tab.isLoading }
    }
    private func locate(_ tab: BrowserTab) async throws { _ = try await tab.webView.evaluateJavaScript("locate(); 0") }
    private func answers(_ tab: BrowserTab, _ count: Int) async throws -> [String] {
        var found: [String] = []
        for _ in 0..<100 {
            found = try await tab.webView.evaluateJavaScript("answers") as? [String] ?? []
            if found.count >= count { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        return found
    }
    private func state(_ tab: BrowserTab) async throws -> String? {
        try await tab.webView.callAsyncJavaScript("return (await navigator.permissions.query({name: 'geolocation'})).state", contentWorld: .page) as? String
    }
    private func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    private func answer(_ response: NSApplication.ModalResponse, remember: Bool? = nil, in window: NSWindow, text: String) async throws {
        try await eventually("Oriv asks") { window.attachedSheet != nil }
        let sheet = try XCTUnwrap(window.attachedSheet), all = views(try XCTUnwrap(sheet.contentView))
        XCTAssertTrue(all.compactMap { ($0 as? NSTextField)?.stringValue }.contains { $0.contains(text) }, "The question says “\(text)”")
        let box = all.compactMap { $0 as? NSButton }.first { $0.title == "Remember for this site" && !$0.isHidden }
        if let remember { try XCTUnwrap(box).state = remember ? .on : .off } else { XCTAssertNil(box) }
        window.endSheet(sheet, returnCode: response)
        try await eventually("the question goes") { window.attachedSheet == nil }
    }

    func testClosingTabDismissesPendingLocationQuestion() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let (tab, window) = try await open(controller); defer { window.close() }
        try await locate(tab)
        try await eventually("Oriv asks") { window.attachedSheet != nil }
        controller.session.closeTab(tab.id)
        try await eventually("Closing the tab dismisses its question") { window.attachedSheet == nil }
        XCTAssertEqual(fake.starts, 0)
    }

    /// Answering it later would leave Oriv for a page that is no longer there.
    func testClosingTabDismissesItsQuestionAboutAnotherApp() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let (tab, window) = try await open(controller); defer { window.close() }
        let other = controller.session.addTab(url: nil, select: false, load: false)
        try await load(tab, "<a href='mailto:a@example.com'>Write</a><a target=_blank href='mailto:b@example.com'>Write in a new tab</a>")
        _ = try await tab.webView.evaluateJavaScript("document.links[1].click(); 0")
        try await answer(.alertSecondButtonReturn, in: window, text: "b@example.com")
        XCTAssertTrue(controller.session.selectedTab === tab)
        _ = try await tab.webView.evaluateJavaScript("document.links[0].click(); 0")
        try await eventually("Oriv asks") { window.attachedSheet != nil }
        let words = views(try XCTUnwrap(window.attachedSheet?.contentView)).compactMap { ($0 as? NSTextField)?.stringValue }
        XCTAssertTrue(words.contains("Open another application?"), "\(words)")
        controller.session.closeTab(other.id)
        XCTAssertNotNil(window.attachedSheet, "Another tab has nothing to do with it")
        controller.session.closeTab(tab.id)
        try await eventually("Closing the tab dismisses its question") { window.attachedSheet == nil }
    }

    func testAPageGetsThePositionOnlyOnceAllowed() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let (tab, window) = try await open(controller); defer { window.close() }
        let before = try await state(tab)
        XCTAssertEqual(before, "prompt", "A page that checks first is told it can ask")
        try await locate(tab)
        try await eventually("Oriv asks") { window.attachedSheet != nil }
        XCTAssertEqual(fake.starts, 0, "Nothing is looked up before the answer")
        try await answer(.alertFirstButtonReturn, remember: false, in: window, text: "maps.example.test")
        let found = try await answers(tab, 1)
        XCTAssertEqual(found, ["12.5,80.25,30,null"])
        try await eventually("Oriv stops looking") { self.fake.stops == 1 }
        XCTAssertEqual(controller.session.settings.rule(for: tab.url, isPrivate: false), SiteRule(), "One yes isn't remembered")
    }

    func testRememberedAnswersAreNotAskedAgain() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let (tab, window) = try await open(controller); defer { window.close() }
        try await locate(tab)
        try await answer(.alertSecondButtonReturn, remember: true, in: window, text: "maps.example.test")
        var found = try await answers(tab, 1), now = try await state(tab)
        XCTAssertEqual(found, ["error 1"]); XCTAssertEqual(now, "denied")
        XCTAssertEqual(controller.session.settings.rule(for: tab.url, isPrivate: false).location, .block)
        try await load(tab, ask); try await locate(tab)
        found = try await answers(tab, 1)
        XCTAssertEqual(found, ["error 1"]); XCTAssertNil(window.attachedSheet); XCTAssertEqual(fake.starts, 0)

        var rule = SiteRule(); rule.location = .allow
        controller.session.settings.setRule(rule, for: try XCTUnwrap(tab.url), isPrivate: false)
        try await load(tab, ask); try await locate(tab)
        found = try await answers(tab, 1); now = try await state(tab)
        XCTAssertEqual(found, ["12.5,80.25,30,null"]); XCTAssertEqual(now, "granted"); XCTAssertNil(window.attachedSheet)
        // The yes is for that site only.
        try await load(tab, ask, at: "https://other.example.test/"); try await locate(tab)
        try await answer(.alertSecondButtonReturn, remember: false, in: window, text: "other.example.test")
        XCTAssertEqual(fake.starts, 1)
    }

    func testAnEmbeddedSiteIsNamedAndNeverRemembered() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let (tab, window) = try await open(controller); defer { window.close() }
        var rule = SiteRule(); rule.location = .allow
        controller.session.settings.setRule(rule, for: URL(string: "http://localhost:8768/")!, isPrivate: false)
        tab.webView.configuration.userContentController.addUserScript(WKUserScript(
            source: "if (window !== top) navigator.geolocation.getCurrentPosition(() => {}, () => {})", injectionTime: .atDocumentEnd, forMainFrameOnly: false))
        let page = "<iframe allow='geolocation' src='http://127.0.0.1:8768/tab-switch'></iframe>"
        try await load(tab, page, at: "http://localhost:8768/")
        try await eventually("Oriv asks") { window.attachedSheet != nil }
        let words = views(try XCTUnwrap(window.attachedSheet?.contentView)).compactMap { ($0 as? NSTextField)?.stringValue }
        XCTAssertTrue(words.contains { $0.contains("Allow “http://127.0.0.1:8768”") }, "\(words)")
        try await answer(.alertSecondButtonReturn, in: window, text: "part of the page from http://localhost:8768")
        XCTAssertEqual(fake.starts, 0, "The page's own yes doesn't cover the site inside it")
        // Blocking the page blocks what's inside it.
        rule.location = .block
        controller.session.settings.setRule(rule, for: URL(string: "http://localhost:8768/")!, isPrivate: false)
        try await load(tab, page, at: "http://localhost:8768/")
        try await Task.sleep(for: .seconds(1))
        XCTAssertNil(window.attachedSheet); XCTAssertEqual(fake.starts, 0)
    }

    func testWhenMacOSRefusesThePageIsToldAndThePersonIsShownWhereOnce() async throws {
        fake.isRefused = true
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let (tab, window) = try await open(controller); defer { window.close() }
        try await locate(tab)
        try await answer(.alertSecondButtonReturn, in: window, text: "Location is turned off for Oriv")
        try await locate(tab)
        let found = try await answers(tab, 2)
        XCTAssertEqual(found, ["error 1", "error 1"]); XCTAssertNil(window.attachedSheet); XCTAssertEqual(fake.starts, 0)
    }

    func testClosingAWatchedTabStopsTheProvider() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let (tab, window) = try await open(controller); defer { window.close() }
        var rule = SiteRule(); rule.location = .allow
        controller.session.settings.setRule(rule, for: try XCTUnwrap(tab.url), isPrivate: false)
        _ = try await tab.webView.evaluateJavaScript("navigator.geolocation.watchPosition(p => answers.push('found'))")
        let found = try await answers(tab, 1)
        XCTAssertEqual(found, ["found"])
        XCTAssertEqual(fake.starts, 1)
        XCTAssertEqual(fake.stops, 0)
        controller.session.closeTab(tab.id)
        try await eventually("the last watcher releases the source") { self.fake.stops == 1 }
        fake.onPosition?(CLLocation(latitude: 0, longitude: 0))
        fake.onFailure?()
        XCTAssertEqual(fake.starts, 1)
    }

    /// Never reaches macOS, so it can't ask the person anything.
    private final class FakeManager: CLLocationManager {
        var status = CLAuthorizationStatus.authorizedAlways
        private(set) var asks = 0, starts = 0, stops = 0
        override var authorizationStatus: CLAuthorizationStatus { status }
        override func requestWhenInUseAuthorization() { asks += 1 }
        override func startUpdatingLocation() { starts += 1 }
        override func stopUpdatingLocation() { stops += 1 }
    }

    func testSystemLocationIgnoresNotYetAndNothingLateIsKept() {
        let manager = FakeManager()
        let source = SystemLocation { manager }
        let location = PageLocation(source: source)
        var failures = 0
        let fail = source.onFailure
        source.onFailure = { failures += 1; fail?() }
        manager.status = .notDetermined
        source.start()
        XCTAssertEqual([manager.asks, manager.starts], [1, 1])
        XCTAssertTrue(manager.delegate === source)
        source.locationManager(manager, didFailWithError: CLError(.locationUnknown))
        source.locationManager(manager, didFailWithError: NSError(domain: kCLErrorDomain, code: CLError.locationUnknown.rawValue))
        XCTAssertEqual(failures, 0, "“Unknown” only means not yet")
        source.locationManager(manager, didFailWithError: CLError(.denied))
        XCTAssertEqual(failures, 1)

        source.stop()
        XCTAssertEqual(manager.stops, 1)
        source.locationManager(manager, didUpdateLocations: [CLLocation(latitude: 12.5, longitude: 80.25)])
        source.locationManager(manager, didUpdateLocations: [])
        source.locationManager(manager, didFailWithError: CLError(.network))
        XCTAssertNil(location.latest, "No page is waiting, so the position isn't kept")
        manager.status = .denied
        XCTAssertTrue(source.isRefused)
        XCTAssertEqual(manager.asks, 1)
    }

    /// WebKit can free a manager and give its address to a new one, which then has no provider.
    func testEveryRequestSetsTheProviderUnlessThatManagerIsWaiting() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let (tab, window) = try await open(controller); defer { window.close() }
        var rule = SiteRule(); rule.location = .allow
        controller.session.settings.setRule(rule, for: try XCTUnwrap(tab.url), isPrivate: false)
        let shared = PageLocation.shared
        let before = shared.providersSet
        XCTAssertTrue(shared.attach(to: tab.webView)); XCTAssertTrue(shared.attach(to: tab.webView))
        XCTAssertEqual(shared.providersSet, before + 2)
        _ = try await tab.webView.evaluateJavaScript("navigator.geolocation.watchPosition(p => answers.push('found')); 0")
        _ = try await answers(tab, 1)
        let watching = shared.providersSet
        XCTAssertTrue(shared.attach(to: tab.webView))
        XCTAssertEqual(shared.providersSet, watching, "A manager waiting for positions keeps the provider it started")
        XCTAssertEqual(fake.starts, 1)
        controller.session.closeTab(tab.id)
        try await eventually("the watcher stops") { self.fake.stops == 1 }
    }

    func testAFailureReachesThePage() async throws {
        fake.fails = true
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let (tab, window) = try await open(controller); defer { window.close() }
        try await locate(tab)
        try await answer(.alertFirstButtonReturn, remember: false, in: window, text: "maps.example.test")
        let found = try await answers(tab, 1)
        XCTAssertEqual(found, ["error 2"])
    }
}
