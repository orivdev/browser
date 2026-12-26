import XCTest
import Darwin
import SwiftUI
import WebKit
import BrowserCore
@testable import BrowserEngine
@testable import OrivMobile

@MainActor final class MobilePolishTests: XCTestCase {
    func testTopFillTracksNativeSwipeFramesThroughCommitCancelAndFlick() async throws {
        let profiles = MobileProfiles(), c = profiles.current
        defer { c.session.shutdown(); profiles.continuity.shutdown() }
        let source = try XCTUnwrap(c.session.selectedTab)
        source.navigate(to:URL(string:"http://127.0.0.1:8768/two")!)
        let target = c.session.addTab(url:URL(string:"http://127.0.0.1:8768/chrome-paint")!,select:false)
        target.activate()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where:\.isKeyWindow), window = UIWindow(windowScene:scene)
        window.rootViewController = UIHostingController(rootView:MobileRootView(controller:c,profiles:profiles)
            .browserAppearance(c.appearance,followsPage:true).environment(\.scenePhase,.active))
        window.makeKeyAndVisible()
        defer { c.tabSwipe.cancel(); window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        try await wait { !source.isLoading && !target.isLoading && c.chrome(for:target).sampledTop != nil && source.webView.window === window }
        try await Task.sleep(for:.milliseconds(300))
        let a = TopFillFrames.rgb(UIColor(c.chrome(for:source).color)), b = TopFillFrames.rgb(UIColor(c.chrome(for:target).color))
        XCTAssertGreaterThan(a.deltaE(b),30)
        for (name,commit,travel) in [("commit",true,0.68),("cancel",false,0.38),("flick",true,0.09)] {
            if c.session.selectedTabID != source.id { c.session.selectTab(source.id) }
            try await wait { source.webView.window === window }
            try await Task.sleep(for:.milliseconds(150))
            c.tabSwipe.begin(source:source.id,destination:target.id,direction:1,image:nil,reduceMotion:false)
            try await wait { c.tabSwipe.isPrepared && target.webView.window === window }
            let surface = try XCTUnwrap((source.webView.superview?.superview?.superview as? MobileWebHost)?.swipeSurface)
            let frames = TopFillFrames(window:window,surface:surface,from:a,to:b)
            frames.endpointForFrame = { c.session.selectedTabID == target.id ? 1 : (!c.tabSwipe.isActive ? 0 : nil) }
            frames.style = { c.topChrome.isDark }
            frames.nativeColor = { c.topChrome.presentationColor }
            let targetSurface = try XCTUnwrap((target.webView.superview?.superview?.superview as? MobileWebHost)?.swipeSurface)
            frames.installMarkers(source:surface,destination:targetSurface)
            // Commit the test-only witness before starting any gesture input.
            CATransaction.flush()
            try await frames.prepareMarkers()
            frames.start()
            for step in 1...8 {
                c.tabSwipe.move(-window.bounds.width*travel*Double(step)/8)
                try await Task.sleep(for:.milliseconds(18))
            }
            c.tabSwipe.finish(commit:commit) { if commit { c.session.selectTab(target.id) } }
            try await wait { !c.tabSwipe.isActive }
            frames.endpoint = commit ? 1 : 0
            try await Task.sleep(for:.milliseconds(240))
            frames.stop()
            let attachment = XCTAttachment(data:try JSONSerialization.data(withJSONObject:frames.rows,options:[.prettyPrinted,.sortedKeys]),uniformTypeIdentifier:"public.json")
            attachment.name = "top-fill-\(name)-frames"; attachment.lifetime = .keepAlways; add(attachment)
            XCTAssertGreaterThan(frames.rows.count,10)
            XCTAssertEqual(frames.invalidMarkerFrames,0,"Every pixel sample must include its surface-position witness")
            XCTAssertLessThanOrEqual(frames.maximumError,3,"\(name): every sampled fill must match surface progress, including handoff")
            XCTAssertLessThanOrEqual(frames.maximumNativeError,0.5,"Native fill and surface transforms must share the same animation clock")
            XCTAssertLessThanOrEqual(frames.maximumStyleLag,1,"Status foreground must switch within one sampled frame of the luminance midpoint")
        }
    }

    func testTopFillNavigationHoldsMeasuredPaintAndNeverFlashesNeutral() async throws {
        let profiles = MobileProfiles(), c = profiles.current
        defer { c.session.shutdown(); profiles.continuity.shutdown() }
        let tab = try XCTUnwrap(c.session.selectedTab)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where:\.isKeyWindow), window = UIWindow(windowScene:scene)
        window.rootViewController = UIHostingController(rootView:MobileRootView(controller:c,profiles:profiles)
            .browserAppearance(c.appearance,followsPage:true).environment(\.scenePhase,.active))
        window.makeKeyAndVisible()
        defer { PageChrome.diagnosticObserver = nil; window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        tab.navigate(to:URL(string:"http://127.0.0.1:8768/chrome-paint?delay=0")!)
        let chrome = c.chrome(for:tab)
        try await wait { chrome.sampledTop != nil && !tab.isLoading }
        try await Task.sleep(for:.milliseconds(250))
        let a = TopFillFrames.rgb(UIColor(chrome.color)), b = ChromeColor(22.0/255,22.0/255,23.0/255)
        let frames = TopFillFrames(window:window,surface:window,from:a,to:b)
        var targets:[ChromeColor] = []
        PageChrome.diagnosticObserver = { current in if current === chrome { targets.append(TopFillFrames.rgb(UIColor(current.color))) } }
        frames.start()
        tab.navigate(to:URL(string:"http://127.0.0.1:8768/chrome-revisit")!)
        try await wait { !tab.isLoading && chrome.sampledTop != nil && TopFillFrames.rgb(UIColor(chrome.color)).deltaE(b)<1 }
        try await Task.sleep(for:.milliseconds(280)); frames.stop()
        XCTAssertTrue(targets.allSatisfy { min($0.deltaE(a),$0.deltaE(b))<3 },"Navigation may hold the old paint or use the measured new band, never a provisional default")
        let pixels = frames.rows.compactMap { $0["actual"] as? [Double] }.map { ChromeColor($0[0],$0[1],$0[2]) }
        XCTAssertGreaterThan(pixels.filter { min($0.deltaE(a),$0.deltaE(b))>3 }.count,2,"A real colour change must cross-fade")
        for pixel in pixels {
            let p = min(max((pixel.red-a.red)/(b.red-a.red),0),1)
            XCTAssertLessThanOrEqual(pixel.deltaE(MobileTopChrome.blend(a,b,p)),3,"No neutral/default detour during navigation")
        }
        XCTAssertLessThanOrEqual(try XCTUnwrap(pixels.last).deltaE(b),3)
        let attachment = XCTAttachment(data:try JSONSerialization.data(withJSONObject:frames.rows,options:[.prettyPrinted,.sortedKeys]),uniformTypeIdentifier:"public.json")
        attachment.name = "top-fill-navigation-frames"; attachment.lifetime = .keepAlways; add(attachment)
    }

