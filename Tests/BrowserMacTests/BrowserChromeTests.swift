import AppKit
import BrowserEngine
import SwiftUI
import WebKit
import XCTest
@testable import PersonalBrowser

@MainActor final class BrowserChromeTests: BackgroundUITestCase {
    func testEmptyChromeFollowsWindowAppearanceAcrossWebViewAttachment() throws {
        let chrome = PageChrome()
        let light = PageChrome.resolveCanvas(Theme.graphite.canvas, scheme: .light)
        let dark = PageChrome.resolveCanvas(Theme.graphite.canvas, scheme: .dark)
        let web = makeWebView()
        chrome.setEmptyPageColor(light)
        chrome.observe(web)
        XCTAssertFalse(chrome.isDark)
        XCTAssertEqual(chrome.luminance, light.luminance, accuracy: 0.001)
        XCTAssertEqual(light.red, 1.0, accuracy: 0.002)
        chrome.setEmptyPageColor(dark)
        chrome.observe(nil)
        XCTAssertTrue(chrome.isDark)
        XCTAssertEqual(chrome.luminance, dark.luminance, accuracy: 0.001)
        XCTAssertEqual(dark.red, 28.0 / 255, accuracy: 0.002)
        chrome.setEmptyPageColor(PageChrome.resolveCanvas(Theme.t3Code.canvas, scheme: .dark))
        XCTAssertEqual(chrome.luminance, 0, accuracy: 0.001)
    }

    func testChromeMessageCountsForTextTimerAndScrollBands() async throws {
        let web = makeWebView(), chrome = PageChrome()
        let window = samplingWindow(web); defer { chrome.observe(nil); window.close() }
        chrome.observe(web)
        web.loadHTMLString("""
            <style>body{margin:0;height:5000px;background:white}
            header{margin-top:200px;position:sticky;top:0;height:80px;background:#6600cc}</style>
            <header>Sticky band</header><p id="timer">0</p>
            <script>let ticks=0;setInterval(()=>document.querySelector('#timer').textContent=++ticks,150)</script>
            """, baseURL:nil)
        try await wait { !web.isLoading && chrome.sampleCount > 0 }
        try await Task.sleep(for:.milliseconds(2500))
        let idleEdges = chrome.edgeMessageCount
        let ticksBefore = try await web.evaluateJavaScript("Number(document.querySelector('#timer').textContent)") as? Int ?? 0
        try await Task.sleep(for:.milliseconds(2200))
        let timerEdges = chrome.edgeMessageCount - idleEdges
        let ticksAfter = try await web.evaluateJavaScript("Number(document.querySelector('#timer').textContent)") as? Int ?? 0
        XCTAssertGreaterThan(ticksAfter,ticksBefore,"The page must keep mutating during the message-count window")
        let scrollStart = chrome.scrollMessageCount
        // Exercise both exact boundaries, movement within a bucket, and the
        // arrival/departure of a sticky coloured band inside the >10 bucket.
        for y in [0,1,2,4,8,10,11,30,60,100,150,220,300,360,420,300,100,30,10,8,2,1,0] {
            _ = try await web.evaluateJavaScript("window.scrollTo(0,\(y));window.dispatchEvent(new Event('scroll'))")
            try await Task.sleep(for:.milliseconds(160))
            if y == 300 {
                try await wait { chrome.sampledTop != nil }
                XCTAssertEqual(chrome.sampledTop?.blue ?? -1,0.8,accuracy:0.002)
                XCTAssertFalse(chrome.showsContentUnderChrome)
            }
            if y == 100 { try await wait { chrome.hasScrolled && chrome.sampledTop == nil && chrome.showsContentUnderChrome } }
        }
        try await wait { !chrome.hasScrolled && chrome.sampledTop == nil }
        let scrollPosts = chrome.scrollMessageCount - scrollStart
        print("Chrome message counts: timerEdges=\(timerEdges), scrollPosts=\(scrollPosts), scrollSteps=23")
        XCTAssertEqual(timerEdges,0,"Text-only churn must not send unchanged edge paint")
        XCTAssertEqual(scrollPosts,4,"Only crossings of 1px and 10px in either direction need scroll messages")
        XCTAssertFalse(chrome.isDark)
    }

    /// Until a page is ready, every frame that adds an element is looked at. Only a change of colour needs a message.
    func testLoadingPageSendsOnlyColourChanges() async throws {
        let web = makeWebView(), chrome = PageChrome()
        // Treat this page as visible, as in a real window. A window that's on no screen still gets no
        // frames, so the test supplies them to the colour script.
        let occlusion = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        try XCTSkipUnless(web.responds(to: occlusion))
        typealias Set = @convention(c) (AnyObject, Selector, ObjCBool) -> Void
        unsafeBitCast(web.method(for: occlusion), to: Set.self)(web, occlusion, false)
        web.configuration.userContentController.addUserScript(WKUserScript(source: """
            window.requestAnimationFrame = frame => setTimeout(() => frame(performance.now()), 16);
            window.cancelAnimationFrame = clearTimeout;
            """, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .world(name: "OrivPageChrome")))
        let window = samplingWindow(web); defer { chrome.observe(nil); window.close() }
        chrome.observe(web)
        web.loadHTMLString("""
            <style>body{margin:0;background:#6600cc}</style><main id="feed">Feed</main>
            <script>const add = () => { document.querySelector('#feed').append(document.createElement('p'));
                window.added = (window.added || 0) + 1; setTimeout(add, 16); }; add();
                window.recolour = () => document.body.insertAdjacentHTML('afterbegin',
                    '<header style="position:fixed;top:0;width:100%;height:64px;background:#008844"></header>')</script>
            <script src="/chrome-slow-image?delay=2.5"></script>
            """, baseURL: URL(string: "http://127.0.0.1:8768/loading-colour"))
        func colour() -> NSColor { NSColor(chrome.color).usingColorSpace(.sRGB)! }
        try await wait { abs(colour().blueComponent - 0.8) < 0.002 }
        XCTAssertTrue(web.isLoading, "The first colour arrives before the page is ready")
        let messages = chrome.edgeMessageCount
        try await Task.sleep(for: .milliseconds(900))
        let sent = chrome.edgeMessageCount - messages
        let frames = try await web.evaluateJavaScript("window.added") as? Int ?? 0
        print("ORIV_CHROME_LOADING_MESSAGES \(sent) frames=\(frames)")
        XCTAssertGreaterThan(frames, 10, "The page must keep changing while it loads")
        XCTAssertLessThanOrEqual(sent, 3)
        _ = try await web.evaluateJavaScript("window.recolour()")
        try await wait { abs(colour().greenComponent - 136.0 / 255) < 0.002 }
        XCTAssertTrue(web.isLoading, "A header that appears during the load is followed at once")
    }

    /// A tab opened in the background has the script but nobody to tell. It must not search the page
    /// for headers all the same, and must catch up as soon as the tab is shown.
    func testUnwatchedPageDoesNoColourWorkAndCatchesUpWhenShown() async throws {
        let web = makeWebView(), chrome = PageChrome()
        let window = samplingWindow(web); defer { chrome.observe(nil); window.close() }
        PageChrome.install(on: web)
        web.loadHTMLString("<style>body{margin:0;height:4000px;background:white}</style><div style='height:250px'></div>", baseURL: nil)
        try await wait { !web.isLoading && web.url != nil }
        let world = WKContentWorld.world(name: "OrivPageChrome")
        _ = try await web.callAsyncJavaScript("""
            const original = window.getComputedStyle;
            window.orivStyles = 0;
            window.getComputedStyle = (...args) => { ++window.orivStyles; return original.apply(window, args); };
            """, arguments: [:], in: nil, contentWorld: world)
        _ = try await web.evaluateJavaScript("""
            const band = document.createElement('div');
            band.style = 'position:sticky;top:0;height:80px;background:#6600cc'; document.body.append(band);
            setInterval(() => document.body.append(document.createElement('p')), 100);
            """)
        try await Task.sleep(for: .milliseconds(1500))
        let styles = try await web.callAsyncJavaScript("return window.orivStyles", arguments: [:], in: nil, contentWorld: world) as? Int
        XCTAssertEqual(styles, 0)
        chrome.observe(web)
        try await wait { chrome.sampleCount > 0 && !chrome.isDark }
        _ = try await web.evaluateJavaScript("window.scrollTo(0,300);window.dispatchEvent(new Event('scroll'))")
        try await eventually("the header added while unwatched is known") { abs((chrome.sampledTop?.blue ?? -1) - 0.8) < 0.002 }
    }

