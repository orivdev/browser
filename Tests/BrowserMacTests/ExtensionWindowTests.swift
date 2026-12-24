import AppKit
import BrowserCore
@testable import BrowserEngine
import CryptoKit
import SwiftUI
import WebKit
import XCTest
@testable import PersonalBrowser

/// The extensions list in Settings and the toolbar button, with stand-ins for the real extensions.
@MainActor final class ExtensionWindowTests: BackgroundUITestCase {
    /// A ZIP archive of files stored as they are.
    private func archive(_ files: [(String, Data)]) -> Data {
        var body = Data(), directory = Data()
        func put(_ data: inout Data, _ values: [(Int, Int)]) { for (value, size) in values { for byte in 0..<size { data.append(UInt8(value >> (8 * byte) & 0xff)) } } }
        for (name, contents) in files {
            let offset = body.count
            put(&body, [(0x0403_4b50, 4), (20, 2), (0, 2), (0, 2), (0, 4), (0, 4), (contents.count, 4), (contents.count, 4), (name.utf8.count, 2), (0, 2)])
            body.append(Data(name.utf8)); body.append(contents)
            put(&directory, [(0x0201_4b50, 4), (20, 2), (20, 2), (0, 2), (0, 2), (0, 4), (0, 4), (contents.count, 4), (contents.count, 4), (name.utf8.count, 2), (0, 2), (0, 2), (0, 2), (0, 2), (0, 4), (offset, 4)])
            directory.append(Data(name.utf8))
        }
        let start = body.count
        body.append(directory)
        put(&body, [(0x0605_4b50, 4), (0, 2), (0, 2), (files.count, 2), (files.count, 2), (directory.count, 4), (start, 4), (0, 2)])
        return body
    }
    /// The real list, with a small stand-in for each one's file.
    private func standIns() throws -> [(ListedExtension, Data)] {
        try ListedExtension.all.map { item in
            let color: NSColor = item.id == "dark-reader" ? .systemTeal : .systemRed
            let icon = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { color.setFill(); NSBezierPath(roundedRect: $0, xRadius: 14, yRadius: 14).fill(); return true }
            let png = try XCTUnwrap(icon.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:]))
            let data = archive([("manifest.json", Data("""
                {"manifest_version":3,"name":"\(item.name)","version":"\(item.version)","description":"-","icons":{"64":"i.png"},
                 "action":{"default_popup":"p.html","default_icon":{"64":"i.png"}},"options_ui":{"page":"o.html"}}
                """.utf8)), ("i.png", png), ("p.html", Data("<!doctype html><p>Pop-up".utf8)),
                ("o.html", Data("<!doctype html><title>Options</title><p>Options <a href='https://example.test/help'>Help</a>".utf8))])
            return (ListedExtension(id: item.id, name: item.name, maker: item.maker, summary: item.summary, access: item.access, reach: item.reach,
                                    version: item.version, homepage: item.homepage, download: item.download, size: data.count,
                                    sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()), data)
        }
    }
    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    private func marker(_ name: String, in window: NSWindow) -> NSView? {
        window.contentView.flatMap { descendants($0).first { $0.identifier?.rawValue == name } }
    }
    private func controller(_ added: [String]) async throws -> (BrowserController, BrowserExtensions) {
        let controller = BrowserController(testing: true)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let list = try standIns()
        for (item, data) in list where added.contains(item.id) { _ = try ExtensionStore.install(data, item, into: directory) }
        let extensions = BrowserExtensions(directory: directory, storageID: nil, dataStore: controller.session.regularWebsiteDataStore, catalog: list.map(\.0))
        controller.session.use(extensions)
        extensions.openPage = { [weak session = controller.session] item, url, configuration in
            if let session { ExtensionPageWindow.show(item, url: url, configuration: configuration, session: session) }
        }
        try await eventually("they start") { extensions.active.allSatisfy { extensions.action(for: $0) != nil } }
        return (controller, extensions)
    }
    private func window(_ root: some View, _ size: NSSize) -> NSWindow {
        let host = NSHostingController(rootView: root)
        host.sizingOptions = []
        host.sceneBridgingOptions = [.toolbars, .title]
        let window = BackgroundUIMode.Window(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = host
        window.setContentSize(size)
        BackgroundUIMode.show(window, key: true)
        return window
    }
    private func attach(_ window: NSWindow, _ name: String) throws {
        let view = try XCTUnwrap(window.contentView?.superview)
        window.displayIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let shot = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])), uniformTypeIdentifier: "public.png")
        shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }

    func testTheToolbarButtonComesAndGoesWithTheExtensions() async throws {
        let (controller, extensions) = try await controller(["dark-reader"]); defer { controller.shutdown() }
        let main = window(BrowserWindow(controller: controller).environment(\.chromeReduceTransparencyOverride, true).browserAppearance(.light), NSSize(width: 1200, height: 700))
        defer { main.close() }
        try await eventually("the button shows") { self.marker("browserExtensionsGeometry", in: main) != nil }
        let button = try XCTUnwrap(marker("browserExtensionsGeometry", in: main)), privacy = try XCTUnwrap(marker("browserPrivacyGeometry", in: main))
        XCTAssertLessThan(button.convert(button.bounds, to: nil).maxX, privacy.convert(privacy.bounds, to: nil).minX + 1, "It sits before Site Privacy")
        XCTAssertEqual(button.convert(button.bounds, to: nil).midY, privacy.convert(privacy.bounds, to: nil).midY, accuracy: 1)

        // Its options open in a window of their own, and a link there opens in the browser.
        let item = try XCTUnwrap(extensions.active.first)
        extensions.openOptions(item)
        let options = try XCTUnwrap(ExtensionPageWindow.open[item.id])
        XCTAssertEqual(options.window.title, "Dark Reader")
        options.isInFront = { _ in true }
        let page = try XCTUnwrap(options.window.contentView as? WKWebView)
        try await eventually("the options load") { page.title == "Options" && !page.isLoading }
        let tabs = controller.session.tabs.count
        _ = try await page.evaluateJavaScript("document.querySelector('a').click(); 1")
        try await eventually("the link opens in a tab") { controller.session.tabs.count == tabs + 1 }
        XCTAssertEqual(controller.session.selectedTab?.url?.host(), "example.test"); XCTAssertEqual(page.title, "Options")
        // Left open behind the browser, it can't bring up tabs.
        options.isInFront = { _ in false }
        _ = try await page.evaluateJavaScript("location.href = 'https://example.test/later'; 1")
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(controller.session.tabs.count, tabs + 1); XCTAssertEqual(page.title, "Options")

        controller.session.addTab(url: nil, isPrivate: true)
        try await eventually("a private tab has no button") { self.marker("browserExtensionsGeometry", in: main) == nil }
        ExtensionPageWindow.close(item.id)
        XCTAssertNil(ExtensionPageWindow.open[item.id])
        await extensions.remove(item)
        controller.session.addTab()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(marker("browserExtensionsGeometry", in: main))
    }

    func testPictures() async throws {
        let profiles = BrowserProfiles(testing: true); defer { profiles.shutdown() }
        for appearance in [BrowserAppearance.light, .dark] {
            let suffix = appearance == .dark ? "dark" : "light"
            let (controller, extensions) = try await controller(["dark-reader", "sponsorblock"]); defer { controller.shutdown() }
            controller.appearance = appearance
            extensions.fetch = { _ in throw URLError(.notConnectedToInternet) }
            let settings = window(AppearanceSettings(appearance: .constant(appearance), controller: controller, profiles: profiles, initialPane: .extensions).environment(\.snapshotUnscrolled, true), NSSize(width: 800, height: 660))
            settings.appearance = NSAppearance(named: appearance == .light ? .aqua : .darkAqua); defer { settings.close() }
            try await Task.sleep(for: .milliseconds(700))
            try attach(settings, "extensions-settings-\(suffix)")
            let obsidian = try XCTUnwrap(extensions.available.last)
            extensions.add(obsidian)
            try await eventually("it can't download") { extensions.states[obsidian.id] != .adding }
            try await Task.sleep(for: .milliseconds(400))
            try attach(settings, "extensions-failed-\(suffix)")
            let main = window(BrowserWindow(controller: controller).environment(\.chromeReduceTransparencyOverride, true).browserAppearance(appearance), NSSize(width: 1100, height: 520)); defer { main.close() }
            try await eventually("the button shows") { self.marker("browserExtensionsGeometry", in: main) != nil }
            try await Task.sleep(for: .milliseconds(500))
            try attach(main, "extensions-toolbar-\(suffix)")
        }
    }
}
