import Foundation
@testable import OrivVault
import XCTest

final class VaultCryptoTests: XCTestCase {
    private func sample(password: String = "correct-Horse-7battery") -> VaultItem {
        VaultItem(title: "GitHub", sites: ["https://github.com"], username: "octo", password: password, notes: "backup codes in drawer")
    }

    func testSealedItemsOpenWithTheirKeyAndHideEveryField() throws {
        let key = VaultKey.generate()
        let item = sample()
        let sealed = try SealedItem.seal(item, with: key)
        XCTAssertEqual(try sealed.open(with: key), item)
        XCTAssertEqual(sealed.id, item.id)
        XCTAssertEqual(sealed.keyID, key.identifier)
        for secret in ["correct-Horse-7battery", "GitHub", "github.com", "octo", "drawer"] {
            XCTAssertNil(sealed.ciphertext.range(of: Data(secret.utf8)), "\(secret) leaked into ciphertext")
        }
    }

    func testPaddingHidesPasswordLength() throws {
        let key = VaultKey.generate()
        let short = try SealedItem.seal(sample(password: "abcd"), with: key)
        let long = try SealedItem.seal(sample(password: String(repeating: "x", count: 60)), with: key)
        XCTAssertEqual(short.ciphertext.count, long.ciphertext.count)
    }

    func testOpeningRejectsOtherKeysTamperingAndMovedRecords() throws {
        let key = VaultKey.generate()
        let sealed = try SealedItem.seal(sample(), with: key)
        XCTAssertThrowsError(try sealed.open(with: .generate())) { XCTAssertEqual($0 as? VaultCryptoError, .wrongKey) }

        var bytes = sealed.ciphertext
        bytes[bytes.count / 2] ^= 0x01
        let tampered = SealedItem(id: sealed.id, format: sealed.format, keyID: sealed.keyID, ciphertext: bytes)
        XCTAssertThrowsError(try tampered.open(with: key)) { XCTAssertEqual($0 as? VaultCryptoError, .damaged) }

        let moved = SealedItem(id: UUID(), format: sealed.format, keyID: sealed.keyID, ciphertext: sealed.ciphertext)
        XCTAssertThrowsError(try moved.open(with: key)) { XCTAssertEqual($0 as? VaultCryptoError, .damaged) }

        let future = SealedItem(id: sealed.id, format: 99, keyID: sealed.keyID, ciphertext: sealed.ciphertext)
        XCTAssertThrowsError(try future.open(with: key)) { XCTAssertEqual($0 as? VaultCryptoError, .unsupportedFormat(99)) }
    }

    func testKeysRoundTripThroughRawBytes() throws {
        let key = VaultKey.generate()
        let copy = try VaultKey(rawRepresentation: key.rawRepresentation)
        XCTAssertEqual(copy.identifier, key.identifier)
        XCTAssertNotEqual(VaultKey.generate().identifier, key.identifier)
        XCTAssertThrowsError(try VaultKey(rawRepresentation: Data(count: 16))) { XCTAssertEqual($0 as? VaultCryptoError, .invalidKey) }
    }

    func testLoggingAndDumpingNeverShowSecrets() {
        var item = sample()
        item.apply(VaultEdit(password: "second-Pass-9word"), at: .now)
        let credential = VaultCredential(itemID: item.id, origin: "https://github.com", username: "octo", password: "second-Pass-9word")
        let edit = VaultEdit(password: "third-Pass-9word")
        let key = VaultKey.generate()
        let recovery = RecoveryKey.generate()
        var dumped = ""
        dump(item, to: &dumped)
        dump(credential, to: &dumped)
        dump(edit, to: &dumped)
        dump(key, to: &dumped)
        dump(recovery, to: &dumped)
        let texts = [String(describing: item), String(reflecting: item), String(describing: credential),
                     String(reflecting: credential), String(describing: edit), String(describing: item.passwordHistory),
                     String(describing: key), String(describing: recovery), dumped]
        for text in texts {
            for secret in ["correct-Horse-7battery", "second-Pass-9word", "third-Pass-9word", "drawer", recovery.displayString] {
                XCTAssertFalse(text.contains(secret), "\(text) shows a secret")
            }
        }
    }
}