    /// Catching up looks at only so many elements, so a header at the end of a large page needs remembering.
    func testHeaderAddedDeepInALargePageWhileUnwatchedIsKnown() async throws {
        let web = makeWebView(), chrome = PageChrome()
        let window = samplingWindow(web); defer { chrome.observe(nil); window.close() }
        PageChrome.install(on: web)
        web.loadHTMLString("""
            <style>body{margin:0;height:9000px;background:white}</style>
            <div id="feed" style="height:1500px;overflow:hidden">\(String(repeating: "<i></i>", count: 3_000))</div>
            """, baseURL: nil)
        try await wait { !web.isLoading && web.url != nil }
        _ = try await web.evaluateJavaScript("""
            const feed = document.querySelector('#feed');
            for (let i = 0; i < 200; ++i) feed.append(document.createElement('b'));
            const band = document.createElement('div');
            band.style = 'position:sticky;top:0;height:80px;background:#6600cc'; document.body.append(band);
            """)
        try await Task.sleep(for: .milliseconds(300))
        chrome.observe(web)
        try await wait { chrome.sampleCount > 0 && !chrome.isDark }
        // Leaving the top looks at the page anyway. Further down, only a header Oriv knows of is noticed.
        let samples = chrome.edgeMessageCount
        _ = try await web.evaluateJavaScript("window.scrollTo(0,600);window.dispatchEvent(new Event('scroll'))")
        try await wait { chrome.edgeMessageCount > samples }
        try await Task.sleep(for: .milliseconds(1_200))
        XCTAssertEqual(chrome.sampledTop?.blue ?? 1, 1, accuracy: 0.002, "The header isn't at the top yet")
        _ = try await web.evaluateJavaScript("window.scrollTo(0,1800);window.dispatchEvent(new Event('scroll'))")
        try await eventually("the header is known") { abs((chrome.sampledTop?.blue ?? -1) - 0.8) < 0.002 }
    }

    /// A page that was open before Oriv watched it gets the observer by a script call, which can fail.
    func testObserverIsInstalledAgainAfterTheFirstTryFails() async throws {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        try RefusingWebView.prepare()
        let web = RefusingWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        let chrome = PageChrome(), window = samplingWindow(web)
        defer { chrome.observe(nil); window.close() }
        web.loadHTMLString("<body style='margin:0;background:#6600cc'>Page</body>", baseURL: nil)
        try await wait { !web.isLoading && web.url != nil }
        web.refusals = 1
        chrome.observe(web)
        XCTAssertEqual(web.refusals, 0, "the first try was refused")
        try await wait { chrome.edgeMessageCount > 0 }
        _ = try await web.evaluateJavaScript("document.body.style.background='#008844'")
        try await wait { abs(NSColor(chrome.color).usingColorSpace(.sRGB)!.greenComponent - 136.0 / 255) < 0.002 }
    }

    func testForcedLifecycleSamplesAndReattachmentBypassEdgeDeduplication() async throws {
        let web = makeWebView(), chrome = PageChrome()
        let window = samplingWindow(web); defer { chrome.observe(nil); window.close() }
        web.loadHTMLString("<body style='background:#6600cc'>Lifecycle</body>",baseURL:nil)
        try await wait { !web.isLoading && web.url != nil }
        chrome.observe(web)
        try await wait { chrome.edgeMessageCount > 0 }
        try await Task.sleep(for:.milliseconds(700))
        for event in ["pageshow","resize","popstate","hashchange"] {
            let count = chrome.edgeMessageCount
            _ = try await web.evaluateJavaScript("window.dispatchEvent(new Event('\(event)'))")
            try await wait { chrome.edgeMessageCount > count }
        }
        for script in ["window.__orivChromeSend();",PageChrome.observerScript] {
            let count = chrome.edgeMessageCount
            _ = try await web.callAsyncJavaScript(script + "; return true;",arguments:[:],in:nil,contentWorld:.world(name:"OrivPageChrome"))
            try await wait { chrome.edgeMessageCount > count }
        }
        chrome.observe(nil)
        let count = chrome.edgeMessageCount
        chrome.observe(web)
        try await wait { chrome.edgeMessageCount > count && chrome.isDark }
        XCTAssertEqual(NSColor(chrome.color).usingColorSpace(.sRGB)!.blueComponent,0.8,accuracy:0.002)
    }

    func testPrivatePagesInstallNeitherChromeObserverNorMessageHandler() async throws {
        let controller = BrowserController(testing:true)
        defer { controller.shutdown() }
        let tab = controller.session.addTab(isPrivate:true,select:true,load:false)
        let web = tab.webView, chrome = PageChrome()
        let window = samplingWindow(web); defer { chrome.observe(nil); window.close() }
        chrome.observe(web,isPrivate:true)
        web.loadHTMLString("<body>Private<script>setInterval(()=>document.body.firstChild.textContent=Date.now(),150)</script></body>",baseURL:nil)
        try await wait { !web.isLoading && web.url != nil }
        func installed() async throws -> [String:Bool] {
            let value = try await web.callAsyncJavaScript("return {observer:typeof window.__orivChromeStop === 'function',handler:!!window.webkit?.messageHandlers?.chromeEdge};",
                arguments:[:],in:nil,contentWorld:.world(name:"OrivPageChrome"))
            return try XCTUnwrap(value as? [String:Bool])
        }
        let initiallyInstalled = try await installed()
        XCTAssertEqual(initiallyInstalled,["observer":false,"handler":false])
        XCTAssertFalse(web.configuration.userContentController.userScripts.contains { $0.source == PageChrome.observerScript })
        // Also remove an already-running normal observer when privacy changes.
        chrome.observe(web)
        try await wait { chrome.edgeMessageCount > 0 }
        let otherScript = WKUserScript(source:"window.unrelatedScript = true",injectionTime:.atDocumentStart,forMainFrameOnly:true)
        web.configuration.userContentController.addUserScript(otherScript)
        chrome.observe(web,isPrivate:true)
        let privatelyInstalled = try await installed()
        XCTAssertEqual(privatelyInstalled,["observer":false,"handler":false])
        XCTAssertTrue(web.configuration.userContentController.userScripts.contains { $0.source == otherScript.source })
        let edges = chrome.edgeMessageCount, scrolls = chrome.scrollMessageCount
        _ = try await web.evaluateJavaScript("window.dispatchEvent(new Event('scroll'));document.body.style.background='white'")
        try await Task.sleep(for:.milliseconds(1400))
        XCTAssertEqual(chrome.edgeMessageCount,edges)
        XCTAssertEqual(chrome.scrollMessageCount,scrolls)
        XCTAssertEqual(chrome.luminance,0)
    }

