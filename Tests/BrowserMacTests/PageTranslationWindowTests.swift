import AppKit
import BrowserCore
@testable import BrowserEngine
import SwiftUI
import WebKit
import XCTest
@testable import PersonalBrowser

/// Translating a page in a real window kept off screen, with a stand-in for Apple's translator.
@MainActor final class PageTranslationWindowTests: BackgroundUITestCase {
    private nonisolated static let words = [
        "Le bateau revient au vieux port": "The ferry returns to the old harbour",
        "Après onze ans, le bateau du matin est de retour.": "After eleven years the morning boat is back.",
        "Il part à sept heures, et la première traversée était complète.": "It leaves at seven, and the first crossing was full.",
    ]
    private static let page = """
        <!doctype html><html lang=fr><title>Nouvelles du port</title><meta name=viewport content="width=device-width">
        <style>*{margin:0;box-sizing:border-box;font-family:-apple-system}body{padding:90px 60px;font-size:17px;line-height:1.5}h1{font-size:40px}p{margin:14px 0;max-width:640px}</style>
        <main>\(["Le bateau revient au vieux port"].map { "<h1>\($0)</h1>" }.joined())<p>Après onze ans, le bateau du matin est de retour.</p>
        <p>Il part à sept heures, et la première traversée était complète.</p></main>
        """

    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    private func marker(_ name: String, in window: NSWindow) -> NSView? {
        window.contentView.flatMap { descendants($0).first { $0.identifier?.rawValue == name } }
    }
    private func open(_ controller: BrowserController, _ appearance: BrowserAppearance = .light, ready: @escaping @MainActor () -> Bool = { true }) async throws -> (NSWindow, BrowserTab) {
        let host = NSHostingController(rootView: BrowserWindow(controller: controller)
            .environment(\.chromeReduceTransparencyOverride, true).browserAppearance(appearance))
        host.sizingOptions = []
        let window = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 700),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = host
        window.setContentSize(NSSize(width: 1200, height: 700))
        BackgroundUIMode.show(window, key: true)
        controller.session.settings.translationLanguage = "en"
        let tab = try XCTUnwrap(controller.session.selectedTab)
        tab.makeTranslate = { _, _ in
            guard ready() else { return nil }
            return { $0.map { [TranslatedRun(part: 0, text: Self.words[$0.parts[0]] ?? $0.parts[0].uppercased())] } }
        }
        tab.webView.loadHTMLString(Self.page, baseURL: URL(string: "https://example.test/port"))
        try await eventually("page loads", timeout: 15) { tab.title == "Nouvelles du port" && !tab.isLoading && tab.hasRenderedContent && tab.switchPresentation == nil }
        controller.dismissAddressFocus()
        try await eventually("the address bar is left") { !controller.profileUI.editingAddress }
        return (window, tab)
    }
    private func heading(_ tab: BrowserTab) async throws -> String? {
        try await tab.webView.callAsyncJavaScript("return document.querySelector('h1').textContent", arguments: [:], in: nil, contentWorld: .page) as? String
    }

    func testTranslatingFromTheMenusAndGoingBack() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let (window, tab) = try await open(controller); defer { window.close() }
        func command() -> OrivCommand? {
            OrivCommandRegistry.commands(OrivCommandContext(controller: controller, profiles: nil, openPrivateWindow: {}, openSettings: {})).first { $0.id == "translate" }
        }
        XCTAssertNil(tab.translator); XCTAssertNil(marker("pageTranslationBar", in: window), "Nothing opens by itself")
        XCTAssertEqual(command()?.title, "Translate Page")
        try XCTUnwrap(command()).run()
        try await eventually("translated") { try await self.heading(tab) == "The ferry returns to the old harbour" && tab.translator?.state == .translated }
        try await eventually("the bar shows") { self.marker("pageTranslationBar", in: window) != nil }
        let bar = try XCTUnwrap(marker("pageTranslationBar", in: window))
        XCTAssertTrue(tab.webView.bounds.contains(bar.convert(bar.bounds, to: tab.webView)))
        tab.translator?.showsBar = false
        try await eventually("the bar goes") { self.marker("pageTranslationBar", in: window) == nil }
        XCTAssertNotNil(marker("browserTranslateGeometry", in: window), "The address bar still says so")
        XCTAssertEqual(command()?.title, "Show Original")
        try XCTUnwrap(command()).run()
        try await eventually("original") { try await self.heading(tab) == "Le bateau revient au vieux port" }
        controller.newTab()
        XCTAssertNil(command(), "The start page has nothing to translate")
    }

    func testEscapeFromThePageClosesFindThenTheTranslationBar() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let (window, tab) = try await open(controller); defer { window.close() }
        func escape() throws {
            window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)))
        }
        tab.translatePage()
        try await eventually("translated") { tab.translator?.state == .translated }
        try await eventually("the bar shows") { self.marker("pageTranslationBar", in: window) != nil }
        controller.findRequest += 1
        try await eventually("find opens") { controller.profileUI.showFind }
        try await eventually("the page takes the keyboard") { window.makeFirstResponder(tab.webView); return window.firstResponder === tab.webView }
        try escape()
        try await eventually("Esc closes find first") { !controller.profileUI.showFind }
        XCTAssertEqual(tab.translator?.showsBar, true)
        try await eventually("the page has the keyboard again") { window.makeFirstResponder(tab.webView); return window.firstResponder === tab.webView }
        try escape()
        try await eventually("then the translation bar") { tab.translator?.showsBar == false }
        XCTAssertEqual(tab.translator?.state, .translated, "The page stays translated")
        XCTAssertFalse(tab.closePageBar(), "Nothing else is open")
    }

    func testTheBarSaysWhatIsHappening() {
        let french = Locale.Language(identifier: "fr"), name = PageTranslator.name(of: french)
        XCTAssertEqual(PageTranslationBar.title(.translating, from: french), "Translating from \(name)…")
        XCTAssertEqual(PageTranslationBar.title(.needsDownload, from: french), "\(name) isn’t on this Mac yet")
        XCTAssertEqual(PageTranslationBar.title(.failed("No."), from: nil), "No.")
    }

    func testPictures() async throws {
        for appearance in [BrowserAppearance.light, .dark] {
            let controller = BrowserController(testing: true); defer { controller.shutdown() }
            let suffix = appearance == .dark ? "dark" : "light"
            var ready = false
            let (window, tab) = try await open(controller, appearance) { ready }; defer { window.close() }
            tab.translatePage()
            try await eventually("needs a download") { tab.translator?.state == .needsDownload }
            try await Task.sleep(for: .milliseconds(700))
            try await attach("translate-download-\(suffix)", window: window, tab: tab)
            ready = true
            tab.translatePage()
            try await eventually("translated") { tab.translator?.state == .translated }
            try await Task.sleep(for: .milliseconds(700))
            try await attach("translate-done-\(suffix)", window: window, tab: tab)
            XCTAssertNil(tab.translator.flatMap(PageTranslationBar.note))
            tab.makeTranslate = { _, _ in
                { try $0.map { block in
                    guard !block.parts[0].hasPrefix("Il part") else { throw CancellationError() }
                    return [TranslatedRun(part: 0, text: Self.words[block.parts[0]] ?? block.parts[0].uppercased())]
                } }
            }
            tab.translatePage()
            try await eventually("all but one translated") { tab.translator?.state == .translated && tab.translator?.isPartial == true }
            XCTAssertEqual(tab.translator.flatMap(PageTranslationBar.note), "Some text couldn’t be translated.")
            try await Task.sleep(for: .milliseconds(700))
            try await attach("translate-partial-\(suffix)", window: window, tab: tab)
        }
    }

    /// The window's own drawing leaves out the page, so the page and the bar are put together.
    private func attach(_ name: String, window: NSWindow, tab: BrowserTab) async throws {
        let content = try XCTUnwrap(window.contentView), web = tab.webView
        let page = try await web.takeSnapshot(configuration: nil)
        let chrome = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: chrome)
        let bar = try XCTUnwrap(marker("pageTranslationBar", in: window))
        let barFrame = bar.convert(bar.bounds, to: nil).insetBy(dx: -6, dy: -6), webFrame = web.convert(web.bounds, to: nil)
        let image = NSImage(size: content.bounds.size)
        image.lockFocus()
        chrome.draw(in: NSRect(origin: .zero, size: image.size))
        page.draw(in: webFrame.offsetBy(dx: 0, dy: -web.obscuredContentInsets.top))
        let top = NSRect(x: webFrame.minX, y: webFrame.maxY - web.obscuredContentInsets.top, width: webFrame.width, height: web.obscuredContentInsets.top)
        for frame in [top, barFrame] {
            NSImage(cgImage: try XCTUnwrap(chrome.cgImage), size: image.size).draw(in: frame, from: frame, operation: .sourceOver, fraction: 1)
        }
        image.unlockFocus()
        let rep = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let shot = XCTAttachment(data: try XCTUnwrap(rep.representation(using: .png, properties: [:])), uniformTypeIdentifier: "public.png")
        shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }
}
