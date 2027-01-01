import SwiftUI
import XCTest
import BrowserCore
import BrowserEngine
import WebKit
@testable import OrivMobile

@MainActor final class MobileGestureIntegrationTests: XCTestCase {
    private func session() -> BrowserSession {
        BrowserSession(dataStore: .nonPersistent(), adBlocker: AdBlocker(defaults: nil), settings: BrowserSettings(defaults: nil))
    }
    func testChromeHysteresisKeepsTopJitterOutAndPreservesCachedBand() async throws {
        let s = session(); defer { s.shutdown() }
        let tab = try XCTUnwrap(s.selectedTab), web = tab.webView, chrome = PageChrome()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let controller = UIViewController(); controller.view = MobileWebHost(webView: web)
        let window = UIWindow(windowScene: scene); window.rootViewController = controller; window.makeKeyAndVisible()
        defer { chrome.observe(nil); window.isHidden = true; previous?.makeKeyAndVisible() }
        web.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
        // A page waits for the ad-blocking rules and its web process. On a Simulator that has just
        // started, either can take longer than every wait below, and neither is what this test checks.
        try await s.adBlocker.prepare()
        _ = try await web.evaluateJavaScript("document.readyState")
        web.loadHTMLString("<meta name='viewport' content='width=device-width'><style>body{margin:0;height:5000px;background:#6600cc}</style><p>Boundary fixture</p>", baseURL: URL(string: "https://fixture.invalid"))
        try await waitForFixtureCondition("the page loads", timeout: 5) { !web.isLoading && web.url != nil }
        chrome.observe(web)
        try await waitForFixtureCondition("the page's colour is measured", timeout: 5) {
            var blue: CGFloat = 0
            UIColor(chrome.color).getRed(nil, green: nil, blue: &blue, alpha: nil)
            return chrome.sampleCount > 0 && abs(blue - 0.8) < 0.002
        }
        let band = chrome.color
        var lastY = 0
        for y in [2,0,2,0,8,2,0] {
            let messages = chrome.scrollMessageCount
            _ = try await web.evaluateJavaScript("window.scrollTo(0, \(y))")
            // Crossing the 1-point line is reported, so the checks below follow the scroll, not precede it.
            if (y > 1) != (lastY > 1) {
                try await waitForFixtureCondition("Oriv hears about y=\(y)", timeout: 5) { chrome.scrollMessageCount > messages }
            }
            lastY = y
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertFalse(chrome.hasScrolled); XCTAssertEqual(chrome.color, band)
        }
        _ = try await web.evaluateJavaScript("window.scrollTo(0,30)")
        try await waitForFixtureCondition("a real scroll is followed", timeout: 5) { chrome.hasScrolled }
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertTrue(chrome.hasScrolled); XCTAssertTrue(chrome.showsContentUnderChrome)
        _ = try await web.evaluateJavaScript("window.scrollTo(0,2)")
        try await Task.sleep(for: .milliseconds(200)); XCTAssertTrue(chrome.hasScrolled)
        _ = try await web.evaluateJavaScript("window.scrollTo(0,0)")
        try await waitForFixtureCondition("the top is followed", timeout: 5) { !chrome.hasScrolled }
        try await Task.sleep(for: .milliseconds(250)); XCTAssertFalse(chrome.hasScrolled)
        XCTAssertEqual(chrome.color, band)
    }