    func testThresholdMessagesCancelDwellAndRejectOutOfOrderPaintAndScroll() async throws {
        let web = makeWebView(), chrome = PageChrome()
        let window = samplingWindow(web); defer { chrome.observe(nil); window.close() }
        chrome.observe(web)
        web.loadHTMLString("<style>body{margin:0;height:5000px;background:white}</style>",baseURL:nil)
        try await wait { !web.isLoading && chrome.sampleCount > 0 }
        func scroll(_ y: Int) async throws {
            _ = try await web.evaluateJavaScript("window.scrollTo(0,\(y));window.dispatchEvent(new Event('scroll'))")
        }
        try await scroll(30)
        try await Task.sleep(for:.milliseconds(25))
        try await scroll(5)
        try await Task.sleep(for:.milliseconds(150))
        XCTAssertFalse(chrome.hasScrolled,"Returning below 10px cancels pending entry")
        try await scroll(30)
        try await wait { chrome.hasScrolled }
        try await scroll(0)
        try await Task.sleep(for:.milliseconds(25))
        try await scroll(5)
        try await Task.sleep(for:.milliseconds(150))
        XCTAssertTrue(chrome.hasScrolled,"Returning above 1px cancels pending exit")
        // Deliver an edge after a threshold message, then an older edge and an
        // older scroll. Neither may undo the latest atomic scroll state.
        _ = try await web.callAsyncJavaScript("""
            const handler = window.webkit.messageHandlers.chromeEdge;
            const time = performance.timeOrigin + performance.now();
            const edge = {body:[1,1,1,1],html:null,edge:null,dimming:false,
                href:location.href,documentID:performance.timeOrigin,initialComplete:true};
            handler.postMessage({scrollY:30,scrollTime:time});
            handler.postMessage({edge:{...edge,scrollY:0,sampleTime:time-2}});
            handler.postMessage({edge:{...edge,scrollY:30,sampleTime:time+2}});
            handler.postMessage({scrollY:0,scrollTime:time+1});
            return true;
            """,arguments:[:],in:nil,contentWorld:.world(name:"OrivPageChrome"))
        try await Task.sleep(for:.milliseconds(100))
        XCTAssertTrue(chrome.hasScrolled,"Older callbacks must not reverse a newer edge/scroll update")
    }

    func testDetachingLightPageResetsHomeInsteadOfRetainingAnotherTabsTint() async throws {
        let view = makeWebView(), chrome = PageChrome()
        let window = samplingWindow(view); defer { window.close() }
        view.loadHTMLString("<body style='background:#ffffff'>Light page</body>",baseURL:nil)
        try await wait { !view.isLoading && view.url != nil }
        chrome.observe(view)
        try await wait { !chrome.isDark }
        chrome.observe(nil)
        let color = try XCTUnwrap(NSColor(chrome.color).usingColorSpace(.sRGB))
        XCTAssertEqual(color.redComponent,0,accuracy:0.002)
        XCTAssertEqual(color.greenComponent,0,accuracy:0.002)
        XCTAssertEqual(color.blueComponent,0,accuracy:0.002)
        XCTAssertTrue(chrome.isDark)
    }

    func testThemeColorIgnoredAndBodyChangesDetachFromPreviousTab() async throws {
        let first = makeWebView(), second = makeWebView()
        let firstWindow = samplingWindow(first), secondWindow = samplingWindow(second)
        defer { firstWindow.close(); secondWindow.close() }
        let chrome = PageChrome()
        first.loadHTMLString("<meta name='theme-color' content='#ffffff'><body style='background:white'>Light</body>", baseURL: nil)
        second.loadHTMLString("<meta name='theme-color' content='#111111'><body style='background:#111111'>Dark</body>", baseURL: nil)
        try await wait { first.themeColor != nil && second.themeColor != nil }
        chrome.observe(first)
        try await wait { !chrome.isDark }
        XCTAssertFalse(chrome.isDark)
        _ = try await first.evaluateJavaScript("document.querySelector('meta').content = '#111111';document.body.style.background='#111111'")
        try await wait { chrome.isDark }
        chrome.observe(second)
        try await wait { chrome.isDark }
        _ = try await first.evaluateJavaScript("document.querySelector('meta').content = '#ffffff';document.body.style.background='#ffffff'")
        try await wait { (first.themeColor?.usingColorSpace(.sRGB)?.redComponent ?? 0) > 0.99 }
        XCTAssertTrue(chrome.isDark, "A background tab must not recolor the displayed chrome")
        chrome.observe(nil)
        XCTAssertTrue(chrome.isDark, "Start page resets to T3 chrome")
    }

    func testPageWithoutThemeColorTracksComputedBodyBackground() async throws {
        let view = makeWebView(), chrome = PageChrome()
        let window = samplingWindow(view); defer { window.close() }
        view.loadHTMLString("<body style='background:#ffffff'>Fallback</body>", baseURL: nil)
        try await wait { !view.isLoading && view.url != nil }
        chrome.observe(view)
        try await wait { !chrome.isDark }
        _ = try await view.evaluateJavaScript("document.body.style.background = '#111111'")
        try await wait { chrome.isDark }
    }

    func testThemeIgnoredAndMidtoneUsesHighContrastForeground() async throws {
        let web = makeWebView(), chrome = PageChrome()
        let window = samplingWindow(web); defer { window.close() }
        web.loadHTMLString("<meta name='theme-color' content='#ffffff'><body style='background:#1f6f5c'>Body</body>", baseURL: nil)
        try await wait { !web.isLoading && web.url != nil }
        chrome.observe(web)
        try await wait { chrome.sampleCount > 0 }
        let color = try XCTUnwrap(NSColor(chrome.color).usingColorSpace(.sRGB))
        XCTAssertEqual(color.redComponent, 31.0 / 255, accuracy: 0.002)
        XCTAssertEqual(color.greenComponent, 111.0 / 255, accuracy: 0.002)
        XCTAssertTrue(chrome.isDark)
        XCTAssertGreaterThanOrEqual(1.05 / (chrome.luminance + 0.05), 4.5)
        XCTAssertEqual(chrome.contrasting(chrome.color), chrome.foreground)
        _ = try await web.evaluateJavaScript("document.querySelector('meta').content='#000000';document.body.style.background='#808080'")
        try await wait { !chrome.isDark }
        XCTAssertGreaterThanOrEqual((chrome.luminance + 0.05) / 0.05, 4.5)
    }

    func testComputedBackgroundFallbackAndCanvasWithoutColour() async throws {
        let web = makeWebView(), chrome = PageChrome()
        let window = samplingWindow(web); defer { window.close() }
        web.loadHTMLString("<body style='background:#1f6f5c'>Computed fallback</body>", baseURL: nil)
        try await wait { !web.isLoading && web.url != nil }
        web.underPageBackgroundColor = .clear
        chrome.observe(web)
        try await wait { chrome.sampleCount > 0 }
        let color = try XCTUnwrap(NSColor(chrome.color).usingColorSpace(.sRGB))
        XCTAssertEqual(color.greenComponent, 111.0 / 255, accuracy: 0.002)
        chrome.observe(nil)
        XCTAssertEqual(chrome.luminance, 0)
        chrome.observe(makeWebView())
        XCTAssertEqual(chrome.luminance, 0, "An unloaded page must not supply the default WebKit background")
    }

    func testScrollEdgeAppearsOnlyAfterScrollingAndDetachesFromOldTab() async throws {
        let web = makeWebView(), next = makeWebView(), chrome = PageChrome()
        web.loadHTMLString("<body style='height:3000px;background:white'>Scroll</body>", baseURL: nil)
        next.loadHTMLString("<body style='height:3000px'>Next</body>", baseURL: nil)
        try await wait { !web.isLoading && web.url != nil && !next.isLoading && next.url != nil }
        chrome.observe(web)
        XCTAssertFalse(chrome.hasScrolled)
        _ = try await web.evaluateJavaScript("window.scrollTo(0, 300)")
        try await wait { chrome.hasScrolled }
        _ = try await web.evaluateJavaScript("window.scrollTo(0, 0)")
        try await wait { !chrome.hasScrolled }
        chrome.observe(next)
        _ = try await web.evaluateJavaScript("window.scrollTo(0, 300)")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(chrome.hasScrolled)
    }