    func testTopFillCrossfadeInterruptsAtDisplayedPaintAndReduceMotionIsInstant() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where:\.isKeyWindow), window = UIWindow(windowScene:scene)
        let host = UIViewController(), fill = UIView(), chrome = MobileTopChrome(), id = UUID()
        host.view.addSubview(fill); fill.frame = window.bounds; window.rootViewController = host; window.makeKeyAndVisible()
        defer { chrome.detach(fill); window.isHidden = true; previous?.makeKeyAndVisible() }
        chrome.attach(fill)
        chrome.render(color:ChromeColor(0,0,0),opacity:1,pageID:id,interactive:false,reduceMotion:false)
        chrome.render(color:ChromeColor(1,1,1),opacity:1,pageID:id,interactive:false,reduceMotion:false)
        try await Task.sleep(for:.milliseconds(70))
        let before = TopFillFrames.rgb(UIColor(cgColor:try XCTUnwrap(fill.layer.presentation()?.backgroundColor)))
        XCTAssertGreaterThan(before.red,0); XCTAssertLessThan(before.red,1)
        chrome.render(color:ChromeColor(0.4,0,0.8),opacity:1,pageID:id,interactive:false,reduceMotion:false)
        let after = TopFillFrames.rgb(UIColor(cgColor:try XCTUnwrap(fill.layer.presentation()?.backgroundColor)))
        XCTAssertLessThanOrEqual(before.deltaE(after),1,"Interrupt from presentation paint, never the previous endpoint")
        try await Task.sleep(for:.milliseconds(240))
        XCTAssertLessThanOrEqual(TopFillFrames.rgb(try XCTUnwrap(fill.backgroundColor)).deltaE(ChromeColor(0.4,0,0.8)),1)
        chrome.render(color:ChromeColor(1,1,1),opacity:1,pageID:id,interactive:false,reduceMotion:true)
        XCTAssertLessThan(TopFillFrames.rgb(try XCTUnwrap(fill.backgroundColor)).deltaE(ChromeColor(1,1,1)),0.01)
        XCTAssertTrue(fill.layer.animationKeys()?.isEmpty ?? true)
    }

    /// The strip above the page must become the grid's own background, never a colour of its own.
    /// That background was always black once; now it follows the appearance.
    func testTopFillGridSelectionAndNewTabHaveNoDefaultDetour() async throws {
        for appearance in [BrowserAppearance.system, .dark, .t3Code] {
            let profiles = MobileProfiles(), c = profiles.current
            defer { c.session.shutdown(); profiles.continuity.shutdown() }
            c.appearance = appearance
            let source = try XCTUnwrap(c.session.selectedTab)
            let target = c.session.addTab(select:false,load:false)
            let (window,restore) = try topFillWindow(c,profiles)
            defer { restore() }
            try await c.session.adBlocker.prepare()
            for (tab, path) in [(target, "swipe-light"), (source, "chrome-paint?delay=0")] {
                c.session.selectTab(tab.id)
                tab.navigate(to:URL(string:"http://127.0.0.1:8768/\(path)")!)
                try await wait { tab.webView.window === window && !tab.isLoading && c.chrome(for:tab).sampledTop != nil }
            }
            let grid = homeColour(appearance,window)
            let sourceColor = TopFillFrames.rgb(UIColor(c.chrome(for:source).color))
            let targetColor = TopFillFrames.rgb(UIColor(c.chrome(for:target).color))
            for (name,a,b,action) in [
                ("page-grid",sourceColor,grid,{ c.sheet = .tabs }),
                ("grid-page",grid,targetColor,{ c.tabPresentation.pendingSelection = target.id; c.sheet = nil }),
                ("page-grid-new",targetColor,grid,{ c.sheet = .tabs }),
                ("grid-new",grid,grid,{ c.tabPresentation.pendingNewTab = false; c.sheet = nil })
            ] as [(String,ChromeColor,ChromeColor,() -> Void)] {
                try await verifyTopFill("\(appearance.rawValue) \(name)",c,window,from:a,to:b,action:action)
                if c.sheet == .tabs {
                    // Beside the cards, halfway down: what the person sees the strip join.
                    XCTAssertLessThanOrEqual(try pixel(in:window,at:CGPoint(x:4,y:window.bounds.midY)).deltaE(b),3,"\(appearance.rawValue) \(name): the strip and the grid are one colour")
                }
            }
            XCTAssertNil(c.session.selectedTab?.url)
        }
    }

    /// Until Oriv has seen a page's colour, the top keeps the home page's colour. Black over a white
    /// home page, or over a page still loading, looks like a fault.
    func testTopFillKeepsTheHomeColourUntilANewPageHasItsOwn() async throws {
        for appearance in [BrowserAppearance.system, .dark] {
            let profiles = MobileProfiles(), c = profiles.current
            defer { c.session.shutdown(); profiles.continuity.shutdown() }
            c.appearance = appearance
            let first = try XCTUnwrap(c.session.selectedTab)
            let (window,restore) = try topFillWindow(c,profiles)
            defer { restore() }
            try await c.session.adBlocker.prepare()
            let home = homeColour(appearance,window), purple = ChromeColor(0x63/255.0,0,0xDD/255.0)
            let pale = ChromeColor(0xF7/255.0,0xF6/255.0,0xF2/255.0)
            try await wait { c.topChrome.hasRendered && c.topChrome.presentationColor.deltaE(home) <= 1 }
            try await verifyTopFill("\(appearance.rawValue) first page in a new tab",c,window,from:home,to:purple) {
                first.navigate(to:URL(string:"http://127.0.0.1:8768/chrome-paint?firstByteDelay=0.6&delay=0")!)
            }
            // A tab from an earlier session has an address, but nothing has been loaded or measured.
            let unopened = c.session.addTab(url:URL(string:"http://127.0.0.1:8768/swipe-light")!,select:false,load:false)
            try await verifyTopFill("\(appearance.rawValue) dark page to grid",c,window,from:purple,to:home) { c.sheet = .tabs }
            try await verifyTopFill("\(appearance.rawValue) unopened tab chosen in the grid",c,window,from:home,to:pale) {
                c.tabPresentation.pendingSelection = unopened.id; c.sheet = nil
            }
            c.session.selectTab(first.id)
            try await wait { c.topChrome.presentationColor.deltaE(purple) <= 1 }
            try await verifyTopFill("\(appearance.rawValue) dark page to grid again",c,window,from:purple,to:home) { c.sheet = .tabs }
            try await verifyTopFill("\(appearance.rawValue) new tab after a dark page",c,window,from:home,to:home) {
                c.tabPresentation.pendingNewTab = false; c.sheet = nil
            }
        }
    }

    private func topFillWindow(_ c:MobileController,_ profiles:MobileProfiles) throws -> (UIWindow,() -> Void) {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where:\.isKeyWindow), window = UIWindow(windowScene:scene)
        window.rootViewController = UIHostingController(rootView:MobileRootView(controller:c,profiles:profiles)
            .browserAppearance(c.appearance,followsPage:true).environment(\.scenePhase,.active))
        window.makeKeyAndVisible()
        return (window,{ window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() })
    }
    private func homeColour(_ appearance:BrowserAppearance,_ window:UIWindow) -> ChromeColor {
        let system:ColorScheme = window.windowScene?.traitCollection.userInterfaceStyle == .dark ? .dark : .light
        return PageChrome.resolveCanvas(appearance.theme.canvas,scheme:appearance.colorScheme ?? system)
    }
    private func pixel(in window:UIWindow,at point:CGPoint) throws -> ChromeColor {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        let image = UIGraphicsImageRenderer(size:CGSize(width:1,height:1),format:format).image { context in
            context.cgContext.translateBy(x:-point.x,y:-point.y)
            window.drawHierarchy(in:window.bounds,afterScreenUpdates:false)
        }
        var bytes = [UInt8](repeating:0,count:4)
        let context = try XCTUnwrap(CGContext(data:&bytes,width:1,height:1,bitsPerComponent:8,bytesPerRow:4,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(try XCTUnwrap(image.cgImage),in:CGRect(x:0,y:0,width:1,height:1))
        return ChromeColor(Double(bytes[0])/255,Double(bytes[1])/255,Double(bytes[2])/255)
    }
    /// Samples the top of the window on every frame. Only the two colours and the fade between them may show.
    private func verifyTopFill(_ name:String,_ c:MobileController,_ window:UIWindow,from a:ChromeColor,to b:ChromeColor,action:() -> Void) async throws {
        let frames = TopFillFrames(window:window,surface:window,from:a,to:b)
        frames.start()
        defer { frames.stop() }
        action()
        try await wait(timeout:5,context:{ "\(name) never reached its final chrome state: \(c.topChrome.presentationColor), expected \(b)" }) {
            frames.rows.count > 10 && c.tabPresentation.activeID == nil && !c.gridMorph.isAnimating && c.session.selectedTab?.isLoading != true
                && c.topChrome.presentationColor.deltaE(b) <= 1
        }
        let settledFrame = frames.rows.count
        try await wait { frames.rows.count > settledFrame }
        frames.stop()
        let attachment = XCTAttachment(data:try JSONSerialization.data(withJSONObject:frames.rows,options:[.prettyPrinted,.sortedKeys]),uniformTypeIdentifier:"public.json")
        attachment.name = "top-fill-\(name)-frames"; attachment.lifetime = .keepAlways; add(attachment)
        let pixels = frames.rows.compactMap { $0["actual"] as? [Double] }.map { ChromeColor($0[0],$0[1],$0[2]) }
        XCTAssertGreaterThan(pixels.count,10)
        let differences = [b.red-a.red,b.green-a.green,b.blue-a.blue]
        let axis = differences.indices.max(by:{ abs(differences[$0])<abs(differences[$1]) })!
        let strays = pixels.filter { pixel in
            let components = [pixel.red-a.red,pixel.green-a.green,pixel.blue-a.blue]
            let p = abs(differences[axis])<0.001 ? 0 : min(max(components[axis]/differences[axis],0),1)
            return pixel.deltaE(MobileTopChrome.blend(a,b,p)) > 3
        }
        print("TOP_FILL \(name): \(strays.count) of \(pixels.count) frames show another colour, such as \(strays.first.map { "\($0)" } ?? "none")")
        XCTAssertEqual(strays.count,0,"\(name): no default or unrelated intermediate fill, such as \(strays.first.map { "\($0)" } ?? "none")")
        XCTAssertLessThanOrEqual(try XCTUnwrap(pixels.last).deltaE(b),3,"\(name) must land exactly on its visible surface")
    }

    func testChromeRegistrationsReleaseWithTheirOwnerWithoutExplicitDetach() async throws {
        var web:WKWebView? = WKWebView()
        var chrome:PageChrome? = PageChrome()
        chrome!.observe(web)
        weak var owner = chrome
        weak var registrations = chrome!.observerLifetime
        weak var page = web
        chrome = nil; web = nil
        try await wait { owner == nil && registrations == nil && page == nil }
        XCTAssertNil(owner); XCTAssertNil(registrations); XCTAssertNil(page)
    }

    func testSnapshotCacheBoundsDecodedBytesAndRetainsActiveBacking() throws {
        let format = UIGraphicsImageRendererFormat(); format.scale = 3
        let image = UIGraphicsImageRenderer(size:CGSize(width:32,height:48),format:format).image { context in
            UIColor.red.setFill(); context.fill(CGRect(x:0,y:0,width:32,height:48))
        }
        let pixels = try XCTUnwrap(image.cgImage), bytes = pixels.bytesPerRow*pixels.height
        let cache = MobileTabPresentation(snapshotByteLimit:bytes*2)
        let active = UUID(), old = UUID(), newest = UUID()
        cache.store(image,for:active,revision:1); cache.activeID = active
        cache.store(image,for:old,revision:1); cache.store(image,for:newest,revision:1)
        XCTAssertEqual(cache.snapshotBytes,bytes*2)
        XCTAssertNotNil(cache.images[active]); XCTAssertNil(cache.images[old]); XCTAssertNotNil(cache.images[newest])
        cache.store(image,for:newest,revision:2)
        XCTAssertEqual(cache.snapshotBytes,bytes*2,"Replacement must not double-count decoded memory")
        cache.remove(active)
        XCTAssertEqual(cache.snapshotBytes,bytes)
        let tooSmall = MobileTabPresentation(snapshotByteLimit:bytes-1)
        tooSmall.store(image,for:UUID(),revision:0)
        XCTAssertEqual(tooSmall.snapshotBytes,0); XCTAssertTrue(tooSmall.images.isEmpty)
    }

    func testDiscardTimeoutKeepsUncertainPageAndIgnoresLateMediaReply() async throws {
        let c = MobileController(); defer { c.session.shutdown() }
        let tab = try XCTUnwrap(c.session.selectedTab)
        tab.createWebView = { PolishControlledMediaWebView(frame:.zero,configuration:$0) }
        let web = try XCTUnwrap(tab.webView as? PolishControlledMediaWebView)
        tab.navigate(to:URL(string:"http://127.0.0.1:8768/two")!)
        try await wait { !tab.isLoading && tab.title == "Second page" }
        c.session.addTab(load:false)
        tab.discardTimeout = .milliseconds(100)
        var result:Bool?, completions = 0
        tab.discardBackgroundWebView { result = $0; completions += 1 }
        try await wait { result != nil }
        XCTAssertEqual(result,false); XCTAssertTrue(tab.isInstantiated)
        XCTAssertEqual(web.mediaReplies.count,1)
        web.mediaReplies.removeFirst()(.none)
        try await Task.sleep(for:.milliseconds(100))
        XCTAssertEqual(completions,1); XCTAssertTrue(tab.isInstantiated,"Late permission to discard must not mutate an expired request")
    }

    func testPendingTrimDoesNotRetainItsController() async throws {
        var c:MobileController? = MobileController()
        let session = c!.session
        defer { session.shutdown() }
        var views:[PolishControlledMediaWebView] = []
        for _ in 0..<2 {
            let tab = session.addTab(load:false)
            tab.createWebView = { PolishControlledMediaWebView(frame:.zero,configuration:$0) }
            let view = try XCTUnwrap(tab.webView as? PolishControlledMediaWebView); views.append(view)
            tab.navigate(to:URL(string:"http://127.0.0.1:8768/two")!)
            try await wait { !tab.isLoading && tab.title == "Second page" }
        }
        session.addTab(load:false)
        c!.trimBackgroundTabs(limit:1)
        try await wait { views.contains { !$0.mediaReplies.isEmpty } }
        weak var owner = c; c = nil
        XCTAssertNil(owner,"A native IPC wait must not keep an abandoned controller alive")
        session.shutdown()
        for view in views {
            let replies = view.mediaReplies; view.mediaReplies.removeAll()
            replies.forEach { $0(.none) }
        }
    }

    func testMemoryWarningReleasesSnapshotsAndInvalidatesPendingCaptures() async throws {
        let c = MobileController(); defer { c.session.shutdown() }
        let tab = try XCTUnwrap(c.session.selectedTab)
        tab.navigate(to:URL(string:"http://127.0.0.1:8768/gestures")!)
        try await wait { !tab.isLoading && tab.title == "Gesture Lab" }
        let image = UIGraphicsImageRenderer(size:CGSize(width:40,height:80)).image { context in
            UIColor.blue.setFill(); context.fill(CGRect(x:0,y:0,width:40,height:80))
        }
        c.tabPresentation.store(image,for:tab.id,revision:tab.documentRevision)
        c.tabPresentation.capture(tab,refresh:true)
        NotificationCenter.default.post(name:UIApplication.didReceiveMemoryWarningNotification,object:nil)
        XCTAssertTrue(c.tabPresentation.images.isEmpty); XCTAssertEqual(c.tabPresentation.snapshotBytes,0)
        try await Task.sleep(for:.milliseconds(300))
        XCTAssertTrue(c.tabPresentation.images.isEmpty,"Stale snapshot callbacks must not refill a purged cache")
    }

    func testClosingTabReleasesWebViewChromeAndContextAdapter() async throws {
        let c = MobileController(); defer { c.session.shutdown() }
        var tab:BrowserTab? = c.session.addTab(load:false)
        tab?.navigate(to:URL(string:"http://127.0.0.1:8768/gestures")!)
        try await wait { tab?.title == "Gesture Lab" && tab?.isLoading == false }
        weak var weakTab = tab
        weak var view = tab?.webView
        weak var chrome = c.chrome(for:tab)
        weak var adapter = tab?.webView.uiDelegate
        let id = try XCTUnwrap(tab?.id)
        c.session.closeTab(id); tab = nil
        try await wait { weakTab == nil && view == nil && chrome == nil && adapter == nil }
    }

    func testNativeSwipeMovesBothSurfacesWithoutObservableFrameUpdates() {
        let swipe = MobileTabSwipe(), source = UUID(), target = UUID()
        let outgoing = UIView(frame:CGRect(x:0,y:0,width:390,height:844))
        let incoming = UIView(frame:outgoing.frame), backing = UIView(frame:outgoing.frame)
        swipe.attach(outgoing,for:source)
        swipe.begin(source:source,destination:target,direction:1,image:nil,reduceMotion:false)
        swipe.attach(incoming,for:target); swipe.attachBacking(backing)
        swipe.prepared(swipe.preparation!,success:true)
        let invalidations = PolishInvalidations()
        withObservationTracking { _ = swipe.sourceID; _ = swipe.destinationID; _ = swipe.preparation } onChange: {
            MainActor.assumeIsolated { invalidations.count += 1 }
        }
        for x in stride(from:CGFloat(-14),through:-220,by:-2) { swipe.move(x) }
        XCTAssertEqual(invalidations.count,0)
        XCTAssertEqual(outgoing.transform.tx,-220); XCTAssertEqual(incoming.transform.tx,170)
        XCTAssertEqual(backing.transform,incoming.transform)
        swipe.cancel()
        XCTAssertEqual(outgoing.transform,.identity); XCTAssertEqual(incoming.transform,.identity)
        XCTAssertEqual(outgoing.alpha,1); XCTAssertEqual(incoming.alpha,0); XCTAssertEqual(backing.alpha,0)
    }

    func testNativeSwipeWaitsForPaintAndRejectsStaleCompletions() async throws {
        let swipe = MobileTabSwipe(), source = UUID(), target = UUID()
        let outgoing = UIView(frame:CGRect(x:0,y:0,width:390,height:844)), incoming = UIView(frame:CGRect(x:0,y:0,width:390,height:844))
        swipe.attach(outgoing,for:source)
        swipe.begin(source:source,destination:target,direction:1,image:nil,reduceMotion:false)
        swipe.attach(incoming,for:target)
        let token = try XCTUnwrap(swipe.preparation)
        var commits = 0
        swipe.move(-170); swipe.finish(commit:true) { commits += 1 }
        try await Task.sleep(for:.milliseconds(600))
        XCTAssertEqual(commits,0,"A finished spring cannot expose an unpainted destination")
        XCTAssertTrue(swipe.isActive)
        XCTAssertEqual(outgoing.transform,.identity,"Keep the painted source visible while the peer has no snapshot or paint")
        swipe.prepared(UUID(),success:true); XCTAssertEqual(commits,0)
        swipe.prepared(token,success:true)
        try await wait { commits == 1 }
        XCTAssertEqual(commits,1); XCTAssertFalse(swipe.isActive)
        XCTAssertEqual(incoming.transform,.identity)
        XCTAssertEqual(outgoing.transform.tx,-390,"Do not reset the old surface into the handoff frame")
    }

    func testNewDestinationNavigationInvalidatesThePreviousPaintToken() async throws {
        let swipe = MobileTabSwipe(), source = UUID(), target = UUID()
        let outgoing = UIView(frame:CGRect(x:0,y:0,width:390,height:844))
        let host = MobileWebHost(webView:WKWebView()); host.frame = outgoing.frame; host.layoutIfNeeded()
        let backing = UIView(frame:outgoing.frame)
        let image = UIGraphicsImageRenderer(size:CGSize(width:16,height:16)).image { context in
            UIColor.red.setFill(); context.fill(CGRect(x:0,y:0,width:16,height:16))
        }
        swipe.attach(outgoing,for:source)
        swipe.begin(source:source,destination:target,direction:1,image:image,reduceMotion:false)
        swipe.attach(host.swipeSurface,for:target); swipe.attachBacking(backing)
        let previous = try XCTUnwrap(swipe.preparation)
        swipe.prepared(previous,success:true)
        NotificationCenter.default.post(name:BrowserTab.navigationStarted,object:host.webView)
        let current = try XCTUnwrap(swipe.preparation)
        XCTAssertNotEqual(previous,current); XCTAssertFalse(swipe.isPrepared)
        var committed = false
        swipe.finish(commit:true) { committed = true }
        try await Task.sleep(for:.milliseconds(450))
        swipe.prepared(previous,success:true)
        XCTAssertFalse(committed); XCTAssertTrue(swipe.isActive)
        swipe.prepared(current,success:true)
        try await wait { committed }
    }

    func testDetachedSwipePeerCancelsAndRejectsLatePaint() async throws {
        let swipe = MobileTabSwipe(), source = UUID(), target = UUID()
        let outgoing = UIView(frame:CGRect(x:0,y:0,width:390,height:844)), incoming = UIView(frame:CGRect(x:0,y:0,width:390,height:844))
        swipe.attach(outgoing,for:source)
        swipe.begin(source:source,destination:target,direction:1,image:nil,reduceMotion:false)
        swipe.attach(incoming,for:target)
        let token = try XCTUnwrap(swipe.preparation)
        swipe.prepared(token,success:true); swipe.move(-100)
        swipe.detach(incoming)
        var committed = false
        swipe.finish(commit:true) { committed = true }
        try await wait { !swipe.isActive }
        swipe.prepared(token,success:true)
        XCTAssertFalse(committed); XCTAssertEqual(outgoing.transform,.identity); XCTAssertEqual(outgoing.alpha,1)
    }

    func testCancelledAndReducedMotionSwipesNeverScaleOrCommitLatePaint() async throws {
        let swipe = MobileTabSwipe(), source = UUID(), target = UUID()
        let outgoing = UIView(frame:CGRect(x:0,y:0,width:390,height:844)), incoming = UIView(frame:CGRect(x:0,y:0,width:390,height:844))
        swipe.attach(outgoing,for:source)
        swipe.begin(source:source,destination:target,direction:-1,image:nil,reduceMotion:true)
        swipe.attach(incoming,for:target)
        let token = try XCTUnwrap(swipe.preparation)
        swipe.move(100)
        XCTAssertEqual(outgoing.transform,.identity); XCTAssertEqual(incoming.transform,.identity)
        var cancelled = false
        swipe.finish(commit:false) { cancelled = true }
        try await wait { cancelled }
        swipe.prepared(token,success:true)
        XCTAssertFalse(swipe.isActive); XCTAssertEqual(outgoing.alpha,1)
    }

    func testBarSwipeKeepsDestinationParentAndChromeAcrossSelection() async throws {
        let profiles = MobileProfiles(), c = profiles.current
        defer { c.session.shutdown(); profiles.continuity.shutdown() }
        let source = try XCTUnwrap(c.session.selectedTab)
        source.navigate(to:URL(string:"http://127.0.0.1:8768/gestures")!)
        let target = c.session.addTab(url:URL(string:"http://127.0.0.1:8768/two"),select:false,load:false)
        target.activate()
        try await wait { !source.isLoading && source.title == "Gesture Lab" && !target.isLoading && target.title == "Second page" }
        let chrome = c.chrome(for:target)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where:\.isKeyWindow)
        let root = UIHostingController(rootView:MobileRootView(controller:c,profiles:profiles).browserAppearance(c.appearance,followsPage:true).environment(\.scenePhase,.active))
        let window = UIWindow(windowScene:scene); window.rootViewController = root; window.makeKeyAndVisible()
        defer { c.tabSwipe.cancel(); window.isHidden = true; previous?.makeKeyAndVisible() }
        try await wait { source.webView.window === window && source.webView.bounds.size == window.bounds.size }
        // The newly created test window must finish its initial geometry and
        // appearance callbacks before starting an interaction.
        try await Task.sleep(for:.milliseconds(100))
        let sourceParent = source.webView.superview
        c.tabSwipe.begin(source:source.id,destination:target.id,direction:1,image:nil,reduceMotion:false)
        try await wait { target.webView.window === window }
        try await wait { c.tabSwipe.isPrepared }
        let targetParent = try XCTUnwrap(target.webView.superview), viewport = target.webView.bounds.size
        let sourceFrame = source.webView.convert(source.webView.bounds,to:window)
        c.tabSwipe.move(-180)
        try await Task.sleep(for:.milliseconds(100))
        XCTAssertEqual(source.webView.convert(source.webView.bounds,to:window).minX,sourceFrame.minX-180,accuracy:1,
                       "SwiftUI must not overwrite the interactive UIKit transform")
        XCTAssertEqual(target.webView.convert(target.webView.bounds,to:window).minX,sourceFrame.minX+window.bounds.width-180,accuracy:1)
        XCTAssertTrue(source.webView.superview === sourceParent)
        c.tabSwipe.finish(commit:true) {
            var transaction = Transaction(); transaction.disablesAnimations = true
            withTransaction(transaction) { c.session.selectTab(target.id) }
        }
        try await wait { c.session.selectedTabID == target.id && !c.tabSwipe.isActive }
        try await Task.sleep(for:.milliseconds(100))
        XCTAssertNil(source.webView.window,"Chrome animation must not retain or reveal the departing page")
        XCTAssertTrue(target.webView.superview === targetParent,"Selection must retain the already-painted host")
        XCTAssertEqual(target.webView.bounds.size,viewport)
        XCTAssertTrue(c.chrome(for:target) === chrome,"Chrome observation must precede and survive the handoff")
    }

    func testBarSwipeCanCommitAfterFirstPaintWhileResourceStillLoads() async throws {
        for privateMode in [false,true] {
            let profiles = MobileProfiles(), c = profiles.current
            defer { c.session.shutdown(); profiles.continuity.shutdown() }
            let source = c.session.addTab(url:URL(string:"http://127.0.0.1:8768/two")!,isPrivate:privateMode)
            try await wait { !source.isLoading && source.title == "Second page" }
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let previous = scene.windows.first(where:\.isKeyWindow), window = UIWindow(windowScene:scene)
            window.rootViewController = UIHostingController(rootView:MobileRootView(controller:c,profiles:profiles)
                .browserAppearance(c.appearance,followsPage:true).environment(\.scenePhase,.active))
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
            try await wait { source.webView.window === window }
            try await Task.sleep(for:.milliseconds(100))
            let target = c.session.addTab(url:URL(string:"http://127.0.0.1:8768/chrome-paint?delay=4")!,isPrivate:privateMode,select:false)
            target.activate()
            c.tabSwipe.begin(source:source.id,destination:target.id,direction:1,image:nil,reduceMotion:false)
            try await wait { c.tabSwipe.isPrepared }
            XCTAssertTrue(target.webView.isLoading,"First paint must release a busy page before its slow image finishes")
            c.tabSwipe.move(-140)
            c.tabSwipe.finish(commit:true) {
                var transaction = Transaction(); transaction.disablesAnimations = true
                withTransaction(transaction) { c.session.selectTab(target.id) }
            }
            try await wait { c.session.selectedTabID == target.id && !c.tabSwipe.isActive }
            XCTAssertTrue(target.webView.isLoading)
        }
    }

    func testBarSwipesBetweenHomeAndPagePrepareTheSameDestinationHost() async throws {
        let profiles = MobileProfiles(), c = profiles.current
        defer { c.session.shutdown(); profiles.continuity.shutdown() }
        let home = try XCTUnwrap(c.session.selectedTab)
        let page = c.session.addTab(url:URL(string:"http://127.0.0.1:8768/two")!,select:false,load:false)
        page.activate()
        try await wait { !page.isLoading && page.title == "Second page" }
        let chrome = c.chrome(for:page)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where:\.isKeyWindow), window = UIWindow(windowScene:scene)
        window.rootViewController = UIHostingController(rootView:MobileRootView(controller:c,profiles:profiles)
            .browserAppearance(c.appearance,followsPage:true).environment(\.scenePhase,.active))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        func pan(_ view:UIView) -> MobileCapsulePan.Host? {
            if let host = view as? MobileCapsulePan.Host { return host }
            return view.subviews.lazy.compactMap { pan($0) }.first
        }
        try await wait { (pan(window)?.bounds.width ?? 0) > 100 }
        try await Task.sleep(for:.milliseconds(100))
        let first = try XCTUnwrap(pan(window))
        first.action?(.began,.zero,.zero)
        first.action?(.changed,CGSize(width:-140,height:0),.zero)
        try await wait { page.webView.window === window }
        let parent = try XCTUnwrap(page.webView.superview), viewport = page.webView.bounds.size
        first.action?(.ended,CGSize(width:-140,height:0),CGSize(width:-220,height:0))
        try await wait { c.session.selectedTabID == page.id }
        try await Task.sleep(for:.milliseconds(100))
        XCTAssertTrue(page.webView.superview === parent)
        XCTAssertEqual(page.webView.bounds.size,viewport); XCTAssertTrue(c.chrome(for:page) === chrome)
        let reverse = try XCTUnwrap(pan(window))
        reverse.action?(.began,.zero,.zero)
        reverse.action?(.changed,CGSize(width:140,height:0),.zero)
        reverse.action?(.ended,CGSize(width:140,height:0),CGSize(width:220,height:0))
        try await wait { c.session.selectedTabID == home.id }
        XCTAssertFalse(home.isInstantiated,"A blank tab must stay lazy and must not enter the WKWebView handoff gate")
        XCTAssertEqual(c.session.tabs.count,2)
    }

    func testEndedOnlyHorizontalFlickPreservesPaintHandoffAndBoundaries() async throws {
        for sourceIsHome in [false,true] {
            let profiles = MobileProfiles(), c = profiles.current
            defer { c.session.shutdown(); profiles.continuity.shutdown() }
            let source = try XCTUnwrap(c.session.selectedTab)
            if !sourceIsHome { source.navigate(to:URL(string:"http://127.0.0.1:8768/gestures")!) }
            let target = c.session.addTab(url:URL(string:"http://127.0.0.1:8768/two")!,select:false)
            target.activate()
            try await wait { !target.isLoading && target.title == "Second page" && (sourceIsHome || source.title == "Gesture Lab") }
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let previous = scene.windows.first(where:\.isKeyWindow), window = UIWindow(windowScene:scene)
            window.rootViewController = UIHostingController(rootView:MobileRootView(controller:c,profiles:profiles)
                .browserAppearance(c.appearance,followsPage:true).environment(\.scenePhase,.active))
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
            func pan(_ view:UIView) -> MobileCapsulePan.Host? {
                if let host = view as? MobileCapsulePan.Host { return host }
                return view.subviews.lazy.compactMap { pan($0) }.first
            }
            try await wait { (pan(window)?.bounds.width ?? 0)>100 && (sourceIsHome || source.webView.window === window) }
            try await Task.sleep(for:.milliseconds(100))
            func flick(_ distance:CGFloat) throws {
                let host = try XCTUnwrap(pan(window))
                XCTAssertTrue(host.acceptsInput)
                host.action?(.began,.zero,.zero)
                // UIKit can finish a short pan without delivering .changed.
                host.action?(.ended,CGSize(width:distance,height:0),CGSize(width:distance*8,height:0))
            }
            try flick(-40)
            try await wait { c.session.selectedTabID == target.id && !c.tabSwipe.isActive }
            let parent = try XCTUnwrap(target.webView.superview), viewport = target.webView.bounds.size
            try await Task.sleep(for:.milliseconds(100))
            XCTAssertTrue(target.webView.superview === parent); XCTAssertEqual(target.webView.bounds.size,viewport)
            try flick(20) // Velocity alone must not bypass the minimum travel.
            try await Task.sleep(for:.milliseconds(500))
            XCTAssertEqual(c.session.selectedTabID,target.id)
            try flick(40)
            try await wait { c.session.selectedTabID == source.id && !c.tabSwipe.isActive }
            try await Task.sleep(for:.milliseconds(100))
            try flick(40) // First-tab boundary.
            try await Task.sleep(for:.milliseconds(500))
            XCTAssertEqual(c.session.selectedTabID,source.id)
            try flick(-40)
            try await wait { c.session.selectedTabID == target.id && !c.tabSwipe.isActive }
            try await Task.sleep(for:.milliseconds(100))
            try flick(-40) // A short flick must not allocate a new last tab.
            try await Task.sleep(for:.milliseconds(500))
            XCTAssertEqual(c.session.selectedTabID,target.id); XCTAssertEqual(c.session.tabs.count,2)
            if sourceIsHome { XCTAssertFalse(source.isInstantiated) }
        }
    }

    func testHistoryControlsDoNotInstantiateADormantTab() throws {
        let controller = MobileController(); defer { controller.session.shutdown() }
        let tab = try XCTUnwrap(controller.session.selectedTab)
        XCTAssertFalse(tab.isInstantiated)
        let host = UIHostingController(rootView:HStack {
            MobileHistoryMenuSource(tab:tab,forward:false)
            MobileHistoryMenuSource(tab:tab,forward:true)
        })
        host.loadViewIfNeeded(); host.view.frame = CGRect(x:0,y:0,width:120,height:48)
        host.view.layoutIfNeeded()
        XCTAssertFalse(tab.isInstantiated, "Rendering disabled history controls must not allocate a WebKit view")
    }

    func testHighRefreshRequestEndsWhenInteractionAndWindowEnd() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where:\.isKeyWindow)
        let window = UIWindow(windowScene:scene), controller = UIViewController()
        let host = MobileWebHost(webView:WKWebView())
        controller.view = host; window.rootViewController = controller; window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        host.layoutIfNeeded(); host.requestHighRefresh()
        XCTAssertTrue(host.requestsHighRefresh)
        try await wait { !host.requestsHighRefresh }
        host.applyMorph(progress:0.5,card:CGRect(x:16,y:80,width:180,height:260),animated:false)
        XCTAssertTrue(host.requestsHighRefresh)
        host.applyMorph(progress:0,card:.zero,animated:false)
        try await wait { !host.requestsHighRefresh }
        host.requestHighRefresh(); window.isHidden = true; window.rootViewController = nil
        try await wait { !host.requestsHighRefresh }
    }

    func testPreparedGridIsHiddenFromAccessibilityBeforeAndDuringSiteSettings() async throws {
        let profiles = MobileProfiles(), c = profiles.current
        defer { c.session.shutdown(); profiles.continuity.shutdown() }
        let tab = try XCTUnwrap(c.session.selectedTab)
        tab.navigate(to:URL(string:"http://127.0.0.1:8768/gestures")!)
        try await wait { !tab.isLoading && tab.title == "Gesture Lab" }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow, window = UIWindow(windowScene:scene)
        let root = UIHostingController(rootView:MobileRootView(controller:c,profiles:profiles)
            .browserAppearance(c.appearance,followsPage:true).environment(\.scenePhase,.active))
        window.rootViewController = root; window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        func grid(_ parent:UIViewController) -> MobileTabGridController? {
            if let value = parent as? MobileTabGridController { return value }
            return parent.children.lazy.compactMap { grid($0) }.first
        }
        try await wait { grid(root)?.navigationController != nil }
        let native = try XCTUnwrap(grid(root)), navigation = try XCTUnwrap(native.navigationController)
        try await wait { native.view.isHidden && native.view.accessibilityElementsHidden }
        XCTAssertTrue(navigation.view.accessibilityElementsHidden)
        c.sheet = .site
        try await wait { root.presentedViewController != nil }
        XCTAssertTrue(native.view.isHidden)
        XCTAssertTrue(native.view.accessibilityElementsHidden)
        XCTAssertTrue(navigation.view.accessibilityElementsHidden,"The prepared grid must not expose Done behind a real sheet")
        c.sheet = nil
        try await wait { root.presentedViewController == nil }
        c.sheet = .tabs
        try await wait { c.tabPresentation.activeID == nil && !native.view.isHidden && !native.view.accessibilityElementsHidden }
        XCTAssertFalse(navigation.view.accessibilityElementsHidden)
    }

    func testGridGeometryUpdatesDoNotRebuildKeyboardContent() async throws {
        let profiles = MobileProfiles(), c = profiles.current
        defer { c.session.shutdown(); profiles.continuity.shutdown() }
        let tab = try XCTUnwrap(c.session.selectedTab)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where:\.isKeyWindow)
        let root = UIHostingController(rootView:MobileRootView(controller:c,profiles:profiles).browserAppearance(c.appearance,followsPage:true).environment(\.scenePhase,.active))
        let window = UIWindow(windowScene:scene); window.rootViewController = root; window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        tab.navigate(to:URL(string:"http://127.0.0.1:8768/gestures")!)
        try await wait(context:{ "Grid fixture: \(tab.title), loading=\(tab.isLoading), error=\(tab.errorMessage ?? "none")" }) {
            tab.webView.window === window && !tab.isLoading && tab.title == "Gesture Lab"
        }
        c.sheet = .tabs
        func findGrid(_ controller:UIViewController) -> MobileTabGridController? {
            if let grid = controller as? MobileTabGridController { return grid }
            return controller.children.lazy.compactMap { findGrid($0) }.first
        }
        try await wait { c.tabPresentation.activeID == nil && findGrid(root)?.viewIfLoaded?.accessibilityElementsHidden == false }
        func findBar(_ controller:UIViewController) -> MobileKeyboardBar.Controller? {
            if let bar = controller as? MobileKeyboardBar.Controller { return bar }
            return controller.children.lazy.compactMap { findBar($0) }.first
        }
        let bar = try XCTUnwrap(findBar(root)), before = bar.contentUpdates
        c.tabPresentation.begin(tab)
        for index in 0..<24 {
            c.tabPresentation.cardFrames[tab.id] = CGRect(x:16+CGFloat(index),y:100,width:180,height:260)
            try await Task.sleep(for:.milliseconds(12))
        }
        XCTAssertLessThanOrEqual(bar.contentUpdates-before,1,"Card geometry must not rebuild the bar's SwiftUI graph per frame")
        c.tabPresentation.finish()
    }

    func testGridOpenCloseKeepsBarGraphAndReadsNativeAvailabilityLive() async throws {
        let profiles = MobileProfiles(), c = profiles.current
        defer { c.session.shutdown(); profiles.continuity.shutdown() }
        let tab = try XCTUnwrap(c.session.selectedTab)
        tab.navigate(to:URL(string:"http://127.0.0.1:8768/gestures")!)
        try await wait { !tab.isLoading && tab.title == "Gesture Lab" }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where:\.isKeyWindow), window = UIWindow(windowScene:scene)
        let root = UIHostingController(rootView:MobileRootView(controller:c,profiles:profiles).browserAppearance(c.appearance,followsPage:true).environment(\.scenePhase,.active))
        window.rootViewController = root; window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        func bar(_ controller:UIViewController) -> MobileKeyboardBar.Controller? {
            if let value = controller as? MobileKeyboardBar.Controller { return value }
            return controller.children.lazy.compactMap { bar($0) }.first
        }
        try await wait { tab.webView.window === window }
        try await Task.sleep(for:.milliseconds(700))
        let native = try XCTUnwrap(bar(root)), initial = native.contentUpdates
        func grid(_ parent:UIViewController) -> MobileTabGridController? {
            if let value = parent as? MobileTabGridController { return value }
            return parent.children.lazy.compactMap { grid($0) }.first
        }
        let gridController = try XCTUnwrap(grid(root))
        func capsule(_ view:UIView) -> MobileCapsulePan.Host? {
            if let value = view as? MobileCapsulePan.Host { return value }
            return view.subviews.lazy.compactMap { capsule($0) }.first
        }
        let pan = try XCTUnwrap(capsule(native.view))
        XCTAssertTrue(pan.acceptsInput)
        for _ in 0..<3 {
            c.sheet = .tabs
            try await wait { c.tabPresentation.activeID == nil && !native.view.isUserInteractionEnabled && !gridController.view.isHidden }
            XCTAssertFalse(pan.acceptsInput,"Native input availability must read current grid state")
            c.sheet = nil
            try await wait { c.tabPresentation.activeID == nil && native.view.isUserInteractionEnabled && gridController.view.isHidden }
            XCTAssertTrue(pan.acceptsInput,"Returning to the page must restore input without replacing the bar")
            try await Task.sleep(for:.milliseconds(100))
        }
        let updates = native.contentUpdates-initial
        let evidence = XCTAttachment(string:"Three grid open/close cycles rebuilt the floating bar graph \(updates) times")
        evidence.name = "Grid bar graph invalidation"; evidence.lifetime = .keepAlways; add(evidence)
        XCTAssertLessThanOrEqual(updates,1,"Input gating must not replace the resting floating bar graph")
    }

    func testHomeGridStaysVisibleUntilItsTransitionFinishes() async throws {
        let profiles = MobileProfiles(), c = profiles.current
        defer { c.session.shutdown(); profiles.continuity.shutdown() }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where:\.isKeyWindow), window = UIWindow(windowScene:scene)
        let root = UIHostingController(rootView:MobileRootView(controller:c,profiles:profiles)
            .browserAppearance(c.appearance,followsPage:true).environment(\.scenePhase,.active))
        window.rootViewController = root; window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        func grid(_ parent:UIViewController) -> MobileTabGridController? {
            if let value = parent as? MobileTabGridController { return value }
            return parent.children.lazy.compactMap { grid($0) }.first
        }
        try await wait { grid(root) != nil }
        let native = try XCTUnwrap(grid(root))
        c.sheet = .tabs
        try await wait { !native.view.isHidden && c.tabPresentation.activeID == nil }
        c.sheet = nil
        try await Task.sleep(for:.milliseconds(100))
        XCTAssertFalse(native.view.isHidden,"Home must not remove the grid during its transition")
        try await wait { native.view.isHidden && c.tabPresentation.activeID == nil }
    }

    func testNativeViewportCoalescesBarGeometryAndPreservesInsets() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where:\.isKeyWindow), window = UIWindow(windowScene:scene)
        let controller = UIViewController(), web = WKWebView(), host = MobileWebHost(webView:web)
        controller.view = host; window.rootViewController = controller; window.makeKeyAndVisible()
        defer { host.detachViewport(); window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        let viewport = MobileViewportLayout()
        host.configureViewport(viewport,top:47,bottom:34,includesBar:true)
        for index in 0..<20 { viewport.update(barHeight:64+CGFloat(index),keyboardOverlap:34) }
        try await Task.sleep(for:.milliseconds(40))
        XCTAssertEqual(web.obscuredContentInsets.top,47)
        XCTAssertEqual(web.obscuredContentInsets.bottom,117)
        XCTAssertEqual(web.scrollView.contentInset.bottom,117)
        viewport.update(barHeight:64,keyboardOverlap:310)
        try await Task.sleep(for:.milliseconds(40))
        XCTAssertEqual(web.obscuredContentInsets.bottom,374)
        host.configureViewport(viewport,top:47,bottom:34,includesBar:false)
        XCTAssertEqual(web.obscuredContentInsets.bottom,310,"Native Find omits the floating bar, not the keyboard occlusion")
    }

    func testFirstDocumentViewportPreparationKeepsRestoredGeometry() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene:scene), viewport = MobileViewportLayout()
        viewport.update(barHeight:56,keyboardOverlap:34)
        viewport.update(barHeight:72,keyboardOverlap:350,resting:false)
        let fresh = WKWebView(frame:.zero)
        viewport.prepare(fresh,window:window)
        XCTAssertEqual(fresh.bounds.size,window.bounds.size)
        XCTAssertEqual(fresh.obscuredContentInsets.bottom,window.safeAreaInsets.bottom+56,
                       "A new document starts with the resting bar, not the address keyboard")
        let restored = WKWebView(frame:CGRect(x:0,y:0,width:390,height:700))
        restored.scrollView.contentInset = UIEdgeInsets(top:17,left:0,bottom:21,right:0)
        viewport.prepare(restored,window:window)
        XCTAssertEqual(restored.bounds.size,CGSize(width:390,height:700))
        XCTAssertEqual(restored.scrollView.contentInset.top,17)
        XCTAssertEqual(restored.scrollView.contentInset.bottom,21)
    }

    func testHomeZoneCannotBeginEvenWhenBarHitAreaExtendsIntoSafeArea() {
        for (window,insets,bar) in [
            (CGRect(x:0,y:0,width:390,height:844),UIEdgeInsets(top:47,left:0,bottom:34,right:0),CGRect(x:70,y:755,width:250,height:89)),
            (CGRect(x:0,y:0,width:844,height:390),UIEdgeInsets(top:0,left:47,bottom:21,right:47),CGRect(x:100,y:320,width:640,height:70))
        ] {
            let y = window.maxY-insets.bottom
            for bottomY in stride(from:y,through:window.maxY,by:1) {
                XCTAssertFalse(MobileCapsulePan.Host.acceptsStart(CGPoint(x:window.midX,y:bottomY),bar:bar,window:window,insets:insets))
            }
            XCTAssertTrue(MobileCapsulePan.Host.acceptsStart(CGPoint(x:window.midX,y:y-10),bar:bar,window:window,insets:insets))
            XCTAssertFalse(MobileCapsulePan.Host.acceptsStart(CGPoint(x:window.midX,y:100),bar:bar,window:window,insets:insets))
            XCTAssertFalse(MobileCapsulePan.Host.acceptsStart(CGPoint(x:4,y:y-10),bar:bar,window:window,insets:insets))
        }
    }

    func testCapsuleRequiresUpwardOrHorizontalIntentAndNeverTwoTouches() {
        let host = MobileCapsulePan.Host(frame:CGRect(x:0,y:0,width:200,height:48)), pan = PolishPan()
        for velocity in [CGPoint(x:50,y:500),CGPoint(x:200,y:-180),CGPoint(x:0,y:200)] {
            pan.speed = velocity; XCTAssertFalse(host.gestureRecognizerShouldBegin(pan))
        }
        for velocity in [CGPoint(x:10,y:-500),CGPoint(x:500,y:20),CGPoint(x:-500,y:20)] {
            pan.speed = velocity; XCTAssertTrue(host.gestureRecognizerShouldBegin(pan))
        }
        host.enabled = false
        XCTAssertFalse(host.gestureRecognizerShouldBegin(pan))
    }

    func testZeroTranslationBeganDoesNotLockHorizontalSwipeToVertical() throws {
        let c = MobileController(); defer { c.session.shutdown() }
        let source = c.session.selectedTabID, next = c.session.addTab(select:false,load:false)
        let state = MobileChromeGestureState()
        state.capsule(.began,translation:.zero,session:c.session)
        XCTAssertNil(state.axis)
        state.capsule(.changed,translation:CGSize(width:-6,height:0),session:c.session)
        XCTAssertNil(state.axis)
        state.capsule(.changed,translation:CGSize(width:-90,height:0),session:c.session)
        XCTAssertEqual(state.axis,.horizontal); XCTAssertEqual(state.gridProgress,0)
        XCTAssertEqual(c.session.selectedTabID,source)
        state.capsule(.ended,translation:CGSize(width:-90,height:0),session:c.session)
        XCTAssertEqual(c.session.selectedTabID,next.id)
    }

    func testShortFastFlickCommitsButHeldReversedAndBoundarySwipesDoNot() throws {
        let c = MobileController(); defer { c.session.shutdown() }
        let source = try XCTUnwrap(c.session.selectedTabID), target = c.session.addTab(select:false,load:false)
        let state = MobileChromeGestureState()
        for predicted in [CGFloat(-28),92] { // Held, then moving back toward the source.
            state.capsule(.began,translation:.zero,session:c.session)
            state.capsule(.changed,translation:CGSize(width:-28,height:0),session:c.session)
            state.capsule(.ended,translation:CGSize(width:-28,height:0),predicted:CGSize(width:predicted,height:0),session:c.session)
            XCTAssertEqual(c.session.selectedTabID,source)
        }
        state.capsule(.began,translation:.zero,session:c.session)
        state.capsule(.changed,translation:CGSize(width:28,height:0),session:c.session)
        state.capsule(.ended,translation:CGSize(width:28,height:0),predicted:CGSize(width:148,height:0),session:c.session)
        XCTAssertEqual(c.session.selectedTabID,source,"The first tab remains a hard boundary")
        state.capsule(.began,translation:.zero,session:c.session)
        state.capsule(.changed,translation:CGSize(width:-28,height:0),session:c.session)
        state.capsule(.ended,translation:CGSize(width:-28,height:0),predicted:CGSize(width:-148,height:0),session:c.session)
        XCTAssertEqual(c.session.selectedTabID,target.id)
    }

    func testResignActiveRevertsTransitionAndLateEndsCannotCommit() throws {
        let controller = MobileController(); defer { controller.session.shutdown() }
        let source = controller.session.selectedTabID, state = MobileChromeGestureState()
        state.capsule(.began,translation:CGSize(width:0,height:-90),session:controller.session)
        XCTAssertGreaterThan(state.gridProgress,0)
        NotificationCenter.default.post(name:UIApplication.willResignActiveNotification,object:nil)
        XCTAssertEqual(state.gridProgress,0); XCTAssertNil(state.source)
        XCTAssertFalse(state.capsule(.ended,translation:CGSize(width:0,height:-320),session:controller.session))
        state.capsule(.changed,translation:CGSize(width:0,height:-150),session:controller.session)
        XCTAssertEqual(state.gridProgress,0); XCTAssertNil(state.source)
        XCTAssertEqual(controller.session.selectedTabID,source)
        NotificationCenter.default.post(name:UIApplication.didBecomeActiveNotification,object:nil)
        state.capsule(.changed,translation:CGSize(width:0,height:-150),session:controller.session)
        XCTAssertNil(state.source); XCTAssertEqual(state.gridProgress,0)
    }

    func testResignDuringOverviewAnimationRestoresThePageAndItsInput() async throws {
        let profiles = MobileProfiles(), c = profiles.current
        defer { c.session.shutdown(); profiles.continuity.shutdown() }
        let tab = try XCTUnwrap(c.session.selectedTab)
        tab.navigate(to:URL(string:"http://127.0.0.1:8768/gestures")!)
        try await wait { tab.title == "Gesture Lab" && !tab.isLoading }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }), selected = c.session.selectedTabID
        let previous = scene.windows.first(where:\.isKeyWindow)
        let root = UIHostingController(rootView:MobileRootView(controller:c,profiles:profiles).browserAppearance(c.appearance,followsPage:true).environment(\.scenePhase,.active))
        let window = UIWindow(windowScene:scene); window.rootViewController = root; window.makeKeyAndVisible()
        defer { NotificationCenter.default.post(name:UIApplication.didBecomeActiveNotification,object:nil); window.isHidden = true; previous?.makeKeyAndVisible() }
        try await wait { tab.webView.window === window }
        c.sheet = .tabs
        try await wait { c.tabPresentation.activeID != nil }
        NotificationCenter.default.post(name:UIApplication.willResignActiveNotification,object:nil)
        try await wait { c.sheet == nil && c.tabPresentation.activeID == nil }
        try await Task.sleep(for:.milliseconds(150))
        XCTAssertEqual(c.session.selectedTabID,selected); XCTAssertEqual(tab.webView.transform,.identity)
        XCTAssertTrue(window.hitTest(CGPoint(x:window.bounds.midX,y:window.bounds.midY),with:nil)?.isDescendant(of:tab.webView) == true)
    }

    func testInactiveGridCancellationDoesNotInventAPullTransition() {
        let profiles = MobileProfiles(), c = profiles.current
        defer { c.session.shutdown(); profiles.continuity.shutdown() }
        var pulls = 0
        let grid = MobileTabGridController(model:MobileTabGrid(controller:c,profiles:profiles,tabs:c.session.orderedTabs,
            largeText:false,reduceMotion:true,open:{ _ in XCTFail() },onPull:{ _,_ in pulls += 1 },presented:false,visible:false))
        grid.loadViewIfNeeded(); grid.cancelGestures()
        XCTAssertEqual(pulls,0)
    }

    func testReorderingAndPinchingExcludeCardSwipe() {
        let cell = MobileTabCell(frame:CGRect(x:0,y:0,width:180,height:280)), pan = PolishPan()
        pan.speed = CGPoint(x:-900,y:5)
        cell.canInteract = { false }
        XCTAssertFalse(cell.gestureRecognizerShouldBegin(pan))
        cell.canInteract = { true }
        XCTAssertTrue(cell.gestureRecognizerShouldBegin(pan))
        let pinch = PolishPinch(); pinch.phase = .began; cell.pinch(pinch)
        XCTAssertTrue(cell.pinching); XCTAssertFalse(cell.gestureRecognizerShouldBegin(pan))
        cell.cancelGestures()
    }

    func testBackgroundDiscardRestoresHistoryAndScrollAndKeepsSelectedAndPrivateViews() async throws {
        try await checkDiscardRestoration(withChrome:true)
    }
    func testDiscardRestorationWithoutChromeControl() async throws {
        try await checkDiscardRestoration(withChrome:false)
    }
    private func checkDiscardRestoration(withChrome:Bool) async throws {
        let previousTiming = getenv("ORIV_CHROME_TIMING").map { String(cString:$0) }
        setenv("ORIV_CHROME_TIMING","1",1)
        defer {
            if let previousTiming { setenv("ORIV_CHROME_TIMING",previousTiming,1) }
            else { unsetenv("ORIV_CHROME_TIMING") }
        }
        let c = MobileController(); defer { c.session.shutdown() }
        if !withChrome { c.session.configureWebView = nil }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where:\.isKeyWindow), window = UIWindow(windowScene:scene)
        let host = UIViewController(); window.rootViewController = host; window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        let tab = try XCTUnwrap(c.session.selectedTab), web = tab.webView
        web.frame = CGRect(x:0,y:0,width:390,height:700); host.view.addSubview(web)
        tab.navigate(to:URL(string:"http://127.0.0.1:8768/gestures")!)
        try await wait { !tab.isLoading && tab.title == "Gesture Lab" }
        web.frame = CGRect(x:0,y:0,width:390,height:700)
        tab.navigate(to:URL(string:"http://127.0.0.1:8768/chrome-paint")!)
        try await wait { !tab.isLoading && tab.canGoBack }
        _ = try await web.evaluateJavaScript("window.scrollTo(0,500)")
        try await Task.sleep(for:.milliseconds(100))
        let scrollBefore = try await web.evaluateJavaScript("scrollY") as? Double
        XCTAssertEqual(scrollBefore ?? 0,500,accuracy:1)
        let selectedDiscarded = await discard(tab)
        XCTAssertFalse(selectedDiscarded)
        let scriptsBefore = web.configuration.userContentController.userScripts.count
        let selected = c.session.addTab(load:false)
        weak var oldWeb = web
        web.removeFromSuperview()
        let discarded = await discard(tab)
        XCTAssertTrue(discarded); XCTAssertFalse(tab.isInstantiated)
        XCTAssertEqual(c.session.selectedTabID,selected.id)
        c.session.selectTab(tab.id)
        host.view.addSubview(tab.webView)
        try await wait(context:{ "restore loading=\(tab.isLoading)/\(tab.webView.isLoading) restoring=\(tab.isRestoringWebView) path=\(tab.webView.url?.path ?? "nil") error=\(tab.errorMessage ?? "nil")" }) {
            tab.isInstantiated && !tab.isLoading && !tab.isRestoringWebView && tab.webView.url?.path == "/chrome-paint"
        }
        try await Task.sleep(for:.milliseconds(150))
        let scrollAfter = try await tab.webView.evaluateJavaScript("scrollY") as? Double
        XCTAssertEqual(scrollAfter ?? 0,scrollBefore ?? 500,accuracy:1)
        print("POLISH_RESTORE scrollBefore=\(scrollBefore ?? -1) scrollAfter=\(scrollAfter ?? -1)")
        XCTAssertEqual(tab.webView.configuration.userContentController.userScripts.count,scriptsBefore)
        XCTAssertFalse(tab.webView === oldWeb); XCTAssertTrue(tab.webView.canGoBack)
        tab.goBack()
        try await wait { !tab.isLoading && tab.webView.url?.path == "/gestures" }
        let privateTab = c.session.addTab(url:URL(string:"http://127.0.0.1:8768/two"),isPrivate:true)
        try await wait { !privateTab.isLoading }
        c.session.selectTab(tab.id)
        let privateDiscarded = await discard(privateTab)
        XCTAssertFalse(privateDiscarded); XCTAssertTrue(privateTab.isInstantiated)
    }

    func testIdleTabWorkingSetIsBoundedAndCanRestoreDiscardedTab() async throws {
        try await checkIdleWorkingSet(withChrome:true)
    }
    func testIdleWorkingSetWithoutChromeControl() async throws {
        try await checkIdleWorkingSet(withChrome:false)
    }
    private func checkIdleWorkingSet(withChrome:Bool) async throws {
        let c = MobileController(); defer { c.session.shutdown() }
        if !withChrome { c.session.configureWebView = nil }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where:\.isKeyWindow), window = UIWindow(windowScene:scene)
        let host = UIViewController(); window.rootViewController = host; window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        // Each selected page gets the same attachment lifecycle as the app.
        // WebKit may defer history/media work for never-presented views.
        for i in 0..<10 {
            let tab = c.session.addTab(url:URL(string:"http://127.0.0.1:8768/two?working-set=\(i)")!)
            host.view.subviews.forEach { $0.removeFromSuperview() }
            tab.webView.frame = window.bounds; host.view.addSubview(tab.webView)
            try await wait { !tab.isLoading && tab.title == "Second page" }
        }
        try await wait { c.session.tabs.filter(\.isInstantiated).allSatisfy {
            !$0.isLoading && !$0.webView.isLoading && $0.webView.url?.path == "/two" && $0.title == "Second page"
        } }
        let before = c.session.tabs.filter(\.isInstantiated).count
        c.trimBackgroundTabs(limit:2)
        try await wait(timeout:45,context:{ c.session.tabs.filter(\.isInstantiated).map {
            "selected=\($0.id == c.session.selectedTabID) private=\($0.isPrivate) loading=\($0.isLoading)/\($0.webView.isLoading) edited=\($0.hasEditedFields) attached=\($0.webView.superview != nil) matches=\($0.url == $0.webView.url)"
        }.joined(separator:"; ") }) { c.session.tabs.filter(\.isInstantiated).count <= 2 }
        let after = c.session.tabs.filter(\.isInstantiated).count
        let state = c.session.tabs.filter(\.isInstantiated).map { "selected=\($0.id == c.session.selectedTabID) loading=\($0.isLoading)/\($0.webView.isLoading) attached=\($0.webView.superview != nil) urlMatches=\($0.url == $0.webView.url)" }
        XCTAssertEqual(before,10); XCTAssertEqual(after,2,state.joined(separator:"; "))
        let dormant = try XCTUnwrap(c.session.tabs.first { !$0.isInstantiated && $0.url != nil })
        c.session.selectTab(dormant.id)
        host.view.subviews.forEach { $0.removeFromSuperview() }
        host.view.addSubview(dormant.webView)
        try await wait { dormant.isInstantiated && !dormant.isLoading && dormant.webView.url?.path == "/two" }
        print("POLISH_WORKING_SET before=\(before) after=\(after) restored=\(dormant.isInstantiated)")
    }

    func testChromeObserverOwnershipTransferKeepsTheSuccessorInstalled() async throws {
        let c = MobileController(); defer { c.session.shutdown() }
        let tab = try XCTUnwrap(c.session.selectedTab), second = PageChrome()
        let web = tab.webView
        web.frame = CGRect(x:0,y:0,width:390,height:700)
        tab.navigate(to:URL(string:"http://127.0.0.1:8768/chrome-paint")!)
        let first = c.chrome(for:tab)
        second.observe(web)
        first.observe(nil)
        try await wait { second.sampledTop != nil }
        XCTAssertGreaterThan(second.sampleCount,0)
        second.observe(nil)
    }

    func testActiveCardKeepsItsRenderedBackingWhileTheLiveHostMounts() throws {
        let c = MobileController(); defer { c.session.shutdown() }
        let tab = try XCTUnwrap(c.session.selectedTab), presentation = c.tabPresentation
        func render() throws -> UIImage {
            let renderer = ImageRenderer(content:MobileGridCard(tab:tab,presentation:presentation,selected:true,
                largeText:false,close:{}).frame(width:180,height:282).browserAppearance(c.appearance))
            renderer.scale = 1
            return try XCTUnwrap(renderer.uiImage)
        }
        let resting = try render()
        presentation.begin(tab)
        let mounting = try render()
        XCTAssertGreaterThan(try XCTUnwrap(resting.pngData()).count,1000)
        XCTAssertEqual(resting.pngData(),mounting.pngData(),"Preparing a live surface must never erase its backing card")
        for (name,image) in [("Resting card",resting),("Card during live-host preparation",mounting)] {
            let attachment = XCTAttachment(image:image); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        }
    }

    func testLivePaintPreparationWaitsForAttachmentAndCancelsStaleCompletion() async throws {
        let c = MobileController(); defer { c.session.shutdown() }
        let tab = try XCTUnwrap(c.session.selectedTab)
        tab.navigate(to:URL(string:"http://127.0.0.1:8768/gestures")!)
        try await wait { !tab.isLoading && tab.title == "Gesture Lab" }
        let host = MobileWebHost(webView:tab.webView)
        host.frame = CGRect(x:0,y:0,width:402,height:874); host.layoutIfNeeded()
        var completed:[UUID] = [], succeeded = false
        let first = UUID()
        host.prepareTransition(first) { token,success in completed.append(token); succeeded = success }
        try await Task.sleep(for:.milliseconds(50))
        XCTAssertTrue(completed.isEmpty,"An unattached host is not ready to expose")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where:\.isKeyWindow), root = UIViewController()
        let window = UIWindow(windowScene:scene); window.rootViewController = root
        root.view.addSubview(host); host.frame = root.view.bounds; host.autoresizingMask = [.flexibleWidth,.flexibleHeight]
        window.makeKeyAndVisible()
        defer { host.prepareTransition(nil); window.isHidden = true; previous?.makeKeyAndVisible() }
        try await wait { completed == [first] }
        XCTAssertTrue(succeeded)
        host.prepareTransition(UUID()) { token,_ in completed.append(token) }
        host.prepareTransition(nil)
        try await Task.sleep(for:.milliseconds(150))
        XCTAssertEqual(completed,[first],"Cancelled render completions must not expose a stale destination")
    }

    func testGridToDifferentPageKeepsLiveHostAndChromeThroughEverySampledFrame() async throws {
        try await verifyHandoff(reduced:false)
    }
    func testReducedMotionHandoffKeepsLiveHostWithoutScaling() async throws {
        try await verifyHandoff(reduced:true)
    }
    private func verifyHandoff(reduced:Bool) async throws {
        let profiles = MobileProfiles(), c = profiles.current
        defer { c.session.shutdown(); profiles.continuity.shutdown() }
        let first = try XCTUnwrap(c.session.selectedTab)
        first.navigate(to:URL(string:"http://127.0.0.1:8768/gestures")!)
        try await wait { !first.isLoading && first.title == "Gesture Lab" }
        let second = c.session.addTab(url:URL(string:"http://127.0.0.1:8768/chrome-paint")!)
        try await wait { !second.isLoading }
        second.webView.frame = CGRect(x:0,y:0,width:402,height:874)
        let destinationChrome = c.chrome(for:second)
        destinationChrome.requestSample()
        try await wait { destinationChrome.sampledTop != nil }
        c.session.selectTab(first.id)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where:\.isKeyWindow)
        let root = PolishHostingController(rootView:MobileBrowserView(controller:c,profiles:profiles,reduceMotionOverride:reduced).browserAppearance(c.appearance,followsPage:true).environment(\.scenePhase,.active))
        let window = UIWindow(windowScene:scene); window.rootViewController = root; window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        try await wait { first.webView.window === window }
        try await wait { root.appeared && window.isKeyWindow && scene.activationState == .foregroundActive && root.view.bounds == window.bounds }
        let hit = window.hitTest(CGPoint(x:window.bounds.midX,y:window.bounds.midY),with:nil)
        XCTAssertTrue(hit?.isDescendant(of:first.webView) == true,"Page input must pass through the chrome overlay: \(String(describing:hit))")
        c.sheet = .tabs
        // Observe entry before rest: activeID is also nil before SwiftUI has
        // consumed the sheet request, so checking only rest races the update.
        try await wait { c.tabPresentation.activeID == first.id }
        try await wait { c.tabPresentation.activeID == nil && c.sheet == .tabs && c.tabPresentation.cardFrames[second.id] != nil }
        let expected = destinationChrome.color
        var samples = 0, parents = Set<ObjectIdentifier>(), sizes = Set<CGSizeKey>(), mismatches = 0, motionFrames = 0
        var unexpectedTransforms:[String] = []
        let sampler = PolishFrameSampler {
            guard c.session.selectedTabID == second.id, second.webView.window === window else { return }
            samples += 1
            if let parent = second.webView.superview { parents.insert(ObjectIdentifier(parent)) }
            sizes.insert(CGSizeKey(second.webView.bounds.size))
            if c.chrome(for:second).color != expected { mismatches += 1 }
            let transform = second.webView.layer.presentation()?.affineTransform() ?? second.webView.transform
            if transform != .identity {
                motionFrames += 1
                if reduced && unexpectedTransforms.count < 5 { unexpectedTransforms.append(String(describing:transform)) }
            }
        }
        sampler.start(); defer { sampler.stop() }
        c.tabPresentation.pendingSelection = second.id; c.sheet = nil
        try await wait { c.session.selectedTabID == second.id && c.tabPresentation.activeID == nil }
        // Sample additional resting frames as well as the transition itself;
        // the minimum count must not depend on animation duration.
        let settledSamples = samples
        try await wait { samples > settledSamples+10 }
        XCTAssertGreaterThan(samples,10); XCTAssertEqual(parents.count,1); XCTAssertEqual(sizes.count,1)
        XCTAssertEqual(mismatches,0); XCTAssertEqual(second.webView.transform,.identity)
        if reduced { XCTAssertEqual(motionFrames,0,"Reduce Motion must cross-fade without scaling the live page: \(unexpectedTransforms)") }
        let attachment = XCTAttachment(string:"frames=\(samples), parents=\(parents.count), viewportSizes=\(sizes.count), chromeMismatches=\(mismatches), motionFrames=\(motionFrames), reduced=\(reduced)")
        attachment.name = "Live handoff frame samples reduced=\(reduced)"; attachment.lifetime = .keepAlways; add(attachment)
        // Pixel correctness of the final actual WebKit backing, in addition to
        // the per-frame host/chrome invariant. Device recordings cover compositing.
        let image = try await second.webView.takeSnapshot(configuration:nil)
        XCTAssertNotNil(image)
        let pixels = XCTAttachment(image:image); pixels.name = "Destination live page reduced=\(reduced)"; pixels.lifetime = .keepAlways; add(pixels)
    }

    func testNewTabAddressEditorStaysAboveKeyboardWithoutANavigationHitShield() async throws {
        let profiles = MobileProfiles(), c = profiles.current, keyboard = PolishKeyboardRecorder()
        defer { c.session.shutdown(); profiles.continuity.shutdown() }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where:\.isKeyWindow)
        let root = UIHostingController(rootView:MobileRootView(controller:c,profiles:profiles).browserAppearance(c.appearance,followsPage:true).environment(\.scenePhase,.active))
        let window = UIWindow(windowScene:scene); window.rootViewController = root; window.makeKeyAndVisible()
        defer { window.endEditing(true); window.isHidden = true; previous?.makeKeyAndVisible() }
        c.newTab(animated:false)
        try await wait { self.focusedField(in:root.view) != nil }
        let field = try XCTUnwrap(focusedField(in:root.view))
        // A headless simulator may have a hardware keyboard and report a zero
        // height software keyboard. Supply a native test input view so this
        // regression always exercises an actual positive-height keyboard.
        let previousInputView = field.inputView
        defer { field.inputView = previousInputView; field.reloadInputViews() }
        field.inputView = UIInputView(frame:CGRect(x:0,y:0,width:window.bounds.width,height:240),inputViewStyle:.keyboard)
        field.reloadInputViews()
        try await wait { (keyboard.frame?.height ?? 0) >= 240 }
        try await Task.sleep(for:.milliseconds(350))
        let frame = try XCTUnwrap(keyboard.frame)
        let rect = field.convert(field.bounds,to:window), keyboardRect = window.convert(frame,from:nil)
        XCTAssertLessThanOrEqual(rect.maxY,keyboardRect.minY+1)
        XCTAssertGreaterThanOrEqual(rect.maxY,keyboardRect.minY-24,"field=\(rect), keyboard=\(keyboardRect), window=\(window.bounds), safe=\(window.safeAreaInsets)")
        XCTAssertGreaterThan(rect.minY,window.safeAreaInsets.top)
    }
    private func focusedField(in view:UIView) -> UITextField? {
        if let field = view as? UITextField, field.isFirstResponder { return field }
        return view.subviews.lazy.compactMap { self.focusedField(in:$0) }.first
    }

    func testProtectionWarmupCompletesBeforeFirstNavigationWithoutRecompiling() async throws {
        let c = MobileController(); defer { c.session.shutdown() }
        c.warmProtection()
        let blocker = c.session.adBlocker, used = Set(try blocker.usedLists())
        func prepared() -> [String] { blocker.compilationMeasurements.map(\.component) }
        XCTAssertFalse(used.isEmpty)
        try await wait { !blocker.isPreparing && used.isSubset(of: prepared()) }
        let started = ProcessInfo.processInfo.systemUptime
        try c.session.navigate("http://127.0.0.1:8768/two")
        try await wait { c.session.selectedTab?.title == "Second page" && c.session.selectedTab?.isLoading == false }
        // The lists of the other modes can still be on their way, in the background.
        XCTAssertEqual(prepared().filter(used.contains).sorted(), used.sorted(), "Each list the page uses was prepared once, before it")
        XCTAssertEqual(Set(prepared()).count, prepared().count)
        print("POLISH_PREWARM navigationMs=\((ProcessInfo.processInfo.systemUptime-started)*1000) recompilations=0")
    }

    func testRulePreparationYieldsUIActorWhileProtectingFirstNavigation() async throws {
        let start = ProcessInfo.processInfo.systemUptime
        let blocker = AdBlocker(cacheNamespace:"oriv.polish."+UUID().uuidString)
        let creation = ProcessInfo.processInfo.systemUptime-start
        var heartbeats = 0
        let heartbeat = Task { @MainActor in
            while !Task.isCancelled { heartbeats += 1; try? await Task.sleep(for:.milliseconds(10)) }
        }
        defer { heartbeat.cancel() }
        try await blocker.prepare()
        XCTAssertGreaterThan(heartbeats,1)
        print("POLISH_RULES initMs=\(creation*1000) prepareMs=\((ProcessInfo.processInfo.systemUptime-start)*1000) UIHeartbeats=\(heartbeats)")
        for measurement in blocker.compilationMeasurements { try await WKContentRuleListStore.default()!.removeContentRuleList(forIdentifier:measurement.identifier) }
    }

    private func discard(_ tab:BrowserTab) async -> Bool {
        await withCheckedContinuation { continuation in tab.discardBackgroundWebView { continuation.resume(returning:$0) } }
    }

    func testUnlaidOutLiveHostNeverScalesTheUnmorphedPageToZero() {
        let web = WKWebView(frame:CGRect(x:0,y:0,width:402,height:874))
        let host = MobileWebHost(webView:web)
        XCTAssertEqual(host.bounds.size,.zero)
        host.applyMorph(progress:0,card:CGRect(x:16,y:120,width:180,height:280),animated:false)
        XCTAssertEqual(web.transform,.identity,"Initial zero-sized SwiftUI layout must not collapse the live page")
        host.frame = CGRect(x:0,y:0,width:402,height:874); host.layoutIfNeeded()
        XCTAssertEqual(web.transform,.identity)
        XCTAssertEqual(web.bounds.size,host.bounds.size)
    }

    func testBaselineGridMorphKeepsFullViewportAndCancelsWithoutReparenting() async throws {
        let web = WKWebView(), host = MobileWebHost(webView:web)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow, root = UIViewController(), window = UIWindow(windowScene:scene)
        root.view = host; window.rootViewController = root; window.makeKeyAndVisible(); host.layoutIfNeeded()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        let parent = try XCTUnwrap(web.superview), viewport = web.bounds
        let card = CGRect(x:16,y:120,width:180,height:280)
        for progress:CGFloat in [0.2,0.5,0.9,1] {
            host.applyMorph(progress:progress,card:card,animated:false)
            XCTAssertTrue(web.superview === parent)
            XCTAssertEqual(web.bounds,viewport,"The baseline live morph must never give WebKit a card-sized viewport")
        }
        host.applyMorph(progress:0,card:card,animated:true)
        try await wait { !host.requestsHighRefresh }
        XCTAssertEqual(web.transform,.identity); XCTAssertTrue(web.superview === parent)
        XCTAssertTrue(window.hitTest(CGPoint(x:window.bounds.midX,y:window.bounds.midY),with:nil)?.isDescendant(of:web) == true)
        host.bounds.size.width -= 20; host.setNeedsLayout(); host.layoutIfNeeded()
        XCTAssertEqual(web.bounds.size,host.bounds.size)
    }

    func testLivePaintPreparationFailsWithinBoundWhenHostNeverAttaches() async throws {
        let host = MobileWebHost(webView:WKWebView())
        host.frame = CGRect(x:0,y:0,width:402,height:874); host.layoutIfNeeded()
        var results:[Bool] = []
        host.prepareTransition(UUID()) { _,success in results.append(success) }
        defer { host.prepareTransition(nil) }
        try await Task.sleep(for:.seconds(4))
        XCTAssertEqual(results,[false],"An unattached destination must fail within the preparation deadline")
    }

    func testLivePaintPreparationTimesOutOnceAndRejectsLateSnapshotCompletion() async throws {
        let web = PolishControlledSnapshotWebView(), host = MobileWebHost(webView:web)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive })
        let previous = scene.keyWindow, root = UIViewController(), window = UIWindow(windowScene:scene)
        root.view = host; window.rootViewController = root; window.makeKeyAndVisible(); window.layoutIfNeeded()
        defer { host.prepareTransition(nil); window.isHidden = true; previous?.makeKeyAndVisible() }
        var results:[Bool] = []
        host.prepareTransition(UUID()) { _,success in results.append(success) }
        try await wait { web.completions.count == 1 }
        try await Task.sleep(for:.seconds(4))
        XCTAssertEqual(results,[false],"A WebKit callback that never arrives must not hold the transition")
        web.completions[0](UIImage(systemName:"circle"),nil)
        XCTAssertEqual(results,[false],"Late paint must not expose a timed-out destination")
        host.prepareTransition(UUID()) { _,success in results.append(success) }
        try await wait { web.completions.count == 2 }
        host.prepareTransition(nil)
        web.completions[1](UIImage(systemName:"circle"),nil)
        XCTAssertEqual(results,[false],"Cancelled callbacks must remain stale")
    }

    func testClosingTabReleasesViewsWhileThumbnailCallbackIsPending() async throws {
        let presentation = MobileTabPresentation()
        var web:PolishControlledSnapshotWebView? = PolishControlledSnapshotWebView()
        var tab:BrowserTab? = BrowserTab(dataStore:.nonPersistent())
        tab!.createWebView = { [view = web!] _ in view }
        weak var weakTab = tab
        weak var weakWeb = web
        tab!.navigate(to:URL(string:"http://127.0.0.1:8768/two")!)
        let id = tab!.id
        presentation.capture(tab!)
        try await wait { web?.completions.count == 1 }
        tab!.close(); presentation.remove(id)
        tab = nil; web = nil
        try await wait(timeout:2) { weakTab == nil && weakWeb == nil }
    }

    func testExpiredThumbnailAllowsRetryAndRejectsItsLateImage() async throws {
        let presentation = MobileTabPresentation(), web = PolishControlledSnapshotWebView()
        let tab = BrowserTab(dataStore:.nonPersistent())
        defer { tab.close(); presentation.remove(tab.id) }
        tab.createWebView = { _ in web }
        tab.navigate(to:URL(string:"http://127.0.0.1:8768/two")!)
        try await wait { !tab.isLoading }
        presentation.capture(tab)
        XCTAssertEqual(web.completions.count,1)
        try await Task.sleep(for:.milliseconds(3200))
        presentation.capture(tab)
        XCTAssertEqual(web.completions.count,2,"A dropped snapshot reply cannot block future thumbnails")
        guard web.completions.count == 2 else { return }
        let image = UIGraphicsImageRenderer(size:CGSize(width:32,height:32)).image { context in
            UIColor.blue.setFill(); context.fill(CGRect(x:0,y:0,width:32,height:32))
        }
        web.completions[0](image,nil)
        XCTAssertNil(presentation.images[tab.id],"An expired capture cannot overwrite the current backing")
        web.completions[1](image,nil)
        XCTAssertNotNil(presentation.images[tab.id])
    }

    func testGridSettlementReleasesLiveHostOnFailedOrStalledSnapshotAndRejectsLateCompletion() async throws {
        let web = PolishControlledSnapshotWebView(), tab = BrowserTab(dataStore:.nonPersistent())
        defer { tab.close() }
        tab.createWebView = { _ in web }
        _ = tab.webView
        let presentation = MobileTabPresentation()
        presentation.begin(tab); presentation.settleInGrid(tab)
        try await wait { web.completions.count == 1 }
        web.completions[0](nil,URLError(.cannotLoadFromNetwork))
        try await wait { presentation.activeID == nil }
        presentation.begin(tab); presentation.settleInGrid(tab)
        try await wait { web.completions.count == 2 }
        try await Task.sleep(for:.seconds(3))
        XCTAssertNil(presentation.activeID,"A stalled thumbnail must leave an interactive resting grid")
        presentation.begin(tab)
        web.completions[1](UIImage(systemName:"circle"),nil)
        XCTAssertEqual(presentation.activeID,tab.id,"A late thumbnail cannot finish a newer interaction")
        XCTAssertNil(presentation.images[tab.id],"A stale thumbnail cannot replace the backing card")
        presentation.finish()
    }

    private func wait(timeout:TimeInterval = 15,context:() -> String = { "" },file:StaticString = #filePath,line:UInt = #line,_ condition:() -> Bool) async throws {
        let end = Date.now.addingTimeInterval(timeout)
        while !condition() && Date.now < end { try await Task.sleep(for:.milliseconds(20)) }
        let ready = condition()
        XCTAssertTrue(ready,context(),file:file,line:line)
        if !ready { throw PolishReadinessTimeout() }
    }
}