    func testNativeRefreshEndsOnFinishFailureCancelAndShortPagesBounce() throws {
        let s = session(); defer { s.shutdown() }
        let tab = try XCTUnwrap(s.selectedTab), view = tab.webView
        let host = UIViewController(); host.view.addSubview(view); view.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene); window.frame = view.frame; window.rootViewController = host; window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        let refresh = try XCTUnwrap(view.scrollView.refreshControl)
        XCTAssertTrue(view.scrollView.alwaysBounceVertical)
        refresh.beginRefreshing(); XCTAssertTrue(refresh.isRefreshing); tab.webView(view, didFinish: nil); XCTAssertFalse(refresh.isRefreshing)
        refresh.beginRefreshing(); XCTAssertTrue(refresh.isRefreshing); tab.webView(view, didFailProvisionalNavigation: nil, withError: URLError(.notConnectedToInternet)); XCTAssertFalse(refresh.isRefreshing)
        refresh.beginRefreshing(); XCTAssertTrue(refresh.isRefreshing); tab.webView(view, didFail: nil, withError: URLError(.cancelled)); XCTAssertFalse(refresh.isRefreshing)
        refresh.beginRefreshing(); XCTAssertTrue(refresh.isRefreshing); tab.stop(); XCTAssertFalse(refresh.isRefreshing)
        XCTAssertTrue(view.configuration.ignoresViewportScaleLimits)
        XCTAssertTrue(view.allowsBackForwardNavigationGestures)
    }
    func testRefreshInsetsRemainStableDuringSwiftUIUpdates() throws {
        let s = session(); defer { s.shutdown() }
        let tab = try XCTUnwrap(s.selectedTab), view = tab.webView
        let host = MobileWebHost(webView: view)
        host.updateInsets(top: 62, bottom: 100)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let controller = UIViewController(); controller.view = host
        let window = UIWindow(windowScene: scene); window.rootViewController = controller; window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        view.scrollView.refreshControl?.beginRefreshing()
        view.scrollView.contentInset.top = 122
        host.updateInsets(top: 62, bottom: 100)
        XCTAssertEqual(view.scrollView.contentInset.top, 122)
        view.scrollView.refreshControl?.endRefreshing()
        host.updateInsets(top: 62, bottom: 100)
        XCTAssertEqual(view.scrollView.contentInset.top, 62)
    }
    func testImageTransferUsesWebKitAndReturnsOriginalPNGBytes() async throws {
        let s = session(); defer { s.shutdown() }
        let tab = try XCTUnwrap(s.selectedTab), transfer = MobileImageTransfer()
        let detach = try mountWebFixture(tab)
        defer { detach(); transfer.cancel() }
        var completion: Result<Data, Error>?
        transfer.run(url: URL(string: "http://127.0.0.1:8768/gesture-image.png")!, in: tab.webView) { completion = $0 }
        try await waitForFixtureCondition("the WebKit image download", timeout: 20) { completion != nil }
        let result = try XCTUnwrap(completion).get()
        XCTAssertEqual(Array(result.prefix(8)), [137,80,78,71,13,10,26,10])
        XCTAssertNotNil(UIImage(data: result))
        XCTAssertFalse(FileManager.default.fileExists(atPath: URL.temporaryDirectory.appendingPathComponent("OrivImage-\(transfer.id.uuidString)").path))
    }
    func testGridAccessibilityMoveActionChangesOrderWithinItsSection() throws {
        let profiles = MobileProfiles(), c = profiles.current
        defer { c.session.shutdown() }
        let first = try XCTUnwrap(c.session.selectedTab), second = c.session.addTab(select: false, load: false)
        let grid = MobileTabGridController(model: MobileTabGrid(controller: c, profiles: profiles, tabs: c.session.orderedTabs, largeText: false, reduceMotion: true, open: { _ in }, onPull: { _, _ in }))
        grid.loadViewIfNeeded()
        grid.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        grid.collectionView.frame = grid.view.bounds
        grid.collectionView.reloadData(); grid.collectionView.layoutIfNeeded()
        let cell = try XCTUnwrap(grid.collectionView.cellForItem(at: IndexPath(item: 0, section: 0)))
        let actions = try XCTUnwrap(cell.accessibilityCustomActions)
        XCTAssertTrue(Set(["Move Earlier", "Move Later", "Close Tab", "Duplicate Tab", "Copy Link", "Close Other Tabs"]).isSubset(of: Set(actions.map(\.name))))
        let later = try XCTUnwrap(actions.first { $0.name == "Move Later" })
        XCTAssertEqual(later.actionHandler?(later), true)
        XCTAssertEqual(c.session.orderedTabs.map(\.id), [second.id, first.id])
    }
    func testPrivateLinksStayInProfileAndCanMoveAsRegularOrPrivateTabs() throws {
        let savedProfiles = UserDefaults.standard.data(forKey: "OrivMobileProfiles")
        let savedSelection = UserDefaults.standard.string(forKey: "BrowserProfileID")
        let profiles = MobileProfiles()
        defer { profiles.openControllers.forEach { $0.shutdown() }; profiles.continuity.shutdown() }
        XCTAssertTrue(profiles.openExternalLinksPrivately)
        let url = URL(string: "http://127.0.0.1:8768/gestures")!
        let source = profiles.current
        let start = try XCTUnwrap(source.session.selectedTab)
        source.session.settings.privateTabIsolation.isEnabled = false
        profiles.route(url)
        XCTAssertTrue(profiles.current === source)
        let tab = try XCTUnwrap(source.session.selectedTab)
        XCTAssertEqual(tab.privateLink?.destination, BrowserProfile.personalID)
        XCTAssertTrue(tab.isPrivate)
        XCTAssertNil(start.url)
        let originalStore = tab.webView.configuration.websiteDataStore
        let manual = source.session.addTab(isPrivate: true, load: false)
        XCTAssertFalse(manual.webView.configuration.websiteDataStore === originalStore)
        profiles.route(url)
        let another = try XCTUnwrap(source.session.selectedTab)
        XCTAssertFalse(another.webView.configuration.websiteDataStore === originalStore)
        another.privateLink = nil
        XCTAssertNotNil(tab.privateLink)
        XCTAssertFalse(source.closeNeedsConfirmation([tab.id]))
        source.move(tab, to: .personal)
        XCTAssertFalse(source.session.tabs.contains { $0 === tab })
        let regular = try XCTUnwrap(source.session.selectedTab)
        XCTAssertFalse(regular.isPrivate)
        XCTAssertEqual(regular.url, url)
        XCTAssertFalse(regular.webView.configuration.websiteDataStore === originalStore)
        XCTAssertEqual(source.session.snapshot().tabs.map(\.id), [start.id, regular.id])
        let work = BrowserProfile(name: "Work")
        profiles.select(work); profiles.select(.personal)
        let choices = MobileMoveTabMenu(controller: source, profiles: profiles, tab: another).menu.children
        XCTAssertEqual(choices.prefix(2).map(\.title), [BrowserProfile.personal.name, work.name])
        let keep = try XCTUnwrap(choices.last as? UIMenu)
        XCTAssertEqual(keep.title, "Keep Private in…")
        XCTAssertEqual(keep.children.map(\.title), [work.name])
        let privateStore = another.webView.configuration.websiteDataStore
        source.move(another, to: work, keepPrivate: true)
        XCTAssertEqual(profiles.current.profileID, work.id)
        let moved = try XCTUnwrap(profiles.current.session.selectedTab)
        XCTAssertTrue(moved.isPrivate); XCTAssertEqual(moved.url, url)
        XCTAssertNil(moved.privateLink)
        XCTAssertFalse(moved.webView.configuration.websiteDataStore === privateStore)
        XCTAssertFalse(profiles.current.session.snapshot().tabs.contains { $0.id == moved.id })
        XCTAssertTrue(source.session.recentlyClosedTabs.isEmpty)
        XCTAssertEqual(UserDefaults.standard.data(forKey: "OrivMobileProfiles"), savedProfiles)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "BrowserProfileID"), savedSelection)
    }
    func testNativeFindSessionPrefillsAndEndsWhenTabChanges() async throws {
        let s = session(); defer { s.shutdown() }
        let tab = try XCTUnwrap(s.selectedTab)
        let webHost = MobileWebHost(webView: tab.webView)
        let host = UIViewController(); host.view = webHost; webHost.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
        tab.webView.frame = webHost.bounds
        var findVisible = false
        webHost.onFindVisibilityChange = { findVisible = $0 }
        let detach = try mountFixtureController(host)
        defer { detach() }
        tab.webView.loadHTMLString("<meta name='viewport' content='width=device-width'><title>Find Integration</title><p>Alpha alpha alphabet Alpha</p>", baseURL: URL(string: "https://example.test"))
        try await wait { tab.title == "Find Integration" && !tab.isLoading }
        XCTAssertTrue(tab.webView.isFindInteractionEnabled)
        let find = try XCTUnwrap(tab.webView.findInteraction)
        find.searchText = "Alpha"; tab.showFind()
        try await wait { find.isFindNavigatorVisible }
        webHost.refreshFindVisibility()
        try await wait { findVisible }
        XCTAssertEqual(find.searchText, "Alpha")
        XCTAssertNotNil(find.activeFindSession)
        s.addTab(load: false)
        XCTAssertFalse(tab.webView.isFindInteractionEnabled)
        XCTAssertNil(tab.webView.findInteraction)
        webHost.refreshFindVisibility()
        try await wait { !findVisible }
        s.selectTab(tab.id)
        XCTAssertTrue(tab.webView.isFindInteractionEnabled)
        XCTAssertFalse(try XCTUnwrap(tab.webView.findInteraction).isFindNavigatorVisible)
    }
    func testImageContextTrackingAndOwnedLinkMenuHasApprovedCommands() async throws {
        let controller = MobileController()
        defer { controller.session.shutdown() }
        let tab = try XCTUnwrap(controller.session.selectedTab)
        let delegate = try XCTUnwrap(tab.webView.uiDelegate as? MobileWebDelegate)
        let detach = try mountWebFixture(tab)
        defer { detach() }
        tab.webView.loadHTMLString("<img src='https://example.test/image.png'><a href='https://example.test/two'>Link</a>", baseURL: URL(string: "https://example.test"))
        try await wait { tab.hasLoaded && !tab.isLoading }
        let titles = delegate.linkActions(URL(string: "https://example.test/two")!, revision: tab.documentRevision).map(\.title)
        XCTAssertEqual(titles, ["Load Preview", "Open", "Open in New Tab", "Open in Background", "Open in Private Tab", "Open in Another Profile", "Download Linked File", "Copy Link", "Copy Original Link", "Share", "Open on Mac"])
        _ = try await tab.webView.callAsyncJavaScript("window.webkit.messageHandlers.orivContext.postMessage({image:'https://example.test/image.png'})", arguments: [:], in: nil, contentWorld: .world(name: "OrivContext"))
        try await wait { delegate.touchedImageURL != nil }
        XCTAssertEqual(delegate.touchedImageRevision, tab.documentRevision)
    }
    func testEditedSeveralPrivateAndBulkClosesAskAndRegularTabsAreRecoverable() async throws {
        let c = MobileController(); defer { c.session.shutdown() }
        let tab = try XCTUnwrap(c.session.selectedTab)
        let detach = try mountWebFixture(tab)
        defer { detach() }
        let draft = URL(string: "http://127.0.0.1:8768/quality")!
        try await waitForWebFixture(tab, at: draft) { tab.navigate(to: draft) }
        _ = try await tab.webView.callAsyncJavaScript("window.webkit.messageHandlers.editedField.postMessage(true)",arguments:[:],in:nil,contentWorld:.world(name:"OrivTabState"))
        try await wait { c.session.requiresCloseConfirmation(tab.id) }
        XCTAssertTrue(c.closeNeedsConfirmation([tab.id]), "Unsent text can't be reopened")
        XCTAssertTrue(c.closeNeedsConfirmation([tab.id],confirmAll:true))
        for confirm in [false,true] {
            c.close([tab.id])
            XCTAssertTrue(c.session.tabs.contains { $0.id == tab.id })
            let alert = try XCTUnwrap(c.closeConfirmation)
            XCTAssertEqual(alert.title,"Close a page with unsent text?")
            c.resolveTabClose(confirm:confirm); alert.dismiss(animated:false)
            XCTAssertEqual(c.session.tabs.contains { $0.id == tab.id },!confirm)
            try await wait { !(MobileWebDelegate.presenter is UIAlertController) }
        }
        XCTAssertFalse(c.session.tabs.contains { $0.id == tab.id })
        XCTAssertTrue(c.session.recentlyClosedTabs.contains { $0.id == tab.id })
        let closed = try XCTUnwrap(c.session.recentlyClosedTabs.first)
        c.session.reopenClosedTab(closed.id)
        XCTAssertEqual(c.session.selectedTab?.url,URL(string:"http://127.0.0.1:8768/quality"))
        let privateTab = c.session.addTab(url:URL(string:"https://example.test/private"),isPrivate:true,load:false)
        XCTAssertFalse(c.closeNeedsConfirmation([privateTab.id]), "One private tab closes like a regular one")
        XCTAssertTrue(c.closeNeedsConfirmation([privateTab.id],confirmAll:true))
        let secondPrivate = c.session.addTab(url:URL(string:"https://example.test/private-2"),isPrivate:true,load:false)
        XCTAssertTrue(c.closeNeedsConfirmation([privateTab.id,secondPrivate.id]))
        XCTAssertFalse(c.closeNeedsConfirmation([tab.id,privateTab.id]), "One of each reopens or is only one private tab")
        XCTAssertFalse(c.session.recentlyClosedTabs.contains { $0.id == privateTab.id })
    }
    func testSwipeVelocityThresholdAndPrivateSnapshotRemoval() async throws {
        XCTAssertTrue(MobileTabCell.swipeCommits(distance:-30,velocity:-1000,width:180))
        XCTAssertFalse(MobileTabCell.swipeCommits(distance:-30,velocity:-100,width:180))
        XCTAssertFalse(MobileTabCell.swipeCommits(distance:-5,velocity:-2000,width:180))
        XCTAssertTrue(MobileTabCell.swipeCommits(distance:-100,velocity:0,width:180))
        let c = MobileController(); defer { c.session.shutdown() }
        let tab = c.session.addTab(isPrivate:true,load:false)
        tab.navigate(to:URL(string:"http://127.0.0.1:8768/gestures")!)
        try await wait { tab.title == "Gesture Lab" && !tab.isLoading }
        c.tabPresentation.begin(tab); c.tabPresentation.cardFrames[tab.id] = CGRect(x:16,y:100,width:180,height:250)
        c.tabPresentation.capture(tab)
        c.tabPresentation.settleInGrid(tab)
        c.session.closeTab(tab.id)
        await Task.yield()
        XCTAssertFalse(tab.isInstantiated,"A queued thumbnail must not recreate a closed private web view")
        XCTAssertNil(c.tabPresentation.images[tab.id])
        XCTAssertNil(c.tabPresentation.activeID); XCTAssertNil(c.tabPresentation.cardFrames[tab.id])
    }
    func testNavigationPaintDoesNotWaitForTheSlowImageOnPhone() async throws {
        let c = MobileController(); defer { c.session.shutdown() }
        let tab = try XCTUnwrap(c.session.selectedTab), web = tab.webView, chrome = PageChrome()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where:\.isKeyWindow)
        let host = UIViewController(); host.view = MobileWebHost(webView:web)
        let window = UIWindow(windowScene:scene); window.rootViewController = host; window.makeKeyAndVisible()
        defer { chrome.observe(nil); window.isHidden = true; previous?.makeKeyAndVisible() }
        web.frame = CGRect(x:0,y:0,width:390,height:700)
        var firstPaintAnimated: Bool?
        PageChrome.diagnosticObserver = { current in
            if current === chrome, current.sampledTop != nil, firstPaintAnimated == nil { firstPaintAnimated = current.animatesColor }
        }
        defer { PageChrome.diagnosticObserver = nil }
        chrome.observe(web)
        tab.navigate(to:URL(string:"http://127.0.0.1:8768/chrome-paint")!)
        try await wait { chrome.sampledTop != nil }
        try await wait { chrome.hasPaintedContent }
        XCTAssertTrue(web.isLoading,"The page colour must arrive while the delayed image still loads")
        XCTAssertEqual(firstPaintAnimated,false,"Initial paint must not fade from the previous page")
        let rgb = UIColor(chrome.color)
        var red:CGFloat=0, green:CGFloat=0, blue:CGFloat=0, alpha:CGFloat=0
        rgb.getRed(&red,green:&green,blue:&blue,alpha:&alpha)
        XCTAssertEqual(red,99.0/255,accuracy:0.002); XCTAssertEqual(blue,221.0/255,accuracy:0.002)
    }

    func testPreviousDocumentPaintCannotReleaseANewNavigation() async throws {
        let c = MobileController(); defer { c.session.shutdown() }
        let tab = try XCTUnwrap(c.session.selectedTab), web = tab.webView, chrome = PageChrome()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where:\.isKeyWindow), window = UIWindow(windowScene:scene)
        let host = UIViewController(); host.view = MobileWebHost(webView:web)
        window.rootViewController = host; window.makeKeyAndVisible()
        defer { chrome.observe(nil); window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        chrome.observe(web)
        tab.navigate(to:URL(string:"http://127.0.0.1:8768/two")!)
        try await wait { chrome.hasPaintedContent && !web.isLoading }
        let origin = try await web.evaluateJavaScript("performance.timeOrigin")
        let oldDocument = try XCTUnwrap(origin as? Double)
        tab.navigate(to:URL(string:"http://127.0.0.1:8768/chrome-paint?firstByteDelay=1&delay=4")!)
        try await wait { !chrome.hasPaintedContent && web.isLoading }
        _ = try await web.callAsyncJavaScript("window.webkit.messageHandlers.chromeEdge.postMessage({painted:id}); return true;",
            arguments:["id":oldDocument],in:nil,in:.world(name:"OrivPageChrome"))
        XCTAssertFalse(chrome.hasPaintedContent,"A late signal from the previous page is not the committed document's paint")
        try await wait { chrome.hasPaintedContent }
        XCTAssertTrue(web.isLoading)
    }

    func testPrivateChromeKeepsPaintGatingWithoutEdgeOrScrollObservation() async throws {
        let c = MobileController(); defer { c.session.shutdown() }
        let tab = c.session.addTab(isPrivate:true,select:true,load:false)
        let web = tab.webView, chrome = PageChrome()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where:\.isKeyWindow)
        let host = UIViewController(); host.view = MobileWebHost(webView:web)
        let window = UIWindow(windowScene:scene); window.rootViewController = host; window.makeKeyAndVisible()
        defer { chrome.observe(nil); window.isHidden = true; previous?.makeKeyAndVisible() }
        web.frame = CGRect(x:0,y:0,width:390,height:700)
        chrome.observe(web,isPrivate:true)
        tab.navigate(to:URL(string:"http://127.0.0.1:8768/chrome-paint")!)
        try await wait { chrome.hasPaintedContent }
        XCTAssertTrue(web.isLoading,"Private paint gating must also release before a delayed image finishes")
        let scripts = web.configuration.userContentController.userScripts.map(\.source)
        XCTAssertTrue(scripts.contains(PageChrome.paintObserverScript))
        XCTAssertFalse(scripts.contains(PageChrome.observerScript))
        _ = try await web.evaluateJavaScript("document.body.style.background='red';window.dispatchEvent(new Event('scroll'))")
        try await Task.sleep(for:.milliseconds(400))
        XCTAssertEqual(chrome.edgeMessageCount,0)
        XCTAssertEqual(chrome.scrollMessageCount,0)
        XCTAssertEqual(chrome.luminance,0)
    }

    func testTransitionReparentingKeepsWebKitViewportAndRestoresItsHost() async throws {
        let c = MobileController(); defer { c.session.shutdown() }
        let tab = try XCTUnwrap(c.session.selectedTab), web = tab.webView
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where:\.isKeyWindow)
        let root = UIViewController(), window = UIWindow(windowScene:scene)
        window.rootViewController = root; window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        let host = MobileWebHost(webView:web); host.frame = CGRect(x:0,y:0,width:390,height:700)
        root.view.addSubview(host); host.layoutIfNeeded()
        tab.navigate(to:URL(string:"http://127.0.0.1:8768/gestures")!)
        try await wait { tab.title == "Gesture Lab" && !tab.isLoading }
        let viewport = try await web.evaluateJavaScript("[innerWidth,innerHeight]") as? [Double]
        let original = web.bounds
        let parent = web.superview
        let card = CGRect(x:16,y:130,width:180,height:250)
        for progress:CGFloat in [0.2,0.7,1,0.6,0] {
            host.applyMorph(progress:progress,card:card,animated:false)
            host.setNeedsLayout(); host.layoutIfNeeded()
            XCTAssertTrue(web.superview === parent,"The live layer must keep its host across both endpoints")
            XCTAssertEqual(web.bounds,original,"The transform must not resize WebKit's viewport")
            let current = try await web.evaluateJavaScript("[innerWidth,innerHeight]") as? [Double]
            XCTAssertEqual(current,viewport)
        }
        XCTAssertEqual(web.transform,.identity)

    }

    private func wait(file: StaticString = #filePath, line: UInt = #line, _ condition: @MainActor () -> Bool) async throws {
        try await waitForFixtureCondition("the UIKit WebView fixture", timeout: 10, file: file, line: line, condition)
    }
}

