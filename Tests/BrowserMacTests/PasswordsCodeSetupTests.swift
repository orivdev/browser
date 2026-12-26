import AppKit
import BrowserEngine
import CoreImage
import OrivVault
import SwiftUI
import WebKit
import XCTest
@testable import PersonalBrowser

@MainActor private final class ApprovingPresence: PasswordPresence {
    func verify(reason: String) async -> PresenceProof? { PresenceProof(verifiedAt: .now) }
}

/// Verification codes from pictures, setup links and Google Authenticator's export.
@MainActor final class PasswordsCodeSetupTests: BackgroundUITestCase {
    /// Exports made by the same encoder as `AuthenticatorExportTests`: three accounts over two QR codes.
    private static let parts = [
        "otpauth-migration://offline?data=CioKFAEBAQEBAQEBAQEBAQEBAQEBAQEBEgRvY3RvGgZHaXRIdWIgASgBMAIKNgoUAgICAgICAgICAgICAgICAgICAgISD2FubkBleGFtcGxlLmNvbRoHRXhhbXBsZSABKAEwAhABGAIgACgH",
        "otpauth-migration://offline?data=Ci0KFAMDAwMDAwMDAwMDAwMDAwMDAwMDEgJibxoLRXhhbXBsZSBPcmcgASgCMAIQARgCIAEoBw%3D%3D",
    ]
    private static let link = "otpauth://totp/Example:ann?secret=JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP&issuer=Example"

    private func makePasswords() async throws -> OrivPasswords {
        addTeardownBlock { @MainActor in
            PasswordForms.isEnabled = false
            PasswordForms.handler = nil
        }
        let passwords = OrivPasswords(.testing(presence: ApprovingPresence()))
        passwords.isEnabled = true
        try await eventually("vault opens") { passwords.isReady }
        _ = await passwords.unlockWindow()
        return passwords
    }

