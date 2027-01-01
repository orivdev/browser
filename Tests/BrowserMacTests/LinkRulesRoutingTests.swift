import AppKit
import BrowserCore
import BrowserEngine
import XCTest
@testable import PersonalBrowser

/// Links from other apps going where the rules in Settings say.
@MainActor final class LinkRulesRoutingTests: BackgroundUITestCase {
    private let slack = LinkSource(id: "com.example.chat", name: "Chat")
    private func url(_ text: String) -> URL { URL(string: text)! }
    private func makeProfiles() throws -> (BrowserProfiles, home: BrowserProfile, work: BrowserProfile) {
        let profiles = BrowserProfiles(testing: true)
        let home = profiles.active, work = try profiles.create(name: "Work", color: .ocean, symbol: .work)
        try profiles.select(home.id)
        return (profiles, home, work)
    }

    func testWithoutRulesNothingChanges() throws {
        let (profiles, home, _) = try makeProfiles(); defer { profiles.shutdown() }
        XCTAssertTrue(profiles.linkRules.isEmpty)
        XCTAssertEqual(profiles.linkDestination(for: url("https://example.com"), from: slack.id).destination, .privately)
        profiles.openExternalLinksPrivately = false
        XCTAssertEqual(profiles.linkDestination(for: url("https://example.com"), from: slack.id).destination, .profile(home.id))
    }

    func testARuleBringsItsProfileForwardEvenWhenLinksOpenPrivately() throws {
        let (profiles, home, work) = try makeProfiles(); defer { profiles.shutdown() }
        var shown = 0; profiles.showRegularWindow = { shown += 1 }
        profiles.linkRules = [LinkRule(source: slack, site: LinkSite("example.com/acme"), destination: .profile(work.id))]
        let link = url("https://example.com/acme/task")
        profiles.handleIncomingURL(link, sourceName: slack.name, sourceID: slack.id)
        XCTAssertEqual(profiles.active.id, work.id); XCTAssertEqual(shown, 1)
        XCTAssertEqual(profiles.controller.session.selectedTab?.url, link)
        XCTAssertEqual(profiles.controller.session.selectedTab?.isPrivate, false); XCTAssertNil(profiles.controller.session.selectedTab?.privateLink)
        XCTAssertEqual(profiles.loadedController(home.id)?.session.tabs.compactMap(\.url), [])
        // Another app, or another part of the site, isn't covered.
        profiles.handleIncomingURL(link, sourceName: "Mail", sourceID: "com.example.mail")
        XCTAssertEqual(profiles.controller.session.tabs.filter(\.isPrivate).compactMap(\.url), [link])
        profiles.handleIncomingURL(url("https://example.com/other"), sourceName: slack.name, sourceID: slack.id)
        XCTAssertEqual(profiles.controller.session.tabs.filter(\.isPrivate).count, 2)
        XCTAssertEqual(profiles.controller.session.tabs.filter { !$0.isPrivate }.compactMap(\.url), [link])
    }

    func testARuleCanKeepASitePrivate() throws {
        let (profiles, _, _) = try makeProfiles(); defer { profiles.shutdown() }
        profiles.openExternalLinksPrivately = false
        profiles.linkRules = [LinkRule(site: LinkSite("example.com"), destination: .privately)]
        profiles.handleIncomingURL(url("https://shop.example.com/a"))
        XCTAssertEqual(profiles.controller.session.tabs.map(\.isPrivate), [false, true])
        XCTAssertEqual(profiles.controller.session.tabs.compactMap(\.url), [url("https://shop.example.com/a")])
    }

    func testASmallWindowUsesTheRulesProfileWithoutSwitching() async throws {
        let (profiles, home, work) = try makeProfiles(); defer { profiles.shutdown() }
        profiles.opensLinksInSmallWindow = true
        profiles.linkRules = [LinkRule(source: slack, destination: .profile(work.id))]
        profiles.handleIncomingURL(url("http://127.0.0.1:8768/tab-switch"), sourceName: slack.name, sourceID: slack.id)
        let item = try XCTUnwrap(profiles.smallWindows.open.first)
        XCTAssertEqual(profiles.active.id, home.id, "The main window stays on its profile")
        XCTAssertEqual(item.controller.profile?.id, work.id); XCTAssertFalse(item.tab.isPrivate)
        try await eventually("a page of a profile not on screen loads", timeout: 15) { !item.tab.isLoading && item.tab.hasRenderedContent }
        item.keep()
        XCTAssertEqual(profiles.active.id, work.id); XCTAssertEqual(profiles.controller.session.selectedTabID, item.tab.id)
    }

    func testALinkIsNotLostWhenItsProfileCannotComeForward() throws {
        let (profiles, home, work) = try makeProfiles(); defer { profiles.shutdown() }
        profiles.linkRules = [LinkRule(source: slack, destination: .profile(work.id))]
        profiles.controller.isExportingPage = true
        profiles.handleIncomingURL(url("https://example.com/a"), sourceID: slack.id)
        XCTAssertEqual(profiles.active.id, home.id)
        XCTAssertTrue(try XCTUnwrap(profiles.error).contains("The link is open in Work"))
        profiles.controller.isExportingPage = false; profiles.error = nil
        try profiles.select(work.id)
        XCTAssertEqual(profiles.controller.session.selectedTab?.url, url("https://example.com/a"))
    }

    func testARuleForAnArchivedProfileIsSkipped() throws {
        let (profiles, _, work) = try makeProfiles(); defer { profiles.shutdown() }
        profiles.linkRules = [LinkRule(source: slack, destination: .profile(work.id))]
        try profiles.archive(work.id)
        XCTAssertEqual(profiles.linkDestination(for: url("https://example.com"), from: slack.id).destination, .privately)
        try profiles.restore(work.id)
        XCTAssertEqual(profiles.linkDestination(for: url("https://example.com"), from: slack.id).destination, .profile(work.id))
    }

    func testTheTestBoxSaysWhatWouldHappen() throws {
        let (profiles, _, work) = try makeProfiles(); defer { profiles.shutdown() }
        profiles.linkRules = [LinkRule(source: slack, site: LinkSite("example.com"), destination: .profile(work.id))]
        func answer(_ text: String, _ source: LinkSource?) -> String? { LinkRulesGroup.answer(text, from: source, profiles: profiles) }
        XCTAssertEqual(answer("example.com/a", slack), "Opens in Work, because of “Chat links to example.com”.")
        XCTAssertEqual(answer("https://example.com/a", nil), "No rule matches, so it opens in a private tab.")
        profiles.openExternalLinksPrivately = false
        XCTAssertEqual(answer("https://example.org", slack), "No rule matches, so it opens in \(profiles.active.name).")
        XCTAssertEqual(answer("mailto:a@example.com", nil), "This isn’t a web link."); XCTAssertNil(answer("  ", nil))
    }

    func testARuleNeedsAnAppOrASite() {
        var draft = LinkRuleDraft(destination: .privately)
        XCTAssertNil(draft.rule); XCTAssertNil(draft.problem)
        draft.site = "two words"
        XCTAssertNil(draft.rule); XCTAssertNotNil(draft.problem)
        draft.source = slack
        XCTAssertNil(draft.rule, "A site that can't be read is never dropped silently")
        draft.site = "https://www.example.com/acme/"
        XCTAssertEqual(draft.rule?.summary, "Chat links to example.com/acme"); XCTAssertEqual(draft.rule?.id, draft.id)
        XCTAssertEqual(draft.rule.map(LinkRuleDraft.init)?.site, "example.com/acme")
        draft.site = ""
        XCTAssertEqual(draft.rule?.summary, "All Chat links")
    }
}
