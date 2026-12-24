import AppKit
import BrowserCore
@testable import BrowserEngine
import SwiftUI
import WebKit
import XCTest
@testable import PersonalBrowser

/// The extensions list in Settings and the toolbar button, with stand-ins for the real extensions.
@MainActor final class ExtensionWindowTests: BackgroundUITestCase {
    private func folder(_ added: [String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for item in ListedExtension.all where added.contains(item.id) {
            let place = root.appendingPathComponent(item.id).appendingPathComponent(item.version)
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            let color: NSColor = item.id == "dark-reader" ? .systemTeal : .systemRed
            let icon = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { color.setFill(); NSBezierPath(roundedRect: $0, xRadius: 14, yRadius: 14).fill(); return true }
            let png = try XCTUnwrap(icon.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:]))
            for (name, data) in ["manifest.json": Data("""
                {"manifest_version":3,"name":"\(item.name)","version":"\(item.version)","description":"-","icons":{"64":"i.png"},
                 "action":{"default_popup":"p.html","default_icon":{"64":"i.png"}},"options_ui":{"page":"o.html"}}
                """.utf8), "i.png": png, "p.html": Data("<!doctype html><p>Pop-up".utf8),
                "o.html": Data("<!doctype html><title>Options</title><p>Options <a href='https://example.test/help'>Help</a>".utf8),
                ".oriv-installed": Data(item.version.utf8)] as [String: Data] { try data.write(to: place.appendingPathComponent(name)) }
        }
        return root
    }
    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    private func marker(_ name: String, in window: NSWindow) -> NSView? {
        window.contentView.flatMap { descendants($0).first { $0.identifier?.rawValue == name } }
    }
    private func controller(_ added: [String]) async throws -> (BrowserController, BrowserExtensions) {
        let controller = BrowserController(testing: true)
        let extensions = BrowserExtensions(directory: try folder(added), storageID: nil)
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
        let page = try XCTUnwrap(options.window.contentView as? WKWebView)
        try await eventually("the options load") { page.title == "Options" && !page.isLoading }
        let tabs = controller.session.tabs.count
        _ = try await page.evaluateJavaScript("document.querySelector('a').click(); 1")
        try await eventually("the link opens in a tab") { controller.session.tabs.count == tabs + 1 }
        XCTAssertEqual(controller.session.selectedTab?.url?.host(), "example.test"); XCTAssertEqual(page.title, "Options")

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
            let settings = window(AppearanceSettings(appearance: .constant(appearance), controller: controller, profiles: profiles, initialPane: .extensions).environment(\.snapshotUnscrolled, true), NSSize(width: 740, height: 560))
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
