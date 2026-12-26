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
        blocker.cookieBannersEnabled = true  // without privacy settings, banners are hidden by rules
        XCTAssertFalse(blocker.canApplyWithoutPreparing)
    }

    func testWhichBundledListsEachSettingWaitsFor() throws {
        let blocker = AdBlocker(cacheNamespace: namespace)
        XCTAssertEqual(try blocker.usedLists(), ["cosmetics-light-0", "network-0"])
        blocker.cookieBannersEnabled = true
        XCTAssertEqual(try blocker.usedLists(), ["cookies-cosmetics-0", "cookies-network-0", "cosmetics-light-0", "network-0"])
        blocker.setMode(.off)
        XCTAssertEqual(try blocker.usedLists(), ["cookies-cosmetics-0", "cookies-network-0"])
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
