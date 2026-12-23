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
    #endif
}
