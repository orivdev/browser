#if os(macOS) && ORIV_BENCH
import XCTest
@testable import BrowserEngine

final class BenchmarkNetworkRulesTests: XCTestCase {
    func testPrefixRetainsAllExceptionsInSourceOrder() {
        let rules = [rule("block", "a"), rule("ignore-previous-rules", "allow1"), rule("block", "b"),
                     rule("block", "c"), rule("ignore-previous-rules", "allow2")]
        let selected = BenchmarkOptions.trimNetworkChunk(rules, limit: 2, keepExceptions: true)
        XCTAssertEqual(selected.blockCount, 2)
        XCTAssertEqual(filters(selected.rules), ["a", "allow1", "b", "allow2"])
    }

    func testBudgetContinuesIntoNextChunkWithoutCountingExceptions() {
        let first = BenchmarkOptions.trimNetworkChunk(
            [rule("block", "a"), rule("block", "b"), rule("ignore-previous-rules", "allow")],
            limit: 3, keepExceptions: true
        )
        let second = BenchmarkOptions.trimNetworkChunk(
            [rule("block", "c"), rule("block", "d"), rule("ignore-previous-rules", "allow")],
            limit: 3 - first.blockCount, keepExceptions: true
        )
        XCTAssertEqual(filters(first.rules), ["a", "b", "allow"])
        XCTAssertEqual(filters(second.rules), ["c", "allow"])
    }

    func testExceptionsCanBeDisabledIndependentlyOfBudget() {
        let rules = [rule("block", "a"), rule("block", "b"), rule("ignore-previous-rules", "allow")]
        XCTAssertEqual(filters(BenchmarkOptions.trimNetworkChunk(rules, limit: .max, keepExceptions: false).rules), ["a", "b"])
    }

    func testEmptyBudgetAndExceptionOnlyChunkBothDropTheChunk() {
        let rules = [rule("block", "a"), rule("ignore-previous-rules", "allow")]
        XCTAssertTrue(BenchmarkOptions.trimNetworkChunk(rules, limit: 0, keepExceptions: true).rules.isEmpty)
        XCTAssertTrue(BenchmarkOptions.trimNetworkChunk(Array(rules.suffix(1)), limit: 1, keepExceptions: true).rules.isEmpty)
    }

    private func rule(_ type: String, _ filter: String) -> [String: Any] {
        ["trigger": ["url-filter": filter], "action": ["type": type]]
    }

    private func filters(_ rules: [[String: Any]]) -> [String] {
        rules.compactMap { ($0["trigger"] as? [String: String])?["url-filter"] }
    }
}
#endif
