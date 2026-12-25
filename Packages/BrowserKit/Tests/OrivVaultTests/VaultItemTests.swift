import Foundation
@testable import OrivVault
import XCTest

final class VaultItemTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func testEditsStampOnlyChangedFields() {
        var item = VaultItem(title: "GitHub", sites: ["github.com"], username: "octo", password: "one", createdAt: start)
        item.apply(VaultEdit(title: "GitHub", username: "octocat"), at: start + 30)
        XCTAssertEqual(item.fieldDates[.title], start)
        XCTAssertEqual(item.fieldDates[.username], start + 30)
        XCTAssertEqual(item.modifiedAt, start + 30)
        XCTAssertEqual(item.passwordHistory, [])

        item.apply(VaultEdit(sites: ["https://GitHub.com/login", "github.com", "nonsense value", "ftp://x.example"]), at: start + 40)
        XCTAssertEqual(item.sites, ["https://github.com"])
    }

    func testPasswordHistoryKeepsTheNewestTwentyWithoutRepeats() {
        var item = VaultItem(password: "p0", createdAt: start)
        for index in 1...25 { item.apply(VaultEdit(password: "p\(index)"), at: start + Double(index)) }
        XCTAssertEqual(item.passwordHistory.count, VaultItem.historyLimit)
        XCTAssertEqual(item.passwordHistory.first?.password, "p24")
        item.apply(VaultEdit(password: "p20"), at: start + 30)
        XCTAssertEqual(item.passwordHistory.first?.password, "p25")
        XCTAssertFalse(item.passwordHistory.contains { $0.password == "p20" }, "the current password isn't also history")
    }

    func testMergeTakesTheNewestValuePerFieldAndConvergesBothWays() {
        let base = VaultItem(title: "GitHub", sites: ["github.com"], username: "octo", password: "one", createdAt: start)
        var mac = base
        var phone = base
        mac.apply(VaultEdit(password: "mac"), at: start + 10)
        phone.apply(VaultEdit(username: "phone", notes: "n"), at: start + 20)
        phone.apply(VaultEdit(password: "phone-older"), at: start + 5)

        let merged = VaultItem.merge(mac, phone)
        XCTAssertEqual(merged, VaultItem.merge(phone, mac))
        XCTAssertEqual(merged.password, "mac")
        XCTAssertEqual(merged.username, "phone")
        XCTAssertEqual(merged.notes, "n")
        XCTAssertEqual(merged.modifiedAt, start + 20)
        XCTAssertEqual(Set(merged.passwordHistory.map(\.password)), ["one", "phone-older"], "the losing password stays recoverable")
    }

    func testSimultaneousEditsPickTheSameWinnerEverywhere() {
        let base = VaultItem(title: "x", createdAt: start)
        var a = base
        var b = base
        a.apply(VaultEdit(title: "alpha", password: "pa"), at: start + 1)
        b.apply(VaultEdit(title: "beta", password: "pb"), at: start + 1)
        XCTAssertEqual(VaultItem.merge(a, b), VaultItem.merge(b, a))
        XCTAssertEqual(VaultItem.merge(a, b).title, "beta")
    }

    func testDeletionAndRestoreMergeByTime() {
        let base = VaultItem(title: "x", createdAt: start)
        var deleted = base
        deleted.setDeleted(true, at: start + 10)
        var restored = deleted
        restored.setDeleted(false, at: start + 20)
        var edited = base
        edited.apply(VaultEdit(notes: "kept"), at: start + 15)

        XCTAssertTrue(VaultItem.merge(edited, deleted).isDeleted, "an older edit doesn't undo a newer delete")
        XCTAssertEqual(VaultItem.merge(edited, deleted).notes, "kept")
        XCTAssertFalse(VaultItem.merge(deleted, restored).isDeleted)
        XCTAssertFalse(VaultItem.merge(restored, deleted).isDeleted)
    }

    func testEditsAdvanceOnlyTheirOwnClocksAndDeletionKeepsRealTime() throws {
        var fast = VaultItem(title: "z", sites: ["z.example"], username: "z", password: "z", notes: "z", createdAt: start + 3600)
        fast.apply(VaultEdit(oneTimeCode: "z", hidesSecurityWarnings: true), at: start + 7200)
        var edited = fast
        edited.apply(VaultEdit(title: "a", sites: ["a.example"], username: "a", password: "a",
                              notes: "a", oneTimeCode: "", hidesSecurityWarnings: false), at: start)
        edited.setDeleted(true, at: start)
        XCTAssertEqual(edited.deletedAt, start)
        for field in VaultItem.Field.allCases {
            XCTAssertGreaterThan(try XCTUnwrap(edited.fieldDates[field]), try XCTUnwrap(fast.fieldDates[field]))
        }
        XCTAssertLessThan(try XCTUnwrap(edited.fieldDates[.title]), start + 7200)
        XCTAssertEqual(VaultItem.merge(fast, edited), edited)
        XCTAssertEqual(VaultItem.merge(edited, fast), edited)
        var restored = edited
        restored.setDeleted(false, at: start - 1)
        XCTAssertEqual(VaultItem.merge(edited, restored), restored)
    }

    func testClearHistoryOutlastsFastPasswordsAndHistoryAndAllowsNewEntries() throws {
        var item = VaultItem(password: "first", createdAt: start + 3600)
        let stale = item
        item.apply(VaultEdit(password: "second"), at: start + 3700)
        item.setPendingPassword("pending", at: start + 3900)
        item.discardPendingPassword(at: start + 4000)
        let beforeClear = item
        item.clearHistory(at: start)
        XCTAssertGreaterThan(try XCTUnwrap(item.historyClearedAt), start + 4000)
        XCTAssertEqual(VaultItem.merge(item, beforeClear), item)
        XCTAssertEqual(VaultItem.merge(stale, item), item)
        item.apply(VaultEdit(password: "third"), at: start)
        XCTAssertEqual(VaultItem.merge(beforeClear, item).passwordHistory.map(\.password), ["second"])
        let beforeNextClear = item
        item.clearHistory(at: start)
        XCTAssertEqual(VaultItem.merge(item, beforeNextClear), item)
    }

    func testItemsSurviveEncodingWithEveryField() throws {
        var item = VaultItem(kind: .note, title: "t", sites: ["example.com"], username: "u", password: "p", notes: "n", createdAt: start)
        item.apply(VaultEdit(password: "q"), at: start + 1)
        item.setDeleted(true, at: start + 2)
        let decoded = try JSONDecoder().decode(VaultItem.self, from: JSONEncoder().encode(item))
        XCTAssertEqual(decoded, item)
    }
}