/// Drive recognizer callbacks without synthesizing system UI or touching user data.
@MainActor private final class CancelTestPan: UIPanGestureRecognizer {
    var phase: UIGestureRecognizer.State = .possible
    var delta = CGPoint.zero
    override var state: UIGestureRecognizer.State { get { phase } set { phase = newValue } }
    override func translation(in view: UIView?) -> CGPoint { delta }
    override func velocity(in view: UIView?) -> CGPoint { delta }
}
@MainActor private final class CancelTestPinch: UIPinchGestureRecognizer {
    var phase: UIGestureRecognizer.State = .possible
    override var state: UIGestureRecognizer.State { get { phase } set { phase = newValue } }
}
@MainActor private final class CancelTestHold: UILongPressGestureRecognizer {
    var phase: UIGestureRecognizer.State = .possible
    override var state: UIGestureRecognizer.State { get { phase } set { phase = newValue } }
}

extension MobileGestureIntegrationTests {
    private var interruptions: [Notification.Name?] { [nil, UIApplication.willResignActiveNotification,
        UIApplication.didEnterBackgroundNotification, UIScene.willDeactivateNotification, UIScene.didEnterBackgroundNotification] }

    func testCapsuleCancellationAndSceneInterruptionRestoreChromeWithoutCommitting() throws {
        for notice in interruptions {
            for delta in [CGSize(width: -180, height: 0), CGSize(width: 0, height: -220)] {
                let s = session(); defer { s.shutdown() }
                let source = try XCTUnwrap(s.selectedTabID)
                s.addTab(select: false, load: false)
                let ids = s.tabs.map(\.id), state = MobileChromeGestureState()
                state.capsule(.began, translation: delta, session: s)
                state.capsule(.changed, translation: delta, session: s)
                XCTAssertNotNil(state.source)
                XCTAssertTrue(state.translation != 0 || state.gridProgress > 0)
                if let notice { NotificationCenter.default.post(name: notice, object: nil) }
                else { state.capsule(.cancelled, translation: delta, session: s) }
                XCTAssertNil(state.source); XCTAssertNil(state.axis)
                XCTAssertEqual(state.translation, 0); XCTAssertEqual(state.gridProgress, 0)
                XCTAssertFalse(state.gridClosing)
                XCTAssertFalse(state.capsule(.ended, translation: delta, session: s))
                XCTAssertEqual(s.selectedTabID, source); XCTAssertEqual(s.tabs.map(\.id), ids)
                if notice != nil {
                    // A late callback while inactive cannot restart the gesture.
                    state.capsule(.changed, translation: delta, session: s)
                    XCTAssertNil(state.source)
                    NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
                }
                state.gridPresented = true; state.gridProgress = 0.4; state.gridClosing = true
                state.cancel()
                XCTAssertEqual(state.gridProgress, 1); XCTAssertFalse(state.gridClosing)
            }
        }
    }
    func testCardSwipeAndPinchCancellationNeverCloseOrOpen() {
        for notice in interruptions {
            for reduced in [false, true] {
                let cell = MobileTabCell(frame: CGRect(x: 0, y: 0, width: 180, height: 280))
                cell.reduceMotion = reduced
                var closes = 0, opens = 0
                cell.close = { closes += 1 }; cell.open = { opens += 1 }
                let pan = CancelTestPan(), pinch = CancelTestPinch()
                pan.delta = CGPoint(x: -140, y: 0); pinch.scale = 1.6
                pan.state = .began; cell.swipe(pan)
                pan.state = .changed; cell.swipe(pan)
                pinch.state = .began; cell.pinch(pinch)
                pinch.state = .changed; cell.pinch(pinch)
                XCTAssertTrue(cell.swiping); XCTAssertFalse(cell.pinching,"A second gesture must not steal an active card swipe")
                if let notice { NotificationCenter.default.post(name: notice, object: nil) }
                else {
                    pan.state = .cancelled; cell.swipe(pan)
                    pinch.state = .cancelled; cell.pinch(pinch)
                }
                XCTAssertFalse(cell.swiping); XCTAssertFalse(cell.pinching)
                // Complete any visual cancellation animation before reading the model layer.
                cell.contentView.layer.removeAllAnimations()
                XCTAssertEqual(cell.contentView.transform, .identity)
                XCTAssertEqual(cell.contentView.alpha, 1)
                pan.state = .ended; cell.swipe(pan)
                pinch.state = .ended; cell.pinch(pinch)
                XCTAssertEqual(closes, 0); XCTAssertEqual(opens, 0)
                NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
            }
        }
    }
    func testGridPullCancellationAndSceneInterruptionRestorePresentedGrid() throws {
        for notice in interruptions {
            let profiles = MobileProfiles(), c = profiles.current
            defer { c.session.shutdown(); profiles.continuity.shutdown() }
            let ids = c.session.tabs.map(\.id), selected = c.session.selectedTabID
            var progress: CGFloat = 1, dismissed = false
            let grid = MobileTabGridController(model: MobileTabGrid(controller: c, profiles: profiles, tabs: c.session.orderedTabs,
                largeText: false, reduceMotion: true, open: { _ in XCTFail("Cancelled grid must not open a tab") }, onPull: { amount, ended in
                    if ended { dismissed = amount > 0.25; progress = dismissed ? 0 : 1 }
                    else { progress = 1 - amount }
                }))
            grid.loadViewIfNeeded(); grid.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
            grid.collectionView.contentOffset.y = -grid.collectionView.adjustedContentInset.top
            let pan = CancelTestPan(); pan.delta = CGPoint(x: 0, y: 350)
            pan.state = .began; grid.panGrid(pan)
            pan.state = .changed; grid.panGrid(pan)
            XCTAssertTrue(grid.pulling); XCTAssertLessThan(progress, 1)
            if let notice { NotificationCenter.default.post(name: notice, object: nil) }
            else { pan.state = .cancelled; grid.panGrid(pan) }
            XCTAssertFalse(grid.pulling); XCTAssertFalse(grid.reordering)
            XCTAssertEqual(progress, 1); XCTAssertFalse(dismissed)
            pan.state = .ended; grid.panGrid(pan)
            XCTAssertFalse(dismissed); XCTAssertEqual(c.session.tabs.map(\.id), ids); XCTAssertEqual(c.session.selectedTabID, selected)
            NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        }
    }
    func testImageHoldCancellationAndSceneInterruptionClearContextWithoutNavigation() throws {
        for notice in interruptions {
            let c = MobileController(); defer { c.session.shutdown() }
            let tab = try XCTUnwrap(c.session.selectedTab), delegate = try XCTUnwrap(tab.webView.uiDelegate as? MobileWebDelegate)
            let ids = c.session.tabs.map(\.id), url = tab.url
            let hold = CancelTestHold(); tab.webView.addGestureRecognizer(hold)
            delegate.touchedImageURL = URL(string: "https://example.test/image.png")
            delegate.touchedImageRevision = tab.documentRevision
            hold.state = .began; delegate.imageHeld(hold)
            hold.state = .changed; delegate.imageHeld(hold)
            XCTAssertNotNil(delegate.imageMenuTarget)
            if let notice { NotificationCenter.default.post(name: notice, object: nil) }
            else { hold.state = .cancelled; delegate.imageHeld(hold) }
            XCTAssertNil(delegate.imageMenuTarget); XCTAssertNil(delegate.touchedImageURL)
            hold.state = .ended; delegate.imageHeld(hold)
            XCTAssertEqual(c.session.tabs.map(\.id), ids); XCTAssertEqual(tab.url, url)
            NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        }
    }
}

