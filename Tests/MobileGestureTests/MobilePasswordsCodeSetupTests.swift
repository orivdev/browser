import BrowserEngine
import CoreImage
import OrivVault
import SwiftUI
import UIKit
import XCTest
@testable import OrivMobile

@MainActor private final class ApprovingPresence: PasswordPresence {
    func verify(reason: String) async -> PresenceProof? { PresenceProof(verifiedAt: .now) }
}

/// Verification codes from screenshots of Google Authenticator and from setup links, on iPhone.
@MainActor final class MobilePasswordsCodeSetupTests: XCTestCase {
    /// Three accounts over two QR codes, as in the Mac tests.
    static let parts = [
        "otpauth-migration://offline?data=CioKFAEBAQEBAQEBAQEBAQEBAQEBAQEBEgRvY3RvGgZHaXRIdWIgASgBMAIKNgoUAgICAgICAgICAgICAgICAgICAgISD2FubkBleGFtcGxlLmNvbRoHRXhhbXBsZSABKAEwAhABGAIgACgH",
        "otpauth-migration://offline?data=Ci0KFAMDAwMDAwMDAwMDAwMDAwMDAwMDEgJibxoLRXhhbXBsZSBPcmcgASgCMAIQARgCIAEoBw%3D%3D",
    ]
    private static let link = "otpauth://totp/Example:ann?secret=JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP&issuer=Example"

    private func screenshot(_ text: String) throws -> Data {
        let filter = try XCTUnwrap(CIFilter(name: "CIQRCodeGenerator"))
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        let code = try XCTUnwrap(filter.outputImage).transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let screen = CIImage(color: .white).cropped(to: CGRect(x: -200, y: -700, width: 1170, height: 2200))
        let image = try XCTUnwrap(CIContext().createCGImage(code.composited(over: screen), from: screen.extent))
        return try XCTUnwrap(UIImage(cgImage: image).heicData() ?? UIImage(cgImage: image).pngData())
    }

    private func makePasswords() async throws -> OrivPasswords {
        addTeardownBlock { @MainActor in
            PasswordForms.isEnabled = false
            PasswordForms.handler = nil
        }
        let passwords = OrivPasswords(.testing(presence: ApprovingPresence()))
        passwords.isEnabled = true
        try await eventually("vault opens") { passwords.isReady }
        return passwords
    }

    func testALoginShownNearbyIsReadThenSaved() async throws {
        let passwords = try await makePasswords()
        _ = await passwords.unlockWindow()
        let entry = try XCTUnwrap(passwords.add(VaultEdit(title: "Example", sites: ["https://example.com"], username: "ann", password: "pw", oneTimeCode: Self.link), kind: .login))
        let found = await passwords.sharedLogin(entry, includesCode: true)
        let login = try XCTUnwrap(found)
        XCTAssertNotNil(PasswordsQRCode.image(try XCTUnwrap(login.text)))
        let image = try XCTUnwrap(PasswordsCodeSetupPicture.image(try screenshot(try XCTUnwrap(login.text))))
        XCTAssertEqual(PasswordsCodeScan.texts(in: image).compactMap(VaultSharedLogin.init), [login])

        let receiver = try await makePasswords()
        XCTAssertNil(receiver.plan(for: login), "nothing about the vault while it's locked")
        XCTAssertNil(receiver.save(login))
        _ = await receiver.unlockWindow()
        XCTAssertEqual(receiver.plan(for: login), .new)
        XCTAssertEqual(receiver.save(login)?.username, "ann")
        XCTAssertEqual(receiver.vault.entries.count, 1)
    }

    func testScreenshotsOfAnExportBecomeCodes() async throws {
        let passwords = try await makePasswords()
        _ = await passwords.unlockWindow()
        let collector = PasswordsCodeCollector()
        let pictures = try Self.parts.map(screenshot)
        let image = try XCTUnwrap(PasswordsCodeSetupPicture.image(pictures[0]), "a HEIC screenshot opens")
        XCTAssertEqual([image.width, image.height], [1170, 2200])
        XCTAssertEqual(PasswordsCodeScan.coreImageTexts(in: image), [Self.parts[0]], "the second reader works on its own")
        await collector.read(pictures: pictures)
        XCTAssertTrue(collector.isComplete)
        XCTAssertEqual(collector.note, .init(text: "Found 3 verification codes.", isProblem: false))
        collector.review(with: passwords)
        let result = passwords.save(try XCTUnwrap(collector.arrivals), page: nil)
        XCTAssertEqual(result?.logins.count, 3)
        XCTAssertEqual(passwords.vault.entries.count(where: \.hasOneTimeCode), 3)
    }

    func testASetupLinkWaitsForFaceIDThenShowsTheReview() async throws {
        let passwords = try await makePasswords()
        let collector = PasswordsCodeCollector(page: URL(string: "https://example.com/security"))
        collector.read(Self.link)
        XCTAssertNil(collector.arrivals)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        window.rootViewController = UIHostingController(rootView: NavigationStack {
            MobilePasswordsCodeSetupView(passwords: passwords, collector: collector, open: { _ in }, close: {})
        }.browserAppearance(.light))
        window.makeKeyAndVisible()
        try await eventually("Face ID opens the review", timeout: 15) { passwords.isWindowUnlocked && collector.arrivals != nil }
        XCTAssertEqual(collector.arrivals?.map(\.destination), [.newLogin])
        XCTAssertTrue(passwords.vault.entries.isEmpty, "nothing is saved until the person agrees")
        collector.arrivals?[0].destination = .skip
        passwords.lockWindow()
        try await Task.sleep(for: .milliseconds(300))
        _ = await passwords.unlockWindow()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(collector.arrivals?[0].destination, .skip, "locking keeps the person's choice")
    }

    func testScannerStartFailureFallsBackOnce() {
        var failures = 0
        let coordinator = MobileCodeScanner.Coordinator(found: { _ in XCTFail("no code") }, unavailable: { failures += 1 })
        coordinator.start { throw CocoaError(.fileReadUnknown) }
        coordinator.start { XCTFail("should not restart a failed session") }
        XCTAssertEqual(failures, 1)
    }

    func testWithoutACameraPicturesStillWork() async {
        let access = await MobileCodeScanner.access()
        #if targetEnvironment(simulator)
        XCTAssertEqual(access, .unavailable)
        #endif
    }
}
