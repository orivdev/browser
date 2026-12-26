import AppKit
import BrowserCore
@testable import BrowserEngine
import SwiftUI
import WebKit
import XCTest
@testable import PersonalBrowser

/// Hiding part of a page in a real window kept off screen, with the mouse and the keyboard.
@MainActor final class PageItemPickerWindowTests: BackgroundUITestCase {
    private final class ActiveWindow: BackgroundUIMode.Window {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
    }
    private static let page = """
        <title>Harbour News</title><meta name=viewport content="width=device-width">
        <style>*{margin:0;box-sizing:border-box;font-family:-apple-system}body{height:2400px;padding:24px 60px;font-size:17px;line-height:1.5}
        .offer-banner{background:#ffe9b8;height:90px;padding:30px;border-radius:12px;margin-bottom:24px}h1{font-size:40px}main p{margin:14px 0;max-width:640px}</style>
        <div class="offer-banner">Subscribe today and save on your first year.</div>
        <main><h1>The ferry returns to the old harbour</h1><p>After eleven years the morning boat is back.</p>
        <p>It leaves at seven, and the first crossing was full.</p></main>
        """

    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    private func marker(_ name: String, in window: NSWindow) -> NSView? {
        window.contentView.flatMap { descendants($0).first { $0.identifier?.rawValue == name } }
    }
    private func layer(in tab: BrowserTab) -> PageItemPickerLayer? { tab.webView.subviews.compactMap { $0 as? PageItemPickerLayer }.first }
    private func open(_ controller: BrowserController, _ appearance: BrowserAppearance = .light) async throws -> (NSWindow, BrowserTab) {
        let host = NSHostingController(rootView: BrowserWindow(controller: controller)
            .environment(\.chromeReduceTransparencyOverride, true).browserAppearance(appearance))
        host.sizingOptions = []
        let window = ActiveWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 760),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = host
        window.setContentSize(NSSize(width: 1200, height: 760))
        BackgroundUIMode.show(window, key: true)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        let tab = try XCTUnwrap(controller.session.selectedTab)
        tab.webView.loadHTMLString(Self.page, baseURL: URL(string: "https://example.test/news"))
        try await eventually("page loads", timeout: 15) { tab.title == "Harbour News" && !tab.isLoading && tab.hasRenderedContent && tab.switchPresentation == nil }
        controller.dismissAddressFocus()
        try await eventually("the address bar is left") { !controller.profileUI.editingAddress }
        return (window, tab)
    }
    /// A point in the page's own pixels, in the layer over it.
    private func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, in tab: BrowserTab, _ window: NSWindow) throws -> NSEvent {
        let view = tab.webView, top = view.obscuredContentInsets.top
        let point = view.convert(NSPoint(x: x, y: view.isFlipped ? y + top : view.bounds.height - y - top), to: nil)
        return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 0))
    }
    private func key(_ code: UInt16, in window: NSWindow) throws {
        NSApp.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)))
    }
    private func bannerHeight(_ tab: BrowserTab) async throws -> Double {
        try await tab.webView.callAsyncJavaScript("return document.querySelector('.offer-banner').getBoundingClientRect().height",
                                                  arguments: [:], in: nil, contentWorld: .page) as? Double ?? -1
    }

    func testPointingClickingAndReturnHideABannerAndEscapeStepsOut() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let (window, tab) = try await open(controller); defer { window.close() }
        window.makeFirstResponder(tab.webView)
        XCTAssertTrue(tab.canHideItems)
        controller.hidePartOfPage()
        let picker = try XCTUnwrap(tab.itemPicker), layer = try XCTUnwrap(layer(in: tab))
        XCTAssertTrue(window.firstResponder === layer)
        try await eventually("the bar shows") { self.marker("pageItemPickerBar", in: window) != nil }
        let bar = try XCTUnwrap(marker("pageItemPickerBar", in: window))
        XCTAssertTrue(tab.webView.bounds.contains(bar.convert(bar.bounds, to: tab.webView)))

        layer.mouseMoved(with: try event(.mouseMoved, 200, 60, in: tab, window))
        try await eventually("the pointer outlines the banner") { picker.item?.frame.height == 90 }
        XCTAssertFalse(picker.isChosen)
        XCTAssertEqual(picker.item?.frame.minY ?? 0, 24 + tab.webView.obscuredContentInsets.top, accuracy: 1, "The outline allows for the toolbar over the page")
        layer.mouseDown(with: try event(.leftMouseDown, 200, 60, in: tab, window))
        try await eventually("a click chooses it") { picker.isChosen }
        XCTAssertEqual(PageItemPickerBar.scope(picker, site: "example.test"), "Hides on all of example.test")
        try key(36, in: window)
        try await eventually("Return hides it") { try await self.bannerHeight(tab) == 0 }
        XCTAssertEqual(controller.session.settings.hiddenItems(for: tab.url, isPrivate: false).map(\.selector), ["div.offer-banner"])

        layer.mouseDown(with: try event(.leftMouseDown, 200, 120, in: tab, window))
        try await eventually("something else is chosen") { picker.isChosen }
        try key(53, in: window)
        try await eventually("Escape lets go first") { !picker.isChosen }
        XCTAssertNotNil(tab.itemPicker)
        try key(53, in: window)
        XCTAssertNil(tab.itemPicker, "Then it closes")
        XCTAssertTrue(window.firstResponder === tab.webView, "Keys go back to the page")
        try await eventually("the bar goes") { self.marker("pageItemPickerBar", in: window) == nil }
    }

    func testDetachedPickerCannotUndoOnAnotherSiteOrCloseItsPicker() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let (window, tab) = try await open(controller); defer { window.close() }
        controller.hidePartOfPage()
        let old = try XCTUnwrap(tab.itemPicker)
        await old.choose(at: CGPoint(x: 200, y: 60 + tab.webView.obscuredContentInsets.top))
        old.hide()
        let rule = try XCTUnwrap(old.hidden.last)
        let next = try XCTUnwrap(URL(string: "https://other.example.test/news"))
        controller.session.settings.hide(rule, for: next, isPrivate: false)
        tab.webView.loadHTMLString(Self.page, baseURL: next)
        try await eventually("navigation ends the picker") { tab.url == next && !tab.isLoading && tab.itemPicker == nil }
        tab.startHidingItems()
        let current = try XCTUnwrap(tab.itemPicker)
        old.undo()
        old.finish()
        XCTAssertEqual(controller.session.settings.hiddenItems(for: next, isPrivate: false), [rule])
        XCTAssertTrue(tab.itemPicker === current)
    }

    func testAnotherTabClosesItAndTheCommandBarBringsPartsBack() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let (window, tab) = try await open(controller); defer { window.close() }
        func command(_ id: String) -> OrivCommand? {
            OrivCommandRegistry.commands(OrivCommandContext(controller: controller, profiles: nil, openPrivateWindow: {}, openSettings: {})).first { $0.id == id }
        }
        XCTAssertNil(command("show-hidden")); XCTAssertNotNil(command("page-picture"))
        try XCTUnwrap(command("hide-part")).run()
        let picker = try XCTUnwrap(tab.itemPicker)
        let top = tab.webView.obscuredContentInsets.top
        await picker.choose(at: CGPoint(x: 200, y: 60 + top))
        picker.hide()
        try await eventually("hidden") { try await self.bannerHeight(tab) == 0 }
        controller.newTab()
        XCTAssertNil(tab.itemPicker)
        XCTAssertNil(command("hide-part"), "The start page has nothing to hide")
        controller.session.selectTab(tab.id)
        try XCTUnwrap(command("show-hidden")).run()
        try await eventually("back again") { try await self.bannerHeight(tab) == 90 }

        // The page's own menu starts with the part under the pointer chosen.
        let menu = NSMenu()
        menu.addItem(withTitle: "Reload", action: nil, keyEquivalent: "")
        try XCTUnwrap(tab.webView as? PasswordContextWebView).willOpenMenu(menu, with: event(.rightMouseDown, 200, 60, in: tab, window))
        XCTAssertEqual(menu.items.map(\.title), ["Reload", "", "Hide Part of Page…"])
        menu.performActionForItem(at: 2)
        try await eventually("chosen from the menu") { tab.itemPicker?.isChosen == true }
        XCTAssertEqual(tab.itemPicker?.item?.rule?.selector, "div.offer-banner")
    }

    func testPictures() async throws {
        for appearance in [BrowserAppearance.light, .dark] {
            let controller = BrowserController(testing: true); defer { controller.shutdown() }
            let (window, tab) = try await open(controller, appearance); defer { window.close() }
            controller.hidePartOfPage()
            let picker = try XCTUnwrap(tab.itemPicker)
            let top = tab.webView.obscuredContentInsets.top
            await picker.choose(at: CGPoint(x: 200, y: 160 + top))
            picker.hide()
            await picker.choose(at: CGPoint(x: 200, y: 60 + top))
            try await Task.sleep(for: .seconds(1))
            try await attach("picker-\(appearance == .dark ? "dark" : "light")", window: window, tab: tab)
        }
    }
    /// A dark page with no background of its own, a fixed header, effects, and an image far below that waits to be scrolled to.
    func testAPagePictureKeepsDarkPagesFixedHeadersAndLateImages() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let (window, tab) = try await open(controller); defer { window.close() }
        let photo = NSImage(size: NSSize(width: 300, height: 200), flipped: false) { rect in
            NSGradient(starting: .systemGreen, ending: .systemOrange)!.draw(in: rect, angle: 30); return true
        }
        let data = try XCTUnwrap(photo.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:]))
        tab.webView.loadHTMLString("""
            <title>Long read</title><meta name=color-scheme content=dark><style>*{margin:0;font-family:-apple-system}body{padding:90px 60px;font-size:18px;line-height:1.6}
            header{position:fixed;top:0;left:0;right:0;height:60px;background:rgba(40,60,120,.7);backdrop-filter:blur(12px);padding:16px 60px;box-sizing:border-box}
            .card{border-radius:18px;box-shadow:0 12px 40px rgba(0,0,0,.6);background:linear-gradient(120deg,#36c,#93c);padding:40px;margin:30px 0;width:500px}</style>
            <header>Fixed header</header><h1>Long read</h1><div class=card>A card with a gradient and a shadow</div>
            \((1...40).map { "<p>Paragraph \($0). The morning boat is back after eleven years.</p>" }.joined())
            <img id=late loading=lazy width=300 height=200 src="data:image/png;base64,\(data.base64EncodedString())"><p>The end</p>
            """, baseURL: URL(string: "https://example.test/long"))
        try await eventually("page loads", timeout: 15) { tab.title == "Long read" && !tab.isLoading && tab.hasRenderedContent }
        let picture = try await PageShot.whole(tab.webView).picture()
        let image = try XCTUnwrap(NSBitmapImageRep(data: picture.png))
        let height = try await tab.webView.callAsyncJavaScript("return document.documentElement.scrollHeight", arguments: [:], in: nil, contentWorld: .page) as? Double ?? 0
        XCTAssertEqual(Double(image.pixelsHigh), height * 2, accuracy: 4)
        let edge = try XCTUnwrap(image.colorAt(x: 10, y: image.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        XCTAssertLessThan(edge.brightnessComponent, 0.3, "A dark page stays dark")
        let box = try await tab.webView.callAsyncJavaScript("const r = late.getBoundingClientRect(); return [r.left + 150, r.top + scrollY + 100]", arguments: [:], in: nil, contentWorld: .page) as? [Double] ?? [0, 0]
        let middle = try XCTUnwrap(image.colorAt(x: Int(box[0] * 2), y: Int(box[1] * 2))?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(middle.saturationComponent, 0.4, "The image below is in the picture")
        let shot = XCTAttachment(data: picture.png, uniformTypeIdentifier: "public.png")
        shot.name = "page-picture"; shot.lifetime = .keepAlways; add(shot)
    }

    /// The window's own drawing leaves out the page, so the page, its outline and the bar are put together.
    private func attach(_ name: String, window: NSWindow, tab: BrowserTab) async throws {
        let content = try XCTUnwrap(window.contentView), web = tab.webView
        let page = try await web.takeSnapshot(configuration: nil)
        let chrome = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: chrome)
        let bar = try XCTUnwrap(marker("pageItemPickerBar", in: window))
        let barFrame = bar.convert(bar.bounds, to: nil).insetBy(dx: -6, dy: -6), webFrame = web.convert(web.bounds, to: nil)
        let image = NSImage(size: content.bounds.size)
        image.lockFocus()
        chrome.draw(in: NSRect(origin: .zero, size: image.size))
        // The page's snapshot starts below the toolbar.
        page.draw(in: webFrame.offsetBy(dx: 0, dy: -web.obscuredContentInsets.top))
        if let layer = layer(in: tab)?.layer, let context = NSGraphicsContext.current?.cgContext {
            context.saveGState(); context.translateBy(x: webFrame.minX, y: webFrame.maxY); context.scaleBy(x: 1, y: -1)
            layer.render(in: context); context.restoreGState()
        }
        NSImage(cgImage: try XCTUnwrap(chrome.cgImage), size: image.size).draw(in: barFrame, from: barFrame, operation: .sourceOver, fraction: 1)
        image.unlockFocus()
        let rep = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let shot = XCTAttachment(data: try XCTUnwrap(rep.representation(using: .png, properties: [:])), uniformTypeIdentifier: "public.png")
        shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }
}
