import BrowserCore
import Foundation
import ImageIO
import WebKit
import XCTest
@testable import BrowserEngine

@MainActor final class HiddenItemsTests: XCTestCase {
    private let suite = "HiddenItemsTests-\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: suite)!
    private var windows: [NSWindow] = []
    override func tearDown() {
        windows.forEach { $0.contentView = nil; $0.close() }; windows = []
        defaults.removePersistentDomain(forName: suite); super.tearDown()
    }

    private static let page = """
        <!doctype html><meta http-equiv="Content-Security-Policy" content="style-src 'nonce-a'">
        <style nonce="a">
          * { margin: 0; box-sizing: border-box } body { height: 3000px; overflow: hidden }
          #top { height: 50px } .promo-box { height: 100px } .promo-box > div { height: 100px }
          main { height: 400px } main p { height: 100px }
          .signup-panel { position: fixed; left: 100px; top: 300px; width: 200px; height: 100px }
        </style>
        <body><div id="top">Top</div><div class="promo-box css-1a2b3c is-open"><div><span>Offer</span></div></div>
        <main id="content"><p>One</p><p>Two</p></main><div class="signup-panel">Join</div></body>
        """

    private func url(_ text: String) -> URL { URL(string: text)! }
    private func open(_ address: String = "https://example.test/a", settings: BrowserSettings, isPrivate: Bool = false,
                      html: String = page) async throws -> BrowserTab {
        let tab = BrowserTab(record: TabRecord(url: nil), isPrivate: isPrivate, settings: settings)
        settings.onHiddenItemsChanged = { [weak tab] in tab?.applyHiddenItems() }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        windows.append(window)
        tab.webView.frame = window.contentLayoutRect
        window.contentView = tab.webView
        try await load(address, in: tab, html: html)
        return tab
    }
    private func load(_ address: String, in tab: BrowserTab, html: String = page) async throws {
        tab.webView.loadHTMLString(html, baseURL: url(address))
        try await wait("page loads") { tab.url?.absoluteString == address && !tab.webView.isLoading }
    }
    private func wait(_ what: String, _ done: () async throws -> Bool) async throws {
        let end = Date().addingTimeInterval(10)
        while Date() < end { if try await done() { return }; try await Task.sleep(for: .milliseconds(20)) }
        XCTFail("Timed out: \(what)")
    }
    private func height(_ selector: String, in tab: BrowserTab) async throws -> Double {
        try await tab.webView.callAsyncJavaScript("return document.querySelector(s).getBoundingClientRect().height",
                                                  arguments: ["s": selector], in: nil, contentWorld: .page) as? Double ?? -1
    }
    private func waitForHeight(_ height: Double, of selector: String, in tab: BrowserTab) async throws {
        try await wait("\(selector) is \(height) high") { try await self.height(selector, in: tab) == height }
    }

    func testHidingAnItemKeepsItHiddenAcrossTheSiteUntilBroughtBack() async throws {
        let settings = BrowserSettings(defaults: defaults)
        let tab = try await open(settings: settings)
        tab.startHidingItems()
        let picker = try XCTUnwrap(tab.itemPicker)
        let chose = await picker.choose(at: CGPoint(x: 20, y: 80))
        XCTAssertTrue(chose)
        XCTAssertEqual(picker.item?.frame, CGRect(x: 0, y: 50, width: 600, height: 100), "The whole box, not the text in it")
        XCTAssertEqual(picker.item?.rule, HiddenItem(selector: "div.promo-box"), "Only names the site gave it")
        picker.hide()
        XCTAssertNil(picker.item)
        try await waitForHeight(0, of: ".promo-box", in: tab)
        XCTAssertEqual(picker.hidden.count, 1)
        XCTAssertNotNil(tab.itemPicker, "The picker stays open to hide more")

        // After a relaunch, another page of the site opens without it.
        let again = BrowserSettings(defaults: defaults)
        let later = try await open("https://www.example.test/b", settings: again)
        try await waitForHeight(0, of: ".promo-box", in: later)
        XCTAssertNil(later.itemPicker)
        XCTAssertEqual(again.hiddenItems(for: later.url, isPrivate: false).count, 1)
        try await load("https://another.test/", in: later)
        try await waitForHeight(100, of: ".promo-box", in: later)

        try await load("https://example.test/c", in: later)
        try await waitForHeight(0, of: ".promo-box", in: later)
        again.showHiddenItems(for: later.url, isPrivate: false)
        try await waitForHeight(100, of: ".promo-box", in: later)
        XCTAssertNil(defaults.object(forKey: "browser.hiddenItems"), "Nothing should be left naming the site")
    }