    func testNativeFallbackPaintAlsoWaitsForStableConfirmation() async throws {
        let web = makeWebView(), chrome = PageChrome()
        let window = samplingWindow(web); defer { window.close() }
        web.loadHTMLString("<body style='background:transparent;height:3000px'>Transparent canvas</body>", baseURL: nil)
        try await wait { !web.isLoading && web.url != nil }
        web.underPageBackgroundColor = NSColor(srgbRed: 0.1, green: 0.3, blue: 0.7, alpha: 1)
        chrome.observe(web)
        try await wait { chrome.sampleCount > 0 }
        let cached = chrome.color
        web.underPageBackgroundColor = NSColor(srgbRed: 0.8, green: 0.1, blue: 0.2, alpha: 1)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(chrome.color, cached, "Native fallback KVO must not bypass paint stability")
        try await wait { NSColor(chrome.color).usingColorSpace(.sRGB)!.redComponent > 0.7 }
        chrome.observe(nil)
    }

    func testPrivatePageAlwaysUsesCanvasDespiteLiveEdgeChanges() async throws {
        let web = makeWebView(), chrome = PageChrome()
        web.loadHTMLString("<meta name='theme-color' content='#ffffff'><body>Private</body>", baseURL: nil)
        try await wait { web.themeColor != nil }
        chrome.observe(web, isPrivate: true)
        XCTAssertEqual(chrome.luminance, 0)
        _ = try await web.evaluateJavaScript("document.body.style.background='#ffffff';document.body.innerHTML=\"<header style='position:fixed;inset:0;background:red'></header>\"")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(chrome.luminance, 0)
        XCTAssertTrue(chrome.isDark)
        XCTAssertEqual(chrome.sampleCount, 0)
    }

    func testWindowBackdropUsesGlassInWindowedLayoutAndFallsBackForFullscreen() {
        let window = BackgroundUIMode.Window(), other = BackgroundUIMode.Window()
        window.isReleasedWhenClosed = false
        other.isReleasedWhenClosed = false
        defer { window.close(); other.close() }
        let otherColor = other.backgroundColor
        let bridge = BrowserWindowChrome.WindowChromeView()
        bridge.backdrop = .darkGray
        bridge.usesWindowMaterial = true
        window.contentView!.addSubview(bridge)
        bridge.configure()

        XCTAssertTrue(window.titlebarAppearsTransparent)
        XCTAssertFalse(window.isOpaque)
        XCTAssertEqual(window.backgroundColor, .clear)
        XCTAssertEqual(window.titlebarSeparatorStyle, .none)

        bridge.simulatesFullscreenLayout = true
        bridge.configure()
        XCTAssertFalse(window.titlebarAppearsTransparent)
        XCTAssertTrue(window.isOpaque)
        XCTAssertEqual(window.backgroundColor, .darkGray)

        bridge.simulatesFullscreenLayout = false
        bridge.usesWindowMaterial = false
        bridge.configure()
        XCTAssertTrue(window.titlebarAppearsTransparent)
        XCTAssertTrue(window.isOpaque)
        XCTAssertEqual(window.backgroundColor, .darkGray)
        XCTAssertEqual(other.backgroundColor, otherColor)
    }

    private func chromeWindow() -> (NSWindow, BrowserWindowChrome.WindowChromeView) {
        let window = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let bridge = BrowserWindowChrome.WindowChromeView()
        bridge.notificationCenter = NotificationCenter()
        window.contentView!.addSubview(bridge)
        bridge.configure()
        return (window, bridge)
    }

    /// Only notifications: a test never enters full screen or changes a display.
    func testAFullscreenEntryThatNeverFinishesGivesTheTitlebarBack() async throws {
        let (window, bridge) = chromeWindow(); defer { window.close() }
        bridge.fullscreenEntryLimit = .milliseconds(50)
        let center = bridge.notificationCenter
        center.post(name: NSWindow.willEnterFullScreenNotification, object: window)
        XCTAssertFalse(window.titlebarAppearsTransparent, "The titlebar is opaque on the way in")
        try await eventually("a failed entry ends", timeout: 2) { window.titlebarAppearsTransparent }

        // An entry cancelled by an exit leaves no timer to end the next one early.
        bridge.fullscreenEntryLimit = .milliseconds(300)
        center.post(name: NSWindow.willEnterFullScreenNotification, object: window)
        try await Task.sleep(for: .milliseconds(200))
        center.post(name: NSWindow.didExitFullScreenNotification, object: window)
        center.post(name: NSWindow.willEnterFullScreenNotification, object: window)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(window.titlebarAppearsTransparent)
        try await eventually("the second entry ends", timeout: 2) { window.titlebarAppearsTransparent }
    }

    func testWindowButtonsReturnAfterScreenChangesAndUnminimising() throws {
        let (window, bridge) = chromeWindow(); defer { window.close() }
        let close = try XCTUnwrap(window.standardWindowButton(.closeButton))
        let home = close.frame.origin
        let events: [(Notification.Name, Any)] = [
            (NSWindow.didChangeScreenNotification, window), (NSWindow.didDeminiaturizeNotification, window),
            (NSApplication.didChangeScreenParametersNotification, NSApplication.shared)]
        for (name, sender) in events {
            close.setFrameOrigin(NSPoint(x: home.x + 40, y: home.y - 3))
            bridge.notificationCenter.post(name: name, object: sender)
            XCTAssertEqual(close.frame.origin, home, name.rawValue)
        }
        // A window that has let go of its chrome is left alone.
        bridge.removeFromSuperview()
        close.setFrameOrigin(NSPoint(x: home.x + 40, y: home.y))
        for (name, sender) in events { bridge.notificationCenter.post(name: name, object: sender) }
        XCTAssertEqual(close.frame.origin.x, home.x + 40)
    }

    func testAccessibilityOrderIsWrittenOnlyWhenItChanges() throws {
        let (window, bridge) = chromeWindow(); defer { window.close() }
        let writes = bridge.accessibilityOrderWrites
        for _ in 0..<20 { bridge.configure() }
        XCTAssertEqual(bridge.accessibilityOrderWrites, writes, "An unchanged window needs no new order")
        let order = try XCTUnwrap(window.accessibilityChildrenInNavigationOrder())
        XCTAssertTrue(order.first as AnyObject === window.accessibilityCloseButton() as AnyObject)
        bridge.simulatesFullscreenLayout = true
        bridge.configure()
        XCTAssertEqual(bridge.accessibilityOrderWrites, writes + 1)
        bridge.simulatesFullscreenLayout = false
        bridge.configure()
        XCTAssertEqual(bridge.accessibilityOrderWrites, writes + 2)
        XCTAssertEqual(window.accessibilityChildrenInNavigationOrder()?.count, order.count)
    }

    func testWebKitExtendsUnderToolbarWithMeasuredInsets() {
        let web = makeWebView()
        let host = WebViewHost(webView: web)
        let window = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.toolbar = NSToolbar(identifier: "ChromeInsetTest")
        window.contentView!.addSubview(host)
        host.frame = window.contentLayoutRect
        host.layout()
        XCTAssertGreaterThan(web.obscuredContentInsets.top, 0)
        XCTAssertEqual(web.bounds.height, host.bounds.height + web.obscuredContentInsets.top, accuracy: 1)
        XCTAssertEqual(web.obscuredContentInsets.bottom, 0)
        XCTAssertTrue(host.clipsToBounds, "WebKit must never paint over the native toolbar")
    }