@MainActor private final class PolishFrameSampler: NSObject {
    private var link:CADisplayLink?
    private let sample:() -> Void
    init(_ sample:@escaping () -> Void) { self.sample = sample }
    func start() { let link = CADisplayLink(target:self,selector:#selector(tick)); self.link = link; link.add(to:.main,forMode:.common) }
    func stop() { link?.invalidate(); link = nil }
    @objc private func tick() { sample() }
}
private struct CGSizeKey: Hashable {
    let width:Double, height:Double
    init(_ size:CGSize) { width = size.width; height = size.height }
}
@MainActor private final class PolishPan: UIPanGestureRecognizer {
    var speed = CGPoint.zero
    override func velocity(in view:UIView?) -> CGPoint { speed }
}
@MainActor private final class PolishPinch: UIPinchGestureRecognizer {
    var phase:UIGestureRecognizer.State = .possible
    override var state:UIGestureRecognizer.State { get { phase } set { phase = newValue } }
}

@MainActor private final class PolishKeyboardRecorder:NSObject {
    var frame:CGRect?
    override init() {
        super.init()
        NotificationCenter.default.addObserver(self,selector:#selector(changed(_:)),name:UIResponder.keyboardWillChangeFrameNotification,object:nil)
    }
    @objc private func changed(_ notification:Notification) { frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect }
    deinit { NotificationCenter.default.removeObserver(self) }
}

@MainActor private final class PolishControlledSnapshotWebView: WKWebView {
    var completions:[@MainActor @Sendable (UIImage?,Error?) -> Void] = []
    override func takeSnapshot(with snapshotConfiguration:WKSnapshotConfiguration?,completionHandler:@escaping @MainActor @Sendable (UIImage?,Error?) -> Void) {
        completions.append(completionHandler)
    }
}

private struct PolishReadinessTimeout:Error {}
@MainActor private final class TopFillFrames:NSObject {
    let window:UIWindow, surface:UIView, from:ChromeColor, to:ChromeColor
    var endpoint:Double?
    var endpointForFrame:(() -> Double?)?
    var style:(() -> Bool)?
    var nativeColor:(() -> ChromeColor)?
    var maximumNativeError = 0.0
    var invalidMarkerFrames = 0
    private var markers:[UIView] = []
    private let markerY:CGFloat = 80
    var maximumStyleLag = 0
    private var styleLag = 0
    var rows:[[String:Any]] = []
    var maximumError = 0.0
    private var link:CADisplayLink?
    init(window:UIWindow,surface:UIView,from:ChromeColor,to:ChromeColor) {
        self.window = window; self.surface = surface; self.from = from; self.to = to
    }
    static func rgb(_ color:UIColor) -> ChromeColor {
        var r:CGFloat = 0,g:CGFloat = 0,b:CGFloat = 0,a:CGFloat = 0
        color.getRed(&r,green:&g,blue:&b,alpha:&a)
        return ChromeColor(r,g,b,alpha:a)
    }
    func installMarkers(source:UIView,destination:UIView) {
        for (surface,color) in [(source,UIColor.green),(destination,UIColor.red)] {
            let marker = UIView(frame:CGRect(x:0,y:markerY,width:surface.bounds.width,height:1))
            marker.backgroundColor = color; marker.isUserInteractionEnabled = false
            marker.accessibilityElementsHidden = true; surface.addSubview(marker); markers.append(marker)
        }
    }
    func prepareMarkers() async throws {
        let deadline = Date.now.addingTimeInterval(2)
        let probe = CADisplayLink(target:self,selector:#selector(frame(_:)))
        defer { probe.invalidate() }
        while Date.now < deadline {
            // drawHierarchy's first render may precede the newly added witness
            // even after a layer flush. Establish actual raster readiness while
            // both surfaces are resting, before sending any gesture movement.
            frame(probe)
            let ready = rows.last?["capturedProgress"] is Double
            rows.removeAll(); invalidMarkerFrames = 0; maximumError = 0
            maximumNativeError = 0; maximumStyleLag = 0; styleLag = 0
            if ready { return }
            try await Task.sleep(for:.milliseconds(16))
        }
        throw PolishReadinessTimeout()
    }
    func start() { let l = CADisplayLink(target:self,selector:#selector(frame(_:))); link = l; l.add(to:.main,forMode:.common) }
    func stop() { link?.invalidate(); link = nil; markers.forEach { $0.removeFromSuperview() }; markers.removeAll() }
    @objc private func frame(_ link:CADisplayLink) {
        func progress() -> Double {
            let x = surface.layer.presentation()?.affineTransform().tx ?? surface.transform.tx
            return endpointForFrame?() ?? endpoint ?? min(max(Double(abs(x)/max(1,window.bounds.width)),0),1)
        }
        let before = progress(), started = CACurrentMediaTime()
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        let image = UIGraphicsImageRenderer(size:markers.isEmpty ? CGSize(width:1,height:1) : CGSize(width:window.bounds.width,height:markerY+1),format:format).image { context in
            if markers.isEmpty { context.cgContext.translateBy(x:-8,y:-8) }
            window.drawHierarchy(in:window.bounds,afterScreenUpdates:false)
        }
        var bytes = [UInt8](repeating:0,count:4)
        let pixel = markers.isEmpty ? image.cgImage : image.cgImage?.cropping(to:CGRect(x:8,y:8,width:1,height:1))
        if let cg = pixel, let ctx = CGContext(data:&bytes,width:1,height:1,bitsPerComponent:8,bytesPerRow:4,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) {
            ctx.draw(cg,in:CGRect(x:0,y:0,width:1,height:1))
        }
        var capturedProgress:Double?
        if !markers.isEmpty, let stripe = image.cgImage?.cropping(to:CGRect(x:0,y:markerY,width:window.bounds.width,height:1)) {
            let width = stripe.width
            var pixels = [UInt8](repeating:0,count:width*4)
            if let ctx = CGContext(data:&pixels,width:width,height:1,bitsPerComponent:8,bytesPerRow:width*4,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) {
                ctx.draw(stripe,in:CGRect(x:0,y:0,width:width,height:1))
                var red = 0,green = 0
                for x in 0..<width {
                    let i = x*4
                    if pixels[i]>190 && pixels[i+1]<80 && pixels[i+2]<80 { red += 1 }
                    if pixels[i+1]>190 && pixels[i]<80 && pixels[i+2]<80 { green += 1 }
                }
                if red+green >= width-3 { capturedProgress = Double(red)/Double(red+green) }
            }
            if capturedProgress == nil { invalidMarkerFrames += 1 }
        }
        let actual = ChromeColor(Double(bytes[0])/255,Double(bytes[1])/255,Double(bytes[2])/255)
        // A synchronous pixel render spans an interval while Core Animation
        // advances. Bound its expected progress by geometry on both sides of
        // that call; independently compare native paint/geometry at one instant.
        let p = progress()
        let expected = ChromeColor(from.red+(to.red-from.red)*p,from.green+(to.green-from.green)*p,from.blue+(to.blue-from.blue)*p)
        let d = [to.red-from.red,to.green-from.green,to.blue-from.blue]
        let v = [actual.red-from.red,actual.green-from.green,actual.blue-from.blue]
        let length = d.reduce(0) { $0+$1*$1 }
        let projection = length>0 ? zip(d,v).reduce(0) { $0+$1.0*$1.1 }/length : p
        let pixelProgress = capturedProgress ?? min(max(projection,min(before,p)),max(before,p))
        let pixelExpected = MobileTopChrome.blend(from,to,pixelProgress)
        let error = actual.deltaE(pixelExpected); maximumError = max(maximumError,error)
        let native = nativeColor?() ?? actual
        let nativeError = native.deltaE(expected); maximumNativeError = max(maximumNativeError,nativeError)
        let dark = style?() ?? actual.whiteForeground
        // Display links report the preceding presentation frame. Allow the
        // single threshold-crossing frame, never an end-of-spring style change.
        if dark != actual.whiteForeground { styleLag += 1 } else { styleLag = 0 }
        maximumStyleLag = max(maximumStyleLag,styleLag)
        rows.append(["time":link.timestamp,"progress":p,"capturedProgress":capturedProgress as Any? ?? NSNull(),"progressBeforeRender":before,"renderMilliseconds":(CACurrentMediaTime()-started)*1000,"actual":[actual.red,actual.green,actual.blue],"expected":[pixelExpected.red,pixelExpected.green,pixelExpected.blue],"deltaE":error,"native":[native.red,native.green,native.blue],"nativeExpected":[expected.red,expected.green,expected.blue],"nativeDeltaE":nativeError,"whiteForeground":dark,"luminance":actual.luminance])
    }
}
@MainActor private final class PolishInvalidations { var count = 0 }

@MainActor private final class PolishHostingController<Content:View>:UIHostingController<Content> {
    private(set) var appeared = false
    override func viewDidAppear(_ animated:Bool) { super.viewDidAppear(animated); appeared = true }
}

@MainActor private final class PolishControlledMediaWebView:WKWebView {
    var mediaReplies:[@MainActor @Sendable (WKMediaPlaybackState) -> Void] = []
    override func requestMediaPlaybackState(completionHandler:@escaping @MainActor @Sendable (WKMediaPlaybackState) -> Void) {
        mediaReplies.append(completionHandler)
    }
}