    private func picture(_ text: String) throws -> Data {
        let filter = try XCTUnwrap(CIFilter(name: "CIQRCodeGenerator"))
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        // A phone screenshot: the QR code sits in the middle of a larger white screen.
        let code = try XCTUnwrap(filter.outputImage).transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let screen = CIImage(color: .white).cropped(to: CGRect(x: -200, y: -700, width: 1170, height: 2200))
        let image = try XCTUnwrap(CIContext().createCGImage(code.composited(over: screen), from: screen.extent))
        return try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    func testOnePageCanHoldSeveralPartsOfAnExport() throws {
        let collector = PasswordsCodeCollector()
        let url = try XCTUnwrap(URL(string: "https://example.com/setup"))
        collector.readPageCodes(Self.parts, url: url)
        XCTAssertTrue(collector.isComplete)
        XCTAssertEqual(collector.collection.setups.count, 3)
        collector.readPageCodes(Self.parts, url: url)
        XCTAssertEqual(collector.note?.text, PasswordsCodeSetupText.repeated)
        XCTAssertEqual(collector.page, url)
    }

    func testAnExportFromPicturesIsReviewedThenSaved() async throws {
        let passwords = try await makePasswords()
        let github = try passwords.vault.add(VaultEdit(sites: ["https://github.com"], username: "octo", password: "pw"))
        let collector = PasswordsCodeCollector()

        await collector.read(pictures: [try picture(Self.parts[1])])
        XCTAssertFalse(collector.isComplete)
        XCTAssertEqual(collector.note?.text, "Read 1 of 2 QR codes, 1 verification code so far. Show the next one to finish.")
        await collector.read(pictures: [try picture(Self.parts[1])])
        XCTAssertEqual(collector.note?.text, PasswordsCodeSetupText.repeated)
        await collector.read(pictures: [try picture(Self.parts[0]), Data("not a picture".utf8)])
        XCTAssertTrue(collector.isComplete)
        XCTAssertEqual(collector.note?.text, "1 of 2 pictures had no setup QR code.")
        XCTAssertTrue(collector.usedPictures)

        collector.review(with: passwords)
        let arrivals = try XCTUnwrap(collector.arrivals)
        XCTAssertEqual(Set(arrivals.map(\.title)), ["GitHub", "Example", "Example Org"])
        XCTAssertEqual(arrivals.first { $0.title == "GitHub" }?.destination, .login(github.id))
        XCTAssertEqual(collector.savingCount, 3)
        XCTAssertFalse(passwords.vault.entries.contains(where: \.hasOneTimeCode), "nothing is saved before the review")
        let result = try XCTUnwrap(passwords.save(arrivals, page: nil))
        XCTAssertEqual(PasswordsCodeSetupText.done(result), "Added 3 verification codes to Oriv Passwords.")
        XCTAssertEqual(passwords.vault.entries.count, 3)
        XCTAssertEqual(passwords.oneTimeCode(try XCTUnwrap(passwords.vault.entries.first { $0.username == "bo" }))?.code.count, 8)

        collector.review(with: passwords)
        XCTAssertEqual(collector.savingCount, 0, "the same export again adds nothing")
        passwords.lockWindow()
        XCTAssertNil(passwords.codeArrivals(for: collector.collection.setups, page: nil))
        XCTAssertNil(passwords.save(arrivals, page: nil))
    }

    func testAnotherQRCodeOrPictureSaysWhyNothingCameIn() async throws {
        let collector = PasswordsCodeCollector()
        collector.read("https://example.com")
        XCTAssertEqual(collector.note, .init(text: PasswordsCodeSetupText.unrecognized, isProblem: true))
        collector.read("otpauth://hotp/x?secret=JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP&counter=1")
        XCTAssertEqual(collector.note, .init(text: PasswordsCodeSetupText.unsupported, isProblem: true))
        await collector.read(pictures: [try picture("https://example.com")])
        XCTAssertEqual(collector.note?.text, "There’s no setup QR code in this picture.")
        XCTAssertFalse(collector.usedPictures)
        XCTAssertTrue(collector.collection.isEmpty)
    }

    func testOneLoginTakesOneCode() throws {
        let one = PasswordsCodeCollector(); one.read(Self.link)
        XCTAssertEqual(PasswordsScanNote.reading(one, action: "Save").link, try XCTUnwrap(OneTimeCodeSetup(Self.link)).link)
        let many = PasswordsCodeCollector(); many.read(Self.parts[0])
        let reading = PasswordsScanNote.reading(many, action: "Save")
        XCTAssertNil(reading.link)
        XCTAssertEqual(reading.note, PasswordsScanNote(text: PasswordsCodeText.manyCodes, isProblem: true))
        let other = PasswordsCodeCollector(); other.read("https://example.com")
        XCTAssertNil(PasswordsScanNote.reading(other, action: "Save").link)
        XCTAssertTrue(PasswordsScanNote.reading(other, action: "Save").note.isProblem)
    }

    func testSetupLinksGoToPasswordsAndOtherLinksDont() throws {
        let setup = PasswordsCodeSetup()
        var shown = 0
        setup.present = { shown += 1 }
        XCTAssertFalse(setup.receive(try XCTUnwrap(URL(string: "https://example.com/otpauth"))))
        XCTAssertNil(setup.pending)
        let page = URL(string: "https://example.com/security")
        XCTAssertTrue(setup.receive(try XCTUnwrap(URL(string: Self.link)), page: page))
        XCTAssertEqual(shown, 1)
        let collector = try XCTUnwrap(setup.take())
        XCTAssertEqual(collector.page, page)
        XCTAssertTrue(collector.isComplete)
        XCTAssertNil(setup.take(), "a link is reviewed once")
        XCTAssertTrue(setup.receive(try XCTUnwrap(URL(string: Self.parts[0]))))
        XCTAssertEqual(setup.take()?.isComplete, false)
        XCTAssertFalse(ExternalAppText.detail(try XCTUnwrap(URL(string: Self.link))).contains("JBSW"))
    }

    func testClickingASetupLinkOnAPageHandsItOver() async throws {
        let session = BrowserSession(dataStore: .nonPersistent(), adBlocker: AdBlocker(defaults: nil), settings: BrowserSettings(defaults: nil))
        defer { session.shutdown() }
        var received: [URL] = []
        session.handleExternalURL = { url, _ in received.append(url) }
        let tab = session.addTab(select: true, load: false)
        let window = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false) // oriv:raw-metric
        window.isReleasedWhenClosed = false
        window.contentView = tab.webView
        defer { window.close() }
        tab.webView.loadHTMLString("<title>Two-factor</title><a href='\(Self.link)'>Set up</a>", baseURL: URL(string: "https://example.com/security"))
        try await eventually("page loads", timeout: 15) { tab.title == "Two-factor" && !tab.isLoading }
        _ = try await tab.webView.callAsyncJavaScript("document.querySelector('a').click()", arguments: [:], in: nil, contentWorld: .page)
        try await eventually("link arrives", timeout: 10) { !received.isEmpty }
        XCTAssertEqual(received.map(\.absoluteString), [Self.link])
        XCTAssertEqual(tab.title, "Two-factor", "the page stays")
        // A page can't open the review on its own.
        _ = try? await tab.webView.callAsyncJavaScript("location.href = 'otpauth://totp/x?secret=JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP'", arguments: [:], in: nil, contentWorld: .page)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(received.count, 1)
    }

