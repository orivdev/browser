import BrowserCore
@testable import BrowserEngine
import SwiftUI
import WebKit
import XCTest
@testable import OrivMobile

/// What a page keeps while Oriv isn't in front.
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