    func testAnItemWithoutANameIsHiddenOnItsPageOnlyAndUndoBringsItBack() async throws {
        let settings = BrowserSettings(defaults: defaults)
        let tab = try await open(settings: settings)
        tab.startHidingItems()
        let picker = try XCTUnwrap(tab.itemPicker)
        await picker.choose(at: CGPoint(x: 20, y: 270))
        XCTAssertEqual(picker.item?.rule, HiddenItem(selector: "#content > p:nth-of-type(2)", path: "/a"))
        await picker.grow()
        XCTAssertEqual(picker.item?.frame.height, 400)
        XCTAssertEqual(picker.item?.rule, HiddenItem(selector: "#content", path: "/a"), "A page's main content is never hidden on other pages")
        XCTAssertEqual(picker.item?.canGrow, false)
        await picker.shrink()
        XCTAssertEqual(picker.item?.canShrink, false)
        picker.hide()
        try await waitForHeight(0, of: "main p + p", in: tab)
        picker.undo()
        try await waitForHeight(100, of: "main p + p", in: tab)
        await picker.choose(at: CGPoint(x: 20, y: 270))
        picker.hide()
        try await waitForHeight(0, of: "main p + p", in: tab)
        _ = try await tab.webView.callAsyncJavaScript("history.pushState(null, '', '/b')", arguments: [:], in: nil, contentWorld: .page)
        try await waitForHeight(100, of: "main p + p", in: tab)
    }

    func testHidingAPanelThatBlocksThePageLetsItScroll() async throws {
        let settings = BrowserSettings(defaults: defaults)
        let tab = try await open(settings: settings)
        tab.startHidingItems()
        let picker = try XCTUnwrap(tab.itemPicker)
        await picker.choose(at: CGPoint(x: 150, y: 350))
        XCTAssertEqual(picker.item?.kind, "Panel")
        XCTAssertEqual(picker.item?.rule, HiddenItem(selector: "div.signup-panel", unlocksScrolling: true))
        picker.hide()
        try await waitForHeight(0, of: ".signup-panel", in: tab)
        try await wait("page scrolls") {
            try await tab.webView.callAsyncJavaScript("return getComputedStyle(document.body).overflowY", arguments: [:], in: nil, contentWorld: .page) as? String == "visible"
        }
    }

    func testTheOutlineIsRightWhenThePageIsZoomed() async throws {
        let settings = BrowserSettings(defaults: defaults)
        let tab = try await open(settings: settings)
        tab.webView.pageZoom = 1.5
        tab.startHidingItems()
        let picker = try XCTUnwrap(tab.itemPicker)
        try await wait("zoomed outline") {
            await picker.choose(at: CGPoint(x: 20, y: 200))
            return picker.item?.frame == CGRect(x: 0, y: 75, width: 600, height: 150)
        }
    }

    func testPrivateHidingIsForgottenAndLeavesNothingBehind() async throws {
        let settings = BrowserSettings(defaults: defaults)
        let tab = try await open(settings: settings, isPrivate: true)
        tab.startHidingItems()
        await tab.itemPicker?.choose(at: CGPoint(x: 20, y: 80))
        tab.itemPicker?.hide()
        try await waitForHeight(0, of: ".promo-box", in: tab)
        XCTAssertNil(defaults.object(forKey: "browser.hiddenItems"))
        XCTAssertTrue(settings.hiddenItems(for: tab.url, isPrivate: false).isEmpty)
        settings.endPrivateSession()
        XCTAssertTrue(settings.hiddenItems(for: tab.url, isPrivate: true).isEmpty)
    }

    func testASiteWithNothingHiddenGetsNoScriptAndForgettingASiteForgetsIt() async throws {
        let settings = BrowserSettings(defaults: defaults)
        let tab = try await open(settings: settings)
        let scripts = tab.webView.configuration.userContentController.userScripts.count
        settings.hide(HiddenItem(selector: "#top"), for: url("https://example.test/"), isPrivate: false)
        settings.hide(HiddenItem(selector: "#top"), for: url("https://another.test/"), isPrivate: false)
        try await waitForHeight(0, of: "#top", in: tab)
        XCTAssertEqual(tab.webView.configuration.userContentController.userScripts.count, scripts + 1)
        settings.forgetHiddenItems(of: BrowserSite(host: "example.test")!)
        try await waitForHeight(50, of: "#top", in: tab)
        XCTAssertEqual(tab.webView.configuration.userContentController.userScripts.count, scripts)
        XCTAssertEqual(settings.hiddenItemSiteCount, 1)
        settings.clearRules()
        XCTAssertEqual(settings.hiddenItemSiteCount, 0)
    }