extension MobileGestureIntegrationTests {
    func testInactiveProfileSuppressesExternalPromptAndDownload() async throws {
        let profiles = MobileProfiles(forceEphemeral: true)
        let old = profiles.current
        let presenter = try XCTUnwrap(MobileWebDelegate.presenter)
        let tab = try XCTUnwrap(old.session.selectedTab)
        let view = tab.webView
        profiles.select(BrowserProfile(name: "Work"))
        XCTAssertFalse(old.session.isProfileActive)
        let downloadHandler = try XCTUnwrap(old.session.handleDownload)
        let request = URLRequest(url: URL(string: "http://127.0.0.1:8768/download")!)
        var delivered = false
        view.startDownload(using: request) { download in
            downloadHandler(download)
            XCTAssertNil(download.delegate)
            delivered = true
        }
        old.session.handleExternalURL?(URL(string: "oriv-fixture://open")!, tab)
        try await waitForFixtureCondition("inactive profile download delivered to the guard", timeout: 25) { delivered }
        XCTAssertTrue(old.downloads.entries.isEmpty)
        XCTAssertNil(presenter.presentedViewController)
        profiles.current.shutdown(); old.shutdown()
    }

    func testArchivingInactiveProfileRefusesUnfinishedWorkAndReleasesController() throws {
        let profiles = MobileProfiles(forceEphemeral: true)
        let work = BrowserProfile(name: "Work")
        profiles.select(work)
        let tab = try XCTUnwrap(profiles.current.session.selectedTab)
        _ = tab.webView
        weak var loaded = profiles.current
        profiles.select(.personal)
        let entry = MobileDownloads.Entry(id: UUID(), name: "Fixture", status: "Downloading")
        loaded?.downloads.entries.append(entry)
        XCTAssertThrowsError(try profiles.archive(work.id))
        XCTAssertNotNil(loaded)
        XCTAssertNil(profiles.profiles.first { $0.id == work.id }?.archivedAt)
        loaded?.downloads.entries.removeAll()
        try profiles.archive(work.id)
        XCTAssertNotNil(profiles.profiles.first { $0.id == work.id }?.archivedAt)
        XCTAssertNil(loaded)
        XCTAssertFalse(tab.isInstantiated)
        profiles.restore(work.id)
        profiles.select(try XCTUnwrap(profiles.profiles.first { $0.id == work.id }))
        XCTAssertEqual(profiles.current.profileID, work.id)
        profiles.current.shutdown()
    }