    func testTheSheetsInEveryStep() async throws {
        let passwords = try await makePasswords()
        try passwords.vault.add(VaultEdit(title: "GitHub", sites: ["https://github.com"], username: "octo", password: "pw"))
        try passwords.vault.add(VaultEdit(title: "Example", sites: ["https://example.com"], username: "me@example.com",
                                          oneTimeCode: "otpauth://totp/Example?secret=KRSXG5CTMVRXEZLUKRSXG5CTMVRXEZLU"))
        for (name, appearance) in [("light", BrowserAppearance.light), ("dark", BrowserAppearance.dark)] {
            try await attach("codes-1-choose-\(name)", appearance) { PasswordsAddCodesSheet(passwords: passwords) }
            let waiting = PasswordsCodeCollector(); waiting.read(Self.parts[0])
            try await attach("codes-2-google-\(name)", appearance) { PasswordsAddCodesSheet(passwords: passwords, collector: waiting, guide: .google) }
            try await attach("codes-3-microsoft-\(name)", appearance) { PasswordsAddCodesSheet(passwords: passwords, guide: .microsoft) }
            let ready = PasswordsCodeCollector(); Self.parts.forEach { ready.read($0) }
            let step = PasswordsAddCodesSheet.step(for: ready, passwords: passwords)
            XCTAssertEqual(step, .review)
            if let example = ready.arrivals?.firstIndex(where: { $0.title == "Example" }), let id = ready.arrivals?[example].suggestions.first {
                ready.arrivals?[example].destination = .login(id)
            }
            try await attach("codes-4-review-\(name)", appearance) { PasswordsAddCodesSheet(passwords: passwords, collector: ready, step: step) }
            let many = PasswordsCodeCollector()
            for index in 0..<12 { many.read(try XCTUnwrap(OneTimeCodeSetup(secret: Data(repeating: UInt8(40 + index), count: 20), issuer: "Site \(index + 1)", account: "me@example.com")).link) }
            let manyStep = PasswordsAddCodesSheet.step(for: many, passwords: passwords)
            try await attach("codes-6-many-\(name)", appearance) { PasswordsAddCodesSheet(passwords: passwords, collector: many, step: manyStep) }
            let id = try XCTUnwrap(passwords.vault.entries.first { $0.hasOneTimeCode }?.id)
            try await attach("codes-5-done-\(name)", appearance) {
                PasswordsAddCodesSheet(passwords: passwords, collector: ready, step: .done(VaultCodeSaveResult(logins: [id])))
            }
        }
    }

    private func attach<V: View>(_ name: String, _ appearance: BrowserAppearance, @ViewBuilder _ content: () -> V) async throws {
        let host = NSHostingView(rootView: content().fixedSize().browserAppearance(appearance))
        host.appearance = NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)
        let window = BackgroundUIMode.Window(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        BackgroundUIMode.show(window, key: true)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertGreaterThan(host.fittingSize.height, 120)
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let attachment = XCTAttachment(data: try XCTUnwrap(rep.representation(using: .png, properties: [:])), uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
