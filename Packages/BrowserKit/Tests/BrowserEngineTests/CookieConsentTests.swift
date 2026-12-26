#if os(macOS)
import Foundation
import WebKit
import XCTest
@testable import BrowserEngine

@MainActor final class CookieConsentTests: XCTestCase {
    func testPreparedFallbackRulesMatchReferenceAndPrecompileRegexes() async throws {
        let resource = try XCTUnwrap(
            try BundledPrivacyRules.resources().first(where: { $0.key == "cookies-cosmetics-0" })
        )
        let json = try resource.read()
        let rawRules = try JSONDecoder().decode([CookieConsent.CosmeticRule].self, from: Data(json.utf8))
        let prepared = await CookieConsent.preparedFallbackRules()
        XCTAssertEqual(prepared.ruleCount, rawRules.count)
        XCTAssertGreaterThan(prepared.compiledRegexCount, 500)

        func referenceSelectors(top: URL, host: String) -> [String] {
            rawRules.compactMap { rule in
                for (condition, filter) in rule.trigger {
                    guard case .patterns(let patterns) = filter else { continue }
                    switch condition {
                    case "if-domain", "unless-domain":
                        let matches = patterns.contains { pattern in
                            guard pattern.hasPrefix("*") else { return pattern == host }
                            let domain = pattern.dropFirst()
                            return host == domain || host.hasSuffix("." + domain)
                        }
                        if matches != (condition == "if-domain") { return nil }
                    case "if-top-url", "unless-top-url":
                        let matches = patterns.contains {
                            top.absoluteString.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil
                        }
                        if matches != (condition == "if-top-url") { return nil }
                    default:
                        return nil
                    }
                }
                return rule.action.selector
            }
        }

        // Include generic hosts, domain-specific hosts, subdomains, and regex-matched top URLs.
        let sampleURLs = [
            "https://example.test/page",
            "http://127.0.0.1:8768/fixture",
            "https://www.bbc.co.uk/news",
            "https://www.zakzak.co.jp/article/1",
            "https://sub.nutmeg.com/invest",
            "https://www.spiegel.de/politik",
            "https://github.com/orivdev"
        ].compactMap(URL.init(string:))

        var referenceTotal: Duration = .zero
        var preparedTotal: Duration = .zero
        for url in sampleURLs {
            let host = try XCTUnwrap(AdBlocker.host(for: url))
            let t0 = ContinuousClock.now
            let expected = referenceSelectors(top: url, host: host)
            referenceTotal += ContinuousClock.now - t0

            let t1 = ContinuousClock.now
            let actual = prepared.selectors(for: url, host: host)
            preparedTotal += ContinuousClock.now - t1

            XCTAssertEqual(actual, expected, "Mismatch for \(url.absoluteString)")
        }
        let refMs = Double(referenceTotal / .microseconds(1)) / 1000.0
        let prepMs = Double(preparedTotal / .microseconds(1)) / 1000.0
        print("COOKIE_FALLBACK_MATCH_INDICATIVE urls=\(sampleURLs.count) reference_ms=\(refMs) prepared_ms=\(prepMs)")
        XCTAssertLessThan(prepMs, refMs, "Precompiled indexed matching should be faster than per-call regex compilation")
    }

    func testUpdateInstallsTinyProbeScriptsNotFullAutoconsentPayload() {
        let controller = WKUserContentController()
        let start = ContinuousClock.now
        CookieConsent.update(controller, enabled: true)
        let elapsed = ContinuousClock.now - start

        XCTAssertEqual(controller.userScripts.count, 2)
        let totalBytes = controller.userScripts.reduce(0) { $0 + $1.source.utf8.count }
        print("COOKIE_PROBE_SCRIPT_INDICATIVE total_bytes=\(totalBytes) update_ms=\(Double(elapsed / .microseconds(1)) / 1000.0)")
        XCTAssertLessThan(totalBytes, 2_000, "Injected probe scripts should be tiny instead of embedding the 712 KB bundle")
    }