    func testSwitchTrimsInactiveProfileToSelectedPage() async throws {
        let profiles = MobileProfiles(forceEphemeral: true)
        let original = profiles.current
        defer { original.shutdown(); profiles.current.shutdown() }
        let url = URL(string: "http://127.0.0.1:8768/one")!
        for _ in 0..<3 {
            let tab = original.session.addTab(load: false)
            tab.navigate(to: url)
            try await waitForFixtureCondition("inactive-profile trim fixture page", timeout: 25) {
                tab.title == "Browser foundation" && !tab.isLoading
            }
        }
        let selected = original.session.selectedTabID
        XCTAssertEqual(original.session.tabs.filter(\.isInstantiated).count, 3)
        profiles.select(BrowserProfile(name: "Work"))
        try await waitForFixtureCondition("inactive profile safe pages discarded", timeout: 25) {
            original.session.tabs.filter(\.isInstantiated).map(\.id) == [selected].compactMap { $0 }
        }
    }

    /// A page that's busy just after the switch must still be released once it's idle.
    func testSwitchTrimsPagesThatWereBusyAtFirst() async throws {
        let profiles = MobileProfiles(forceEphemeral: true)
        let original = profiles.current
        defer { original.shutdown(); profiles.current.shutdown() }
        for _ in 0..<2 {
            let tab = original.session.addTab(load: false)
            tab.navigate(to: URL(string: "http://127.0.0.1:8768/one")!)
            try await waitForFixtureCondition("busy-page trim fixture page", timeout: 25) {
                tab.title == "Browser foundation" && !tab.isLoading
            }
        }
        let selected = original.session.selectedTabID
        let page = try XCTUnwrap(original.session.tabs.first { $0.isInstantiated && $0.id != selected })
        var busy = true, asked = 0
        page.hasActiveDownloads = { asked += 1; return busy }
        profiles.select(BrowserProfile(name: "Work"))
        try await waitForFixtureCondition("both early tries refused", timeout: 25) { asked >= 2 }
        XCTAssertTrue(page.isInstantiated)
        busy = false
        try await waitForFixtureCondition("page released by a later try", timeout: 25) { !page.isInstantiated }
        XCTAssertEqual(original.session.tabs.filter(\.isInstantiated).map(\.id), [selected])
    }

