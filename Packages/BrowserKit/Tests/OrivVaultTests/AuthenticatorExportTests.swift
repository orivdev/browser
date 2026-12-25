import Foundation
@testable import OrivVault
import XCTest

/// Builds the protobuf Google Authenticator puts in its export QR codes.
enum ExportFixture {
    struct Account {
        var secret = Data("12345678901234567890".utf8), name = "", issuer = "", algorithm = 1, digits = 1, type = 2
    }

    private static func varint(_ value: Int) -> Data {
        var rest = UInt64(bitPattern: Int64(value)), data = Data()
        repeat {
            let byte = UInt8(rest & 0x7f)
            rest >>= 7
            data.append(rest == 0 ? byte : byte | 0x80)
        } while rest != 0
        return data
    }

    private static func field(_ number: Int, _ value: Int) -> Data { varint(number << 3) + varint(value) }
    private static func field(_ number: Int, _ value: Data) -> Data { varint(number << 3 | 2) + varint(value.count) + value }

    static func link(_ accounts: [Account], index: Int = 0, count: Int = 1, batch: Int = -7) -> String {
        var payload = Data()
        for account in accounts {
            payload += field(1, field(1, account.secret) + field(2, Data(account.name.utf8)) + field(3, Data(account.issuer.utf8))
                             + field(4, account.algorithm) + field(5, account.digits) + field(6, account.type))
        }
        payload += field(2, 1) + field(3, count) + field(4, index) + field(5, batch)
        var components = URLComponents(string: "otpauth-migration://offline")!
        components.percentEncodedQuery = "data=" + payload.base64EncodedString()
            .addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        return components.string!
    }
}

final class AuthenticatorExportTests: XCTestCase {
    /// A widely published sample, with its account moved to example.com, so the format isn't only checked against this file's own encoder.
    func testAPublishedSample() throws {
        let export = try XCTUnwrap(AuthenticatorExport("otpauth-migration://offline?data=CjIKCkhlbGxvId6tvu8SGUV4YW1wbGU6YWxpY2VAZXhhbXBsZS5jb20aB0V4YW1wbGUgASgBMAIQARgBIAAo6%2BCSivv%2F%2F%2F%2F%2FAQ%3D%3D"))
        XCTAssertEqual(export.setups.count, 1)
        XCTAssertEqual(export.setups[0].secret, Data("Hello!".utf8) + Data([0xde, 0xad, 0xbe, 0xef]))
        XCTAssertEqual(export.setups[0].issuer, "Example")
        XCTAssertEqual(export.setups[0].account, "alice@example.com")
        XCTAssertEqual([export.index, export.count, export.unsupported], [0, 1, 0])
    }

    func testSettingsNamesAndAccountsOrivCantUse() throws {
        let link = ExportFixture.link([
            .init(name: "GitHub:octo", issuer: "", algorithm: 2, digits: 2),
            .init(name: "ann@example.com", issuer: "Example", algorithm: 0, digits: 0, type: 0),
            .init(name: "Counter", type: 1),
            .init(name: "MD5", algorithm: 4),
            .init(secret: Data([1, 2, 3]), name: "Short"),
        ])
        let export = try XCTUnwrap(AuthenticatorExport(link))
        XCTAssertEqual(export.unsupported, 3)
        XCTAssertEqual(export.setups.map(\.issuer), ["GitHub", "Example"])
        XCTAssertEqual(export.setups.map(\.account), ["octo", "ann@example.com"])
        XCTAssertEqual(export.setups.map(\.algorithm), [.sha256, .sha1])
        XCTAssertEqual(export.setups.map(\.digits), [8, 6])
        XCTAssertEqual(export.setups.map(\.period), [30, 30])
        XCTAssertFalse("\(export) \(String(reflecting: export))".contains("12345678"), "a description never shows a secret")
    }

    func testDamagedLinksAreRefused() {
        let good = ExportFixture.link([.init(name: "ann", issuer: "Example")])
        XCTAssertNotNil(AuthenticatorExport(good))
        for bad in ["", "otpauth-migration://offline", "otpauth-migration://offline?data=", "otpauth-migration://offline?data=%%%",
                    "otpauth-migration://elsewhere?data=CgA", "otpauth://totp/x?secret=ABC", String(good.dropLast(40)),
                    // A length far past the end, a varint that never ends, and field 0.
                    "otpauth-migration://offline?data=" + Data([0x0a, 0xff, 0xff, 0xff, 0xff, 0x7f]).base64EncodedString(),
                    "otpauth-migration://offline?data=" + Data(repeating: 0xff, count: 24).base64EncodedString(),
                    "otpauth-migration://offline?data=" + Data([0x02, 0x00]).base64EncodedString()] {
            XCTAssertNil(AuthenticatorExport(bad), bad)
        }
    }

