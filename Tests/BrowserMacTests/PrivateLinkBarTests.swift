import AppKit
import SwiftUI
import XCTest
@testable import PersonalBrowser

@MainActor final class PrivateLinkBarTests: BackgroundUITestCase {
    private func makeHostedBrowserWindow<V: View>(size: NSSize, identifier: String, rootView: V) -> NSWindow {
        let window = BackgroundUIMode.Window(contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.identifier = NSUserInterfaceItemIdentifier(identifier)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: rootView)
        window.setContentSize(size)
        BackgroundUIMode.show(window, key: false)
        return window
    }

    func testNoticeFollowsSelectionAndKeepPrivateAffectsJustOneTab() async throws {
        let profiles = BrowserProfiles(testing: true)
        defer { profiles.shutdown() }
        let controller = profiles.controller, session = controller.session
        let regular = try XCTUnwrap(session.selectedTabID)
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:8768/one"))
        profiles.handleIncomingURL(url, sourceName: "Mail")
        let first = try XCTUnwrap(session.selectedTab)
        profiles.handleIncomingURL(url, sourceName: "Messages")
        let second = try XCTUnwrap(session.selectedTab)
        let window = makeHostedBrowserWindow(size: NSSize(width: 1000, height: 720), identifier: "browser",
                                             rootView: BrowserWindow(controller: controller, profiles: profiles))
        defer { window.close() }
        func hasBar(_ view: NSView) -> Bool {
            view.identifier?.rawValue == "externalPrivateBarGeometry" || view.subviews.contains { hasBar($0) }
        }
        let root = try XCTUnwrap(window.contentView)
        try await eventually("second notice") { hasBar(root) }
        session.selectTab(regular)
        try await eventually("no notice on the start page") { !hasBar(root) }
        session.selectTab(first.id)
        try await eventually("first notice") { hasBar(root) }
        first.privateLink = nil
        try await eventually("first notice dismissed") { !hasBar(root) }
        session.selectTab(second.id)
        try await eventually("second notice still present") { hasBar(root) }
        XCTAssertEqual(second.privateLink?.sourceName, "Messages")
        XCTAssertTrue(first.isPrivate)
        XCTAssertEqual(first.url, url)
    }