    func testPrivateLinkUsesProfilePreferencesAndCanDeleteInactiveProfile() async throws {
        let profiles = MobileProfiles(forceEphemeral: true)
        let personal = profiles.current
        let work = BrowserProfile(name: "Work")
        profiles.select(work)
        let source = profiles.current
        source.session.settings.searchEngine = .brave
        source.session.adBlocker.setMode(.off)
        source.session.settings.privacy.setEnabled(false, .linkCleaning)
        source.appearance = .light
        profiles.route(URL(string: "http://127.0.0.1:8768/one")!)
        let context = profiles.current
        defer { personal.shutdown(); profiles.continuity.shutdown() }
        XCTAssertTrue(context === source)
        XCTAssertEqual(context.profileID, work.id)
        XCTAssertEqual(context.session.selectedTab?.privateLink?.destination, work.id)
        XCTAssertEqual(context.session.settings.searchEngine, .brave)
        XCTAssertEqual(context.session.adBlocker.mode, .off)
        XCTAssertFalse(context.session.settings.privacy.isEnabled(.linkCleaning))
        XCTAssertEqual(context.appearance, .light)
        XCTAssertFalse(context.session.selectedTab!.webView.configuration.websiteDataStore.isPersistent)
        profiles.select(.personal)
        try await profiles.delete(work)
        XCTAssertFalse(profiles.profiles.contains { $0.id == work.id })
        XCTAssertTrue(profiles.continuity.state.isProfileDeleted(work.id))
        do { try await profiles.delete(.personal); XCTFail("Deleted Personal") }
        catch ProfileError.protectedProfile {}
    }