final class RecoveryKeyTests: XCTestCase {
    func testCodesAreSevenGroupsOfFourUnambiguousCharacters() {
        let code = RecoveryKey.generate().displayString
        let groups = code.split(separator: "-")
        XCTAssertEqual(groups.count, 7)
        XCTAssertTrue(groups.allSatisfy { $0.count == 4 })
        XCTAssertTrue(code.allSatisfy { $0 == "-" || RecoveryKey.alphabet.contains($0) })
        XCTAssertNotEqual(code, RecoveryKey.generate().displayString)
    }

    func testTypedCodesReadBackForgivingCaseSpacingAndLookAlikes() throws {
        let key = RecoveryKey(entropy: Data((0..<16).map { UInt8($0 * 17) }))
        let code = key.displayString
        XCTAssertEqual(RecoveryKey(code), key)
        XCTAssertEqual(RecoveryKey(code.lowercased().replacingOccurrences(of: "-", with: " ")), key)
        XCTAssertEqual(RecoveryKey(code.replacingOccurrences(of: "0", with: "O").replacingOccurrences(of: "1", with: "l")), key)
        for _ in 0..<50 {
            let random = RecoveryKey.generate()
            XCTAssertEqual(RecoveryKey(random.displayString), random)
        }
    }

    func testTyposAndWrongLengthsAreRejected() {
        let key = RecoveryKey(entropy: Data((0..<16).map { UInt8($0 * 17) }))
        let code = Array(key.displayString)
        var rejected = 0
        var tried = 0
        for position in code.indices where code[position] != "-" {
            for replacement in RecoveryKey.alphabet where replacement != code[position] {
                var typo = code
                typo[position] = replacement
                tried += 1
                if RecoveryKey(String(typo)) == nil { rejected += 1 }
            }
        }
        XCTAssertGreaterThan(Double(rejected) / Double(tried), 0.99, "the check catches nearly every one-character typo")
        XCTAssertNil(RecoveryKey(String(code.dropLast())))
        XCTAssertNil(RecoveryKey(String(code) + "A"))
        XCTAssertNil(RecoveryKey("not a code"))
        XCTAssertNil(RecoveryKey(""))
    }

    func testRecoveryKeyUnwrapsOnlyItsOwnCopyOfTheVaultKey() throws {
        let vaultKey = VaultKey.generate()
        let recovery = RecoveryKey.generate()
        let wrapped = try recovery.wrap(vaultKey)
        XCTAssertEqual(wrapped.keyID, vaultKey.identifier)
        XCTAssertNil(wrapped.ciphertext.range(of: vaultKey.rawRepresentation))
        XCTAssertEqual(try recovery.unwrap(wrapped).rawRepresentation, vaultKey.rawRepresentation)
        XCTAssertThrowsError(try RecoveryKey.generate().unwrap(wrapped)) { XCTAssertEqual($0 as? VaultCryptoError, .wrongKey) }
        let relabeled = WrappedVaultKey(format: wrapped.format, keyID: "0000000000000000", ciphertext: wrapped.ciphertext)
        XCTAssertThrowsError(try recovery.unwrap(relabeled))
        let decoded = try JSONDecoder().decode(WrappedVaultKey.self, from: JSONEncoder().encode(wrapped))
        XCTAssertEqual(try recovery.unwrap(decoded).identifier, vaultKey.identifier)
    }
}

final class PasswordGeneratorTests: XCTestCase {
    func testStrongPasswordsHaveThreeGroupsOneCapitalAndOneDigit() throws {
        var seen = Set<String>()
        let shape = try NSRegularExpression(pattern: "^[A-Za-z0-9]{6}-[A-Za-z0-9]{6}-[A-Za-z0-9]{6}$")
        for _ in 0..<500 {
            let password = PasswordGenerator.strongPassword()
            XCTAssertEqual(password.count, 20)
            XCTAssertNotNil(shape.firstMatch(in: password, range: NSRange(password.startIndex..., in: password)), password)
            XCTAssertEqual(password.filter(\.isUppercase).count, 1, password)
            XCTAssertEqual(password.filter(\.isNumber).count, 1, password)
            XCTAssertFalse(password.contains { "01l".contains($0) }, "no 0, 1 or l, so O, I and L read unambiguously in \(password)")
            seen.insert(password)
        }
        XCTAssertEqual(seen.count, 500)
    }
}
