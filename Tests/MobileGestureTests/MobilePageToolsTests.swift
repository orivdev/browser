import ImageIO
import PDFKit
import SwiftUI
import WebKit
import XCTest
import BrowserCore
@testable import BrowserEngine
@testable import OrivMobile

/// Hiding part of a page and saving a page as a picture, in the iPhone's own browser screen.
@MainActor final class MobilePageToolsTests: XCTestCase {
    private static let page = """
        <title>Harbour News</title><meta name=viewport content="width=device-width,initial-scale=1">
        <style>*{margin:0;box-sizing:border-box;font-family:-apple-system}body{height:2000px;padding:16px;font-size:17px;line-height:1.5}
        .offer-banner{background:#ffe9b8;height:90px;padding:20px;border-radius:12px;margin-bottom:20px}h1{font-size:32px;line-height:1.2}main p{margin:14px 0}
        .join-bar{position:fixed;left:16px;right:16px;top:420px;height:80px;border-radius:12px;background:#d9e6ff;padding:26px}</style>
        <div class="offer-banner">Subscribe today and save on your first year.</div>
        <main><h1>The ferry returns to the old harbour</h1><p>After eleven years the morning boat is back.</p>
        <p>It leaves at seven, and the first crossing was full.</p></main><div class="join-bar">Join our mailing list</div>
        """

    private func wait(_ what: String, _ condition: () async throws -> Bool) async throws {
        let end = Date.now.addingTimeInterval(20)
        while Date.now < end { if try await condition() { return }; try await Task.sleep(for: .milliseconds(30)) }
        XCTFail("Timed out: \(what)")
    }
    private func height(_ selector: String, in tab: BrowserTab) async throws -> Double {
        try await tab.webView.callAsyncJavaScript("return document.querySelector(s).getBoundingClientRect().height",
                                                  arguments: ["s": selector], in: nil, contentWorld: .page) as? Double ?? -1
    }
    /// The page's own point, in the layer over the scrolling page.
    private func place(_ selector: String, in tab: BrowserTab) async throws -> CGRect {
        let box = try await tab.webView.callAsyncJavaScript("const r = document.querySelector(s).getBoundingClientRect(); return [r.left, r.top, r.width, r.height]",
            arguments: ["s": selector], in: nil, contentWorld: .page) as? [Double] ?? [0, 0, 0, 0]
        let scroll = tab.webView.scrollView
        return CGRect(x: box[0], y: box[1] + scroll.contentOffset.y + scroll.adjustedContentInset.top, width: box[2], height: box[3])
    }

    func testHidingPartsOfAPageAndSavingItAsAPicture() async throws {
        let profiles = MobileProfiles(), controller = profiles.current
        defer { controller.session.settings.clearHiddenItems(); controller.session.shutdown(); profiles.continuity.shutdown() }
        // The first page otherwise waits for the ad blocker's rules, which can take a while on a new simulator.
        try await controller.session.adBlocker.prepare()
        let tab = try XCTUnwrap(controller.session.selectedTab)
        tab.webView.loadHTMLString(Self.page, baseURL: URL(string: "https://example.test/news"))
        try await wait("page loads") { tab.title == "Harbour News" && !tab.isLoading }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: MobileBrowserView(controller: controller, profiles: profiles)
            .browserAppearance(controller.appearance, followsPage: true).environment(\.scenePhase, .active))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        try await wait("page is on screen") { tab.webView.window === window }
        try await Task.sleep(for: .seconds(1))