    func testDeleteProfileConfirmationCapture() throws {
        let renderer = ImageRenderer(content: DeleteProfileConfirmation(profile: BrowserProfile(name: "Work"), confirm: {})
            .background(Color(uiColor: .systemBackground)).environment(\.colorScheme, .light))
        renderer.proposedSize = ProposedViewSize(width: 390, height: nil)
        renderer.scale = 3
        let image = try XCTUnwrap(renderer.uiImage)
        let attachment = XCTAttachment(image: image)
        attachment.name = "iphone-delete-profile-confirmation"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

extension MobileGestureIntegrationTests {
    func testStaleProfileMoveKeepsPrivateSource() async throws {
        let profiles = MobileProfiles(forceEphemeral: true)
        defer { profiles.openControllers.forEach { $0.shutdown() }; profiles.continuity.shutdown() }
        let destination = BrowserProfile(name: "Other")
        profiles.select(destination)
        profiles.select(.personal)
        let controller = profiles.current
        let tab = controller.session.addTab(url: URL(string: "https://example.test"), isPrivate: true, load: false)
        try await profiles.delete(destination)
        controller.move(tab, to: destination)
        XCTAssertTrue(controller.session.selectedTab === tab)
        XCTAssertTrue(controller.session.tabs.contains { $0 === tab })
    }

    func testDamagedProfileListSurvivesSelectionAndEditing() throws {
        let suite = UUID().uuidString, defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let broken = Data("[{".utf8)
        let id = UUID()
        let legacy = try JSONSerialization.data(withJSONObject: [["id": id.uuidString, "name": "Earlier"]])
        defaults.set(legacy, forKey: "OrivMobileLibraries")
        defaults.set(broken, forKey: "OrivMobileProfiles")
        let profiles = MobileProfiles(forceEphemeral: true, registryDefaults: defaults)
        defer { profiles.current.shutdown(); profiles.continuity.shutdown() }
        profiles.select(.personal)
        XCTAssertThrowsError(try profiles.saveName("Other", for: nil))
        XCTAssertEqual(defaults.data(forKey: "OrivMobileProfiles"), broken)
        XCTAssertEqual(defaults.data(forKey: "OrivMobileLibraries"), legacy)

        defaults.removeObject(forKey: "OrivMobileProfiles")
        let migrated = MobileProfiles(forceEphemeral: true, registryDefaults: defaults)
        defer { migrated.current.shutdown(); migrated.continuity.shutdown() }
        XCTAssertTrue(migrated.profiles.contains { $0.id == id && $0.name == "Earlier" })
        try migrated.saveName("Renamed", for: id)
        let data = try XCTUnwrap(defaults.data(forKey: "OrivMobileProfiles"))
        XCTAssertTrue(try JSONDecoder().decode([BrowserProfile].self, from: data).contains { $0.id == id && $0.name == "Renamed" })
        XCTAssertNil(defaults.data(forKey: "OrivMobileLibraries"))
    }
}

@MainActor private final class DialogFrame: NSObject, WKScriptMessageHandler {
    var frame: WKFrameInfo?
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        frame = message.frameInfo
    }
}

extension MobileGestureIntegrationTests {
    func testWebsiteDialogResolvesOnceOnCloseAndDeclinesBehindSheet() async throws {
        let controller = MobileController(forceEphemeral: true)
        defer { controller.shutdown() }
        let tab = try XCTUnwrap(controller.session.selectedTab)
        let web = tab.webView, adapter = try XCTUnwrap(web.uiDelegate as? MobileWebDelegate)
        let detach = try mountWebFixture(tab)
        defer { detach() }
        let probe = DialogFrame()
        defer { web.configuration.userContentController.removeScriptMessageHandler(forName: "dialogFrame") }
        web.configuration.userContentController.add(probe, name: "dialogFrame")
        // Use the initial document so the dialog does not depend on a navigation or content rule compilation.
        _ = try await web.callAsyncJavaScript("window.webkit.messageHandlers.dialogFrame.postMessage(1)",
                                              arguments: [:], in: nil, contentWorld: .page)
        try await wait { probe.frame != nil }
        let frame = try XCTUnwrap(probe.frame)
        let presenter = try XCTUnwrap(MobileWebDelegate.presenter)
        defer { presenter.dismiss(animated: false) }
        controller.sheet = .settings
        var replies: [Bool] = []
        adapter.webView(web, runJavaScriptConfirmPanelWithMessage: "Continue?", initiatedByFrame: frame) { replies.append($0) }
        XCTAssertEqual(replies, [false])
        XCTAssertNil(presenter.presentedViewController)
        controller.sheet = nil
        // A menu that is still closing delays the dialog instead of refusing it.
        let menu = UIViewController()
        presenter.present(menu, animated: false)
        try await wait { presenter.presentedViewController === menu && !menu.isBeingPresented }
        adapter.webView(web, runJavaScriptConfirmPanelWithMessage: "Continue?", initiatedByFrame: frame) { replies.append($0) }
        XCTAssertEqual(replies, [false])
        menu.dismiss(animated: true)
        try await wait { presenter.presentedViewController is UIAlertController }
        XCTAssertEqual(replies, [false])
        adapter.cancelDialog()
        XCTAssertEqual(replies, [false, false])
        try await wait { presenter.presentedViewController == nil }
        adapter.webView(web, runJavaScriptConfirmPanelWithMessage: "Continue?", initiatedByFrame: frame) { replies.append($0) }
        try await wait { presenter.presentedViewController is UIAlertController }
        XCTAssertEqual(replies, [false, false])
        var prompts = 0
        adapter.webView(web, runJavaScriptTextInputPanelWithPrompt: "Name", defaultText: nil, initiatedByFrame: frame) {
            XCTAssertNil($0); prompts += 1
        }
        XCTAssertEqual(prompts, 1)
        controller.session.closeTab(tab.id)
        adapter.invalidate()
        XCTAssertEqual(replies, [false, false, false])
        try await wait { presenter.presentedViewController == nil }
    }

    func testSwipeStopsWhenDestinationClosesAndMorphStopsOnProfileExit() throws {
        let controller = MobileController(forceEphemeral: true)
        defer { controller.shutdown() }
        let source = try XCTUnwrap(controller.session.selectedTabID)
        let target = controller.session.addTab(select: false, load: false)
        let swipe = controller.tabSwipe
        swipe.begin(source: source, destination: target.id, direction: 1, image: nil, reduceMotion: false)
        let token = try XCTUnwrap(swipe.preparation)
        controller.session.closeTab(target.id)
        swipe.prepared(token, success: true)
        XCTAssertFalse(swipe.isActive)
        XCTAssertFalse(swipe.isPrepared)
        let morph = controller.gridMorph
        morph.animate(from: 0, to: 1, reduceMotion: false, tabID: source, update: { _ in }, completion: { XCTFail("Cancelled") })
        controller.background(leavingProfile: true)
        XCTAssertFalse(morph.isAnimating)
        XCTAssertNil(morph.tabID)
    }
}
