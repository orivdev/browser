import SwiftUI
import WebKit
import XCTest
import BrowserCore
@testable import BrowserEngine
@testable import OrivMobile

/// Summarizing a page in the iPhone's own browser screen, with a stand-in for Apple's model.
@MainActor final class MobilePageSummaryTests: XCTestCase {
    private static func many(_ text: String) -> String { String(repeating: text + " ", count: 8) }
    private static let page = """
        <title>Harbour News</title><meta name=viewport content="width=device-width,initial-scale=1">
        <style>*{margin:0;box-sizing:border-box;font-family:-apple-system}body{padding:16px 16px 900px;font-size:17px;line-height:1.5}h1{font-size:32px;line-height:1.2}p{margin:14px 0 60px}
        @media(prefers-color-scheme:dark){body{background:#15181a;color:#eceff0}}</style>
        <main><h1>The ferry returns to the old harbour</h1><p>\(many("After eleven years the morning boat is back, and the first crossing was full of people from both villages on the bay."))</p>
        <h2>Bread at five</h2><p>\(many("The bakery beside the pier now opens at five so that sailors and early walkers can buy warm bread before it leaves."))</p>
        <h2>Free for school</h2><p id=school>\(many("Pupils from the island school cross on weekdays, and the council pays their tickets until they finish their exams."))</p></main>
        """
    private nonisolated static let answers = [
        ("morning boat", "After eleven years the morning ferry is back at the old harbour, and its first crossing was full."),
        ("bakery", "The pier’s bakery now opens at five, so walkers and sailors can buy bread before the boat leaves."),
        ("Pupils", "Island pupils travel free on weekdays until they finish their final exams."),
    ]

    private func wait(_ what: String, _ condition: () async throws -> Bool) async throws {
        let end = Date.now.addingTimeInterval(20)
        while Date.now < end { if try await condition() { return }; try await Task.sleep(for: .milliseconds(30)) }
        XCTFail("Timed out: \(what)")
    }

    func testASummaryOverThePage() async throws {
        let profiles = MobileProfiles(), controller = profiles.current
        let before = controller.appearance
        defer { controller.appearance = before; controller.session.shutdown(); profiles.continuity.shutdown() }
        // The first page otherwise waits for the ad blocker's rules, which can take a while on a new simulator.
        try await controller.session.adBlocker.prepare()
        let tab = try XCTUnwrap(controller.session.selectedTab)
        tab.webView.loadHTMLString(Self.page, baseURL: URL(string: "https://example.test/harbour"))
        try await wait("page loads") { tab.title == "Harbour News" && !tab.isLoading }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        defer { previous?.makeKeyAndVisible() }
        for appearance in [BrowserAppearance.light, .dark] {
            controller.appearance = appearance
            let window = UIWindow(windowScene: scene)
            window.rootViewController = UIHostingController(rootView: MobileBrowserView(controller: controller, profiles: profiles)
                .browserAppearance(appearance, followsPage: true).environment(\.scenePhase, .active))
            window.makeKeyAndVisible()
            defer { window.isHidden = true }
            try await wait("page is on screen") { tab.webView.window === window }
            try await Task.sleep(for: .seconds(1))
            let name = appearance == .dark ? "dark" : "light"

            tab.summaryModel = SummaryModel(availability: { .ready }, supports: { _ in true }) { _, prompt in
                if prompt.contains("Pupils") { try await Task.sleep(for: .seconds(4)) }
                return Self.answers.first { prompt.components(separatedBy: "Text:\n")[1].contains($0.0) }?.1 ?? ""
            }
            tab.summarizePage()
            let summary = try XCTUnwrap(tab.summary)
            try await wait("two points") { summary.points.count == 2 }
            try await Task.sleep(for: .milliseconds(700))
            try shoot("summary-working-\(name)", window)
            try await wait("the summary is ready") { summary.state == .done }
            XCTAssertEqual(summary.points.count, 3)
            try await Task.sleep(for: .milliseconds(700))
            try shoot("summary-done-\(name)", window)
            let found = await summary.show(summary.points[2]); XCTAssertTrue(found)
            // The passage has to be above the card, where it can be read.
            try await wait("the passage is on screen") {
                try await tab.webView.callAsyncJavaScript("const r = document.querySelector('#school').getBoundingClientRect(); return r.top >= 60 && r.top < innerHeight * 0.45",
                                                          arguments: [:], in: nil, contentWorld: .page) as? Bool == true
            }
            try await Task.sleep(for: .milliseconds(900))
            try shoot("summary-passage-\(name)", window)
            tab.closeSummary(); XCTAssertNil(tab.summary)
            tab.webView.scrollView.contentOffset.y = -tab.webView.scrollView.adjustedContentInset.top

            tab.summaryModel = SummaryModel(availability: { .off }, supports: { _ in true }) { _, _ in "" }
            tab.summarizePage()
            try await Task.sleep(for: .milliseconds(700))
            try shoot("summary-off-\(name)", window)
            tab.closeSummary()
        }
    }

    private func shoot(_ name: String, _ window: UIWindow) throws {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        let shot = XCTAttachment(data: try XCTUnwrap(image.pngData()), uniformTypeIdentifier: "public.png")
        shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }
}
