import AppKit
import BrowserEngine
import OrivVault
import SwiftUI
import XCTest
@testable import PersonalBrowser

@MainActor private final class CountingPresence: PasswordPresence {
    var checks = 0
    var answers = true
    func verify(reason: String) async -> PresenceProof? {
        checks += 1
        return answers ? PresenceProof(verifiedAt: .now) : nil
    }
}

/// The Passwords list's order, clearing old passwords, sharing one login, and the menu bar.
@MainActor final class PasswordsEverydayTests: BackgroundUITestCase {
    private let presence = CountingPresence()
    private static let code = "otpauth://totp/Example:me?secret=JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP&issuer=Example"

    private func makePasswords(defaults: UserDefaults? = nil) async throws -> OrivPasswords {
        addTeardownBlock { @MainActor in
            PasswordForms.isEnabled = false
            PasswordForms.handler = nil
        }
        var configuration = OrivPasswords.Configuration.testing(presence: presence)
        configuration.defaults = defaults
        let passwords = OrivPasswords(configuration)
        passwords.isEnabled = true
        try await eventually("vault opens") { passwords.isReady }
        _ = await passwords.unlockWindow()
        return passwords
    }

    private func makeDefaults() throws -> UserDefaults {
        let name = "passwords-everyday-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    func testTheOrderIsRememberedAndChangesTheList() async throws {
        let defaults = try makeDefaults()
        let passwords = try await makePasswords(defaults: defaults)
        passwords.add(VaultEdit(title: "Beta", sites: ["https://a.example.com"]), kind: .login)
        passwords.add(VaultEdit(title: "Alpha", sites: ["https://b.example.com"]), kind: .login)
        XCTAssertEqual(passwords.sortedEntries.map(\.title), ["Alpha", "Beta"])
        passwords.sort = .website
        XCTAssertEqual(passwords.sortedEntries.map(\.title), ["Beta", "Alpha"])
        let next = OrivPasswords({ var c = OrivPasswords.Configuration.testing(presence: presence); c.defaults = defaults; return c }())
        XCTAssertEqual(next.sort, .website)
        next.isEnabled = false
    }

    func testClearingHistoryNeedsTheWindowUnlocked() async throws {
        let passwords = try await makePasswords()
        let entry = try XCTUnwrap(passwords.add(VaultEdit(title: "Example", password: "one"), kind: .login))
        passwords.update(entry, with: VaultEdit(password: "two"))
        XCTAssertEqual(passwords.details(entry.id)?.passwordChanges.count, 1)
        passwords.lockWindow()
        XCTAssertFalse(passwords.clearHistory(entry))
        _ = await passwords.unlockWindow()
        XCTAssertEqual(passwords.details(entry.id)?.passwordChanges.count, 1)
        XCTAssertTrue(passwords.clearHistory(entry))
        XCTAssertEqual(passwords.details(entry.id)?.passwordChanges, [])
    }

