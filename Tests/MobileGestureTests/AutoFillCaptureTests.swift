import AuthenticationServices
import OrivVault
import SwiftUI
import XCTest

/// Renders the AutoFill extension's screens for design review, from a sample vault. Run with
/// `ORIV_PASSWORDS_CAPTURE_DIR` (passed as `TEST_RUNNER_ORIV_PASSWORDS_CAPTURE_DIR`).
@MainActor final class AutoFillCaptureTests: XCTestCase {
    func testCaptureAutoFill() async throws {
        #if targetEnvironment(simulator)
        guard let path = ProcessInfo.processInfo.environment["ORIV_PASSWORDS_CAPTURE_DIR"] else {
            throw XCTSkip("Set ORIV_PASSWORDS_CAPTURE_DIR to render the AutoFill extension's screens.")
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("autofill-capture-\(UUID().uuidString)")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "autofill-capture-\(UUID().uuidString)"))
        let keychain = DeviceVaultKeychain(service: "dev.oriv.vault.autofill-capture.\(UUID().uuidString)")
        let location = PasswordsLocation(directory: root, keychain: keychain, isShared: true, sharedDefaults: defaults)
        addTeardownBlock { try? keychain.delete(); try? FileManager.default.removeItem(at: root) }
        let key = VaultKey.generate()
        try keychain.save(key)
        let vault = Vault(storage: DirectoryVaultStorage(directory: location.items))
        try vault.unlock(with: key)
        _ = try vault.add(VaultEdit(sites: ["https://www.example.com"], username: "me@example.com", password: "a"))
        _ = try vault.add(VaultEdit(title: "Example (work)", sites: ["https://example.com"], username: "work@example.com", password: "b"))
        for (title, site, user) in [("Atlas", "atlas.example.org", "ann"), ("Bank of Example", "bank.example.org", "ann.lee"),
                                    ("Garden Club", "garden.example.org", "ann@example.com"), ("Library", "library.example.org", "alee")] {
            _ = try vault.add(VaultEdit(title: title, sites: [site], username: user, password: "c",
                                        oneTimeCode: title == "Bank of Example" ? "JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP" : nil))
        }
        _ = try vault.add(VaultEdit(title: "Example", sites: ["https://www.example.com"], username: "me@example.com",
                                    oneTimeCode: "JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXQ"))
        defaults.set(true, forKey: PasswordsLocation.enabledKey)

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        addTeardownBlock { @MainActor in window.isHidden = true; previous?.makeKeyAndVisible() }
        window.makeKeyAndVisible()

        func shot<V: View>(_ name: String, dark: Bool, _ view: V) async throws {
            window.overrideUserInterfaceStyle = dark ? .dark : .light
            window.rootViewController = UIHostingController(rootView: view)
            try await Task.sleep(for: .milliseconds(1200))
            let format = UIGraphicsImageRendererFormat(); format.scale = 2; format.opaque = true
            let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            try XCTUnwrap(image.pngData()).write(to: directory.appendingPathComponent("autofill-\(name).png"))
        }

        let maker = AutoFillModel(location: location) { _ in true }
        _ = await maker.register(relyingParty: "example.com", userName: "me@example.com", userHandle: Data("me".utf8),
                                 clientDataHash: Data(count: 32), algorithms: [-7], excluded: [])
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            let model = AutoFillModel(location: location) { _ in true }
            model.open(for: [ASCredentialServiceIdentifier(identifier: "www.example.com", type: .domain)])
            try await shot("\(mode)-01-list", dark: dark, AutoFillListView(model: model, fill: { _ in }, cancel: {}))

            let empty = AutoFillModel(location: location) { _ in true }
            empty.open(for: [ASCredentialServiceIdentifier(identifier: "www.example.net", type: .domain)])
            try await shot("\(mode)-02-no-match", dark: dark, AutoFillListView(model: empty, fill: { _ in }, cancel: {}))

            let other = AutoFillModel(location: location) { _ in true }
            other.open(for: [ASCredentialServiceIdentifier(identifier: "www.example.com", type: .domain)])
            let library = try XCTUnwrap(other.filtered.others.first { $0.title == "Library" })
            _ = await other.choose(library)
            try await shot("\(mode)-03-other-site", dark: dark, AutoFillListView(model: other, fill: { _ in }, cancel: {}))

            defaults.set(false, forKey: PasswordsLocation.enabledKey)
            let off = AutoFillModel(location: location) { _ in true }
            off.open(for: [ASCredentialServiceIdentifier(identifier: "www.example.com", type: .domain)])
            try await shot("\(mode)-04-off", dark: dark, AutoFillListView(model: off, fill: { _ in }, cancel: {}))
            defaults.set(true, forKey: PasswordsLocation.enabledKey)

            let codes = AutoFillModel(location: location) { _ in true }
            codes.open(for: [ASCredentialServiceIdentifier(identifier: "www.example.com", type: .domain)], mode: .codes)
            try await shot("\(mode)-07-codes", dark: dark, AutoFillListView(model: codes, fill: { _ in }, cancel: {}))
            let noCodes = AutoFillModel(location: location) { _ in true }
            noCodes.open(for: [ASCredentialServiceIdentifier(identifier: "www.example.net", type: .domain)], mode: .codes)
            let passkeys = AutoFillModel(location: location) { _ in true }
            passkeys.openPasskeys(.init(relyingParty: "example.com", clientDataHash: Data(count: 32), allowed: []))
            try await shot("\(mode)-09-passkeys", dark: dark, AutoFillListView(model: passkeys, fill: { _ in }, cancel: {}))
            try await shot("\(mode)-08-no-codes", dark: dark, AutoFillListView(model: noCodes, fill: { _ in }, cancel: {}))

            try await shot("\(mode)-05-configuration", dark: dark,
                           AutoFillConfigurationView(isOnInOriv: true, presence: "Face ID or your passcode") {})
            try await shot("\(mode)-06-configuration-off", dark: dark,
                           AutoFillConfigurationView(isOnInOriv: false, presence: "Face ID or your passcode") {})
        }
        #else
        throw XCTSkip("Captures run in the simulator.")
        #endif
    }
}