    func testAddressShowsHostAndSelectsCompleteURLOnFocus() async throws {
        let address = "https://docs.example.com/designing-calm-interfaces?q=glass#details"
        let state = AddressTestState(text: address)
        let hosting = NSHostingController(rootView: AddressTestView(state: state).browserAppearance(.t3Code))
        let window = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 700),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = hosting
        defer { window.close() }
        BackgroundUIMode.show(window, key: true, activate: BackgroundUIMode.foregroundAllowed)
        try await Task.sleep(for: .milliseconds(200))
        window.makeFirstResponder(nil)
        func addressField(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.accessibilityIdentifier() == "addressField" { return field }
            return view.subviews.lazy.compactMap { addressField(in: $0) }.first
        }
        try await wait { addressField(in: window.contentView!.superview!)?.stringValue == "docs.example.com" }
        let field = try XCTUnwrap(addressField(in: window.contentView!.superview!))
        XCTAssertEqual(field.alignment, .center)
        // Direct responder entry is shared by mouse focus and the Command-L request.
        window.makeFirstResponder(field)
        try await wait { field.currentEditor()?.string == address }
        try await wait { field.currentEditor()?.selectedRange == NSRange(location: 0, length: (address as NSString).length) }
        window.makeFirstResponder(nil)
        try await wait { field.stringValue == "docs.example.com" }
        state.focusRequest += 1
        try await wait { field.currentEditor()?.string == address }
        try await wait { field.currentEditor()?.selectedRange == NSRange(location: 0, length: (address as NSString).length) }
        XCTAssertEqual(state.text, address, "Focusing must not replace the URL with its display host")
    }

    func testDocumentMatchAllowsFragmentLagWithoutAcceptingAnotherPage() {
        XCTAssertTrue(PageChrome.matchesDocument("about:blank#next", url: URL(string: "about:blank")))
        XCTAssertTrue(PageChrome.matchesDocument("about:blank#next", url: URL(string: "about:blank%23next")))
        XCTAssertFalse(PageChrome.matchesDocument("https://example.test/page#next", url: URL(string: "https://example.test/page%23next")))
        XCTAssertFalse(PageChrome.matchesDocument("about:blank#next", url: URL(string: "about:other%23next")))
        XCTAssertTrue(PageChrome.matchesDocument("https://example.test/page?q=1#next", url: URL(string: "https://example.test/page?q=1#old")))
        XCTAssertFalse(PageChrome.matchesDocument("https://other.test/page?q=1", url: URL(string: "https://example.test/page?q=1")))
        XCTAssertFalse(PageChrome.matchesDocument("https://example.test/other?q=1", url: URL(string: "https://example.test/page?q=1")))
        XCTAssertFalse(PageChrome.matchesDocument("https://example.test/page?q=2", url: URL(string: "https://example.test/page?q=1")))
        XCTAssertFalse(PageChrome.matchesDocument(nil, url: URL(string: "about:blank")))
    }

    func testFixedHeaderBeatsWhiteCanvasAndUpdatesAfterSPAMutation() async throws {
        let web = makeWebView(), chrome = PageChrome()
        let window = samplingWindow(web); defer { window.close() }
        web.loadHTMLString("<style>body{margin:0;background:white}header{position:fixed;top:0;width:100%;height:100px;background:#6600cc}</style><header>Header</header><main>Content</main>", baseURL: nil)
        try await wait { !web.isLoading && web.url != nil }
        chrome.observe(web)
        try await wait { chrome.sampleCount > 0 }
        XCTAssertEqual(chrome.sampledTop?.red ?? -1, 0.4, accuracy: 0.01)
        XCTAssertTrue(chrome.isDark)
        let documentURL = try await web.evaluateJavaScript("history.pushState({}, '', '#next');document.querySelector('header').style.background='#ffffff';location.href")
        try await wait { !chrome.isDark }
        XCTAssertEqual(chrome.sampledTop?.red ?? -1, 1, accuracy: 0.01, "Native URL: \(String(describing: web.url)); document URL: \(documentURL)")
        chrome.observe(nil)
    }

    func testLateStickyHeaderAndClassColourFollowRenderedPaint() async throws {
        let web = makeWebView(), chrome = PageChrome()
        let window = samplingWindow(web); defer { chrome.observe(nil); window.close() }
        chrome.observe(web)
        web.loadHTMLString("""
            <style>body{margin:0;height:4000px;background:white}
            .band{position:sticky;top:0;height:80px;background:#6600cc}
            .band.changed{background:#008844}</style><div style="height:250px"></div>
            """, baseURL: nil)
        try await eventually("initial white page") { !web.isLoading && chrome.sampleCount > 0 && !chrome.isDark }
        _ = try await web.evaluateJavaScript("window.scrollTo(0,100)")
        try await eventually("scrolled page without a header") { chrome.showsContentUnderChrome }
        let world = WKContentWorld.world(name: "OrivPageChrome")
        func latestSampleTime() async throws -> Double {
            try await web.callAsyncJavaScript("return window.__orivChromeLatest?.sampleTime ?? 0",
                arguments: [:], in: nil, contentWorld: world) as? Double ?? 0
        }
        let beforeInsertion = try await latestSampleTime()
        _ = try await web.evaluateJavaScript("const band = document.createElement('div'); band.className='band'; document.body.append(band)")
        try await eventually("late band discovered while still below the edge") {
            try await latestSampleTime() > beforeInsertion
        }
        _ = try await web.evaluateJavaScript("window.scrollTo(0,248)")
        // Give WebKit two separate scroll frames to distinguish entry into
        // the old taller strip from reaching the actual hit-test point.
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(chrome.sampledTop)
        _ = try await web.evaluateJavaScript("window.scrollTo(0,250)")
        try await eventually("late sticky band reaches the sampled line") {
            abs((chrome.sampledTop?.red ?? -1) - 0.4) < 0.002
        }
        _ = try await web.evaluateJavaScript("document.querySelector('.band').classList.add('changed')")
        try await eventually("sticky band class colour") {
            abs((chrome.sampledTop?.green ?? -1) - 136.0 / 255) < 0.002
        }
    }

    func testInBucketScrollingAvoidsRepeatedEdgeHitTests() async throws {
        let web = makeWebView(), chrome = PageChrome()
        let window = samplingWindow(web); defer { chrome.observe(nil); window.close() }
        chrome.observe(web)
        web.loadHTMLString("<style>body{margin:0;height:3200px;background:white}</style><main>Scroll</main>", baseURL: nil)
        try await eventually("initial scroll fixture paint") { !web.isLoading && chrome.sampleCount > 0 && !chrome.isDark }
        let world = WKContentWorld.world(name: "OrivPageChrome")
        // Hosted runners can drop the first scroll before the observer is live; resend it.
        try await eventually("scroll bucket entered", timeout: 20, poll: .milliseconds(250)) {
            if chrome.hasScrolled { return true }
            _ = try await web.evaluateJavaScript("window.scrollTo(0,100);window.dispatchEvent(new Event('scroll'))")
            return false
        }
        _ = try await web.callAsyncJavaScript("""
            const original = document.elementsFromPoint.bind(document);
            window.orivHitTests = 0;
            document.elementsFromPoint = (...args) => { ++window.orivHitTests; return original(...args); };
            """, arguments: [:], in: nil, contentWorld: world)
        for offset in stride(from: 120, through: 960, by: 40) {
            _ = try await web.evaluateJavaScript("window.scrollTo(0,\(offset));window.dispatchEvent(new Event('scroll'))")
            // Spread the input across the old 125 ms sampling timer.
            try await Task.sleep(for: .milliseconds(50))
        }
        let hits = try await web.callAsyncJavaScript("return window.orivHitTests", arguments: [:], in: nil, contentWorld: world)
        let count = try XCTUnwrap(hits as? Int)
        print("ORIV_CHROME_SCROLL_HIT_TESTS \(count)")
        XCTAssertLessThanOrEqual(count, 15, "In-bucket motion can finish startup work without continuously hit-testing")
    }

    func testStickyBecomesPinnedOnlyAfterScroll() async throws {
        let web = makeWebView(), chrome = PageChrome()
        let window = samplingWindow(web); defer { window.close() }
        web.loadHTMLString("<style>body{margin:0;height:3000px;background:white}header{position:sticky;top:0;height:100px;background:#6600cc}</style><div style='height:180px'>Intro</div><header>Header</header>", baseURL: nil)
        try await wait { !web.isLoading && web.url != nil }
        chrome.observe(web)
        try await wait { chrome.sampleCount > 0 }
        XCTAssertNil(chrome.sampledTop)
        XCTAssertFalse(chrome.isDark)
        _ = try await web.evaluateJavaScript("window.scrollTo(0,300)")
        try await wait { chrome.hasScrolled && chrome.sampledTop != nil }
        XCTAssertEqual(chrome.sampledTop?.blue ?? -1, 0.8, accuracy: 0.01)
        _ = try await web.evaluateJavaScript("window.scrollTo(0,0)")
        try await wait { !chrome.hasScrolled && chrome.sampledTop == nil }
        XCTAssertFalse(chrome.isDark)
        chrome.observe(nil)
    }

    func testNonFixedHeaderFallsBackToBodyAndTransparentStickyFallsThrough() async throws {
        let web = makeWebView(), chrome = PageChrome()
        let window = samplingWindow(web); defer { window.close() }
        // A scrolling document: its in-flow header leaves the top edge as soon as the reader scrolls.
        web.loadHTMLString("<style>body{margin:0;height:3000px;background:white}header{height:100px;background:#6600cc}</style><header>Header</header>", baseURL: nil)
        try await wait { !web.isLoading && web.url != nil }
        chrome.observe(web)
        try await wait { chrome.sampleCount > 0 }
        XCTAssertNil(chrome.sampledTop)
        XCTAssertFalse(chrome.isDark)
        let before = chrome.sampleCount
        _ = try await web.evaluateJavaScript("document.querySelector('header').style.cssText='position:sticky;top:0;background:transparent';document.body.style.background='#1f6f5c'")
        try await wait { chrome.sampleCount > before && NSColor(chrome.color).usingColorSpace(.sRGB)!.greenComponent < 0.5 }
        XCTAssertNil(chrome.sampledTop)
        XCTAssertEqual(NSColor(chrome.color).usingColorSpace(.sRGB)!.greenComponent, 111.0/255, accuracy: 0.002)
    }

    func testAppShellHeaderIsPinnedWhileItsInnerPaneScrolls() async throws {
        let web = makeWebView(), chrome = PageChrome()
        let window = samplingWindow(web); defer { chrome.observe(nil); window.close() }
        // Web mail and chat apps keep the document still and scroll an inner pane, so their
        // in-flow header never leaves the top, like Zoho Workplace's dark header over a light body.
        web.loadHTMLString("""
            <style>html,body{margin:0;height:100%;overflow:hidden;background:#e0e0e0}
            #app{height:100%;display:flex;flex-direction:column;background:#101318}
            header{height:70px;flex:none;background:#2f3235}#pane{flex:1;overflow:auto}</style>
            <div id="app"><header>Mail</header><div id="pane"><div style="height:3000px">Inbox</div></div></div>
            """, baseURL: nil)
        try await wait { !web.isLoading && web.url != nil }
        chrome.observe(web)
        try await wait { chrome.sampledTop != nil }
        XCTAssertEqual(chrome.sampledTop?.red ?? -1, 47.0 / 255, accuracy: 0.002)
        XCTAssertTrue(chrome.isDark)
        _ = try await web.evaluateJavaScript("document.getElementById('pane').scrollTop = 600")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(chrome.sampledTop?.red ?? -1, 47.0 / 255, accuracy: 0.002, "Scrolling the inner pane keeps the header pinned")

        // A full-height pane that scrolls itself is not a header: its content moves under the toolbar.
        _ = try await web.evaluateJavaScript("document.querySelector('header').remove(); document.getElementById('pane').style.background = '#ffffff'; document.getElementById('pane').firstElementChild.style.background = '#6600cc'")
        try await wait { chrome.sampledTop == nil }
        XCTAssertFalse(chrome.isDark, "Scrolling content inside a pane never becomes the toolbar colour")
    }

    func testTranslucentHeaderClampsButDimmingOverlayComposites() async throws {
        let web = makeWebView(), chrome = PageChrome()
        let window = samplingWindow(web); defer { window.close() }
        web.loadHTMLString("<style>body{margin:0;background:white}header{position:fixed;inset:0 0 auto;height:80px;background:rgba(22,22,23,.8)}</style><header>Apple-like header</header>", baseURL: nil)
        try await wait { !web.isLoading && web.url != nil }
        chrome.observe(web)
        try await wait { chrome.sampleCount > 0 }
        XCTAssertEqual(NSColor(chrome.color).usingColorSpace(.sRGB)!.redComponent, 22.0/255, accuracy: 0.002)
        _ = try await web.evaluateJavaScript("const overlay=document.createElement('div');overlay.style.cssText='position:fixed;inset:0;background:rgba(0,0,0,.25);z-index:10';document.body.append(overlay)")
        try await wait { !chrome.isDark }
        XCTAssertEqual(NSColor(chrome.color).usingColorSpace(.sRGB)!.redComponent, 0.75, accuracy: 0.005)
        // A full-viewport dimmer must composite even at alpha >= .75.
        _ = try await web.evaluateJavaScript("document.body.lastElementChild.style.background='rgba(0,0,0,.8)'")
        try await wait { chrome.isDark }
        XCTAssertEqual(NSColor(chrome.color).usingColorSpace(.sRGB)!.redComponent, 0.2, accuracy: 0.005)
    }

    func testTransparentStickyRevealsFixedLayerAndResizeInvalidates() async throws {
        let web = makeWebView(), chrome = PageChrome()
        let window = samplingWindow(web); defer { window.close() }
        web.loadHTMLString("<style>body{margin:0;background:white}aside{position:fixed;inset:0 0 auto;height:100px;background:#6600cc}header{position:sticky;top:0;height:100px;background:transparent}</style><aside></aside><header>Transparent</header>", baseURL: nil)
        try await wait { !web.isLoading && web.url != nil }
        chrome.observe(web)
        try await wait { chrome.sampledTop != nil }
        XCTAssertTrue(chrome.isDark)
        let before = chrome.sampleCount
        _ = try await web.evaluateJavaScript("document.querySelector('aside').style.width='100px';window.dispatchEvent(new Event('resize'))")
        try await wait { chrome.sampleCount > before && chrome.sampledTop == nil }
        XCTAssertNil(chrome.sampledTop, "A narrow fixed widget must not tint the full toolbar")
        XCTAssertFalse(chrome.isDark)
    }

    func testAppearanceChangesAndHtmlFallback() async throws {
        let web = makeWebView(), chrome = PageChrome()
        let window = samplingWindow(web); defer { window.close() }
        web.appearance = NSAppearance(named: .aqua)
        web.loadHTMLString("<style>html{background:white}body{background:transparent}@media(prefers-color-scheme:dark){html{background:#111111}}</style><body>Appearance</body>", baseURL: nil)
        try await wait { !web.isLoading && web.url != nil }
        chrome.observe(web)
        try await wait { chrome.sampleCount > 0 }
        XCTAssertFalse(chrome.isDark)
        web.appearance = NSAppearance(named: .darkAqua)
        try await wait { chrome.isDark }
        XCTAssertEqual(NSColor(chrome.color).usingColorSpace(.sRGB)!.redComponent, 17.0/255, accuracy: 0.002)
    }

    func testNativeInsetDoesNotSkipShortHeaderAndUnloadedPrivateTabResets() async throws {
        let web = makeWebView(), chrome = PageChrome()
        let window = samplingWindow(web); defer { window.close() }
        web.obscuredContentInsets = NSEdgeInsets(top: 62, left: 0, bottom: 0, right: 0)
        web.loadHTMLString("<style>body{margin:0;background:white}header{position:sticky;top:0;height:44px;background:#6600cc}</style><header>Short header</header>", baseURL: nil)
        try await wait { !web.isLoading && web.url != nil }
        chrome.observe(web)
        try await wait { chrome.sampleCount > 0 }
        XCTAssertEqual(chrome.sampledTop?.blue ?? -1, 0.8, accuracy: 0.002)
        chrome.observe(makeWebView(), isPrivate: true)
        XCTAssertEqual(chrome.luminance, 0)
        XCTAssertTrue(chrome.isDark)
    }

    func testScrollSamplingIsDebouncedAndDetached() async throws {
        let web = makeWebView(), chrome = PageChrome()
        let window = samplingWindow(web); defer { window.close() }
        web.loadHTMLString("<style>body{margin:0;height:3000px;background:#6600cc}</style>", baseURL: nil)
        try await wait { !web.isLoading && web.url != nil }
        chrome.observe(web)
        try await wait { chrome.sampleCount > 0 }
        let initial = chrome.sampleCount
        for _ in 0..<30 { chrome.requestSample() }
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertLessThanOrEqual(chrome.sampleCount - initial, 2)
        chrome.observe(nil)
        let detached = chrome.sampleCount
        _ = try await web.evaluateJavaScript("document.body.style.background='white';window.scrollTo(0,300)")
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertEqual(chrome.sampleCount, detached)
        XCTAssertFalse(chrome.hasScrolled)
    }

    func testScrolledContentBackdropCrossesTopAndStickyBoundaryAtomically() async throws {
        let web = makeWebView(), chrome = PageChrome()
        let window = samplingWindow(web); defer { window.close() }
        web.loadHTMLString("<style>body{margin:0;background:white;height:4000px}header{margin-top:200px;position:sticky;top:0;height:80px;background:#6600cc}</style><header>Sticky later</header>", baseURL: nil)
        try await wait { !web.isLoading && web.url != nil }
        chrome.observe(web)
        try await wait { chrome.sampleCount > 0 }
        XCTAssertFalse(chrome.showsContentUnderChrome)
        _ = try await web.evaluateJavaScript("window.scrollTo(0,100)")
        try await wait { chrome.showsContentUnderChrome }
        XCTAssertNil(chrome.sampledTop)
        _ = try await web.evaluateJavaScript("window.scrollTo(0,300)")
        try await wait { chrome.hasScrolled && chrome.sampledTop != nil }
        XCTAssertFalse(chrome.showsContentUnderChrome)
        XCTAssertEqual(chrome.sampledTop?.blue ?? -1, 0.8, accuracy: 0.002)
        _ = try await web.evaluateJavaScript("document.querySelector('header').style.position='static';window.scrollTo(0,400)")
        try await wait { chrome.showsContentUnderChrome }
        _ = try await web.evaluateJavaScript("window.scrollTo(0,0)")
        try await wait { !chrome.hasScrolled }
        XCTAssertFalse(chrome.showsContentUnderChrome)
        XCTAssertFalse(chrome.isDark, "Returning to the top restores the white canvas in the same update")
        chrome.observe(web, isPrivate: true)
        _ = try await web.evaluateJavaScript("window.scrollTo(0,300)")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(chrome.showsContentUnderChrome)
    }

    func testScrollingDoesNotReplayAddressFocusAcrossChromeModes() async throws {
        let profiles = BrowserProfiles(testing: true)
        defer { profiles.shutdown() }
        let controller = profiles.controller
        let tab = try XCTUnwrap(controller.session.selectedTab)
        let url = "https://docs.example.com/scroll-focus?q=complete#address"
        tab.webView.loadHTMLString("<style>body{margin:0;height:5000px;background:white}</style><p>Scroll focus fixture</p>", baseURL: URL(string: url))
        try await wait { !tab.webView.isLoading && tab.url != nil }
        let state = AddressTestState(text: url)
        let chrome = PageChrome()
        let hosting = NSHostingController(rootView: ScrollAddressTestView(state: state, tab: tab, chrome: chrome).browserAppearance(.t3Code))
        let window = BackgroundUIMode.Window(contentRect: NSRect(x: 100, y: 100, width: 1200, height: 800),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.toolbarStyle = .unified
        window.contentViewController = hosting
        defer { window.close() }
        BackgroundUIMode.show(window, key: true, activate: BackgroundUIMode.foregroundAllowed)
        try XCTSkipIf(BackgroundUIMode.isEnabled && !window.isKeyWindow,
            "Native wheel/mouse event-routing verification needs a key window; inactive accessory mode refused it. ORIV_FOREGROUND_UI=1 requires orchestrator approval.")
        try await Task.sleep(for: .milliseconds(1200))
        func field(in view: NSView) -> NSTextField? {
            if let f = view as? NSTextField, f.accessibilityIdentifier() == "addressField" { return f }
            return view.subviews.lazy.compactMap { field(in: $0) }.first
        }
        func rootView() -> NSView { window.contentView!.superview ?? window.contentView! }
        state.focusRequest += 1
        try await wait { field(in: rootView())?.currentEditor() != nil }
        window.makeFirstResponder(tab.webView)
        try await wait { field(in: rootView())?.stringValue == "docs.example.com" }
        let original = try XCTUnwrap(field(in: rootView()))
        let request = state.focusRequest
        var sawNativeScroll = false
        for toolbar in [false, true] {
            for momentum in [false, true] {
                for (phaseIndex, delta) in [-20.0, -40, 30, 30].enumerated() {
                    let point = toolbar ? original.convert(NSPoint(x: 10, y: 10), to: nil) : tab.webView.convert(NSPoint(x: 300, y: 300), to: nil)
                    let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(delta), wheel2: 0, wheel3: 0))
                    let screen = window.convertPoint(toScreen: point)
                    event.location = CGPoint(x: screen.x, y: (NSScreen.screens.first?.frame.height ?? 0) - screen.y)
                    event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                    event.setIntegerValueField(.scrollWheelEventScrollPhase, value: momentum ? 0 : (phaseIndex == 0 ? 1 : (phaseIndex == 3 ? 4 : 2)))
                    event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum ? (phaseIndex == 0 ? 1 : (phaseIndex == 3 ? 3 : 2)) : 0)
                    let native = try XCTUnwrap(NSEvent(cgEvent: event))
                    let expectedPhase: NSEvent.Phase = phaseIndex == 0 ? .began : (phaseIndex == 3 ? .ended : .changed)
                    XCTAssertEqual(momentum ? native.momentumPhase : native.phase, expectedPhase)
                    // In-process delivery only; never post global/shell UI events.
                    let beforeWheel = (try await tab.webView.evaluateJavaScript("scrollY")) as? Double ?? 0
                    let recipient = toolbar ? original : (tab.webView.hitTest(NSPoint(x: 300, y: 300)) ?? tab.webView)
                    recipient.scrollWheel(with: native)
                    try await Task.sleep(for: .milliseconds(100))
                    let afterWheel = (try await tab.webView.evaluateJavaScript("scrollY")) as? Double ?? 0
                    if !toolbar && abs(afterWheel - beforeWheel) > 1 { sawNativeScroll = true }
                    print("In-process wheel: toolbar=\(toolbar), momentum=\(momentum), recipient=\(type(of: recipient)), before=\(beforeWheel), after=\(afterWheel)")
                    // Ensure both chrome identities are exercised even on an occluded test host.
                    _ = try await tab.webView.evaluateJavaScript("window.scrollTo(0, \(delta < 0 ? 40 : 0))")
                    try await Task.sleep(for: .milliseconds(350))
                    let current = try XCTUnwrap(field(in: rootView()))
                    XCTAssertNil(current.currentEditor(), "Scrolling must not edit the address (toolbar=\(toolbar), momentum=\(momentum))")
                    XCTAssertEqual(current.stringValue, "docs.example.com")
                    XCTAssertTrue(current === original, "Chrome mode updates must preserve the native address field")
                    XCTAssertEqual(state.focusRequest, request)
                    XCTAssertEqual(tab.url?.absoluteString, url)
                    XCTAssertEqual(state.text, url)
                    XCTAssertFalse(state.editing)
                }
            }
        }
        XCTAssertTrue(sawNativeScroll, "Native wheel delivery must actually move WebKit before any scripted boundary adjustment")
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: original.convert(NSPoint(x: 20, y: 12), to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        let release = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: click.locationInWindow, modifierFlags: [], timestamp: click.timestamp + 0.01, windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0))
        NSApp.postEvent(release, atStart: true)
        original.mouseDown(with: click)
        try await wait { original.currentEditor()?.string == url }
        window.makeFirstResponder(tab.webView)
        try await wait { original.stringValue == "docs.example.com" }
        state.focusRequest += 1
        try await wait { field(in: rootView())?.currentEditor()?.string == url }
    }

    func testNavigationPaintDoesNotWaitForTheSlowImageOnMac() async throws {
        let web = makeWebView(), chrome = PageChrome()
        let window = samplingWindow(web); defer { chrome.observe(nil); window.close() }
        var firstPaintAnimated: Bool?
        PageChrome.diagnosticObserver = { current in
            if current === chrome, current.sampledTop != nil, firstPaintAnimated == nil { firstPaintAnimated = current.animatesColor }
        }
        defer { PageChrome.diagnosticObserver = nil }
        chrome.observe(web)
        web.load(URLRequest(url:URL(string:"http://127.0.0.1:8768/chrome-paint")!))
        try await wait { chrome.sampledTop != nil }
        XCTAssertTrue(web.isLoading)
        XCTAssertEqual(firstPaintAnimated,false)
        let rgb = try XCTUnwrap(NSColor(chrome.color).usingColorSpace(.sRGB))
        XCTAssertEqual(rgb.redComponent,99.0/255,accuracy:0.002)
        XCTAssertEqual(rgb.blueComponent,221.0/255,accuracy:0.002)
    }

    func testRevisitKeepsKnownTintThroughTemporaryHeaderAndBackForward() async throws {
        let web = makeWebView(), chrome = PageChrome()
        let window = samplingWindow(web); defer { chrome.observe(nil); window.close() }
        chrome.observe(web)
        web.load(URLRequest(url:URL(string:"http://127.0.0.1:8768/chrome-revisit?stage=stable")!))
        try await wait { !web.isLoading && chrome.sampledTop != nil && web.title == "Revisit ready" }
        let expected = chrome.color
        var observed: [Color] = []
        PageChrome.diagnosticObserver = { current in if current === chrome { observed.append(current.color) } }
        defer { PageChrome.diagnosticObserver = nil }
        web.load(URLRequest(url:URL(string:"http://127.0.0.1:8768/chrome-revisit?stage=placeholder")!))
        try await wait { web.url?.query == "stage=placeholder" && !web.isLoading && web.title == "Revisit ready" }
        XCTAssertFalse(observed.isEmpty)
        XCTAssertTrue(observed.allSatisfy { $0 == expected },"A cached revisit must not pulse through the temporary near-identical header")
        let count = chrome.sampleCount
        web.goBack()
        try await wait { web.url?.query == "stage=stable" && !web.isLoading && chrome.sampleCount > count }
        XCTAssertEqual(chrome.color,expected,"Back/forward accepts restored documents with an older time origin")
        _ = try await web.evaluateJavaScript("document.querySelector('header').style.background='#6300dd'")
        try await wait { abs(NSColor(chrome.color).usingColorSpace(.sRGB)!.redComponent - 99.0/255) < 0.002 }
        XCTAssertEqual(NSColor(chrome.color).usingColorSpace(.sRGB)!.blueComponent,221.0/255,accuracy:0.002)
    }

    private func samplingWindow(_ web: WKWebView) -> NSWindow {
        let window = BackgroundUIMode.Window(contentRect: NSRect(x: 40, y: 40, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = web
        BackgroundUIMode.show(window, key: false)
        return window
    }

    private func makeWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        return WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
    }
    private func wait(file: StaticString = #filePath, line: UInt = #line, _ condition: @escaping () -> Bool) async throws {
        for _ in 0..<100 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Chrome observation did not settle", file: file, line: line)
    }
}

