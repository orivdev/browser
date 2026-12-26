import XCTest
import WebKit
@testable import BrowserEngine

@MainActor
final class RuleWarmUpTests: XCTestCase {
    private let namespace = "oriv.test.warmup.\(UUID().uuidString)"
    private let rules = #"[{"trigger":{"url-filter":"warm-up-test"},"action":{"type":"block"}}]"#

    override func tearDown() async throws {
        let store = WKContentRuleListStore.default()!
        for identifier in await store.availableIdentifiers() ?? [] where identifier.hasPrefix(namespace) {
            try? await store.removeContentRuleList(forIdentifier: identifier)
        }
    }

    /// Launch keeps the main thread busy, so anything that waits for a later turn starts too late.
    func testWarmUpStartsBeforeTheMainThreadIsFree() async throws {
        let blocker = AdBlocker(rules: [.balanced: rules], cacheNamespace: namespace)
        blocker.warmUp()
        XCTAssertTrue(blocker.isPreparing, "Preparation must start in the same turn")
        XCTAssertFalse(blocker.canApplyWithoutPreparing, "The first page still waits for the lists")

        try await blocker.prepare()
        XCTAssertTrue(blocker.canApplyWithoutPreparing)
        XCTAssertFalse(blocker.isPreparing)
    }

    /// A cold list takes seconds, or minutes on a hot iPhone, so a page mustn't wait for one it doesn't use.
    func testAPageWaitsOnlyForTheListsItsSettingsUse() async throws {
        let blocker = AdBlocker(rules: [.balanced: rules, .strict: "not valid json"], cookieRules: "not valid json", cacheNamespace: namespace)
        try await blocker.prepare()
        XCTAssertTrue(blocker.canApplyWithoutPreparing)
        XCTAssertNil(blocker.preparationError)

        // The other mode's page does need its own list, and stays stopped without it.
        blocker.setMode(.strict)
        XCTAssertFalse(blocker.canApplyWithoutPreparing)
        do { try await blocker.prepare(); XCTFail("Strict must not start without its list") } catch {}
        XCTAssertNotNil(blocker.preparationError)
        blocker.setMode(.balanced)
        XCTAssertTrue(blocker.canApplyWithoutPreparing)
        XCTAssertNil(blocker.preparationError, "Everything Balanced needs is ready")
        blocker.cookieBannersEnabled = true  // without privacy settings, banners are hidden by rules
        XCTAssertFalse(blocker.canApplyWithoutPreparing)
    }

    func testWhichBundledListsEachSettingWaitsFor() throws {
        let blocker = AdBlocker(cacheNamespace: namespace)
        XCTAssertEqual(try blocker.usedLists(), ["cosmetics-light-0", "network-0", "original-strict"])
        blocker.cookieBannersEnabled = true
        XCTAssertEqual(try blocker.usedLists(), ["cookies-cosmetics-0", "cookies-network-0", "cosmetics-light-0", "network-0", "original-strict"])
        blocker.setMode(.off)
        XCTAssertEqual(try blocker.usedLists(), ["cookies-cosmetics-0", "cookies-network-0", "cosmetics-light-0", "cosmetics-strict-0", "network-0", "original-strict"])
        blocker.cookieBannersEnabled = false
        XCTAssertEqual(try blocker.usedLists(), [])
        let strict = AdBlocker(rules: nil, cacheNamespace: namespace)
        strict.setMode(.strict)
        XCTAssertEqual(try strict.usedLists(), ["cosmetics-strict-0", "network-0", "original-strict"])
    }

    func testTheOtherModesListsFollowSoThatChangingItNeedsNoWait() async throws {
        let strictRules = rules.replacingOccurrences(of: "warm-up-test", with: "strict-test")
        let blocker = AdBlocker(rules: [.balanced: rules, .strict: strictRules], cacheNamespace: namespace)
        try await blocker.prepare()
        for _ in 0..<500 where blocker.compilationMeasurements.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
        blocker.setMode(.strict)
        XCTAssertTrue(blocker.canApplyWithoutPreparing)
    }

