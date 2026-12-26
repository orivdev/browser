import AppKit
import AuthenticationServices
import OrivVault
import SwiftUI
import XCTest
@testable import PersonalBrowser

/// Renders the Mac AutoFill extension's sheet for design review, from a sample vault. Run with
/// `ORIV_PASSWORDS_CAPTURE_DIR` (passed as `TEST_RUNNER_ORIV_PASSWORDS_CAPTURE_DIR`). The sandboxed test
/// app can't write to that folder, so the pictures are attached to the test results.
/// `PasswordsLocation` here is this bundle's copy, the one the extension's model is built with.
private typealias Location = BrowserMacTests.PasswordsLocation

@MainActor final class AutoFillMacCaptureTests: BackgroundUITestCase {
    func testCaptureMacAutoFill() async throws {
        guard ProcessInfo.processInfo.environment["ORIV_PASSWORDS_CAPTURE_DIR"] != nil else {
            throw XCTSkip("Set ORIV_PASSWORDS_CAPTURE_DIR to render the AutoFill extension's sheet.")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("autofill-mac-capture-\(UUID().uuidString)")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "autofill-mac-capture-\(UUID().uuidString)"))
        let keychain = DeviceVaultKeychain(service: "dev.oriv.vault.autofill-mac-capture.\(UUID().uuidString)")
        let location = Location(directory: root, keychain: keychain, isShared: true, sharedDefaults: defaults)
        addTeardownBlock { try? keychain.delete(); try? FileManager.default.removeItem(at: root) }
        let key = VaultKey.generate()
        try keychain.save(key)
        let vault = Vault(storage: DirectoryVaultStorage(directory: location.items))
        try vault.unlock(with: key)
        _ = try vault.add(VaultEdit(sites: ["https://www.example.com"], username: "me@example.com", password: "a"))
        _ = try vault.add(VaultEdit(title: "Example (work)", sites: ["https://example.com"], username: "work@example.com", password: "b"))
        for (title, site, user) in [("Atlas", "atlas.example.org", "ann"), ("Bank of Example", "bank.example.org", "ann.lee"),
                                    ("Garden Club", "garden.example.org", "ann@example.com"), ("Library", "library.example.org", "alee")] {
            _ = try vault.add(VaultEdit(title: title, sites: [site], username: user, password: "c"))
        }
        defaults.set(true, forKey: Location.enabledKey)

        func shot<V: View>(_ name: String, dark: Bool, _ view: V) async throws {
            let host = NSHostingView(rootView: view.frame(width: 460, height: 520).background(Color(nsColor: .windowBackgroundColor)))
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let window = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 460, height: 520),
                                                 styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            BackgroundUIMode.show(window, key: true)
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(800))
            host.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let picture = XCTAttachment(data: try XCTUnwrap(rep.representation(using: .png, properties: [:])), uniformTypeIdentifier: "public.png")
            picture.name = "autofill-mac-\(name)"; picture.lifetime = .keepAlways
            add(picture)
        }

        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            let model = AutoFillModel(location: location) { _ in true }
            model.open(for: [ASCredentialServiceIdentifier(identifier: "www.example.com", type: .domain)])
            try await shot("\(mode)-01-list", dark: dark, AutoFillListView(model: model, fill: { _ in }, cancel: {}))

            let empty = AutoFillModel(location: location) { _ in true }
            empty.open(for: [ASCredentialServiceIdentifier(identifier: "www.example.net", type: .domain)])
            try await shot("\(mode)-02-no-match", dark: dark, AutoFillListView(model: empty, fill: { _ in }, cancel: {}))

            defaults.set(false, forKey: Location.enabledKey)
            let off = AutoFillModel(location: location) { _ in true }
            off.open(for: [ASCredentialServiceIdentifier(identifier: "www.example.com", type: .domain)])
            try await shot("\(mode)-04-off", dark: dark, AutoFillListView(model: off, fill: { _ in }, cancel: {}))
            defaults.set(true, forKey: Location.enabledKey)

            try await shot("\(mode)-05-configuration", dark: dark,
                           AutoFillConfigurationView(isOnInOriv: true, presence: "Touch ID or your Mac password") {})
        }
    }
}