/// Refuses the next script calls, as WebKit does while a page's process is going away.
private final class RefusingWebView: WKWebView {
    var refusals = 0
    @MainActor static func prepare() throws {
        let selector = NSSelectorFromString("evaluateJavaScript:inFrame:inContentWorld:completionHandler:")
        let method = try XCTUnwrap(class_getInstanceMethod(WKWebView.self, selector))
        typealias Reply = @convention(block) (Any?, (any Error)?) -> Void
        typealias Evaluate = @convention(c) (WKWebView, Selector, NSString, WKFrameInfo?, WKContentWorld, Reply?) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Evaluate.self)
        let refusing: @convention(block) (WKWebView, NSString, WKFrameInfo?, WKContentWorld, Reply?) -> Void = { view, script, frame, world, reply in
            guard let view = view as? RefusingWebView, view.refusals > 0 else { return original(view, selector, script, frame, world, reply) }
            view.refusals -= 1
            reply?(nil, WKError(.webContentProcessTerminated))
        }
        class_replaceMethod(RefusingWebView.self, selector, imp_implementationWithBlock(refusing), method_getTypeEncoding(method))
    }
}

@MainActor @Observable private final class AddressTestState {
    var text: String
    var editing = false
    var focusRequest = 0
    init(text: String) { self.text = text }
}

private struct AddressTestView: View {
    @Bindable var state: AddressTestState
    var body: some View {
        AddressField(text: $state.text, isEditing: $state.editing, displayText: "docs.example.com",
                     focusRequest: state.focusRequest, submit: { true }, cancel: {})
            .frame(width: 500, height: 32)
    }
}

private struct ScrollAddressTestView: View {
    @Bindable var state: AddressTestState
    let tab: BrowserEngine.BrowserTab
    @Bindable var chrome: PageChrome
    @Environment(\.browserTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        let mode = OrivMacV3.AppearanceMode.resolve(theme: theme, colorScheme: colorScheme)
        let recipe = state.editing ? OrivMacV3.Address.focusFill(mode) : OrivMacV3.Address.restFill(mode)
        VStack {
            AddressTestView(state: state)
                .orivV3Glass(recipe, in: Capsule())
            WebPageView(tab: tab, chrome: chrome, contentUnderChrome: chrome.showsContentUnderChrome)
        }.onAppear { chrome.observe(tab.webView) }.onDisappear { chrome.observe(nil) }
    }
}
