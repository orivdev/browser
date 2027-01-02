import BrowserCore
@testable import BrowserEngine
import SwiftUI
import WebKit
import XCTest
@testable import OrivMobile

/// What a page keeps, and what can be seen of it, while Oriv isn't in front.
@MainActor final class MobileLeavingTests: XCTestCase {
    private var unmount: (() -> Void)?
    override func tearDown() async throws { unmount?(); unmount = nil }

    // MARK: Calls and media

    /// Control Centre, Notification Centre and system questions make Oriv inactive without leaving it.
    func testAPageKeepsItsCallAndMediaUntilOrivLeavesTheScreen() async throws {
        let profiles = MobileProfiles(forceEphemeral: true), session = profiles.current.session
        defer { profiles.current.shutdown(); profiles.continuity.shutdown() }
        let configuration = WKWebViewConfiguration()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        let tab = session.addTab(configuration: configuration, load: false)
        tab.createWebView = { CaptureRecordingWebView(frame: .zero, configuration: $0) }
        let view = try XCTUnwrap(tab.webView as? CaptureRecordingWebView), host = UIViewController()
        unmount = try mountFixtureController(host)
        view.frame = host.view.bounds
        host.view.addSubview(view)
        profiles.phaseChanged(to: .active)
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:8768/one"))
        try await waitForWebFixture(tab, at: url) { tab.navigate(to: url) }
        _ = try await view.evaluateJavaScript("""
            window.fixtureAudio = new Audio('/media-files/tone.wav');
            fixtureAudio.loop = true;
            fixtureAudio.muted = true;
            document.body.append(fixtureAudio);
            fixtureAudio.play().catch(error => document.title = String(error));
            true;
            """)
        func playback() async -> WKMediaPlaybackState { await view.requestMediaPlaybackState() }
        try await eventually("media plays", timeout: 15, scaleForWebKit: true) { await playback() == .playing }
        let revision = tab.documentRevision
        view.stopped = []

        for _ in 0..<2 {
            profiles.phaseChanged(to: .inactive)
            XCTAssertTrue(session.isProfileActive, "Oriv is still on screen")
            XCTAssertTrue(profiles.continuity.isForeground)
            try await Task.sleep(for: .milliseconds(400))
            var state = await playback()
            XCTAssertEqual(state, .playing, "Control Centre doesn't pause the page")
            profiles.phaseChanged(to: .active)
            try await Task.sleep(for: .milliseconds(200))
            state = await playback()
            XCTAssertEqual(state, .playing)
            XCTAssertEqual(view.stopped, [], "The camera and microphone stay on")
        }

        profiles.phaseChanged(to: .inactive)
        profiles.phaseChanged(to: .background)
        XCTAssertFalse(session.isProfileActive)
        XCTAssertFalse(profiles.continuity.isForeground)
        XCTAssertEqual(Set(view.stopped), ["camera", "microphone"], "Leaving Oriv ends them")
        try await eventually("media waits in the background", timeout: 15, scaleForWebKit: true) { await playback() == .suspended }
        // The way back passes through inactive, where nothing starts yet, and can end in the background again.
        for phase in [ScenePhase.inactive, .background, .inactive] {
            profiles.phaseChanged(to: phase)
            XCTAssertFalse(session.isProfileActive)
        }
        profiles.phaseChanged(to: .active)
        XCTAssertTrue(session.isProfileActive)
        XCTAssertTrue(profiles.continuity.isForeground)
        try await eventually("media goes on", timeout: 15, scaleForWebKit: true) { await playback() == .playing }
        XCTAssertEqual(tab.documentRevision, revision, "The page was never loaded again")
    }

    // MARK: The app switcher

    /// iOS keeps a picture of every window for the app switcher.
    func testPrivatePagesAndCardsAreCoveredWhileOrivIsntInFront() async throws {
        let profiles = MobileProfiles(forceEphemeral: true), controller = profiles.current, session = controller.session
        defer { controller.shutdown(); profiles.continuity.shutdown() }
        // The app's own delegate looks at the app's own tabs. This one looks at the test's.
        let delegate = MobileAppDelegate()
        delegate.profiles = profiles
        let host = UIHostingController(rootView: MobileBrowserView(controller: controller, profiles: profiles)
            .browserAppearance(controller.appearance, followsPage: true).environment(\.scenePhase, .active))
        unmount = try mountFixtureController(host)
        let scene = try XCTUnwrap(host.view.window?.windowScene), key = scene.keyWindow
        func leave() { NotificationCenter.default.post(name: UIScene.willDeactivateNotification, object: scene) }
        func enterBackground() { NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: scene) }
        func comeBack() { NotificationCenter.default.post(name: UIScene.didActivateNotification, object: scene) }
        defer { comeBack() }
        var covers: [Data] = []
        /// Leaves and comes back, and says whether anything of Oriv could be seen meanwhile.
        func isCovered(_ what: String) async throws -> Bool {
            let before = visibleWindows(of: scene)
            leave()
            // At once: iOS may take its picture before anything else runs.
            let added = visibleWindows(of: scene).filter { !before.contains($0) }
            if !added.isEmpty { covers.append(picture(of: scene)) }
            XCTAssertTrue(scene.keyWindow === key, "The keyboard stays where it was")
            comeBack()
            XCTAssertEqual(visibleWindows(of: scene), before, "\(what) is back at once")
            return !added.isEmpty
        }

