import Foundation
import XCTest
@testable import BrowserCore

final class LinkRulesTests: XCTestCase {
    private func url(_ text: String) -> URL { URL(string: text)! }
    private let slack = LinkSource(id: "com.tinyspeck.slackmacgap", name: "Slack")
    private let work = UUID(), home = UUID()

    func testASiteIsReadFromWhatPeopleType() {
        XCTAssertEqual(LinkSite("github.com")?.title, "github.com")
        XCTAssertEqual(LinkSite("  GitHub.com/Acme/ ")?.title, "github.com/acme")
        XCTAssertEqual(LinkSite("https://www.figma.com/files/team?x=1#top")?.title, "figma.com/files/team")
        XCTAssertEqual(LinkSite("*.example.co.uk")?.title, "example.co.uk")
        XCTAssertEqual(LinkSite("localhost:3000")?.title, "localhost:3000")
        XCTAssertEqual(LinkSite("192.168.1.4/admin")?.title, "192.168.1.4/admin")
        XCTAssertEqual(LinkSite("bücher.example")?.title, "xn--bcher-kva.example")
        for bad in ["", " ", "com", "two words", "file:///etc/hosts", "https://user:pass@example.com", "mailto:a@example.com", "https://"] {
            XCTAssertNil(LinkSite(bad), bad)
        }
    }

    func testASiteCoversItsSubdomainsAndPathOnly() throws {
        let site = try XCTUnwrap(LinkSite("github.com/acme"))
        for good in ["https://github.com/acme", "https://github.com/Acme/app/pull/3?x=1", "http://www.github.com/acme/", "https://gist.github.com/acme"] {
            XCTAssertTrue(site.contains(url(good)), good)
        }
        for bad in ["https://github.com/", "https://github.com/acme-labs", "https://github.com/acme/../other", "https://github.com/acme/%2e%2e/other",
                    "https://notgithub.com/acme", "https://github.com.example.net/acme", "https://github.com@example.net/acme",
                    "https://example.net/?u=https://github.com/acme", "ftp://github.com/acme"] {
            XCTAssertFalse(site.contains(url(bad)), bad)
        }
        XCTAssertTrue(try XCTUnwrap(LinkSite("github.com")).contains(url("https://GITHUB.com./x")))
        let local = try XCTUnwrap(LinkSite("localhost:3000"))
        XCTAssertTrue(local.contains(url("http://localhost:3000/a"))); XCTAssertFalse(local.contains(url("http://localhost:8080/a")))
    }

    func testTheFirstMatchingRuleWithARealDestinationWins() throws {
        let gone = LinkRule(source: slack, destination: .profile(UUID()))
        let both = LinkRule(source: slack, site: LinkSite("github.com"), destination: .profile(home))
        let app = LinkRule(source: slack, destination: .profile(work))
        let site = LinkRule(site: LinkSite("github.com"), destination: .privately)
        let rules = [gone, both, app, site], profiles: Set = [work, home]
        func match(_ text: String, _ id: String?) -> UUID? { LinkRules.match(url(text), from: id, in: rules, profiles: profiles)?.id }
        XCTAssertEqual(match("https://github.com/x", slack.id), both.id)
        XCTAssertEqual(match("https://example.com", slack.id.uppercased()), app.id)
        XCTAssertEqual(match("https://github.com/x", "com.apple.mail"), site.id)
        XCTAssertEqual(match("https://github.com/x", nil), site.id, "An unknown app still matches rules about sites")
        XCTAssertNil(match("https://example.com", "com.apple.mail")); XCTAssertNil(match("https://example.com", nil))
        XCTAssertNil(LinkRules.match(url("https://example.com"), from: slack.id, in: [LinkRule(destination: .privately)], profiles: []), "An empty rule takes nothing")
    }

    func testRulesAreSavedAndOneUnreadableRuleLosesOnlyItself() throws {
        let name = "LinkRulesTests-\(UUID().uuidString)", defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(LinkRules.load(from: defaults), [])
        let rules = [LinkRule(source: slack, destination: .profile(work)), LinkRule(site: LinkSite("example.com/a"), destination: .privately)]
        LinkRules.save(rules, to: defaults)
        XCTAssertEqual(LinkRules.load(from: defaults), rules)
        var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(defaults.data(forKey: LinkRules.defaultsKey))) as? [Any])
        saved.insert(["id": "later version"], at: 0)
        defaults.set(try JSONSerialization.data(withJSONObject: saved), forKey: LinkRules.defaultsKey)
        XCTAssertEqual(LinkRules.load(from: defaults), rules)
        defaults.set(Data("damaged".utf8), forKey: LinkRules.defaultsKey)
        XCTAssertEqual(LinkRules.load(from: defaults), [])
    }
}