    func testExternalPrivateHandoffBarGeometryNarrowCollapseAndActions() async throws {
        let profiles = BrowserProfiles(testing: true)
        defer { profiles.shutdown() }
        let work = try profiles.create(name: "Work", color: .ocean, symbol: .work)
        profiles.handleIncomingURL(URL(string: "https://example.test/handoff")!, sourceName: "Slack")
        let context = profiles.controller
        let tab = try XCTUnwrap(context.session.selectedTab)
        tab.webView.loadHTMLString("<title>Handoff Fixture</title><body><p>External content</p></body>",
                                   baseURL: URL(string: "https://example.test/handoff"))

        let window = makeHostedBrowserWindow(
            size: NSSize(width: 1100, height: 740),
            identifier: "browser",
            rootView: BrowserWindow(controller: context, profiles: profiles).browserAppearance(.light)
        )
        defer { window.close() }

        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func marker(_ name: String) -> NSView? {
            window.contentView.flatMap(descendants)?.first { $0.identifier?.rawValue == name && !$0.bounds.isEmpty }
        }
        func markerFrame(_ name: String) throws -> NSRect {
            let view = try XCTUnwrap(marker(name), "Missing geometry marker \(name)")
            return view.convert(view.bounds, to: nil)
        }

        try await eventually("external private handoff bar mounted", timeout: 5, poll: .milliseconds(25)) {
            window.contentView?.layoutSubtreeIfNeeded()
            return marker("externalPrivateBarGeometry") != nil
                && marker("browserTopBarGeometry") != nil
                && marker("sidebarSection-Private") != nil
                && marker("externalPrivateNoticeGeometry") != nil
                && marker("externalMoveProfileGeometry") != nil
                && marker("moveExternalPageGeometry") != nil
                && marker("keepExternalPrivateGeometry") != nil
                && tab.webView.superview != nil
                && !tab.webView.bounds.isEmpty
        }

        let barFrame = try markerFrame("externalPrivateBarGeometry")
        let toolbarFrame = try markerFrame("browserTopBarGeometry")
        let webFrame = tab.webView.convert(tab.webView.bounds, to: nil)

        XCTAssertEqual(barFrame.height, OrivMacV3.ToolbarLayout.handoffHeight, accuracy: 1, "Handoff bar must be 44 pt single-line")
        XCTAssertLessThanOrEqual(barFrame.maxY, toolbarFrame.minY + 1, "Handoff bar must sit below toolbar without overlap")
        XCTAssertLessThanOrEqual(webFrame.maxY, barFrame.minY + 1, "Page content must start below the handoff bar")
        XCTAssertEqual(toolbarFrame.height, OrivMacV3.ToolbarLayout.overlayHeight, accuracy: 1, "Handoff bar must not push or resize toolbar")

        let wideBarFrame = try markerFrame("externalPrivateBarGeometry")
        let wideControlWidths = try ["externalMoveProfileGeometry", "moveExternalPageGeometry", "keepExternalPrivateGeometry"]
            .map { try markerFrame($0).width }
        XCTAssertEqual(barFrame.height, wideBarFrame.height)
        XCTAssertEqual(try markerFrame("keepExternalPrivateGeometry").height, OrivMacV3.ToolbarLayout.handoffControlHeight, accuracy: 1)
        XCTAssertEqual(try markerFrame("moveExternalPageGeometry").height, OrivMacV3.ToolbarLayout.handoffControlHeight, accuracy: 1)

        let wideNoticeWidth = try markerFrame("externalPrivateNoticeGeometry").width
        func assertSingleLineBar(_ context: String) throws -> NSRect {
            let bar = try markerFrame("externalPrivateBarGeometry")
            XCTAssertEqual(bar.height, OrivMacV3.ToolbarLayout.handoffHeight, accuracy: 1, "\(context): bar stays single-line 44 pt")
            XCTAssertLessThanOrEqual(bar.maxY, try markerFrame("browserTopBarGeometry").minY + 1, "\(context): bar never overlaps the toolbar")
            XCTAssertEqual(try markerFrame("browserTopBarGeometry").height, OrivMacV3.ToolbarLayout.overlayHeight, accuracy: 1)
            XCTAssertLessThanOrEqual(tab.webView.convert(tab.webView.bounds, to: nil).maxY, bar.minY + 1, "\(context): page starts below the bar")
            var previousMaxX = bar.minX
            for id in ["externalPrivateNoticeGeometry", "externalMoveProfileGeometry", "moveExternalPageGeometry", "keepExternalPrivateGeometry"] {
                let rect = try markerFrame(id)
                XCTAssertGreaterThanOrEqual(rect.width, OrivMacV3.ToolbarLayout.handoffControlHeight - 1, "\(context): \(id) stays visible")
                XCTAssertGreaterThanOrEqual(rect.minX, previousMaxX - 1, "\(context): \(id) must not overlap its leading neighbour")
                XCTAssertLessThanOrEqual(rect.maxX, bar.maxX + 1, "\(context): \(id) must not clip past the trailing bar edge")
                XCTAssertGreaterThanOrEqual(rect.minY, bar.minY - 1); XCTAssertLessThanOrEqual(rect.maxY, bar.maxY + 1)
                previousMaxX = rect.maxX
            }
            return bar
        }
        _ = try assertSingleLineBar("wide")

        // A long source name in a medium window: only the label truncates; every button keeps its full width.
        tab.privateLink?.sourceName = "Very Long Messenger Application Name For Handoff Testing"
        window.setContentSize(NSSize(width: 1000, height: 680))
        try await eventually("medium handoff layout", timeout: 4, poll: .milliseconds(25)) {
            window.contentView?.layoutSubtreeIfNeeded()
            guard abs((window.contentView?.bounds.width ?? 0) - 1000) <= 1,
                  let bar = marker("externalPrivateBarGeometry") else { return false }
            return bar.convert(bar.bounds, to: nil).width < wideBarFrame.width - 50
        }
        _ = try assertSingleLineBar("medium")
        for (id, wideWidth) in zip(["externalMoveProfileGeometry", "moveExternalPageGeometry", "keepExternalPrivateGeometry"], wideControlWidths) {
            XCTAssertEqual(try markerFrame(id).width, wideWidth, accuracy: 1, "\(id) keeps its full width; the label truncates first")
        }
        XCTAssertLessThan(try markerFrame("externalPrivateNoticeGeometry").width, wideNoticeWidth + 200,
                          "The long source name is truncated rather than widening the bar")

        // Narrowest app window (760 pt, PersonalBrowserApp minWidth): still one 44 pt line, nothing clipped;
        // the profile picker and Move keep their full labels.
        window.setContentSize(NSSize(width: 760, height: 640))
        try await eventually("narrow handoff layout", timeout: 4, poll: .milliseconds(25)) {
            window.contentView?.layoutSubtreeIfNeeded()
            guard abs((window.contentView?.bounds.width ?? 0) - 760) <= 1,
                  let bar = marker("externalPrivateBarGeometry") else { return false }
            return bar.convert(bar.bounds, to: nil).width < wideBarFrame.width - 200
        }
        _ = try assertSingleLineBar("narrow")
        XCTAssertEqual(try markerFrame("externalMoveProfileGeometry").width, wideControlWidths[0], accuracy: 1)
        XCTAssertEqual(try markerFrame("moveExternalPageGeometry").width, wideControlWidths[1], accuracy: 1)

        // Nil sourceName fallback renders cleanly without crashing or dropping the notice.
        tab.privateLink?.sourceName = nil
        try await eventually("unknown source fallback still mounted", timeout: 3, poll: .milliseconds(25)) {
            window.contentView?.layoutSubtreeIfNeeded()
            return marker("externalPrivateNoticeGeometry") != nil
        }

        // Dismiss (Keep Private) removes the bar while keeping the private tab open.
        let notice = tab.privateLink
        tab.privateLink = nil
        try await eventually("handoff bar dismissed", timeout: 3, poll: .milliseconds(25)) {
            window.contentView?.layoutSubtreeIfNeeded()
            return marker("externalPrivateBarGeometry") == nil
        }
        XCTAssertEqual(context.session.tabs.count, 2)
        XCTAssertTrue(context.session.selectedTab === tab)

        // Re-show and verify Move to selected profile moves the URL and closes the private tab.
        tab.privateLink = notice
        tab.privateLink?.destination = work.id
        try await eventually("handoff bar restored", timeout: 3, poll: .milliseconds(25)) {
            window.contentView?.layoutSubtreeIfNeeded()
            return marker("moveExternalPageGeometry") != nil
        }
        try profiles.movePrivateTab(tab, from: context, to: XCTUnwrap(tab.privateLink?.destination))
        XCTAssertEqual(profiles.active.id, work.id)
        XCTAssertFalse(context.session.tabs.contains { $0 === tab })
        XCTAssertEqual(profiles.controller.session.selectedTab?.url?.path, "/handoff")
        XCTAssertEqual(profiles.controller.session.selectedTab?.isPrivate, false)
    }