    func testRandomBytesNeverCrash() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<2_000 {
            let bytes = (0..<Int.random(in: 0...80, using: &generator)).map { _ in UInt8.random(in: 0...255, using: &generator) }
            _ = AuthenticatorExport("otpauth-migration://offline?data=" + Data(bytes).base64EncodedString())
        }
    }

    func testAnExportInPartsIsCompleteOnceEveryPartIsRead() {
        func part(_ index: Int, _ byte: UInt8) -> String {
            ExportFixture.link([.init(secret: Data(repeating: byte, count: 20), name: "a\(index)", issuer: "Example")], index: index, count: 3)
        }
        var collection = OneTimeCodeCollection()
        XCTAssertEqual(collection.add(part(2, 3)), .added)
        XCTAssertEqual(collection.add(part(2, 3)), .repeated)
        XCTAssertEqual([collection.partsRead, collection.partsTotal], [1, 3])
        XCTAssertFalse(collection.isComplete)
        XCTAssertEqual(collection.add(part(0, 1)), .added)
        XCTAssertEqual(collection.add(part(1, 2)), .added)
        XCTAssertTrue(collection.isComplete)
        XCTAssertEqual(collection.setups.count, 3)
    }

    func testPlainSetupLinksJoinTheCollectionOnce() {
        var collection = OneTimeCodeCollection()
        let link = "otpauth://totp/Example:ann?secret=JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP&issuer=Example"
        XCTAssertEqual(collection.add(link), .added)
        XCTAssertTrue(collection.isComplete)
        XCTAssertEqual(collection.add(link.replacingOccurrences(of: "ann", with: "bo")), .repeated, "the same secret makes the same codes")
        XCTAssertEqual(collection.add("https://example.com"), .unrecognized)
        XCTAssertEqual(collection.add("otpauth://hotp/x?secret=JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP&counter=1"), .unsupported)
        XCTAssertEqual(collection.setups.count, 1)
    }

    func testCameraCountsEachUnsupportedSetupOnlyOnce() {
        var collection = OneTimeCodeCollection()
        let first = "otpauth://hotp/Mail:kim?secret=KRSXG5CTMVRXEZLU&counter=1"
        XCTAssertEqual(collection.add(first), .unsupported)
        XCTAssertEqual(collection.add("otpauth://hotp/Bank:sam?secret=JBSWY3DPEHPK3PXP&counter=1"), .unsupported)
        XCTAssertEqual(collection.add(first), .repeated)
        XCTAssertEqual(collection.unsupported, 2)
        XCTAssertTrue(collection.setups.isEmpty)
    }

    func testReviewCountsUnsupportedCodesAlongsideSupportedOnes() {
        var collection = OneTimeCodeCollection()
        XCTAssertEqual(collection.add("otpauth://totp/Demo:sam?secret=JBSWY3DPEHPK3PXP"), .added)
        XCTAssertEqual(collection.add("otpauth://hotp/Mail:kim?secret=KRSXG5CTMVRXEZLU&counter=1"), .unsupported)
        XCTAssertEqual(collection.setups.count, 1)
        XCTAssertEqual(collection.unsupported, 1, "The review should count the omitted counter-based code")
    }
}

@MainActor final class VaultCodeArrivalTests: XCTestCase {
    private func makeVault() throws -> Vault {
        let vault = Vault(storage: MemoryVaultStorage())
        try vault.unlock(with: .generate())
        return vault
    }

    private func setup(_ issuer: String, _ account: String, _ byte: UInt8 = 1) throws -> OneTimeCodeSetup {
        try XCTUnwrap(OneTimeCodeSetup(secret: Data(repeating: byte, count: 20), issuer: issuer, account: account))
    }

    func testACodeJoinsTheLoginWithTheSameSiteAndUserName() throws {
        let vault = try makeVault()
        let octo = try vault.add(VaultEdit(title: "Code host", sites: ["https://github.com"], username: "octo", password: "a"))
        let work = try vault.add(VaultEdit(sites: ["https://github.com"], username: "work", password: "b"))
        try vault.add(VaultEdit(sites: ["https://example.com"], username: "octo", password: "c"))
        let arrivals = try vault.codeArrivals(for: [setup("GitHub", "OCTO")])
        XCTAssertEqual(arrivals[0].destination, .login(octo.id))
        XCTAssertEqual(arrivals[0].suggestions, [octo.id, work.id])
        XCTAssertEqual(try vault.save(arrivals).logins, [octo.id])
        XCTAssertEqual(vault.entry(octo.id)?.hasOneTimeCode, true)
        XCTAssertEqual(vault.item(octo.id)?.password, "a")
    }

    func testADifferentUserNameNeedsThePersonUnlessTheWebsiteSentTheCode() throws {
        let vault = try makeVault()
        let login = try vault.add(VaultEdit(sites: ["https://github.com"], username: "me@example.com", password: "a"))
        XCTAssertEqual(try vault.codeArrivals(for: [setup("GitHub", "octo")])[0].destination, .newLogin)
        XCTAssertEqual(try vault.codeArrivals(for: [setup("GitHub", "octo")])[0].suggestions, [login.id])
        XCTAssertEqual(try vault.codeArrivals(for: [setup("GitHub", "octo")], page: URL(string: "https://github.com/settings"))[0].destination,
                       .login(login.id))
        XCTAssertEqual(try vault.codeArrivals(for: [setup("GitHub", "")])[0].destination, .login(login.id))
    }

