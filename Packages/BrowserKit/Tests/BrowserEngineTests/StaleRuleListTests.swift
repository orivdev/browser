import XCTest
import WebKit
@testable import BrowserEngine

@MainActor
final class StaleRuleListTests: XCTestCase {
    private let namespace = "oriv.test.stale.\(UUID().uuidString)"
    private let rules = #"[{"trigger":{"url-filter":"stale-rule-test"},"action":{"type":"block"}}]"#

    override func tearDown() async throws {
        let store = WKContentRuleListStore.default()!
        for identifier in await store.availableIdentifiers() ?? [] where identifier.hasPrefix(namespace) {
            try? await store.removeContentRuleList(forIdentifier: identifier)
        }
    }

    func testRemovesOnlyOtherCoreListsInTheNamespace() async throws {
        let store = WKContentRuleListStore.default()!
        let current = "\(namespace).current", stale = "\(namespace).stale", cname = "\(namespace).cname.kept"
        let other = "\(namespace)-other.stale"
        for identifier in [current, stale, cname, other] {
            _ = try await store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: rules)
        }
        await AdBlocker.removeStaleCoreLists(namespace: namespace, keeping: [current]).value
        let left = Set(await store.availableIdentifiers() ?? []).filter { $0.hasPrefix(namespace) }
        XCTAssertEqual(left, [current, cname, other])
    }
}
