import Foundation
@testable import OrivVault
import XCTest

/// Clearing a login's old passwords, list orders, and sharing one login with someone nearby.
@MainActor final class VaultEverydayTests: XCTestCase {
    private final class Clock: @unchecked Sendable { var now = Date(timeIntervalSinceReferenceDate: 800_000_000) }
    private let clock = Clock()

    private func makeVault() throws -> Vault {
        let clock = clock
        let vault = Vault(storage: MemoryVaultStorage(), now: { clock.now })
        try vault.unlock(with: VaultKey.generate())
        return vault
    }

    private var person: VaultRequester { .person(PresenceProof(verifiedAt: clock.now)) }

    // MARK: History

    func testSeededEditDeleteRestoreAndReopen() throws {
        let seed: UInt64 = 0xC0DE_172
        var state = seed
        func pick(_ count: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1
            return Int((state >> 32) % UInt64(count))
        }
        let vault = Vault(storage: MemoryVaultStorage())
        let key = VaultKey.generate()
        try vault.unlock(with: key)
        var active: [UUID] = [], deleted: [UUID] = []
        var titles: [UUID: String] = [:]
        for step in 0..<400 {
            let context = "seed \(seed), step \(step)"
            let title = "Login \(step)"
            switch pick(6) {
            case 0 where !active.isEmpty:
                let id = active.remove(at: pick(active.count))
                try vault.moveToRecentlyDeleted(id)
                deleted.append(id)
            case 1 where !deleted.isEmpty:
                let id = deleted.remove(at: pick(deleted.count))
                try vault.restore(id)
                active.append(id)
            case 2 where !active.isEmpty:
                let id = active[pick(active.count)]
                try vault.update(id, with: VaultEdit(title: title))
                titles[id] = title
            case 3:
                vault.lock()
                XCTAssertTrue(vault.entries.isEmpty && vault.recentlyDeleted.isEmpty, context)
                try vault.unlock(with: key)
            case 4 where !deleted.isEmpty:
                let id = deleted.remove(at: pick(deleted.count))
                try vault.deletePermanently(id)
                titles[id] = nil
            default:
                let entry = try vault.add(VaultEdit(title: title, sites: ["example.test"]))
                active.append(entry.id)
                titles[entry.id] = title
            }
            let entries = vault.entries, trash = vault.recentlyDeleted
            XCTAssertEqual(Set(entries.map(\.id)), Set(active), context)
            XCTAssertEqual(Set(trash.map(\.id)), Set(deleted), context)
            XCTAssertEqual(entries.count + trash.count, titles.count, context)
            XCTAssertTrue((entries + trash).allSatisfy { titles[$0.id] == $0.title }, context)
        }
    }

    func testClearedHistoryStaysGoneWhenAnOlderCopyArrives() {
        let start = clock.now
        var phone = VaultItem(title: "GitHub", password: "one", createdAt: start)
        phone.apply(VaultEdit(password: "two"), at: start + 10)
        let staleMac = phone
        phone.apply(VaultEdit(password: "three"), at: start + 20)
        phone.clearHistory(at: start + 30)

        let merged = VaultItem.merge(phone, staleMac)
        XCTAssertEqual(merged, VaultItem.merge(staleMac, phone))
        XCTAssertEqual(merged.password, "three")
        XCTAssertEqual(merged.passwordHistory, [], "neither the stale history nor the stale password comes back")

        var later = merged
        later.apply(VaultEdit(password: "four"), at: start + 40)
        XCTAssertEqual(VaultItem.merge(later, staleMac).passwordHistory.map(\.password), ["three"], "history starts again after clearing")
        later.clearHistory(at: start + 50)
        XCTAssertEqual(VaultItem.merge(later, merged).passwordHistory, [], "it can be cleared again")
    }

    func testClearingHistoryKeepsThePasswordAndIsSaved() throws {
        let storage = MemoryVaultStorage(), key = VaultKey.generate(), clock = clock
        let vault = Vault(storage: storage, now: { clock.now })
        try vault.unlock(with: key)
        let entry = try vault.add(VaultEdit(title: "GitHub", password: "one"))
        try vault.update(entry.id, with: VaultEdit(password: "two"))
        try vault.clearHistory(entry.id)

        let reopened = Vault(storage: storage, now: { clock.now })
        try reopened.unlock(with: key)
        XCTAssertEqual(try reopened.details(entry.id, for: person).passwordChanges, [])
        XCTAssertEqual(try reopened.reveal(entry.id, for: person), "two")
    }