    func testRegularWindowWithPrivateTabDoesNotSwitchToAmethystDusk() async throws {
        // Binding Q5: only standalone private windows switch backdrop/sidebar to Amethyst Dusk.
        XCTAssertEqual(OrivMacV3.AppearanceMode.resolve(theme: .graphite, colorScheme: .light, isPrivateWindow: false), .light)
        XCTAssertEqual(OrivMacV3.AppearanceMode.resolve(theme: .graphite, colorScheme: .dark, isPrivateWindow: false), .dark)
        XCTAssertEqual(OrivMacV3.AppearanceMode.resolve(theme: .t3Code, colorScheme: .dark, isPrivateWindow: false), .black)
        XCTAssertEqual(OrivMacV3.AppearanceMode.resolve(theme: .graphite, colorScheme: .light, isPrivateWindow: true), .private)
        XCTAssertEqual(OrivMacV3.AppearanceMode.resolve(theme: .t3Code, colorScheme: .dark, isPrivateWindow: true), .private)

        let profiles = BrowserProfiles(testing: true)
        defer { profiles.shutdown() }
        let regularController = profiles.controller
        regularController.appearance = .light
        _ = regularController.session.addTab(isPrivate: true, select: true, load: false)

        let regularWindow = makeHostedBrowserWindow(
            size: NSSize(width: 1000, height: 700),
            identifier: "browser",
            rootView: BrowserWindow(controller: regularController, profiles: profiles).browserAppearance(.light)
        )
        defer { regularWindow.close() }

        let privateID = profiles.createPrivateWindow()
        let privateController = try XCTUnwrap(profiles.privateWindows[privateID])
        privateController.appearance = .light
        let privateWindow = makeHostedBrowserWindow(
            size: NSSize(width: 1000, height: 700),
            identifier: "private-browser",
            rootView: BrowserWindow(controller: privateController).browserAppearance(.light)
        )
        defer { privateWindow.close() }

        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func marker(_ name: String, in window: NSWindow) -> NSView? {
            window.contentView.flatMap(descendants)?.first { $0.identifier?.rawValue == name && !$0.bounds.isEmpty }
        }

        try await eventually("regular mixed-private and standalone private windows mounted", timeout: 5, poll: .milliseconds(25)) {
            regularWindow.contentView?.layoutSubtreeIfNeeded()
            privateWindow.contentView?.layoutSubtreeIfNeeded()
            return marker("privateAddressPillGeometry", in: regularWindow) != nil
                && marker("sidebarSurfaceGeometry", in: regularWindow) != nil
                && marker("privateAddressPillGeometry", in: privateWindow) != nil
                && marker("sidebarSection-Private", in: privateWindow) != nil
                && marker("sidebarSurfaceGeometry", in: privateWindow) != nil
        }

        func samplePixel(in window: NSWindow, point: NSPoint) throws -> NSColor {
            let content = try XCTUnwrap(window.contentView)
            let rect = NSRect(x: point.x, y: point.y, width: 2, height: 2)
            let bitmap = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: rect))
            content.cacheDisplay(in: rect, to: bitmap)
            return try XCTUnwrap(bitmap.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB))
        }
        func luminance(_ color: NSColor) -> Double {
            func linear(_ c: CGFloat) -> Double { c <= 0.04045 ? Double(c) / 12.92 : pow((Double(c) + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent) + 0.0722 * linear(color.blueComponent)
        }

        // Sample the outer 8 pt backdrop margin and the sidebar body in both windows.
        let regularBackdrop = try samplePixel(in: regularWindow, point: NSPoint(x: 2, y: 200))
        let regularSidebar = try samplePixel(in: regularWindow, point: NSPoint(x: 120, y: 200))
        let privateBackdrop = try samplePixel(in: privateWindow, point: NSPoint(x: 2, y: 200))
        let privateSidebar = try samplePixel(in: privateWindow, point: NSPoint(x: 120, y: 200))

        // Regular Light window with private tab selected keeps a light backdrop & sidebar.
        XCTAssertGreaterThan(luminance(regularBackdrop), 0.55, "Regular Light window backdrop must stay light with a private tab selected")
        XCTAssertGreaterThan(luminance(regularSidebar), 0.55, "Regular Light window sidebar must stay light with a private tab selected")

        // Standalone Private window switches both backdrop and sidebar to dark Amethyst Dusk (purple: blue > green).
        XCTAssertLessThan(luminance(privateBackdrop), 0.15, "Private window backdrop must be dark Amethyst Dusk")
        XCTAssertLessThan(luminance(privateSidebar), 0.15, "Private window sidebar must be dark Amethyst Dusk")
        XCTAssertGreaterThan(privateSidebar.blueComponent, privateSidebar.greenComponent, "Private window sidebar must carry Amethyst Dusk purple hue")

        // Private windows draw their traffic lights for the dark Amethyst chrome; the regular window keeps the app appearance.
        try await eventually("window control appearance", timeout: 3, poll: .milliseconds(25)) {
            privateWindow.standardWindowButton(.closeButton)?.appearance?.name == .darkAqua
        }
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            XCTAssertEqual(privateWindow.standardWindowButton(type)?.appearance?.name, .darkAqua)
            XCTAssertNil(regularWindow.standardWindowButton(type)?.appearance, "Q5: a private tab never restyles regular window controls")
        }
    }

}