        tab.startHidingItems()
        let picker = try XCTUnwrap(tab.itemPicker), scroll = tab.webView.scrollView
        let layer = try XCTUnwrap(scroll.subviews.compactMap { $0 as? PageItemPickerLayer }.first)
        XCTAssertGreaterThanOrEqual(layer.bounds.height, scroll.contentSize.height)
        try await Task.sleep(for: .milliseconds(600))
        try shoot("start", window)
        let banner = try await place(".offer-banner", in: tab)
        let middle = CGPoint(x: banner.midX, y: banner.midY)
        XCTAssertTrue(window.hitTest(layer.convert(middle, to: nil), with: nil) === layer, "Taps go to the layer, not the page")
        await picker.choose(at: middle)
        XCTAssertEqual(picker.item?.rule?.selector, "div.offer-banner")
        let outline = try XCTUnwrap(picker.item?.frame)
        XCTAssertEqual(outline.minY, banner.minY, accuracy: 1); XCTAssertEqual(outline.height, 90, accuracy: 1)
        try await Task.sleep(for: .milliseconds(600))
        try shoot("chosen", window)
        picker.hide()
        try await wait("banner is hidden") { try await self.height(".offer-banner", in: tab) == 0 }

        // The page still scrolls, and the outline stays on something fixed to the screen.
        let bar = try await place(".join-bar", in: tab)
        await picker.choose(at: CGPoint(x: bar.midX, y: bar.midY))
        XCTAssertEqual(picker.item?.kind, "Panel")
        let before = try XCTUnwrap(picker.item?.frame.minY)
        scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentOffset.y + 300), animated: false)
        try await wait("the outline follows it") { abs((picker.item?.frame.minY ?? 0) - before - 300) < 2 }
        try await Task.sleep(for: .milliseconds(400))
        try shoot("scrolled", window)
        picker.hide()
        try await wait("bar is hidden") { try await self.height(".join-bar", in: tab) == 0 }
        picker.undo()
        try await wait("bar is back") { try await self.height(".join-bar", in: tab) == 80 }
        picker.finish()
        XCTAssertNil(layer.superview)
        controller.session.settings.showHiddenItems(for: tab.url, isPrivate: false)
        try await wait("banner is back") { try await self.height(".offer-banner", in: tab) == 90 }

        let picture = try await PageShot.whole(tab.webView).picture()
        let source = try XCTUnwrap(CGImageSourceCreateWithData(picture.png as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(Double(image.width) / 2, Double(tab.webView.bounds.width), accuracy: 2)
        XCTAssertGreaterThanOrEqual(image.height, 3900, "The whole page, not just the screen")
        let shot = XCTAttachment(data: picture.png, uniformTypeIdentifier: "public.png"); shot.name = "phone-page"; shot.lifetime = .keepAlways; add(shot)
    }

    func testTranslatingAPageAndGoingBack() async throws {
        let profiles = MobileProfiles(), controller = profiles.current
        let chosen = controller.session.settings.translationLanguage
        defer { controller.session.settings.translationLanguage = chosen; controller.session.shutdown(); profiles.continuity.shutdown() }
        controller.session.settings.translationLanguage = "en"
        try await controller.session.adBlocker.prepare()
        let tab = try XCTUnwrap(controller.session.selectedTab)
        tab.makeTranslate = { _, _ in { blocks in blocks.map { [TranslatedRun(part: 0, text: $0.parts[0].hasPrefix("Le") ? "The ferry returns to the old harbour" : "After eleven years the morning boat is back.")] } } }
        tab.webView.loadHTMLString("""
            <!doctype html><html lang=fr><title>Nouvelles du port</title><meta name=viewport content="width=device-width,initial-scale=1">
            <style>*{margin:0;font-family:-apple-system}body{padding:16px;font-size:17px;line-height:1.5}h1{font-size:32px;line-height:1.2}</style>
            <h1>Le bateau revient au vieux port</h1><p>Après onze ans, le bateau du matin est de retour.</p>
            """, baseURL: URL(string: "https://example.test/port"))
        try await wait("page loads") { tab.title == "Nouvelles du port" && !tab.isLoading }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: MobileBrowserView(controller: controller, profiles: profiles)
            .browserAppearance(controller.appearance, followsPage: true).environment(\.scenePhase, .active))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        try await wait("page is on screen") { tab.webView.window === window }
        func heading() async throws -> String? {
            try await tab.webView.callAsyncJavaScript("return document.querySelector('h1').textContent", arguments: [:], in: nil, contentWorld: .page) as? String
        }
        XCTAssertNil(tab.translator, "Never without being asked")
        tab.translatePage()
        try await wait("translated") { try await heading() == "The ferry returns to the old harbour" && tab.translator?.state == .translated }
        try await Task.sleep(for: .milliseconds(800))
        try shoot("translated", window)
        tab.translator?.showsBar = false
        try await Task.sleep(for: .milliseconds(600))
        try shoot("translated-away", window)
        tab.showOriginalPage()
        try await wait("original") { try await heading() == "Le bateau revient au vieux port" }
        tab.makeTranslate = { _, _ in
            { try $0.map { block in
                guard block.parts[0].hasPrefix("Le") else { throw CancellationError() }
                return [TranslatedRun(part: 0, text: "The ferry returns to the old harbour")]
            } }
        }
        tab.translatePage()
        try await wait("translated in part") { tab.translator?.state == .translated && tab.translator?.isPartial == true }
        XCTAssertEqual(tab.translator.flatMap(PageTranslationBar.note), "Some text couldn’t be translated.")
        try await Task.sleep(for: .milliseconds(800))
        try shoot("translated-partly", window)
        tab.showOriginalPage()
        try await wait("original again") { try await heading() == "Le bateau revient au vieux port" }
    }

    func testAPictureIsNamedAfterItsPage() {
        XCTAssertEqual(MobileController.pictureName("News: A/B \"test\""), "News  A B  test.png")
        XCTAssertEqual(MobileController.pictureName("..."), "Page.png")
        XCTAssertEqual(MobileController.pictureName(String(repeating: "a", count: 300)).count, 84)
    }

    private func shoot(_ name: String, _ window: UIWindow) throws {
        let picture = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        let shot = XCTAttachment(image: picture); shot.name = "phone-\(name)"; shot.lifetime = .keepAlways; add(shot)
    }

    func testClosingTabBeforeExportStartsReleasesPageTools() async throws {
        let controller = MobileController(forceEphemeral: true)
        defer { controller.shutdown() }
        let id = controller.session.addTab(url: URL(string: "https://example.test"), load: false).id
        controller.copyPage(as: .pdf)
        XCTAssertTrue(controller.isMakingPicture)
        controller.session.closeTab(id)
        try await waitForFixtureCondition("export controls released", timeout: 2) { !controller.isMakingPicture }
        XCTAssertFalse(controller.isMakingPicture)
        XCTAssertNil(controller.failure)
    }

    /// What the alert over `host` offers, and choosing one of its buttons.
    private func buttons(_ alert: UIAlertController) -> [String] { alert.actions.compactMap(\.title) }
    private func choose(_ title: String, in alert: UIAlertController) throws {
        typealias Handler = @convention(block) (UIAlertAction) -> Void
        let action = try XCTUnwrap(alert.actions.first { $0.title == title }), block = try XCTUnwrap(action.value(forKey: "handler"))
        alert.dismiss(animated: false)
        unsafeBitCast(block as AnyObject, to: Handler.self)(action)
    }
    private func sharedFile(_ ending: String) -> URL? {
        let folder = URL.temporaryDirectory.appending(path: "OrivPicture", directoryHint: .isDirectory)
        return (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?.first { $0.pathExtension == ending }
    }

    func testAPageTooLongForOnePictureSaysSoAndOffersThePDF() async throws {
        let controller = MobileController(forceEphemeral: true)
        defer { controller.shutdown() }
        let tab = try XCTUnwrap(controller.session.selectedTab)
        try await controller.session.adBlocker.prepare()
        let detach = try mountWebFixture(tab), host = try XCTUnwrap(tab.webView.window?.rootViewController)
        defer { host.dismiss(animated: false); detach() }
        func load(_ height: Int) async throws {
            let title = "Page \(height)"
            tab.webView.loadHTMLString("<title>\(title)</title><meta name=viewport content='width=device-width'><style>*{margin:0}</style><div style='height:\(height)px'>Top</div>",
                                       baseURL: URL(string: "https://example.test/\(height)"))
            try await wait("\(title) loads") { tab.title == title && !tab.isLoading }
        }
        // A picture holds 30,000 points at most.
        try await load(31_000)
        controller.copyPage(as: .picture)
        try await waitForFixtureCondition("the picture is made", timeout: 60) { host.presentedViewController != nil }
        let alert = try XCTUnwrap(host.presentedViewController as? UIAlertController, "It shared part of the page without saying so")
        XCTAssertEqual(alert.message, "This page is too long for one picture, so it holds the top part. Save as PDF keeps the whole page.")
        XCTAssertEqual(buttons(alert), ["Save as PDF", "Save Top Part", "Cancel"])
        XCTAssertFalse(controller.isMakingPicture)
        try choose("Save as PDF", in: alert)
        try await waitForFixtureCondition("the PDF is shared", timeout: 30) { host.presentedViewController is UIActivityViewController }
        XCTAssertGreaterThan(try XCTUnwrap(PDFDocument(url: XCTUnwrap(sharedFile("pdf")))).pageCount, 20)
        host.dismiss(animated: false)
        try await wait("sharing closes") { host.presentedViewController == nil }

        // Nothing new for a page that fits.
        try await load(2_000)
        controller.copyPage(as: .picture)
        try await waitForFixtureCondition("it opens", timeout: 30) { host.presentedViewController != nil }
        XCTAssertTrue(host.presentedViewController is UIActivityViewController)
        XCTAssertNotNil(sharedFile("png"))
    }

    func testAPageLongerThanOrivReadsSaysSoBeforeSavingOrPrinting() async throws {
        let controller = MobileController(forceEphemeral: true)
        defer { controller.shutdown() }
        let tab = try XCTUnwrap(controller.session.selectedTab), host = UIViewController()
        let detach = try mountFixtureController(host)
        defer { host.dismiss(animated: false); detach() }
        let png = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 80)).pngData { $0.fill(CGRect(x: 0, y: 0, width: 40, height: 80)) }
        let size = CGSize(width: 400, height: 800)
        let shot = PageShot(size: size, isCutShort: true, tiles: [.init(frame: CGRect(origin: .zero, size: size), png: png)], words: .init())
        for (copy, message, button) in [(MobileController.PageCopy.pdf, "saved", "Save Top Part"), (.picture, "saved", "Save Top Part"), (.print, "printed", "Print Top Part")] {
            try await controller.handOver(shot, as: copy, of: tab, revision: tab.documentRevision, title: "Long page")
            let alert = try XCTUnwrap(host.presentedViewController as? UIAlertController)
            XCTAssertEqual(alert.message, "This page is very long, so only its top part can be \(message).")
            XCTAssertEqual(buttons(alert), [button, "Cancel"], "A PDF would be cut short too")
            if copy == .print { alert.dismiss(animated: false) } else {
                try choose(button, in: alert)
                try await wait("sharing opens") { host.presentedViewController is UIActivityViewController }
                XCTAssertNotNil(sharedFile(copy == .pdf ? "pdf" : "png"))
                host.dismiss(animated: false)
            }
            try await wait("it closes") { host.presentedViewController == nil }
        }
    }

    func testTheQuestionAboutALongPageGoesWithThePage() async throws {
        let controller = MobileController(forceEphemeral: true)
        defer { controller.shutdown() }
        try await controller.session.adBlocker.prepare()
        let tab = controller.session.addTab(url: URL(string: "https://example.test"), load: false), host = UIViewController()
        let detach = try mountFixtureController(host)
        defer { host.dismiss(animated: false); detach() }
        let png = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 80)).pngData { $0.fill(CGRect(x: 0, y: 0, width: 40, height: 80)) }
        let size = CGSize(width: 400, height: 800)
        func ask(wide: Bool = false) async throws -> UIAlertController {
            let shot = PageShot(size: size, isCutShort: true, tiles: [.init(frame: CGRect(origin: .zero, size: size), png: png)], words: .init(), isTooWide: wide)
            try await controller.handOver(shot, as: .picture, of: tab, revision: tab.documentRevision, title: "Long page")
            return try XCTUnwrap(host.presentedViewController as? UIAlertController)
        }
        // Something else opened before the answer arrived.
        var alert = try await ask(wide: true)
        XCTAssertEqual(alert.message, "This page is very wide, so only its left part can be saved.")
        XCTAssertEqual(buttons(alert), ["Save Left Part", "Cancel"])
        alert.dismiss(animated: false)
        try await wait("the question closes") { host.presentedViewController == nil }
        let other = UIViewController()
        host.present(other, animated: false)
        XCTAssertTrue(host.presentedViewController === other)
        try choose("Save Left Part", in: alert)
        try await Task.sleep(for: .milliseconds(1500))
        XCTAssertTrue(host.presentedViewController === other)
        XCTAssertNil(sharedFile("png"), "It went on under another screen")
        host.dismiss(animated: false)
        try await wait("it closes") { host.presentedViewController == nil }

        // The tab went on to another page.
        alert = try await ask()
        let revision = tab.documentRevision
        tab.webView.loadHTMLString("<title>Next</title>", baseURL: URL(string: "https://example.test/next"))
        try await wait("the next page loads") { tab.title == "Next" && !tab.isLoading }
        XCTAssertNotEqual(tab.documentRevision, revision)
        try choose("Save Top Part", in: alert)
        try await wait("it says so") { controller.failure != nil }
        XCTAssertNil(sharedFile("png"), "It saved the page before this one")
        XCTAssertNil(host.presentedViewController)

        // The tab closed.
        alert = try await ask()
        controller.session.closeTab(tab.id)
        try await wait("the question goes too") { host.presentedViewController == nil }
    }

    func testBusySheetDeclinesSharingAndReleasesTheExport() throws {
        let controller = MobileController(forceEphemeral: true)
        defer { controller.shutdown() }
        let host = UIViewController()
        let detach = try mountFixtureController(host)
        defer { host.dismiss(animated: false); detach() }
        controller.sheet = .settings
        var cleanups = 0
        controller.share([try XCTUnwrap(URL(string: "https://example.test"))]) { cleanups += 1 }
        XCTAssertEqual(cleanups, 1)
        XCTAssertNil(host.presentedViewController)
    }

    func testSharingWaitsForTheMenuThatIsStillClosing() async throws {
        let controller = MobileController(forceEphemeral: true)
        defer { controller.shutdown() }
        let host = UIViewController(), menu = UIViewController()
        let detach = try mountFixtureController(host)
        defer { host.dismiss(animated: false); detach() }
        host.present(menu, animated: false)
        try await wait("the menu opens") { host.presentedViewController === menu && !menu.isBeingPresented }
        var cleanups = 0
        controller.share([try XCTUnwrap(URL(string: "https://example.test"))]) { cleanups += 1 }
        XCTAssertTrue(host.presentedViewController === menu)
        menu.dismiss(animated: true)
        try await wait("sharing opens") { host.presentedViewController is UIActivityViewController }
        XCTAssertEqual(cleanups, 0)
        // The shared file must outlast the wait for a sheet that never opened.
        try await Task.sleep(for: .seconds(3.5))
        XCTAssertTrue(host.presentedViewController is UIActivityViewController)
        XCTAssertEqual(cleanups, 0)
    }

    func testPageSourceDoesNotReplaceANewerSheet() async throws {
        let controller = MobileController(forceEphemeral: true)
        defer { controller.shutdown() }
        let tab = try XCTUnwrap(controller.session.selectedTab)
        try await controller.session.adBlocker.prepare()
        let detach = try mountWebFixture(tab)
        defer { detach() }
        tab.webView.loadHTMLString(Self.page, baseURL: URL(string: "https://example.test/news"))
        try await wait("source page loads") { tab.title == "Harbour News" && !tab.isLoading }
        let request = try XCTUnwrap(controller.showPageSource())
        controller.sheet = .settings
        await request.value
        XCTAssertEqual(controller.sheet, .settings)
        XCTAssertNil(controller.pageSource)
        controller.sheet = nil
        await controller.showPageSource()?.value
        XCTAssertEqual(controller.sheet, .source)
        XCTAssertTrue(controller.pageSource?.markup.contains("Harbour News") == true)
    }
}