    // MARK: Order

    func testSortOrders() throws {
        let vault = try makeVault()
        func add(_ title: String, _ site: String?, after seconds: TimeInterval) throws -> UUID {
            clock.now += seconds
            return try vault.add(VaultEdit(title: title, sites: site.map { [$0] } ?? [])).id
        }
        let zebra = try add("Zebra", "https://www.apple.example.com", after: 1)
        _ = try add("alpha", "https://zoo.example.com", after: 1)
        _ = try add("Note 10", nil, after: 1)
        _ = try add("Note 9", nil, after: 1)
        clock.now += 1
        try vault.update(zebra, with: VaultEdit(username: "z"))

        func titles(_ sort: VaultSort) -> [String] { sort.sorted(vault.entries.shuffled()).map(\.title) }
        XCTAssertEqual(titles(.title), ["alpha", "Note 9", "Note 10", "Zebra"])
        XCTAssertEqual(titles(.website), ["Zebra", "alpha", "Note 9", "Note 10"], "www. doesn't count, and items without a website come last")
        XCTAssertEqual(titles(.recentlyAdded), ["Note 9", "Note 10", "alpha", "Zebra"])
        XCTAssertEqual(titles(.recentlyChanged), ["Zebra", "Note 9", "Note 10", "alpha"])
    }

    // MARK: Sharing

    private static let code = "otpauth://totp/Example:me?secret=JBSWY3DPEHPK3PXP&issuer=Example"

    func testASharedLoginArrivesWholeAndLeavesOutTheCodeUnlessChosen() throws {
        let sender = try makeVault(), receiver = try makeVault()
        let entry = try sender.add(VaultEdit(title: "Café ☕️", sites: ["https://example.com", "https://login.example.org"], username: "me@example.com",
                                             password: "p\"\\/🔑", notes: "private note", oneTimeCode: Self.code))
        let plain = try sender.sharedLogin(entry.id, includesCode: false, for: person)
        XCTAssertEqual(plain.oneTimeCode, "")
        let text = try XCTUnwrap(sender.sharedLogin(entry.id, includesCode: true, for: person).text)
        XCTAssertNil(URL(string: text)?.host, "nothing another app could open")

        let arrived = try XCTUnwrap(VaultSharedLogin(text))
        XCTAssertEqual(try receiver.plan(for: arrived), .new)
        let saved = try receiver.save(arrived)
        XCTAssertEqual([saved.title, saved.username], ["Café ☕️", "me@example.com"])
        XCTAssertEqual(saved.sites, ["https://example.com", "https://login.example.org"])
        XCTAssertTrue(saved.hasOneTimeCode)
        XCTAssertEqual(try receiver.reveal(saved.id, for: person), "p\"\\/🔑")
        XCTAssertEqual(try receiver.details(saved.id, for: person).notes, "", "notes aren't shared")
        XCTAssertEqual(try receiver.plan(for: arrived), .alreadySaved(saved))
    }