final class VaultSiteTests: XCTestCase {
    func testOriginsNormalize() {
        XCTAssertEqual(VaultSite.normalize("GitHub.com"), "https://github.com")
        XCTAssertEqual(VaultSite.normalize(" https://GitHub.com:443/login?x=1 "), "https://github.com")
        XCTAssertEqual(VaultSite.normalize("http://localhost:3000/"), "http://localhost:3000")
        XCTAssertEqual(VaultSite.normalize("https://192.168.1.10:8443"), "https://192.168.1.10:8443")
        XCTAssertEqual(VaultSite.normalize("https://[::1]:8080/"), "https://[::1]:8080")
        for invalid in ["", "   ", "ftp://example.com", "mailto:a@example.com", "https://", "file:///etc"] {
            XCTAssertNil(VaultSite.normalize(invalid), invalid)
        }
    }

    func testMatchingFollowsSitesHostsAndSchemes() {
        func match(_ stored: String, _ page: String) -> VaultSite.Match? { VaultSite.match(stored, page: URL(string: page)!) }
        XCTAssertEqual(match("https://github.com", "https://github.com/login"), .sameHost)
        XCTAssertEqual(match("https://github.com", "https://gist.github.com/"), .sameSite)
        XCTAssertEqual(match("https://www.bbc.co.uk", "https://account.bbc.co.uk/"), .sameSite)
        XCTAssertEqual(match("http://intranet.example", "https://intranet.example/"), .sameHost, "upgrades to HTTPS are fine")
        XCTAssertNil(match("https://github.com", "http://github.com/"), "no downgrade to plain HTTP")
        XCTAssertNil(match("https://github.com", "https://github.com.evil.example/"))
        XCTAssertNil(match("https://github.com", "https://notgithub.com/"))
        XCTAssertNil(match("https://alice.github.io", "https://mallory.github.io/"), "separate tenants of shared hosts stay separate")
        XCTAssertNil(match("https://example.co.uk", "https://other.co.uk/"))
        XCTAssertEqual(match("http://localhost:3000", "http://localhost:3000/a"), .sameHost)
        XCTAssertEqual(match("http://localhost:3000", "http://localhost:4000/"), .sameSite)
        XCTAssertNil(match("https://10.0.0.1", "https://10.0.0.2/"))
        XCTAssertNil(match("https://github.com", "file:///github.com"))
    }
}