    func testACodeThatsAlreadySavedIsSkippedAndNoSavedCodeIsReplacedUnasked() throws {
        let vault = try makeVault()
        let login = try vault.add(VaultEdit(sites: ["https://github.com"], username: "octo", oneTimeCode: setup("GitHub", "octo", 1).link))
        let arrivals = try vault.codeArrivals(for: [setup("Renamed", "x", 1), setup("GitHub", "octo", 2)])
        XCTAssertTrue(arrivals[0].isAlreadySaved)
        XCTAssertEqual(arrivals.map(\.destination), [.skip, .newLogin])
        XCTAssertEqual(arrivals[1].suggestions, [login.id])
        XCTAssertEqual(try vault.save(arrivals).logins.count, 1)
        XCTAssertEqual(vault.item(login.id)?.oneTimeCode, try setup("GitHub", "octo", 1).link)
    }

    func testReviewCanSkipOneCodeAndExplicitlyChangeAnother() throws {
        let vault = try makeVault()
        let previous = try setup("Demo", "sam", 1)
        let replacement = try setup("Demo", "sam", 2)
        let entry = try vault.add(VaultEdit(title: "Demo", username: "sam", password: "saved", oneTimeCode: previous.link))
        var arrivals = try vault.codeArrivals(for: [replacement, setup("Mail", "sam", 3)])
        XCTAssertEqual(arrivals.map(\.destination), [.newLogin, .newLogin])
        arrivals[0].destination = .login(entry.id)
        arrivals[1].destination = .skip
        XCTAssertEqual(vault.item(entry.id)?.oneTimeCode, previous.link)
        XCTAssertEqual(try vault.save(arrivals).logins, [entry.id])
        XCTAssertEqual(vault.entries.count, 1)
        XCTAssertEqual(vault.item(entry.id)?.oneTimeCode, replacement.link)
        XCTAssertEqual(vault.item(entry.id)?.password, "saved")
    }

    func testReviewChecksEveryDestinationBeforeWriting() throws {
        let vault = try makeVault()
        let login = try vault.add(VaultEdit(title: "Example", username: "user"))
        var arrivals = try vault.codeArrivals(for: [setup("Other", "user"), setup("Example", "user", 2)])
        XCTAssertEqual(arrivals.map(\.destination), [.newLogin, .login(login.id)])
        arrivals[0].destination = .login(login.id)
        XCTAssertThrowsError(try vault.save(arrivals))
        XCTAssertEqual(vault.entry(login.id)?.hasOneTimeCode, false)
        arrivals[0].destination = .newLogin
        try vault.moveToRecentlyDeleted(login.id)
        XCTAssertThrowsError(try vault.save(arrivals))
        XCTAssertTrue(vault.entries.isEmpty, "a stale review must not partially save the batch")
        XCTAssertEqual(vault.entry(login.id)?.hasOneTimeCode, false)
    }

    func testTwoCodesNeverTakeTheSameLogin() throws {
        let vault = try makeVault()
        let login = try vault.add(VaultEdit(sites: ["https://github.com"], username: "octo", password: "a"))
        let arrivals = try vault.codeArrivals(for: [setup("GitHub", "octo", 1), setup("GitHub", "octo", 2)])
        XCTAssertEqual(arrivals.map(\.destination), [.login(login.id), .newLogin])
    }

    func testANewLoginKeepsItsNameAndWebsite() throws {
        let vault = try makeVault()
        try vault.save(try vault.codeArrivals(for: [setup("Example", "ann", 1), setup("gitlab.com", "bo", 2)]))
        XCTAssertEqual(vault.entries.map(\.title).sorted(), ["Example", "gitlab.com"])
        XCTAssertEqual(vault.entries.first { $0.username == "bo" }?.sites, ["https://gitlab.com"])
        XCTAssertEqual(vault.entries.first { $0.username == "ann" }?.sites, [])
        let page = try XCTUnwrap(URL(string: "https://accounts.example.org/2fa?step=1"))
        try vault.save(try vault.codeArrivals(for: [setup("Org", "cy", 3)], page: page), page: page)
        XCTAssertEqual(vault.entries.first { $0.username == "cy" }?.sites, ["https://accounts.example.org"])
    }

    func testDeletedLoginsAndNotesAreLeftAlone() throws {
        let vault = try makeVault()
        let old = try vault.add(VaultEdit(sites: ["https://github.com"], username: "octo", oneTimeCode: setup("GitHub", "octo").link))
        try vault.moveToRecentlyDeleted(old.id)
        try vault.add(VaultEdit(title: "GitHub"), kind: .note)
        let arrival = try vault.codeArrivals(for: [setup("GitHub", "octo")])[0]
        XCTAssertEqual(arrival.destination, .newLogin)
        XCTAssertEqual(arrival.suggestions, [])
    }

    func testALockedVaultPlansAndSavesNothing() throws {
        let vault = try makeVault()
        let arrivals = try vault.codeArrivals(for: [setup("GitHub", "octo")])
        vault.lock()
        XCTAssertThrowsError(try vault.codeArrivals(for: [setup("GitHub", "octo")]))
        XCTAssertThrowsError(try vault.save(arrivals))
    }
}
