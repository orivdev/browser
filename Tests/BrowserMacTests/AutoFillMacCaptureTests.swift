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
    /// The × is drawn about 15 pt wide. A press 13 pt from its middle still clears the search.
    func testClearSearchAnswersNearEachEdge() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("autofill-mac-clear-\(UUID().uuidString)")
        let suite = "autofill-mac-clear-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
            UserDefaults().removePersistentDomain(forName: suite)
        }
        let location = Location(directory: root, keychain: MemoryVaultKeychain(), isShared: true, sharedDefaults: defaults)
        let key = VaultKey.generate()
        try location.keychain.save(key)
        let vault = Vault(storage: DirectoryVaultStorage(directory: location.items))
        try vault.unlock(with: key)
        _ = try vault.add(VaultEdit(sites: ["https://www.example.com"], username: "me@example.com", password: "a"))
        defaults.set(true, forKey: Location.enabledKey)
        let model = AutoFillModel(location: location) { _ in true }
        model.open(for: [ASCredentialServiceIdentifier(identifier: "www.example.com", type: .domain)])
        XCTAssertEqual(model.state, .ready)

        let window = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 460, height: 520),
                                             styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: AutoFillListView(model: model, fill: { _ in }, cancel: {}))
        window.contentView = host
        BackgroundUIMode.show(window, key: true)
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        func field() -> NSRect? { views(host).first { $0 is NSTextField && !$0.bounds.isEmpty && ($0 as? NSTextField)?.isEditable == true }.map { $0.convert($0.bounds, to: nil) } }
        try await eventually("the search field is drawn") { field() != nil }
        let empty = try XCTUnwrap(field())
        for (x, y) in [(CGFloat(-13), CGFloat(0)), (13, 0), (0, -13), (0, 13)] {
            model.search = "exam"
            // The field gives up the width of the × and the gap before it.
            try await eventually("the × is drawn") { host.layoutSubtreeIfNeeded(); return (field()?.maxX ?? .infinity) < empty.maxX - 4 }
            let typed = try XCTUnwrap(field())
            XCTAssertEqual(typed.height, empty.height, accuracy: 0.5, "The larger target takes no room")
            let width = empty.maxX - typed.maxX - OrivSpacing.xs
            XCTAssertLessThan(width, 24, "Drawn as before")
            let point = NSPoint(x: empty.maxX - width / 2 + x, y: typed.midY + y)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)))
            }
            try await eventually("a press at \(x), \(y) clears the search") { model.search.isEmpty }
        }
    }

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