    func testProbeIndexMatchesSiteSpecificRulesAndDetectsCMPsInWebView() async throws {
        let preparedBundle = await CookieConsent.preparedBundle()
        let bundle = try XCTUnwrap(preparedBundle)
        let probe = bundle.probe
        XCTAssertGreaterThan(bundle.source.utf8.count, 500_000)
        XCTAssertGreaterThan(probe.genericSelectorGroups.count, 5)

        // Site-specific URL matching.
        XCTAssertTrue(probe.matchesSpecificURL(URL(string: "https://www.telekom.hu/")!, host: "www.telekom.hu"))
        XCTAssertTrue(probe.matchesSpecificURL(URL(string: "https://www.reddit.com/r/swift")!, host: "www.reddit.com"))
        XCTAssertTrue(probe.matchesSpecificURL(URL(string: "https://www.bbc.co.uk/news")!, host: "www.bbc.co.uk"))
        XCTAssertTrue(probe.matchesSpecificURL(URL(string: "https://ccpa-notice.sp-prod.net/?message_id=42")!, host: "ccpa-notice.sp-prod.net"))
        XCTAssertFalse(probe.matchesSpecificURL(URL(string: "https://example.test/")!, host: "example.test"))
        XCTAssertFalse(probe.matchesSpecificURL(URL(string: "http://127.0.0.1:8768/local")!, host: "127.0.0.1"))

        // Verify the DOM probe script returns false on a clean page and true when a CMP element exists.
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: config)

        let navDelegate = LoadWaiter()
        webView.navigationDelegate = navDelegate

        // Clean page -> probe must return false.
        webView.loadHTMLString("<!doctype html><html><body><main><h1>Hello world</h1></main></body></html>", baseURL: URL(string: "https://example.test/"))
        try await navDelegate.waitForFinish()
        let cleanDetected = try await webView.callAsyncJavaScript(
            CookieConsent.domProbeScript,
            arguments: ["groups": probe.genericSelectorGroups],
            in: nil,
            contentWorld: CookieConsent.world
        ) as? Bool
        XCTAssertEqual(cleanDetected, false, "Clean page must not trigger full Autoconsent injection")

        // Page with OneTrust banner -> probe must detect immediately.
        webView.loadHTMLString("<!doctype html><html><body><div id='onetrust-banner-sdk'><button id='onetrust-reject-all-handler'>Reject</button></div></body></html>", baseURL: URL(string: "https://example.test/"))
        try await navDelegate.waitForFinish()
        let oneTrustDetected = try await webView.callAsyncJavaScript(
            CookieConsent.domProbeScript,
            arguments: ["groups": probe.genericSelectorGroups],
            in: nil,
            contentWorld: CookieConsent.world
        ) as? Bool
        XCTAssertEqual(oneTrustDetected, true, "OneTrust banner must be detected by the probe")

        // Page with Cookiebot script hint -> probe must detect immediately.
        webView.loadHTMLString("<!doctype html><html><head><script id='Cookiebot' type='text/plain'></script></head><body><p>Site</p></body></html>", baseURL: URL(string: "https://example.test/"))
        try await navDelegate.waitForFinish()
        let cookiebotDetected = try await webView.callAsyncJavaScript(
            CookieConsent.domProbeScript,
            arguments: ["groups": probe.genericSelectorGroups],
            in: nil,
            contentWorld: CookieConsent.world
        ) as? Bool
        XCTAssertEqual(cookiebotDetected, true, "Cookiebot script hint must be detected by the probe")

