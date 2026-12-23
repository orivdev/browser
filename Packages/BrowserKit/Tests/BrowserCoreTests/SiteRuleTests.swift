import Foundation
import XCTest
@testable import BrowserCore

final class SiteRuleTests: XCTestCase {
    func testRulesSavedBeforeLocationKeepTheirChoices() throws {
        let old = Data(#"{"https://example.com:443":{"camera":"Block","microphone":"Ask","allowsAutomaticPopups":true}}"#.utf8)
        let rule = try XCTUnwrap(JSONDecoder().decode([String: SiteRule].self, from: old)["https://example.com:443"])
        XCTAssertEqual(rule.camera, .block); XCTAssertTrue(rule.allowsAutomaticPopups); XCTAssertEqual(rule.location, .ask)
        var next = rule; next.location = .allow
        XCTAssertEqual(try JSONDecoder().decode(SiteRule.self, from: JSONEncoder().encode(next)), next)
        let later = Data(#"{"camera":"Ask","microphone":"Ask","allowsAutomaticPopups":false,"location":"Something new"}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(SiteRule.self, from: later).location, .ask, "An unknown choice asks")
    }
}