    /// Settings and Site Privacy show the tracker preparation from the moment Strict is chosen.
    func testChoosingStrictStartsTheTrackerListsAtOnce() async throws {
        let strictRules = rules.replacingOccurrences(of: "warm-up-test", with: "strict-test")
        let trackerRules = rules.replacingOccurrences(of: "warm-up-test", with: "tracker-test")
        let blocker = AdBlocker(rules: [.balanced: rules, .strict: strictRules], cacheNamespace: namespace, cnameFixture: { trackerRules })
        try await blocker.prepare()
        XCTAssertFalse(blocker.isPreparingCNAME)
        blocker.setMode(.strict)
        XCTAssertTrue(blocker.isPreparingCNAME)
        for _ in 0..<500 where blocker.isPreparingCNAME { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(blocker.isPreparingCNAME)
        XCTAssertNil(blocker.cnamePreparationError)
    }

    #if DEBUG
    /// A page's own window opens at once, and can load something before any navigation is checked. So what
    /// Strict stops from loading is there from the start, and only its longer list of ad spaces may follow.
    func testOpenPagesAndNewWindowsBlockWhatStrictBlocksAtOnce() async throws {
        let (allowed, allow) = AsyncStream<Void>.makeStream()
        AdBlocker.beforeCompiling = { [self] key in
            if key == "cosmetics-strict-0" { for await _ in allowed {} }
            return smallRules(key)
        }
        defer { allow.finish(); AdBlocker.beforeCompiling = nil }
        let blocker = AdBlocker(cacheNamespace: namespace), session = session(blocker, cookies: .off)
        defer { session.shutdown() }
        let opener = try XCTUnwrap(session.selectedTab), page = opener.webView.configuration.userContentController
        try await blocker.apply(to: page, url: URL(string: "https://example.test/"), isPrivate: false)
        XCTAssertEqual(blocker.installedRuleComponents(in: page), ["cosmetics-light-0", "network-0"], "Balanced doesn't use Strict's lists")

        blocker.setMode(.strict)
        XCTAssertFalse(blocker.canApplyWithoutPreparing)
        let window = try XCTUnwrap(session.openPopup(from: opener, url: URL(string: "about:blank"), configuration: WKWebViewConfiguration()))
        let opened = window.configuration.userContentController
        for page in [page, opened] {
            XCTAssertEqual(blocker.installedRuleComponents(in: page), ["cosmetics-light-0", "network-0", "original-strict"])
        }
        XCTAssertFalse(blocker.applyIfPrepared(to: opened, url: URL(string: "https://example.test/"), isPrivate: false), "A navigation still waits")

        allow.finish()
        try await blocker.prepare()
        for page in [page, opened] {
            // The disguised trackers' lists follow when they're ready.
            XCTAssertEqual(blocker.installedRuleComponents(in: page).filter { !$0.hasPrefix("network-cname") }, ["cosmetics-strict-0", "network-0", "original-strict"])
        }
    }

    func testTurningCookieRulesOffClearsTheirErrorWithoutAnOpenPage() async throws {
        let blocker = AdBlocker(rules: [.balanced: rules], cookieRules: "not valid json", cacheNamespace: namespace)
        let settings = BrowserSettings(defaults: nil)
        settings.privacy.setCookieBannerMode(.hide)
        let session = BrowserSession(dataStore: .nonPersistent(), adBlocker: blocker, settings: settings)
        defer { session.shutdown() }
        do { try await blocker.prepare(); XCTFail("The cookie rules are missing") } catch {}
        XCTAssertNotNil(blocker.preparationError)
        XCTAssertFalse(session.tabs.contains(where: \.isInstantiated))
        settings.privacy.setCookieBannerMode(.off)
        XCTAssertNil(blocker.preparationError)
    }

    /// Blocking is what the person just turned off, so no list still under way may keep it on.
    func testOffCountsAtOnceWhileOtherListsAreMissing() async throws {
        let strictRules = rules.replacingOccurrences(of: "warm-up-test", with: "strict-test")
        let cookieRules = rules.replacingOccurrences(of: "warm-up-test", with: "cookie-test")
        for steps in [[AdBlockingMode.off], [.strict, .off]] {
            let (allowed, allow) = AsyncStream<Void>.makeStream()
            AdBlocker.beforeCompiling = { key in if key != "Balanced" { for await _ in allowed {} }; return nil }
            defer { allow.finish(); AdBlocker.beforeCompiling = nil }
            let blocker = AdBlocker(rules: [.balanced: rules, .strict: strictRules], cookieRules: cookieRules, cacheNamespace: namespace + ".\(steps.count)")
            let settings = BrowserSettings(defaults: nil)
            settings.privacy.setCookieBannerMode(.off)
            let session = BrowserSession(dataStore: .nonPersistent(), adBlocker: blocker, settings: settings)
            defer { session.shutdown() }
            let page = try XCTUnwrap(session.selectedTab).webView.configuration.userContentController
            try await blocker.apply(to: page, url: URL(string: "https://example.test/"), isPrivate: false)
            settings.privacy.setCookieBannerMode(.hide)
            XCTAssertFalse(blocker.canApplyWithoutPreparing, "The cookie list is still missing")
            XCTAssertEqual(blocker.installedRuleComponents(in: page), ["Balanced"])
            for mode in steps { blocker.setMode(mode) }
            XCTAssertEqual(blocker.installedRuleComponents(in: page), [], "Off waited for \(steps)")
            allow.finish()
            try await blocker.prepare()
            XCTAssertEqual(blocker.installedRuleComponents(in: page), ["cookies-fixture"])
        }
    }

    func testAnExceptionCountsAtOnceWhileListsAreMissing() async throws {
        let strictRules = rules.replacingOccurrences(of: "warm-up-test", with: "strict-test")
        let (allowed, allow) = AsyncStream<Void>.makeStream()
        AdBlocker.beforeCompiling = { key in if key == "Strict" { for await _ in allowed {} }; return nil }
        defer { allow.finish(); AdBlocker.beforeCompiling = nil }
        let blocker = AdBlocker(rules: [.balanced: rules, .strict: strictRules], cacheNamespace: namespace)
        let session = BrowserSession(dataStore: .nonPersistent(), adBlocker: blocker, settings: BrowserSettings(defaults: nil))
        defer { session.shutdown() }
        let page = try XCTUnwrap(session.selectedTab).webView.configuration.userContentController, site = URL(string: "https://example.test/")
        try await blocker.apply(to: page, url: site, isPrivate: false)
        blocker.setMode(.strict)
        XCTAssertEqual(blocker.installedRuleComponents(in: page), ["Balanced"])
        blocker.setException(true, for: site, isPrivate: false)
        XCTAssertEqual(blocker.installedRuleComponents(in: page), [], "The exception waited")
        blocker.setException(false, for: site, isPrivate: false)
        XCTAssertEqual(blocker.installedRuleComponents(in: page), ["Balanced"], "Blocking stayed off")
        XCTAssertFalse(blocker.canApplyWithoutPreparing)
        allow.finish()
        try await blocker.prepare()
        XCTAssertEqual(blocker.installedRuleComponents(in: page), ["Strict"])
    }

    /// Gives every bundled list a small rule of its own, so that none takes long.
    private func smallRules(_ key: String) -> String { rules.replacingOccurrences(of: "warm-up-test", with: key) }

    private func session(_ blocker: AdBlocker, cookies: CookieBannerMode) -> BrowserSession {
        let settings = BrowserSettings(defaults: nil)
        settings.privacy.setCookieBannerMode(cookies)
        return BrowserSession(dataStore: .nonPersistent(), adBlocker: blocker, settings: settings)
    }

    func testTurningBlockingOnFindsItsListsReadyWhenCookieRulesWereNeeded() async throws {
        AdBlocker.beforeCompiling = { [self] key in
            if !key.hasPrefix("cookies") { try await Task.sleep(for: .milliseconds(200)) }
            return smallRules(key)
        }
        defer { AdBlocker.beforeCompiling = nil }
        let blocker = AdBlocker(cacheNamespace: namespace)
        blocker.setMode(.off)
        let session = session(blocker, cookies: .hide)
        defer { session.shutdown() }
        let opener = try XCTUnwrap(session.selectedTab), page = opener.webView.configuration.userContentController
        try await blocker.apply(to: page, url: URL(string: "https://example.test/"), isPrivate: false)
        XCTAssertEqual(blocker.installedRuleComponents(in: page), ["cookies-cosmetics-0", "cookies-network-0"])
        blocker.setMode(.strict)
        let window = try XCTUnwrap(session.openPopup(from: opener, url: URL(string: "about:blank"), configuration: WKWebViewConfiguration()))
        for page in [page, window.configuration.userContentController] {
            XCTAssertEqual(blocker.installedRuleComponents(in: page),
                           ["cookies-cosmetics-0", "cookies-network-0", "cosmetics-strict-0", "network-0", "original-strict"])
        }
    }

    func testEachListReachesOpenPagesWhenItIsReady() async throws {
        let (allowed, allow) = AsyncStream<Void>.makeStream()
        var fails = true
        AdBlocker.beforeCompiling = { [self] key in
            if key == "cosmetics-light-0", fails {
                for await _ in allowed {}
                throw CocoaError(.fileReadCorruptFile)
            }
            return smallRules(key)
        }
        defer { allow.finish(); AdBlocker.beforeCompiling = nil }
        let blocker = AdBlocker(cacheNamespace: namespace), session = session(blocker, cookies: .off)
        defer { session.shutdown() }
        let page = try XCTUnwrap(session.selectedTab).webView.configuration.userContentController
        blocker.applyPrepared(to: page, url: URL(string: "https://example.test/"), isPrivate: false)
        let preparing = Task { try await blocker.prepare() }
        for _ in 0..<500 where blocker.installedRuleComponents(in: page).isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(blocker.installedRuleComponents(in: page), ["network-0"], "It waited for a slower list")
        XCTAssertFalse(blocker.canApplyWithoutPreparing, "A navigation still waits for both")

        allow.finish()
        do { try await preparing.value; XCTFail("A required list is missing") } catch {}
        XCTAssertEqual(blocker.installedRuleComponents(in: page), ["network-0"])
        XCTAssertFalse(blocker.canApplyWithoutPreparing)
        XCTAssertNotNil(blocker.preparationError)
        fails = false
        try await blocker.prepare()
        XCTAssertEqual(blocker.installedRuleComponents(in: page), ["cosmetics-light-0", "network-0"])
        XCTAssertNil(blocker.preparationError)
    }

    func testWarmUpUsesTheListCompiledEarlier() async throws {
        let first = AdBlocker(rules: [.balanced: rules], cacheNamespace: namespace)
        try await first.prepare()
        XCTAssertEqual(first.compilationMeasurements.map(\.cached), [false])

        let second = AdBlocker(rules: [.balanced: rules], cacheNamespace: namespace)
        second.warmUp()
        try await second.prepare()
        XCTAssertEqual(second.compilationMeasurements.map(\.cached), [true])
    }

    func testAnUpdateCompilesOnlyTheListsItChanges() async throws {
        let changed = rules.replacingOccurrences(of: "warm-up-test", with: "changed-test")
        let first = AdBlocker(rules: [.strict: rules], cookieRules: rules.replacingOccurrences(of: "warm-up-test", with: "cookie-test"), cacheNamespace: namespace)
        first.setMode(.strict); first.cookieBannersEnabled = true
        try await first.prepare()
        let updated = AdBlocker(rules: [.strict: changed], cookieRules: rules.replacingOccurrences(of: "warm-up-test", with: "cookie-test"), cacheNamespace: namespace)
        updated.setMode(.strict); updated.cookieBannersEnabled = true
        try await updated.prepare()
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: updated.compilationMeasurements.map { ($0.component, $0.cached) }),
                       ["Strict": false, "cookies-fixture": true])
    }
    #endif
}
