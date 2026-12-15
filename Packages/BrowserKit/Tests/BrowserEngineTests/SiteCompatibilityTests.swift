@testable import BrowserEngine
import Foundation
import XCTest

@MainActor final class SiteCompatibilityTests: XCTestCase {
    private let hotstar = URL(string: "https://www.hotstar.com/in/home")!
    private let example = URL(string: "https://example.com/")!

    private func makeBlocker() -> (AdBlocker, UserDefaults, String) {
        let suite = "OrivSiteCompatibility-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return (AdBlocker(defaults: defaults, cacheNamespace: "oriv.test.\(suite)"), defaults, suite)
    }

    func testBundledListMatchesListedDomainsAndTheirSubdomainsOnly() {
        XCTAssertFalse(SiteCompatibility.sites.isEmpty)
        XCTAssertEqual(SiteCompatibility.site(forHost: "www.hotstar.com")?.reason, .accountLock)
        XCTAssertEqual(SiteCompatibility.site(forHost: "hotstar.com")?.name, "JioHotstar")
        XCTAssertEqual(SiteCompatibility.site(forHost: "open.spotify.com")?.reason, .terms)
        XCTAssertNotNil(SiteCompatibility.site(forHost: "www.netflix.com"))
        XCTAssertNil(SiteCompatibility.site(forHost: "nothotstar.com"))
        XCTAssertNil(SiteCompatibility.site(forHost: "hotstar.com.example"))
        XCTAssertNil(SiteCompatibility.site(forHost: "www.youtube.com"), "YouTube keeps its own ad controls")
        XCTAssertNil(SiteCompatibility.site(forHost: nil))
        for site in SiteCompatibility.sites {
            XCTAssertEqual(URL(string: "https://" + site.domain).flatMap(AdBlocker.host), site.domain)
        }
    }

    func testListedSitesStartUnblockedAndPeopleCanTurnBlockingBackOn() {
        let (blocker, defaults, suite) = makeBlocker()
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(blocker.isEnabled(for: example, isPrivate: false))
        XCTAssertFalse(blocker.isEnabled(for: hotstar, isPrivate: false))
        XCTAssertFalse(blocker.isEnabled(for: hotstar, isPrivate: true))
        XCTAssertEqual(blocker.listedSiteDefault(for: hotstar, isPrivate: false)?.name, "JioHotstar")
        XCTAssertNil(blocker.listedSiteDefault(for: example, isPrivate: false))

        blocker.setException(false, for: hotstar, isPrivate: false)
        XCTAssertTrue(blocker.isEnabled(for: hotstar, isPrivate: false))
        XCTAssertNil(blocker.listedSiteDefault(for: hotstar, isPrivate: false))
        XCTAssertFalse(blocker.isEnabled(for: hotstar, isPrivate: true), "Private choices are separate")
        XCTAssertEqual(defaults.stringArray(forKey: "adBlockingListedOverrides"), ["www.hotstar.com"])
        XCTAssertTrue(AdBlocker(defaults: defaults).isEnabled(for: hotstar, isPrivate: false), "The choice is saved")

        blocker.setException(true, for: hotstar, isPrivate: false)
        XCTAssertFalse(blocker.isEnabled(for: hotstar, isPrivate: false))
        XCTAssertEqual(defaults.stringArray(forKey: "adBlockingListedOverrides"), [])
        XCTAssertNil(blocker.listedSiteDefault(for: hotstar, isPrivate: false), "An explicit exception isn't the list's default")

        blocker.resetSite(hotstar, isPrivate: false)
        XCTAssertFalse(blocker.isEnabled(for: hotstar, isPrivate: false))
        XCTAssertEqual(blocker.listedSiteDefault(for: hotstar, isPrivate: false)?.name, "JioHotstar")
        XCTAssertTrue(blocker.regularExceptions.isEmpty)
    }

    func testPrivateOverridesEndWithThePrivateSession() {
        let (blocker, defaults, suite) = makeBlocker()
        defer { defaults.removePersistentDomain(forName: suite) }
        blocker.setException(false, for: hotstar, isPrivate: true)
        XCTAssertTrue(blocker.isEnabled(for: hotstar, isPrivate: true))
        XCTAssertNil(defaults.stringArray(forKey: "adBlockingListedOverrides").flatMap { $0.isEmpty ? nil : $0 })
        blocker.endPrivateSession()
        XCTAssertFalse(blocker.isEnabled(for: hotstar, isPrivate: true))
    }

    func testTurningTheListOffBlocksListedSitesLikeAnyOther() {
        let (blocker, defaults, suite) = makeBlocker()
        defer { defaults.removePersistentDomain(forName: suite) }
        var changes = 0
        blocker.onChange = { changes += 1 }
        blocker.setAllowsListedSites(false)
        XCTAssertEqual(changes, 1)
        XCTAssertTrue(blocker.isEnabled(for: hotstar, isPrivate: false))
        XCTAssertNil(blocker.listedSiteDefault(for: hotstar, isPrivate: false))
        XCTAssertFalse(AdBlocker(defaults: defaults).allowsListedSites)
        blocker.setException(false, for: hotstar, isPrivate: false)
        XCTAssertEqual(defaults.stringArray(forKey: "adBlockingListedOverrides"), [], "No override without the list")
        blocker.setMode(.off)
        XCTAssertFalse(blocker.isEnabled(for: example, isPrivate: false))
    }
}
