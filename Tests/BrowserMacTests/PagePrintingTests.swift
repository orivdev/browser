import AppKit
import BrowserCore
import BrowserEngine
import PDFKit
import SwiftUI
import WebKit
import XCTest
@testable import PersonalBrowser

/// Print, Save as PDF and Capture: what's in the preview is the whole page, and it's what comes out.
@MainActor final class PagePrintingTests: BackgroundUITestCase {
    private let file = FileManager.default.temporaryDirectory.appendingPathComponent("PagePrintingTests-\(UUID().uuidString).pdf")
    private let paragraphs = (1...120).map { "<p>Paragraph \($0) of the page.</p>" }.joined()
    private let suite = "PagePrintingTests-\(UUID().uuidString)"
    private var controller: BrowserController!
    private var window: NSWindow!

    private func prepare() throws {
        guard controller == nil else { return }
        PagePreview.defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        controller = BrowserController(testing: true)
        addTeardownBlock { @MainActor [self] in
            if let window { PagePreviewPresenter.presenter(on: window)?.close(); window.close() }
            controller.shutdown()
            PagePreview.defaults.removePersistentDomain(forName: suite); PagePreview.defaults = .standard
            PagePrinter.info = .shared; PagePrinter.showsPanel = true
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func open(_ body: String, appearance: BrowserAppearance = .light) async throws -> BrowserTab {
        try prepare()
        controller.appearance = appearance
        let host = NSHostingController(rootView: BrowserWindow(controller: controller).browserAppearance(appearance))
        host.sizingOptions = []
        window = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = host; window.setContentSize(NSSize(width: 1100, height: 700))
        BackgroundUIMode.show(window, key: true)
        let tab = try XCTUnwrap(controller.session.selectedTab)
        tab.webView.loadHTMLString("<!doctype html><title>A long page</title>" + body, baseURL: URL(string: "https://example.test/long"))
        try await eventually("page loads", timeout: 20) { tab.title == "A long page" && !tab.isLoading && tab.hasRenderedContent && tab.webView.window === self.window }
        return tab
    }
    private func preview(_ purpose: PagePreview.Purpose, _ change: (PagePreview) -> Void = { _ in }) async throws -> PagePreview {
        XCTAssertEqual(controller.session.frontTab?.isLoading, false); XCTAssertFalse(controller.isExportingPage)
        controller.preview(for: purpose)
        let preview = try XCTUnwrap(PagePreviewPresenter.presenter(on: window)?.preview)
        change(preview)
        try await ready(preview)
        return preview
    }
    private func ready(_ preview: PagePreview) async throws {
        try await eventually("the preview is ready", timeout: 30) { preview.isReady || preview.failure != nil }
        XCTAssertNil(preview.failure)
    }
    private var drawn: (size: CGSize, image: NSBitmapImageRep)?
    /// The picture's color at a place on the page.
    private func color(_ shot: PageShot, x: CGFloat, y: CGFloat) throws -> NSColor {
        if drawn?.size != shot.size { drawn = (shot.size, try XCTUnwrap(NSBitmapImageRep(data: shot.picture().png))) }
        let image = try XCTUnwrap(drawn).image, scale = CGFloat(image.pixelsWide) / shot.size.width
        return try XCTUnwrap(image.colorAt(x: min(Int(x * scale), image.pixelsWide - 1), y: min(Int(y * scale), image.pixelsHigh - 1))?.usingColorSpace(.sRGB))
    }

    // MARK: The whole page

    func testEverySheetHasItsTextInBothLooks() async throws {
        _ = try await open(paragraphs + "<p><a href='https://example.test/next'>A link at the end</a></p>")
        let preview = try await preview(.print)
        XCTAssertEqual(preview.look, .screen)
        for look in PagePreview.Look.allCases {
            preview.look = look
            try await ready(preview)
            let document = try XCTUnwrap(preview.document), text = try XCTUnwrap(document.string)
            XCTAssertTrue((2...12).contains(document.pageCount), "\(document.pageCount) pages for \(look)")
            for number in 1...120 { XCTAssertTrue(text.contains("Paragraph \(number) of the page."), "\(number) for \(look)") }
            for index in 0..<document.pageCount {
                XCTAssertFalse((document.page(at: index)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Page \(index + 1) isn't blank for \(look)")
            }
            let links = (0..<document.pageCount).flatMap { document.page(at: $0)?.annotations ?? [] }.compactMap(\.url?.absoluteString)
            if look == .screen { XCTAssertEqual(links, ["https://example.test/next"]) }
        }
    }

    /// Sections that fade in as they're scrolled to: once, with an animation, and only while they're on screen.
    func testSectionsThatFadeInAreThereAndThePageGoesBackAsItWas() async throws {
        let tab = try await open("""
            <style>*{margin:0}section{height:400px;background:#0a0;opacity:0;transform:translateY(40px);transition:all .6s}section.on{opacity:1;transform:none}
            section.move{transition:none}section.move.on{animation:come .6s both}@keyframes come{from{opacity:0;transform:translateX(-90px)}to{opacity:1;transform:none}}</style>
            \((1...12).map { "<section class='\($0 % 3 == 0 ? "move" : $0 % 3 == 1 ? "again" : "once")'><h2>Section \($0)</h2></section>" }.joined())
            <script>const o=new IntersectionObserver(all=>all.forEach(x=>{if(x.isIntersecting)x.target.classList.add('on');else if(x.target.className.includes('again'))x.target.classList.remove('on')}));
            document.querySelectorAll('section').forEach(x=>o.observe(x));scrollTo(0,300)</script>
            """)
        try await eventually("scrolled") { try await tab.webView.evaluateJavaScript("scrollY") as? Double == 300 }
        let preview = try await preview(.print)
        let shot = try XCTUnwrap(preview.shot)
        XCTAssertEqual(shot.size.height, 4800)
        for number in 0..<12 {
            XCTAssertGreaterThan(try color(shot, x: 400, y: CGFloat(number) * 400 + 300).greenComponent, 0.5, "Section \(number + 1)")
            XCTAssertLessThan(try color(shot, x: 400, y: CGFloat(number) * 400 + 300).redComponent, 0.2, "Section \(number + 1)")
        }
        preview.look = .paper
        try await ready(preview)
        for number in 1...12 { XCTAssertTrue(preview.document?.string?.contains("Section \(number)") == true, "Section \(number)") }
        try await eventually("the page is where it was") {
            try await tab.webView.evaluateJavaScript("scrollY + '|' + document.documentElement.getAttribute('style') + '|' + document.querySelectorAll('section[style]').length") as? String == "300|null|0"
        }
        XCTAssertTrue(tab.webView.subviews.allSatisfy { !String(describing: type(of: $0)).contains("StillPage") })
    }

    /// An app's own panel scrolls, not its page. Bars that stay put are in the picture once.
    func testAPanelThatScrollsIsOpenedUpAndFixedBarsShowOnce() async throws {
        _ = try await open("""
            <style>*{margin:0;box-sizing:border-box}html,body{height:100%;overflow:hidden}.app{display:flex;height:100vh}nav{width:200px;background:#234}main{flex:1;overflow:auto}p{height:40px}
            header{position:fixed;top:0;left:200px;right:0;height:40px;background:#f00}footer{position:fixed;bottom:0;left:200px;right:0;height:40px;background:#00f}</style>
            <div class=app><nav></nav><main>\((1...80).map { "<p>Row \($0)</p>" }.joined())</main></div><header></header><footer></footer>
            """)
        let preview = try await preview(.print)
        let shot = try XCTUnwrap(preview.shot)
        XCTAssertEqual(shot.size.height, 3200, accuracy: 60)
        for number in 1...80 { XCTAssertTrue(preview.document?.string?.contains("Row \(number)") == true, "Row \(number)") }
        XCTAssertGreaterThan(try color(shot, x: 600, y: 20).redComponent, 0.9)
        XCTAssertGreaterThan(try color(shot, x: 600, y: shot.size.height - 20).blueComponent, 0.9)
        var reds = 0, blues = 0
        for y in stride(from: 20.0, to: shot.size.height, by: 40) {
            let color = try color(shot, x: 900, y: y)
            if color.redComponent > 0.9, color.greenComponent < 0.2 { reds += 1 }
            if color.blueComponent > 0.9, color.greenComponent < 0.2 { blues += 1 }
        }
        XCTAssertEqual(reds, 1); XCTAssertEqual(blues, 1)
    }

    /// Masks, blurs and a canvas look as they do on screen, and a wide page isn't cut at the side.
    func testEffectsAndTheWidthOfAPage() async throws {
        _ = try await open("""
            <style>*{margin:0}</style><div style="width:2400px;height:300px;background:#0a0"></div>
            <div style="width:200px;height:200px;background:#c3c;-webkit-mask:radial-gradient(circle,#000 50%,transparent 51%)"></div>
            <canvas id=c width=200 height=200></canvas><script>const x=c.getContext('2d');x.fillStyle='#f80';x.fillRect(0,0,200,200)</script>
            """)
        let preview = try await preview(.capture)
        XCTAssertEqual(preview.paper, .long); XCTAssertEqual(preview.document?.pageCount, 1)
        let shot = try XCTUnwrap(preview.shot)
        XCTAssertEqual(shot.size.width, 2400)
        XCTAssertGreaterThan(try color(shot, x: 2380, y: 100).greenComponent, 0.5)
        XCTAssertGreaterThan(try color(shot, x: 5, y: 305).greenComponent, 0.9, "Outside the mask there's nothing, not black")
        XCTAssertGreaterThan(try color(shot, x: 100, y: 400).redComponent, 0.7)
        XCTAssertGreaterThan(try color(shot, x: 100, y: 600).redComponent, 0.9)
        preview.paper = .a4
        try await ready(preview)
        XCTAssertEqual(preview.document?.page(at: 0)?.bounds(for: .mediaBox).size, CGSize(width: 595, height: 842))
        preview.isLandscape = true
        try await ready(preview)
        XCTAssertEqual(preview.document?.page(at: 0)?.bounds(for: .mediaBox).size, CGSize(width: 842, height: 595))
        // A site lays out for paper only on paper.
        preview.paper = .long; preview.look = .paper
        XCTAssertNotEqual(preview.paper, .long)
        try await ready(preview)
        XCTAssertFalse(preview.hasPicture)
    }

    // MARK: Printing

    /// WebKit prints the see-through parts of a gradient, and anything with a mask, as solid black.
    func testFadesAndMasksKeepTheirLookOnPaper() async throws {
        let icon = "url(&quot;data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='100' height='100'%3E%3Crect width='50' height='100'/%3E%3C/svg%3E&quot;)"
        let tab = try await open("""
            <style>body{margin:0;background:#fff}section{position:relative;height:100px;background-color:#0f0}
            #before::before{content:'';position:absolute;inset:0;background:linear-gradient(90deg,transparent 50%,rgb(255 0 0 / .5) 50%)}
            #none{background-image:linear-gradient(transparent,red)}@media print{#none{background-image:none}}</style>
            <section id=fade style="background-image:linear-gradient(90deg,transparent 50%,rgb(255 0 0 / .5) 50%)"></section>
            <section id=before></section><section id=none></section>
            <section id=icon style="background-color:#00f;mask:\(icon) 0 0/100% 100%"></section>
            <section id=words style="mask-image:linear-gradient(black,transparent)">Words</section>
            """)
        let page = try XCTUnwrap(tab.webView)
        let looks = "[...document.querySelectorAll('section')].flatMap(e => [null, '::before'].map(p => { const s = getComputedStyle(e, p); return [s.backgroundImage, s.backgroundSize, s.backgroundPosition, s.backgroundRepeat, s.backgroundOrigin, s.backgroundColor, s.maskImage].join() + e.attributes.length })).join('\\n')"
        let before = try await page.evaluateJavaScript(looks) as? String
        let info = NSPrintInfo(); info.paperSize = CGSize(width: 600, height: 800)
        info.leftMargin = 0; info.rightMargin = 0; info.topMargin = 0; info.bottomMargin = 0
        let data = try await PagePrinter.layOut(page, info: info, backgrounds: true)
        let document = try XCTUnwrap(PDFDocument(data: data)), sheet = try XCTUnwrap(document.page(at: 0))
        let after = try await page.evaluateJavaScript(looks) as? String
        XCTAssertEqual(after, before, "the page is as it was")
        XCTAssertEqual(page.mediaType, nil)
        let canvas = try XCTUnwrap(CGContext(data: nil, width: 600, height: 800, bitsPerComponent: 8, bytesPerRow: 0,
            space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        canvas.setFillColor(gray: 1, alpha: 1); canvas.fill(CGRect(x: 0, y: 0, width: 600, height: 800))
        sheet.draw(with: .mediaBox, to: canvas)
        let image = NSBitmapImageRep(cgImage: try XCTUnwrap(canvas.makeImage()))
        let shot = XCTAttachment(data: try XCTUnwrap(image.representation(using: .png, properties: [:])), uniformTypeIdentifier: "public.png")
        shot.name = "paper-fades"; shot.lifetime = .keepAlways; add(shot)
        // How tall 100 px of the page is on this sheet.
        let row = try XCTUnwrap((0..<image.pixelsHigh).last { y in
            guard let c = image.colorAt(x: image.pixelsWide - 4, y: y) else { return false }
            return c.redComponent + c.blueComponent < 0.3 && c.greenComponent > 0.7
        }) + 1
        func look(_ section: Int, _ x: Double) throws -> String {
            let y = Int((Double(section) + 0.8) * Double(row) / 5)
            let c = try XCTUnwrap(image.colorAt(x: Int(Double(image.pixelsWide) * x), y: y))
            return [c.redComponent, c.greenComponent, c.blueComponent].map { $0 < 0.3 ? "0" : $0 > 0.75 ? "1" : "½" }.joined()
        }
        for section in 0...1 {
            XCTAssertEqual(try look(section, 0.25), "010", "clear part of \(section)")
            XCTAssertEqual(try look(section, 0.75), "½½0", "faded part of \(section)")
        }
        XCTAssertEqual(try look(2, 0.75), "010", "the page's own print style stays")
        XCTAssertEqual(try look(3, 0.25), "001", "the icon")
        XCTAssertEqual(try look(3, 0.75), "111", "around the icon")
        XCTAssertEqual(try look(4, 0.75), "010", "content that fades out is all there")
        XCTAssertEqual(sheet.string?.contains("Words"), true)
    }

    func testPrintingGivesTheSheetsInThePreview() async throws {
        _ = try await open(paragraphs)
        let preview = try await preview(.print)
        let info = try XCTUnwrap(NSPrintInfo.shared.copy() as? NSPrintInfo)
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = file
        let operation = try XCTUnwrap(preview.printOperation(info))
        operation.showsPrintPanel = false; operation.showsProgressPanel = false
        XCTAssertTrue(operation.run())
        let printed = try XCTUnwrap(PDFDocument(url: file))
        XCTAssertEqual(printed.pageCount, preview.document?.pageCount)
        XCTAssertTrue(printed.string?.contains("Paragraph 120 of the page.") == true)
    }

    func testAPagesOwnPrintButtonPrintsItAndThePageCarriesOn() async throws {
        let info = try XCTUnwrap(NSPrintInfo.shared.copy() as? NSPrintInfo)
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = file
        PagePrinter.info = info; PagePrinter.showsPanel = false
        let tab = try await open(paragraphs)
        try await tab.webView.evaluateJavaScript("setTimeout(() => { window.print(); document.title = 'Printed' }, 0); 0")
        try await eventually("the file is finished", timeout: 15) { PDFDocument(url: self.file) != nil }
        let document = try XCTUnwrap(PDFDocument(url: file))
        XCTAssertTrue(document.string?.contains("Paragraph 120 of the page.") == true)
        try await eventually("the page goes on after printing", timeout: 10) { tab.title == "Printed" }
    }

    func testCancelledCaptureDoesNotLeavePreviewBusy() async throws {
        try prepare()
        var attempts = 0
        let preview = PagePreview(title: "Test", purpose: .capture) { _ in
            attempts += 1
            if attempts == 1 { throw CancellationError() }
            throw PageShot.Failure.unreadable
        }
        preview.render()
        try await eventually("capture cancellation is reported", timeout: 2) { preview.failure != nil }
        XCTAssertNil(preview.progress)
        preview.render()
        try await eventually("a fresh attempt finishes") { attempts == 2 && preview.failure != nil }
        XCTAssertNil(preview.progress)
    }

    func testLayoutDoesNotPrintAfterThePageLeavesItsWindow() async throws {
        let tab = try await open("<div style='height:3000px'>Print preview</div>")
        let web = tab.webView
        let job = Task { try await PagePrinter.layOut(web, info: NSPrintInfo(), backgrounds: false) }
        defer { job.cancel() }
        try await eventually("the page is being prepared") {
            web.subviews.contains { String(describing: type(of: $0)).contains("StillPage") }
        }
        window.contentViewController = nil
        XCTAssertNil(web.window)
        do {
            _ = try await job.value
            XCTFail("A detached page must not start a print job on its old window")
        } catch PageShot.Failure.unreadable {}
        XCTAssertFalse(web.subviews.contains { String(describing: type(of: $0)).contains("StillPage") })
    }

    func testAPageThatChangesItsAddressAsItScrollsStillPrints() async throws {
        let tab = try await open("<div style='height:6000px'>Print preview</div><script>addEventListener('scroll', () => { location.hash = 'y' + Math.round(scrollY) })</script>")
        let before = tab.webView.url
        let data = try await PagePrinter.layOut(tab.webView, info: NSPrintInfo(), backgrounds: false)
        XCTAssertNotNil(PDFDocument(data: data))
        XCTAssertNotEqual(tab.webView.url, before, "The page didn't change its address, so this proves nothing")
    }

    func testCaptureRejectsEmptyAndOffPageSelections() async throws {
        let tab = try await open("<body></body>")
        for area in [CGRect.zero, CGRect(x: -100, y: -100, width: 10, height: 10)] {
            do {
                _ = try await PageShot.showing(tab.webView, area: area)
                XCTFail("Expected no picture")
            } catch PageShot.Failure.unreadable {}
        }
    }

    func testCancelledExportStopsBeforeDrawing() async throws {
        let tab = try await open("<p>Cancel</p>")
        let shot = try await PageShot.showing(tab.webView)
        let job = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            XCTAssertThrowsError(try shot.pdf(paper: nil, margin: 0, title: "Test")) { XCTAssertTrue($0 is CancellationError) }
            XCTAssertThrowsError(try shot.picture()) { XCTAssertTrue($0 is CancellationError) }
        }
        try await job.value
    }

    func testCopyingAPictureCutShortSaysSo() async throws {
        // A clipboard of its own, so the person's stays as it is.
        let pasteboard = NSPasteboard(name: .init("PagePrintingTests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        for (height, isCutShort) in [(2_000, false), (36_000, true)] {
            _ = try await open("<style>*{margin:0}div{height:\(height)px;background:#0a0}</style><div></div>")
            _ = try await preview(.capture)
            let presenter = try XCTUnwrap(PagePreviewPresenter.presenter(on: window)), sheet = try XCTUnwrap(presenter.sheet)
            pasteboard.clearContents()
            presenter.copyPicture(to: pasteboard)
            try await eventually("copied", timeout: 20) { pasteboard.data(forType: .png) != nil }
            if isCutShort {
                try await eventually("it says so") { sheet.attachedSheet != nil }
                XCTAssertTrue(PagePreviewPresenter.isOpen(on: window), "Save as PDF is still there")
                sheet.endSheet(try XCTUnwrap(sheet.attachedSheet))
                presenter.close()
            }
            try await eventually("closed") { self.window.attachedSheet == nil && !self.controller.isExportingPage }
            window.close()
        }
    }

    func testClosingParentWindowEndsPreview() async throws {
        _ = try await open("<p>Print preview</p>")
        controller.preview(for: .print)
        XCTAssertTrue(controller.isExportingPage)
        window.close()
        try await eventually("closing the window releases the preview", timeout: 3) {
            !self.controller.isExportingPage && !PagePreviewPresenter.isOpen(on: self.window)
        }
    }

    func testClosingThePreviewEarlyPutsThePageBack() async throws {
        let tab = try await open("<style>*{margin:0}div{height:30000px}</style><div></div>")
        controller.preview(for: .print)
        let presenter = try XCTUnwrap(PagePreviewPresenter.presenter(on: window))
        XCTAssertTrue(controller.isExportingPage)
        try await eventually("under way", timeout: 15) { (presenter.preview.progress ?? 0) > 0.05 }
        presenter.close()
        try await eventually("closed") { !self.controller.isExportingPage && self.window.attachedSheet == nil }
        try await eventually("back at the top, with nothing over it", timeout: 15) {
            let state = try await tab.webView.evaluateJavaScript("scrollY + '|' + document.documentElement.getAttribute('style')") as? String
            return state == "0|null" && tab.webView.subviews.allSatisfy { !String(describing: type(of: $0)).contains("StillPage") }
        }
    }

    // MARK: Part of a page

    func testCapturingAnAreaAndWhatIsShowing() async throws {
        let tab = try await open("<style>*{margin:0}div{height:2000px;background:linear-gradient(#f00 0 300px,#00f 300px)}</style><div></div>")
        controller.captureArea()
        let picker = try XCTUnwrap(tab.webView.subviews.compactMap { $0 as? PageAreaPicker }.first)
        func send(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws -> NSEvent {
            let point = picker.convert(CGPoint(x: x, y: y + tab.webView.obscuredContentInsets.top), to: nil)
            return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        // A click alone chooses nothing.
        picker.mouseDown(with: try send(.leftMouseDown, 100, 250)); picker.mouseUp(with: try send(.leftMouseUp, 100, 250))
        XCTAssertNotNil(picker.superview)
        picker.mouseDown(with: try send(.leftMouseDown, 100, 250)); picker.mouseDragged(with: try send(.leftMouseDragged, 300, 350)); picker.mouseUp(with: try send(.leftMouseUp, 300, 350))
        XCTAssertNil(picker.superview)
        let presenter = try XCTUnwrap(PagePreviewPresenter.presenter(on: window))
        try await ready(presenter.preview)
        XCTAssertEqual(presenter.preview.looks, [.screen])
        let shot = try XCTUnwrap(presenter.preview.shot)
        XCTAssertEqual(shot.size, CGSize(width: 200, height: 100))
        XCTAssertGreaterThan(try color(shot, x: 100, y: 25).redComponent, 0.9)
        XCTAssertGreaterThan(try color(shot, x: 100, y: 75).blueComponent, 0.9)
        presenter.close()
        try await eventually("closed") { self.window.attachedSheet == nil && !self.controller.isExportingPage }

        controller.captureArea()
        let second = try XCTUnwrap(tab.webView.subviews.compactMap { $0 as? PageAreaPicker }.first)
        second.cancelOperation(nil)
        XCTAssertNil(second.superview); XCTAssertNil(window.attachedSheet)

        controller.captureVisible()
        let showing = try XCTUnwrap(PagePreviewPresenter.presenter(on: window)?.preview)
        try await ready(showing)
        XCTAssertEqual(try XCTUnwrap(showing.shot).size.height, tab.webView.bounds.height - tab.webView.obscuredContentInsets.top, accuracy: 1)
    }

    func testPicturesInLight() async throws { try await pictures(.light) }
    func testPicturesInDark() async throws { try await pictures(.dark) }
    private func pictures(_ appearance: BrowserAppearance) async throws {
        let tab = try await open("""
            <style>*{margin:0;font-family:-apple-system}body{padding:40px 60px;line-height:1.6;font-size:17px}h1{font-size:44px}.hero{height:260px;border-radius:20px;background:linear-gradient(120deg,#1b6f8a,#f2b872)}</style>
            <div class=hero></div><h1>The harbour ferry</h1>\((1...60).map { "<p>\($0). The morning boat is back after eleven years, and the whole town came down to the harbour to see it in.</p>" }.joined())
            """, appearance: appearance)
        let name = appearance == .dark ? "dark" : "light"
        controller.captureArea()
        let picker = try XCTUnwrap(tab.webView.subviews.compactMap { $0 as? PageAreaPicker }.first)
        try attach("area-\(name)", picker)
        picker.cancelOperation(nil)
        for purpose in [PagePreview.Purpose.print, .capture] {
            _ = try await preview(purpose)
            let sheet = try XCTUnwrap(PagePreviewPresenter.presenter(on: window)?.sheet)
            try await Task.sleep(for: .seconds(1))
            try attach("\(purpose)-\(name)", try XCTUnwrap(sheet.contentView))
            PagePreviewPresenter.presenter(on: window)?.close()
            try await eventually("closed") { self.window.attachedSheet == nil && !self.controller.isExportingPage }
        }
    }
    private func descendant(of view: NSView) -> PDFView? {
        view as? PDFView ?? view.subviews.lazy.compactMap { self.descendant(of: $0) }.first
    }
    private func attach(_ name: String, _ view: NSView) throws {
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        // The preview draws its sheets later and elsewhere, so they're drawn here where it has them.
        if let pages = descendant(of: view), let context = NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext {
            let frame = pages.convert(pages.bounds, to: view)
            context.clip(to: view.isFlipped ? CGRect(x: frame.minX, y: view.bounds.height - frame.maxY, width: frame.width, height: frame.height) : frame)
            for index in 0..<(pages.document?.pageCount ?? 0) {
                guard let page = pages.document?.page(at: index) else { continue }
                let size = page.bounds(for: .mediaBox).size, place = pages.convert(pages.convert(CGRect(origin: .zero, size: size), from: page), to: view)
                context.saveGState()
                context.translateBy(x: place.minX, y: view.isFlipped ? view.bounds.height - place.maxY : place.minY)
                context.scaleBy(x: place.width / size.width, y: place.height / size.height)
                page.draw(with: .mediaBox, to: context)
                context.restoreGState()
            }
        }
        let shot = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])), uniformTypeIdentifier: "public.png")
        shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }
}