        let regular = try await page("harbour.example", in: session, isPrivate: false)
        var covered = try await isCovered("A regular page")
        XCTAssertFalse(covered)
        for name in ["first.example", "second.example"] {
            _ = try await page(name, in: session, isPrivate: true)
            covered = try await isCovered(name)
            XCTAssertTrue(covered, "A private page can't be seen")
        }
        controller.sheet = .settings
        try await eventually("Settings is open") { host.presentedViewController?.isBeingPresented == false }
        covered = try await isCovered("Settings over a private page")
        XCTAssertTrue(covered, "The page behind a sheet can't be seen")
        controller.sheet = nil
        try await eventually("Settings has closed") { host.presentedViewController == nil }

        session.selectTab(regular.id)
        covered = try await isCovered("A regular page beside private tabs")
        XCTAssertFalse(covered)
        controller.sheet = .tabs
        var mode: UISegmentedControl?
        try await eventually("the tab grid is open") {
            mode = host.view.window.flatMap { self.first(UISegmentedControl.self, in: $0) }
            return mode != nil && controller.tabPresentation.activeID == nil && !controller.gridMorph.isAnimating
        }
        covered = try await isCovered("The regular tabs")
        XCTAssertFalse(covered)
        let picker = try XCTUnwrap(mode)
        picker.selectedSegmentIndex = 1
        picker.sendActions(for: .valueChanged)
        try await eventually("the private tabs are shown") { controller.showsPrivatePages }
        covered = try await isCovered("The private tabs")
        XCTAssertTrue(covered, "Private cards can't be seen")
        XCTAssertEqual(covers.count, 4)
        XCTAssertEqual(Set(covers).count, 1, "The cover is the same whatever is under it")

        // A link opened privately can arrive on the way back, before Oriv is in front.
        picker.selectedSegmentIndex = 0
        picker.sendActions(for: .valueChanged)
        try await eventually("the regular tabs are shown") { !controller.showsPrivatePages }
        leave()
        XCTAssertNotEqual(picture(of: scene), covers[0])
        session.addTab(isPrivate: true, load: false)
        enterBackground()
        XCTAssertEqual(picture(of: scene), covers[0], "What opened meanwhile is covered too")
    }

    private func page(_ name: String, in session: BrowserSession, isPrivate: Bool) async throws -> BrowserTab {
        let tab = session.addTab(isPrivate: isPrivate, select: true, load: false), url = try XCTUnwrap(URL(string: "https://\(name)/"))
        try await waitForWebFixture(tab, at: url, timeout: 40) {
            tab.webView.loadHTMLString("<html lang=en><title>\(name)</title><h1>\(name)</h1>", baseURL: url)
        }
        return tab
    }
    private func picture(of scene: UIWindowScene) -> Data {
        UIGraphicsImageRenderer(bounds: scene.coordinateSpace.bounds).pngData { _ in
            for window in visibleWindows(of: scene) {
                window.drawHierarchy(in: window.frame, afterScreenUpdates: true)
            }
        }
    }
    /// The one in front comes last.
    private func visibleWindows(of scene: UIWindowScene) -> [UIWindow] {
        scene.windows.filter { !$0.isHidden }.sorted { $0.windowLevel < $1.windowLevel }
    }
    private func first<V: UIView>(_ type: V.Type, in view: UIView) -> V? {
        if let view = view as? V { return view }
        for child in view.subviews { if let found = first(type, in: child) { return found } }
        return nil
    }
}

/// Notes when a page's camera and microphone are ended, without using real ones.
@MainActor private final class CaptureRecordingWebView: WKWebView {
    var stopped: [String] = []
    override func setCameraCaptureState(_ state: WKMediaCaptureState, completionHandler: (@MainActor @Sendable () -> Void)? = nil) {
        if state == .none { stopped.append("camera") }
        completionHandler?()
    }
    override func setMicrophoneCaptureState(_ state: WKMediaCaptureState, completionHandler: (@MainActor @Sendable () -> Void)? = nil) {
        if state == .none { stopped.append("microphone") }
        completionHandler?()
    }
}
