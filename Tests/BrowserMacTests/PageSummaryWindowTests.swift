import AppKit
import BrowserCore
@testable import BrowserEngine
import SwiftUI
import WebKit
import XCTest
@testable import PersonalBrowser

/// Summarizing a page in a real window kept off screen, with a stand-in for Apple's model.
@MainActor final class PageSummaryWindowTests: BackgroundUITestCase {
    private nonisolated static let answers = [
        ("morning boat", "After eleven years the morning ferry is back at the old harbour, and its first crossing was full."),
        ("bakery", "The pier’s bakery now opens at five, so walkers and sailors can buy bread before the boat leaves."),
        ("Pupils", "Island pupils travel free on weekdays until they finish their final exams."),
    ]
    private static func many(_ text: String) -> String { String(repeating: text + " ", count: 8) }
    private static let page = """
        <!doctype html><html lang=en><title>Harbour News</title><meta name=viewport content="width=device-width">
        <style>*{margin:0;box-sizing:border-box;font-family:-apple-system}body{padding:90px 60px;font-size:17px;line-height:1.5}h1{font-size:40px}p{margin:14px 0 60px;max-width:640px}
        @media(prefers-color-scheme:dark){body{background:#15181a;color:#eceff0}}</style>
        <main><h1>The ferry returns to the old harbour</h1><p>\(many("After eleven years the morning boat is back, and the first crossing was full of people from both villages on the bay."))</p>
        <h2>Bread at five</h2><p>\(many("The bakery beside the pier now opens at five so that sailors and early walkers can buy warm bread before it leaves."))</p>
        <h2>Free for school</h2><p id=school>\(many("Pupils from the island school cross on weekdays, and the council pays their tickets until they finish their exams."))</p></main>
        """

    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    private func marker(_ name: String, in window: NSWindow) -> NSView? {
        window.contentView.flatMap { descendants($0).first { $0.identifier?.rawValue == name } }
    }
    private func open(_ controller: BrowserController, _ appearance: BrowserAppearance = .light, availability: PageSummary.Availability = .ready,
                      pause: @escaping @Sendable (String) async throws -> Void = { _ in }) async throws -> (NSWindow, BrowserTab) {
        let host = NSHostingController(rootView: BrowserWindow(controller: controller)
            .environment(\.chromeReduceTransparencyOverride, true).browserAppearance(appearance))
        host.sizingOptions = []
        let window = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 700),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = host
        window.setContentSize(NSSize(width: 1200, height: 700))
        BackgroundUIMode.show(window, key: true)
        let tab = try XCTUnwrap(controller.session.selectedTab)
        tab.summaryModel = SummaryModel(availability: { availability }, supports: { _ in true }) { _, prompt in
            try await pause(prompt)
            return Self.answers.first { prompt.components(separatedBy: "Text:\n")[1].contains($0.0) }?.1 ?? ""
        }
        tab.webView.loadHTMLString(Self.page, baseURL: URL(string: "https://example.test/harbour"))
        try await eventually("page loads", timeout: 15) { tab.title == "Harbour News" && !tab.isLoading && tab.hasRenderedContent && tab.switchPresentation == nil }
        controller.dismissAddressFocus()
        try await eventually("the address bar is left") { !controller.profileUI.editingAddress }
        return (window, tab)
    }

    func testSummarizingAPageAndFindingWhereAPointCameFrom() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let (window, tab) = try await open(controller); defer { window.close() }
        XCTAssertNil(tab.summary); XCTAssertNil(marker("pageSummaryCard", in: window), "Nothing opens by itself")
        controller.summarizePage()
        let summary = try XCTUnwrap(tab.summary)
        try await eventually("the summary is ready") { summary.state == .done }
        XCTAssertEqual(summary.points.map(\.text), Self.answers.map(\.1))
        try await eventually("the card shows") { self.marker("pageSummaryCard", in: window) != nil }
        try await Task.sleep(for: .milliseconds(500))
        let card = try XCTUnwrap(marker("pageSummaryCard", in: window))
        XCTAssertTrue(tab.webView.bounds.contains(card.convert(card.bounds, to: tab.webView)))
        XCTAssertLessThan(card.bounds.width, tab.webView.bounds.width / 2, "The page stays readable beside it")
        let found = await summary.show(summary.points[2]); XCTAssertTrue(found)
        try await eventually("the passage is on screen") {
            try await tab.webView.callAsyncJavaScript("const r = document.querySelector('#school').getBoundingClientRect(); return r.top >= 0 && r.top < innerHeight / 2",
                                                      arguments: [:], in: nil, contentWorld: .page) as? Bool == true
        }
        // A page that moves to another address without loading one takes its summary away.
        _ = try await tab.webView.callAsyncJavaScript("history.pushState({}, '', '/next')", arguments: [:], in: nil, contentWorld: .page)
        try await eventually("the summary closes with its page") { tab.summary == nil && self.marker("pageSummaryCard", in: window) == nil }
        controller.summarizePage(); XCTAssertNotNil(tab.summary)
        controller.summarizePage(); XCTAssertNil(tab.summary, "The same command puts it away")
    }

    func testPictures() async throws {
        for appearance in [BrowserAppearance.light, .dark] {
            let suffix = appearance == .dark ? "dark" : "light"
            let controller = BrowserController(testing: true); defer { controller.shutdown() }
            let (window, tab) = try await open(controller, appearance, pause: { prompt in
                if prompt.contains("Pupils") { try await Task.sleep(for: .seconds(4)) }
            }); defer { window.close() }
            tab.summarizePage()
            try await eventually("two points") { tab.summary?.points.count == 2 }
            try await Task.sleep(for: .milliseconds(700))
            try await attach("summary-working-\(suffix)", window: window, tab: tab)
            try await eventually("done") { tab.summary?.state == .done }
            try await Task.sleep(for: .milliseconds(700))
            try await attach("summary-done-\(suffix)", window: window, tab: tab)
            let off = BrowserController(testing: true); defer { off.shutdown() }
            let (second, other) = try await open(off, appearance, availability: .off); defer { second.close() }
            other.summarizePage()
            try await eventually("says it's off") { other.summary?.availability == .off }
            try await Task.sleep(for: .milliseconds(700))
            try await attach("summary-off-\(suffix)", window: second, tab: other)
        }
    }

    /// The window's own drawing leaves out the page, so the page and the card are put together.
    private func attach(_ name: String, window: NSWindow, tab: BrowserTab) async throws {
        let content = try XCTUnwrap(window.contentView), web = tab.webView
        let page = try await web.takeSnapshot(configuration: nil)
        let chrome = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: chrome)
        let card = try XCTUnwrap(marker("pageSummaryCard", in: window))
        let cardFrame = card.convert(card.bounds, to: nil).insetBy(dx: -6, dy: -6), webFrame = web.convert(web.bounds, to: nil)
        let image = NSImage(size: content.bounds.size)
        image.lockFocus()
        chrome.draw(in: NSRect(origin: .zero, size: image.size))
        page.draw(in: webFrame.offsetBy(dx: 0, dy: -web.obscuredContentInsets.top))
        let top = NSRect(x: webFrame.minX, y: webFrame.maxY - web.obscuredContentInsets.top, width: webFrame.width, height: web.obscuredContentInsets.top)
        for frame in [top, cardFrame] {
            NSImage(cgImage: try XCTUnwrap(chrome.cgImage), size: image.size).draw(in: frame, from: frame, operation: .sourceOver, fraction: 1)
        }
        image.unlockFocus()
        let rep = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let shot = XCTAttachment(data: try XCTUnwrap(rep.representation(using: .png, properties: [:])), uniformTypeIdentifier: "public.png")
        shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }
}