    func testSharedCopyIsIndependentAndContainsNoPasskeyOrNotes() throws {
        let sender = try makeVault(), receiver = try makeVault()
        let id = try sender.createPasskey(relyingParty: "demo.example", userName: "sam",
                                          userHandle: Data([1]), requester: person).itemID
        try sender.update(id, with: VaultEdit(password: "first", notes: "private", oneTimeCode: Self.code))
        XCTAssertNotNil(sender.entry(id)?.passkey)
        let text = try XCTUnwrap(sender.sharedLogin(id, includesCode: false, for: person).text)
        let prefix = "ORIV-LOGIN:1:"
        XCTAssertTrue(text.hasPrefix(prefix))
        let data = try XCTUnwrap(Data(base64Encoded: String(text.dropFirst(prefix.count))))
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(payload.keys), ["t", "s", "u", "p"])
        let login = try XCTUnwrap(VaultSharedLogin(text))
        XCTAssertEqual(try receiver.plan(for: login), .new)
        XCTAssertTrue(receiver.entries.isEmpty)
        let copy = try receiver.save(login)
        try sender.update(id, with: VaultEdit(password: "second"))
        XCTAssertNil(copy.passkey)
        XCTAssertEqual(try receiver.reveal(copy.id, for: person), "first")
    }

    func testASharedLoginUpdatesTheSavedOneAndKeepsItsOldPassword() throws {
        let vault = try makeVault()
        let entry = try vault.add(VaultEdit(title: "My name for it", sites: ["https://example.com"], username: "Me@example.com", password: "old", oneTimeCode: Self.code))
        let shared = VaultSharedLogin(VaultItem(title: "Example", sites: ["https://example.com"], username: "me@example.com", password: "new"), includesCode: true)
        XCTAssertEqual(try vault.plan(for: shared), .update(entry, replacesPassword: true))
        let saved = try vault.save(shared)
        XCTAssertEqual(vault.entries.count, 1)
        XCTAssertEqual(saved.title, "My name for it")
        XCTAssertTrue(saved.hasOneTimeCode)
        XCTAssertEqual(try vault.reveal(entry.id, for: person), "new")
        XCTAssertEqual(try vault.revealHistory(entry.id, at: 0, for: person), "old")
    }

    func testASharedCodeJoinsALoginWithoutOne() throws {
        let vault = try makeVault()
        let entry = try vault.add(VaultEdit(sites: ["https://example.com"], username: "me", password: "same"))
        var item = VaultItem(sites: ["https://example.com"], username: "me", password: "same")
        item.apply(VaultEdit(oneTimeCode: Self.code), at: clock.now)
        let shared = VaultSharedLogin(item, includesCode: true)
        XCTAssertEqual(try vault.plan(for: shared), .update(entry, replacesPassword: false))
        XCTAssertTrue(try vault.save(shared).hasOneTimeCode)
        XCTAssertEqual(try vault.details(entry.id, for: person).passwordChanges, [])
    }

    func testOnlyThePersonWithAFreshCheckCanShare() throws {
        let vault = try makeVault()
        let entry = try vault.add(VaultEdit(sites: ["https://example.com"], username: "me", password: "pw"))
        XCTAssertThrowsError(try vault.sharedLogin(entry.id, includesCode: false, for: .agent(id: "a")))
        XCTAssertThrowsError(try vault.sharedLogin(entry.id, includesCode: false, for: .person(PresenceProof(verifiedAt: clock.now - 120))))
        XCTAssertFalse("\(try vault.sharedLogin(entry.id, includesCode: false, for: person))".contains("pw\""))
        let note = try vault.add(VaultEdit(title: "Note", notes: "n"), kind: .note)
        XCTAssertThrowsError(try vault.sharedLogin(note.id, includesCode: false, for: person))
    }

    func testDamagedAndOversizedTextIsRefused() throws {
        let good = try XCTUnwrap(VaultSharedLogin(VaultItem(sites: ["https://example.com"], username: "me", password: "pw"), includesCode: false).text)
        XCTAssertNotNil(VaultSharedLogin(good))
        for bad in ["", "ORIV-LOGIN:1:", "ORIV-LOGIN:1:!!!!", String(good.dropLast(6)), "ORIV-LOGIN:2:" + good.dropFirst(13), Self.code, "https://example.com"] {
            XCTAssertNil(VaultSharedLogin(bad), bad)
        }
        func payload(_ json: String) -> String { "ORIV-LOGIN:1:" + Data(json.utf8).base64EncodedString() }
        XCTAssertNil(VaultSharedLogin(payload(#"{"t":"","s":["javascript:alert(1)"],"u":"me","p":"x"}"#)), "no usable website or name")
        XCTAssertNil(VaultSharedLogin(payload(#"{"t":"Empty","s":[],"u":"","p":""}"#)))
        XCTAssertEqual(VaultSharedLogin(payload(#"{"t":"T","s":[],"u":"me","p":"x","c":"not a code"}"#))?.oneTimeCode, "")
        XCTAssertNil(VaultSharedLogin(VaultItem(title: "Long", username: "me", password: String(repeating: "x", count: 1200)), includesCode: false).text)
    }
}