        // Verify every selector group parses cleanly in WebKit with zero SyntaxErrors.
        let groupFailures = try await webView.callAsyncJavaScript("""
            let failedGroups = 0;
            for (const group of groups) {
                try { document.querySelector(group.join(',')); }
                catch { failedGroups += 1; }
            }
            return failedGroups;
            """, arguments: ["groups": probe.genericSelectorGroups], in: nil, contentWorld: CookieConsent.world) as? Int
        XCTAssertEqual(groupFailures, 0, "Every grouped probe selector list must parse cleanly in WebKit")
    }

    /// Matching runs away from the main thread, so it must give the same answer there.
    func testMatchingAwayFromTheMainThreadGivesTheSameRules() async throws {
        let rules = await CookieConsent.preparedFallbackRules()
        for address in ["https://example.test/page", "https://www.bbc.co.uk/news", "https://www.zakzak.co.jp/article/1",
                        "https://sub.nutmeg.com/invest", "https://www.spiegel.de/politik"] {
            let url = try XCTUnwrap(URL(string: address)), host = try XCTUnwrap(AdBlocker.host(for: url))
            let here = rules.selectors(for: url, host: host)
            let elsewhere = await withTaskGroup(of: [String].self) { group in
                for _ in 0..<4 { group.addTask { rules.selectors(for: url, host: host) } }
                var results: [[String]] = []
                for await result in group { results.append(result) }
                return results
            }
            XCTAssertFalse(here.isEmpty, address)
            XCTAssertEqual(elsewhere, Array(repeating: here, count: 4), address)
        }
    }

    /// Hiding a banner needs only the stylesheet. Whether anything was hidden matters to the privacy popover alone.
    func testHidingABannerDoesNotSearchThePageForEveryRule() async throws {
        let settings = BrowserSettings()
        settings.privacy.setEnabled(true, .cookieBanners)
        settings.privacy.setCookieBannerMode(.reject)
        let rules = await CookieConsent.preparedFallbackRules()
        let url = try XCTUnwrap(URL(string: "https://clean.example.test/"))
        let simple = try XCTUnwrap(rules.selectors(for: url, host: "clean.example.test").flatMap { $0.split(separator: ",") }
            .last { $0.wholeMatch(of: /#[A-Za-z][A-Za-z0-9_-]*/) != nil })
        for (hasBanner, label) in [(true, "Hidden only"), (false, nil as String?)] {
            let tab = BrowserTab(dataStore: .nonPersistent(), adBlocker: nil, settings: settings)
            defer { tab.close() }
            let webView = tab.webView, controller = webView.configuration.userContentController
            // Counts the searches in the script's own world.
            controller.addUserScript(WKUserScript(source: """
                window.orivSearches = 0;
                const search = Document.prototype.querySelector;
                Document.prototype.querySelector = function(...args) { ++window.orivSearches; return search.apply(this, args); };
                """, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: CookieConsent.world))
            CookieConsent.update(controller, enabled: true)
            webView.loadHTMLString("<!doctype html><body><main>Page</main>\(hasBanner ? "<div id='\(simple.dropFirst())'>Cookies?</div>" : "")</body>", baseURL: url)
            func number(_ script: String) async -> Int {
                (try? await webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: CookieConsent.world)) as? Int ?? 0
            }
            let clock = ContinuousClock(), deadline = clock.now + .seconds(10)
            while await number("return document.adoptedStyleSheets.length") == 0, clock.now < deadline {
                try await Task.sleep(for: .milliseconds(25))
            }
            let hidden = await number("return document.adoptedStyleSheets[0]?.cssRules.length ?? 0")
            XCTAssertGreaterThan(hidden, 400)
            if hasBanner {
                let display = try await webView.callAsyncJavaScript("return getComputedStyle(document.getElementById(id)).display",
                    arguments: ["id": String(simple.dropFirst())], in: nil, contentWorld: CookieConsent.world) as? String
                XCTAssertEqual(display, "none")
            }
            let groups = await CookieConsent.preparedBundle()?.probe.genericSelectorGroups.count ?? 0
            let searches = await number("return window.orivSearches")
            print("COOKIE_BANNER_SEARCHES \(searches) probeGroups=\(groups) rules=\(hidden) banner=\(hasBanner)")
            // Two passes of the probe for known platforms, and the scroll restoration's two.
            XCTAssertLessThanOrEqual(searches, groups * 2 + 10)
            await tab.checkCookieBanner()
            XCTAssertEqual(tab.cookieBannerResult, label)
        }
    }

    /// A page's request to hide its banner can be answered after another page has taken its place.
    func testHidingRulesReachOnlyThePageThatAskedForThem() async throws {
        let settings = BrowserSettings()
        settings.privacy.setEnabled(true, .cookieBanners)
        settings.privacy.setCookieBannerMode(.reject)
        let tab = BrowserTab(dataStore: .nonPersistent(), adBlocker: nil, settings: settings)
        defer { tab.close() }
        let webView = tab.webView
        CookieConsent.update(webView.configuration.userContentController, enabled: true)
        webView.loadHTMLString("<!doctype html><body><main>Page</main></body>", baseURL: URL(string: "https://clean.example.test/"))
        func sheets() async -> Int {
            (try? await webView.callAsyncJavaScript("return document.adoptedStyleSheets.length", arguments: [:],
                                                    in: nil, contentWorld: CookieConsent.world)) as? Int ?? 0
        }
        let clock = ContinuousClock(), deadline = clock.now + .seconds(10)
        while await sheets() == 0, clock.now < deadline { try await Task.sleep(for: .milliseconds(25)) }
        let own = await sheets()
        XCTAssertEqual(own, 1, "the page's own request")
        for (message, expected) in [("{type: 'hide', doc: 'earlier-page'}", 1), ("{type: 'hide'}", 1), ("{type: 'hide', doc: ''}", 1),
                                    ("{type: 'hide', doc: window.__orivConsentDoc}", 2)] {
            // The reply comes once the request has been dealt with.
            _ = try await webView.callAsyncJavaScript("return await webkit.messageHandlers.orivConsent.postMessage(\(message))",
                                                      arguments: [:], in: nil, contentWorld: CookieConsent.world)
            let now = await sheets()
            XCTAssertEqual(now, expected, message)
        }
    }

    /// A first-party ConsentManager or an inlined Cookiebot has no DOM hint before its banner
    /// renders; the page-global check still finds it.
    func testPageGlobalsProbeFindsCookiebotAndConsentManagerWithoutDOMHints() async throws {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: config)
        let waiter = LoadWaiter()
        webView.navigationDelegate = waiter
        for (html, expected) in [("<p>Site</p>", false),
                                 ("<script>window.__cmp = function() {};</script><p>Site</p>", true),
                                 ("<script>window.Cookiebot = { consent: {} };</script><p>Site</p>", true)] {
            webView.loadHTMLString("<!doctype html><html><body>\(html)</body></html>", baseURL: URL(string: "https://example.test/"))
            try await waiter.waitForFinish()
            let found = try await webView.callAsyncJavaScript(CookieConsent.pageGlobalsProbe, arguments: [:], in: nil,
                                                              contentWorld: .page) as? Bool
            XCTAssertEqual(found, expected, html)
        }
    }

    /// Patterns whose host part continues after the first domain (alternations, optional
    /// TLD groups) must stay reachable; these five were indexed under a truncated domain.
    func testSiteSpecificPatternsWithWideHostsStayReachable() async throws {
        let preparedBundle = await CookieConsent.preparedBundle()
        let probe = try XCTUnwrap(preparedBundle).probe
        for address in ["https://music.amazon.com/", "https://music.amazon.co.uk/", "https://pay.amazon.com/",
                        "https://orders.bestsecret.com/", "https://www.galaxus.fr/", "https://www.net-a-porter.com/"] {
            let url = try XCTUnwrap(URL(string: address))
            XCTAssertTrue(probe.matchesSpecificURL(url, host: try XCTUnwrap(url.host)), address)
        }
        XCTAssertTrue(CookieConsent.ProbeIndex.domainEndsPattern(""))
        XCTAssertTrue(CookieConsent.ProbeIndex.domainEndsPattern("/path"))
        XCTAssertFalse(CookieConsent.ProbeIndex.domainEndsPattern("\\.(com|co\\.uk)/"))
        XCTAssertFalse(CookieConsent.ProbeIndex.domainEndsPattern("(?:\\.de)?/"))
    }

    func testProbeSkipsFullScriptOnCleanPageAndInjectsOnCMPPage() async throws {
        let settings = BrowserSettings()
        settings.privacy.setEnabled(true, .cookieBanners)
        settings.privacy.setCookieBannerMode(.reject)
        // Use adBlocker: nil so loadHTMLString's synthetic about:blank policy check
        // does not clear manually installed consent scripts.
        let tab = BrowserTab(dataStore: .nonPersistent(), adBlocker: nil, settings: settings)
        defer { tab.close() }
        let webView = tab.webView
        CookieConsent.update(webView.configuration.userContentController, enabled: true)

        // 1. Clean page: probe runs, does NOT inject the 712 KB Autoconsent script.
        webView.loadHTMLString(
            "<!doctype html><html><body><main><h1>Clean page</h1></main></body></html>",
            baseURL: URL(string: "https://clean.example.test/")
        )
        for _ in 0..<40 where webView.isLoading || webView.url == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        try await Task.sleep(for: .milliseconds(650))
        let startedOnClean = try await webView.callAsyncJavaScript(
            "return Boolean(globalThis.orivConsentStarted);",
            arguments: [:], in: nil, contentWorld: CookieConsent.world
        ) as? Bool
        XCTAssertEqual(startedOnClean, false, "Clean page must not inject the full Autoconsent bundle")

        // 2. CMP page: probe detects OneTrust and injects full Autoconsent on demand.
        webView.loadHTMLString(
            "<!doctype html><html><body><div id='onetrust-banner-sdk'><button id='onetrust-reject-all-handler'>Reject All</button></div></body></html>",
            baseURL: URL(string: "https://cmp.example.test/")
        )
        var startedOnCMP = false
        for _ in 0..<80 {
            if let value = try? await webView.callAsyncJavaScript(
                "return Boolean(globalThis.orivConsentStarted);",
                arguments: [:], in: nil, contentWorld: CookieConsent.world
            ) as? Bool, value {
                startedOnCMP = true
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(startedOnCMP, "CMP page must trigger on-demand injection of the full Autoconsent bundle")
    }
}

@MainActor private final class LoadWaiter: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Error>?
    private var finished = false

    func waitForFinish() async throws {
        if finished {
            finished = false
            return
        }
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let continuation {
            self.continuation = nil
            continuation.resume()
        } else {
            finished = true
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if let continuation {
            self.continuation = nil
            continuation.resume(throwing: error)
        }
    }
}
#endif