    func testLeavingThePageOrClosingTheTabClosesThePicker() async throws {
        let settings = BrowserSettings(defaults: defaults)
        let tab = try await open(settings: settings)
        tab.startHidingItems()
        XCTAssertEqual(tab.webView.subviews.filter { $0 is PageItemPickerLayer }.count, 1)
        try await load("https://example.test/next", in: tab)
        XCTAssertNil(tab.itemPicker)
        XCTAssertTrue(tab.webView.subviews.allSatisfy { !($0 is PageItemPickerLayer) })
        tab.startHidingItems()
        XCTAssertNotNil(tab.itemPicker)
        tab.close()
        XCTAssertNil(tab.itemPicker)
    }

    func testAPictureHoldsTheWholePage() async throws {
        let html = "<!doctype html><style>*{margin:0}div{height:1500px}</style><div style='background:#f00'></div><div style='background:#00f'></div>"
        let tab = try await open(settings: BrowserSettings(defaults: defaults), html: html)
        let picture = try await PageShot.whole(tab.webView).picture()
        XCTAssertFalse(picture.isCutShort)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(picture.png as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        // A Mac that always shows scroll bars leaves the page less than the window's 600 points.
        let width = try await tab.webView.callAsyncJavaScript("return document.documentElement.clientWidth", arguments: [:], in: nil, contentWorld: .page) as? Int
        XCTAssertEqual(image.width, try XCTUnwrap(width) * 2)
        XCTAssertEqual(image.height, 6000)
        let bitmap = NSBitmapImageRep(cgImage: image)
        let top = try XCTUnwrap(bitmap.colorAt(x: 600, y: 100)), bottom = try XCTUnwrap(bitmap.colorAt(x: 600, y: 5900))
        XCTAssertGreaterThan(top.redComponent, 0.9); XCTAssertLessThan(top.blueComponent, 0.1)
        XCTAssertGreaterThan(bottom.blueComponent, 0.9); XCTAssertLessThan(bottom.redComponent, 0.2)
    }

    func testCaptureBudgetOnlyKeepsCompleteRows() async throws {
        let html = "<!doctype html><style>*{margin:0}div{height:1500px;width:1100px;background:#0a0}</style><div></div>"
        let tab = try await open(settings: BrowserSettings(defaults: defaults), html: html)
        let full = try await PageShot.whole(tab.webView)
        XCTAssertEqual(full.tiles.count, 6)
        let bytes = full.tiles.prefix(3).reduce(0) { $0 + $1.png.count }
        let shot = try await PageShot.whole(tab.webView, tileByteLimit: bytes)
        XCTAssertTrue(shot.isCutShort)
        XCTAssertFalse(shot.isTooWide)
        XCTAssertEqual(shot.size, CGSize(width: 1100, height: 500))
        XCTAssertEqual(shot.tiles.count, 2)
        XCTAssertFalse(try shot.pdf(paper: nil, margin: 0, title: "Test").isEmpty)
        do {
            _ = try await PageShot.whole(tab.webView, tileByteLimit: 1)
            XCTFail("A partial first row cannot be exported")
        } catch PageShot.Failure.unreadable {}
        let y = try await tab.webView.evaluateJavaScript("scrollY") as? Double
        XCTAssertEqual(y, 0)
    }

    func testAVeryWidePageIsntCalledTooLong() async throws {
        let html = "<!doctype html><style>*{margin:0}div{height:300px;width:6600px;background:#0a0}</style><div></div>"
        let tab = try await open(settings: BrowserSettings(defaults: defaults), html: html)
        let shot = try await PageShot.whole(tab.webView)
        XCTAssertEqual(shot.size.width, 6_000)
        XCTAssertTrue(shot.isCutShort && shot.isTooWide)
    }

    func testAVeryLongPictureIsCutShortInsteadOfBecomingUnreadable() async throws {
        let html = "<!doctype html><style>*{margin:0}div{height:36000px;background:#0a0}</style><div></div>"
        let tab = try await open(settings: BrowserSettings(defaults: defaults), html: html)
        let shot = try await PageShot.whole(tab.webView)
        XCTAssertFalse(shot.isCutShort, "The capture has the whole page, and so does its PDF")
        XCTAssertEqual(shot.size.height, 36_000)
        let picture = try shot.picture()
        XCTAssertTrue(picture.isCutShort)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(picture.png as CFData, nil))
        XCTAssertEqual(CGImageSourceCreateImageAtIndex(source, 0, nil)?.height, 30_000)
    }
}
