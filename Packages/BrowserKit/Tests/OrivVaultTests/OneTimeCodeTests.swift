import Foundation
@testable import OrivVault
import XCTest

final class OneTimeCodeTests: XCTestCase {
    private func setup(_ ascii: String, _ algorithm: OneTimeCodeSetup.Algorithm) -> OneTimeCodeSetup {
        OneTimeCodeSetup(secret: Data(ascii.utf8), algorithm: algorithm, digits: 8)!
    }

    func testCodesAboutToRunOutWaitForTheNextOne() {
        let code = VaultOneTimeCode(code: "123456", expiresAt: Date(timeIntervalSince1970: 60), period: 30)
        XCTAssertNil(code.fillDelay(at: Date(timeIntervalSince1970: 31)))
        XCTAssertNil(code.fillDelay(at: Date(timeIntervalSince1970: 57)))
        XCTAssertEqual(try XCTUnwrap(code.fillDelay(at: Date(timeIntervalSince1970: 58))), 2.05, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(code.fillDelay(at: Date(timeIntervalSince1970: 61))), 0.05, accuracy: 0.001)
    }

    func testRFC6238Vectors() {
        let sha1 = setup("12345678901234567890", .sha1)
        let sha256 = setup("12345678901234567890123456789012", .sha256)
        let sha512 = setup("1234567890123456789012345678901234567890123456789012345678901234", .sha512)
        let vectors: [(TimeInterval, String, String, String)] = [
            (59, "94287082", "46119246", "90693936"),
            (1111111109, "07081804", "68084774", "25091201"),
            (1234567890, "89005924", "91819424", "93441116"),
            (2000000000, "69279037", "90698825", "38618901"),
        ]
        for (time, a, b, c) in vectors {
            let date = Date(timeIntervalSince1970: time)
            XCTAssertEqual(sha1.code(at: date), a)
            XCTAssertEqual(sha256.code(at: date), b)
            XCTAssertEqual(sha512.code(at: date), c)
        }
        XCTAssertEqual(sha1.expiry(after: Date(timeIntervalSince1970: 59)), Date(timeIntervalSince1970: 60))
    }

    func testReadsLinksAndSetupKeysAndWritesACanonicalLink() throws {
        let link = try XCTUnwrap(OneTimeCodeSetup("otpauth://totp/GitHub:octo%40example.com?secret=JBSWY3DPEHPK3PXP&issuer=GitHub"))
        XCTAssertEqual(link.issuer, "GitHub")
        XCTAssertEqual(link.account, "octo@example.com")
        XCTAssertEqual(link.digits, 6)
        XCTAssertEqual(OneTimeCodeSetup(link.link), link, "the stored link reads back the same")
        XCTAssertTrue(link.link.hasPrefix("otpauth://totp/GitHub:octo@example.com?secret=JBSWY3DPEHPK3PXP"))

        let typed = try XCTUnwrap(OneTimeCodeSetup("jbsw y3dp-ehpk 3pxp"))
        XCTAssertEqual(typed.secret, link.secret)
        XCTAssertEqual(typed.code(at: Date(timeIntervalSince1970: 0)), link.code(at: Date(timeIntervalSince1970: 0)))

        let custom = try XCTUnwrap(OneTimeCodeSetup("otpauth://totp/x?secret=JBSWY3DPEHPK3PXP&algorithm=sha256&digits=8&period=60"))
        XCTAssertEqual(custom.algorithm, .sha256)
        XCTAssertEqual(custom.period, 60)
        XCTAssertEqual(OneTimeCodeSetup(custom.link), custom)

        for bad in ["", "not a key!", "JBSW", "otpauth://hotp/x?secret=JBSWY3DPEHPK3PXP&counter=1",
                    "otpauth://totp/x?secret=JBSWY3DPEHPK3PXP&algorithm=MD5", "otpauth://totp/x?secret=JBSWY3DPEHPK3PXP&digits=12",
                    "https://example.com"] {
            XCTAssertNil(OneTimeCodeSetup(bad), bad)
        }
        XCTAssertFalse(String(describing: link).contains("JBSW"))
        XCTAssertEqual(Base32.encode(Base32.decode("JBSWY3DPEHPK3PXP")!), "JBSWY3DPEHPK3PXP")
    }
}