    func testASharedLoginCanBeReadBackFromItsQRCode() async throws {
        let passwords = try await makePasswords()
        let entry = try XCTUnwrap(passwords.add(VaultEdit(title: "Example", sites: ["https://example.com"], username: "me@example.com",
                                                          password: String(repeating: "Long-pass phrase 9! ", count: 24), oneTimeCode: Self.code), kind: .login))
        for includesCode in [false, true] {
            let found = await passwords.sharedLogin(entry, includesCode: includesCode)
            let login = try XCTUnwrap(found)
            XCTAssertEqual(login.oneTimeCode.isEmpty, !includesCode)
            let image = try XCTUnwrap(PasswordsQRCode.image(XCTUnwrap(login.text)))
            // As large as the card draws it on a Retina screen.
            let side = 520
            let context = try XCTUnwrap(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            let texts = PasswordsCodeScan.texts(in: try XCTUnwrap(context.makeImage()))
            XCTAssertEqual(texts.compactMap(VaultSharedLogin.init), [login])
        }
        passwords.lockWindow()
        let locked = await passwords.sharedLogin(entry, includesCode: false)
        XCTAssertNil(locked)
        _ = await passwords.unlockWindow()
        let saved = passwords.save(try XCTUnwrap(VaultSharedLogin("ORIV-LOGIN:1:" + Data(#"{"t":"","s":["https://new.example.com"],"u":"ann","p":"x"}"#.utf8).base64EncodedString())))
        XCTAssertEqual(saved?.title, "new.example.com")
    }

    func testShareCodeHidesAfterOneMinute() async throws {
        let passwords = try await makePasswords()
        let entry = try XCTUnwrap(passwords.add(VaultEdit(title: "Demo", username: "sam", password: "sample"), kind: .login))
        let host = NSHostingView(rootView: PasswordShareCode(entry: entry, passwords: passwords)
            .frame(width: 420).fixedSize().browserAppearance(.light))
        let window = BackgroundUIMode.Window(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        BackgroundUIMode.show(window, key: true)
        defer { window.close() }

        // Read only this synthetic view, in memory. Never capture a display or write an attachment.
        func visible() throws -> Bool {
            host.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            return PasswordsCodeScan.texts(in: try XCTUnwrap(rep.cgImage))
                .compactMap(VaultSharedLogin.init).contains { $0.username == "sam" }
        }
        try await eventually("the sharing QR appears") { try visible() }
        let shown = ContinuousClock.now
        try await Task.sleep(until: shown + .seconds(55), clock: .continuous)
        XCTAssertTrue(try visible())
        try await Task.sleep(until: shown + .seconds(61), clock: .continuous)
        XCTAssertFalse(try visible())
        XCTAssertTrue(passwords.isWindowUnlocked, "the sharing timer hides the code on its own")
    }

    func testSharingUsesRecentPresenceAndExportAsksAgain() async throws {
        let passwords = try await makePasswords()
        let entry = try XCTUnwrap(passwords.add(VaultEdit(title: "Demo", username: "sam", password: "sample"), kind: .login))
        let afterUnlock = presence.checks
        let shared = await passwords.sharedLogin(entry, includesCode: false)
        XCTAssertNotNil(shared)
        XCTAssertEqual(presence.checks, afterUnlock)
        presence.answers = false
        let declined = await passwords.exchangeExport(version: .v1)
        XCTAssertNil(declined)
        XCTAssertEqual(presence.checks, afterUnlock + 1)
        presence.answers = true
        let accepted = await passwords.exchangeExport(version: .v1)
        XCTAssertEqual(accepted?.accounts.first?.items.count, 1)
        XCTAssertEqual(presence.checks, afterUnlock + 2)
    }

    func testTheMenuBarSettingAndItsLock() async throws {
        let defaults = try makeDefaults()
        let passwords = try await makePasswords()
        let menuBar = PasswordsMenuBar(passwords: passwords, defaults: defaults)
        XCTAssertFalse(menuBar.isShown, "off until the person turns it on")
        menuBar.isShown = true
        XCTAssertNil(menuBar.item, "background checks never add to the real menu bar")
        XCTAssertTrue(PasswordsMenuBar(passwords: passwords, defaults: defaults).isShown)
        menuBar.lockSoon(after: 0.05, windowIsOpen: false)
        XCTAssertTrue(passwords.isWindowUnlocked)
        try await eventually("locks after the panel closes") { !passwords.isWindowUnlocked }
    }

    func testVerifyingIsKnownWhileTouchIDAsks() async throws {
        @MainActor final class SlowPresence: PasswordPresence {
            var answer: CheckedContinuation<Void, Never>?
            func verify(reason: String) async -> PresenceProof? {
                await withCheckedContinuation { answer = $0 }
                return PresenceProof(verifiedAt: .now)
            }
        }
        let slow = SlowPresence()
        let passwords = OrivPasswords(.testing(presence: slow))
        passwords.isEnabled = true
        try await eventually("vault opens") { passwords.isReady }
        let unlock = Task { await passwords.unlockWindow() }
        try await eventually("asks") { slow.answer != nil }
        XCTAssertTrue(passwords.isVerifying, "the menu bar panel stays open behind Touch ID")
        slow.answer?.resume()
        let unlocked = await unlock.value
        XCTAssertTrue(unlocked)
        XCTAssertFalse(passwords.isVerifying)
        passwords.isEnabled = false
    }

    func testPictures() async throws {
        let passwords = try await makePasswords()
        for (title, site) in [("Atlas", "atlas"), ("Bank of Example", "bank"), ("Garden Club", "garden"), ("Library", "library"), ("Mail", "mail"), ("News", "news"), ("Zoo Tickets", "zoo")] {
            passwords.add(VaultEdit(title: title, sites: ["https://\(site).example.com"], username: "me@example.com", password: "pw-\(site)"), kind: .login)
        }
        let example = try XCTUnwrap(passwords.add(VaultEdit(title: "Example", sites: ["https://example.com"], username: "me@example.com",
                                                            password: "one", oneTimeCode: Self.code), kind: .login))
        passwords.update(example, with: VaultEdit(password: "kodbyp-3exhuc-Fazhoq"))
        passwords.sort = .recentlyChanged
        for (name, appearance) in [("light", BrowserAppearance.light), ("dark", BrowserAppearance.dark)] {
            let entry = try XCTUnwrap(passwords.vault.entry(example.id))
            try await attach("everyday-1-window-\(name)", appearance, size: NSSize(width: 860, height: 640)) {
                PasswordsWindowView(passwords: passwords, state: PasswordsWindowState(), selection: example.id)
            }
            try await attach("everyday-2-share-\(name)", appearance) { PasswordShareSheet(entry: entry, passwords: passwords) }
            let page = URL(string: "https://example.com/login")
            try await attach("everyday-3-menubar-\(name)", appearance) { PasswordsMenuBarView(passwords: passwords, page: page, close: {}).padding(OrivSpacing.large) }
            try await attach("everyday-4-menubar-login-\(name)", appearance) { PasswordsMenuBarView(passwords: passwords, page: nil, shown: example.id, close: {}).padding(OrivSpacing.large) }
        }
        presence.answers = false
        passwords.lockWindow()
        try await attach("everyday-5-menubar-locked", .light) { PasswordsMenuBarView(passwords: passwords, page: nil, close: {}).padding(OrivSpacing.large) }
    }

    private func attach<V: View>(_ name: String, _ appearance: BrowserAppearance, size: NSSize? = nil, @ViewBuilder _ content: () -> V) async throws {
        let view = content()
        let host = NSHostingView(rootView: AnyView(size == nil ? AnyView(view.fixedSize()) : AnyView(view)).browserAppearance(appearance))
        host.appearance = NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)
        let window = BackgroundUIMode.Window(contentRect: NSRect(origin: .zero, size: size ?? host.fittingSize), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        BackgroundUIMode.show(window, key: true)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(600))
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let attachment = XCTAttachment(data: try XCTUnwrap(rep.representation(using: .png, properties: [:])), uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
