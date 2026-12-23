import AppKit
import BrowserCore
@testable import BrowserEngine
import SwiftUI
import XCTest
@testable import PersonalBrowser

/// Closing duplicates, sorting and earlier tabs, from the Mac's menus and Library.
@MainActor final class TabTidyingWindowTests: BackgroundUITestCase {
    private func url(_ path: String) -> URL { URL(string: "https://example.com/\(path)")! }

    private func page(_ site: String) -> URL { URL(string: "https://\(site).example/")! }

    func testTheTabMenuClosesDuplicatesAndSortsAndUndoTakesBoth() async throws {
        let c = BrowserController(testing: true); defer { c.shutdown() }
        let s = c.session
        // A tab that hasn't loaded is titled by its site.
        for site in ["b", "a", "b"] { s.addTab(url: page(site), select: false, load: false) }
        let w = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; defer { w.close() }
        w.contentViewController = NSHostingController(rootView: BrowserWindow(controller: c).browserAppearance(.light))
        BackgroundUIMode.show(w, key: true)
        try await eventually("window attached") { c.sidebarWindow === w }
        let undo = try XCTUnwrap(w.undoManager)
        undo.removeAllActions(); undo.groupsByEvent = false
        func step(_ change: () -> Void) { undo.beginUndoGrouping(); change(); undo.endUndoGrouping() }
        func paths() -> [String] { s.tabs.compactMap { $0.url?.host.map { String($0.prefix(1)) } } }

        step { c.closeDuplicateTabs() }
        XCTAssertEqual(paths().count, 2)
        XCTAssertEqual(undo.undoActionName, "Close Tab")
        undo.undo()
        XCTAssertEqual(paths(), ["b", "a", "b"])

        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        func list() -> SidebarCollectionData? {
            w.contentView.flatMap { views($0).compactMap { $0 as? SidebarTabCollection }.first?.sidebar }
        }
        try await eventually("tab list shown") { list()?.controller === c }
        let data = try XCTUnwrap(list())
        let menu = data.menu(for: try XCTUnwrap(s.tabs.last)); menu.update()
        XCTAssertEqual(menu.item(withTitle: "Close Duplicate Tab")?.isEnabled, true)
        let sorting = try XCTUnwrap(menu.item(withTitle: "Sort Tabs")?.submenu)
        XCTAssertEqual(sorting.items.map(\.title), ["By Site", "By Title", "By Last Used"])
        step { sorting.performActionForItem(at: 1) }
        XCTAssertEqual(paths(), ["a", "b", "b"])
        XCTAssertEqual(undo.undoActionName, "Sort Tabs")
        undo.undo()
        XCTAssertEqual(paths(), ["b", "a", "b"])
        // Regular tabs don't count for a private one.
        let secret = s.addTab(url: page("a"), isPrivate: true, select: false, load: false)
        let privateMenu = data.menu(for: secret); privateMenu.update()
        XCTAssertEqual(privateMenu.item(withTitle: "Close Duplicate Tab")?.isEnabled, false)
    }

    func testTheCommandBarOffersOnlyWhatApplies() {
        let c = BrowserController(testing: true); defer { c.shutdown() }
        func ids() -> [String] {
            OrivCommandRegistry.commands(OrivCommandContext(controller: c, profiles: nil, openPrivateWindow: {}, openSettings: {})).map(\.id)
        }
        XCTAssertFalse(ids().contains("close-duplicates")); XCTAssertFalse(ids().contains("sort-tabs-site"))
        XCTAssertTrue(ids().contains("earlier-tabs"))
        for _ in 0..<2 { c.session.addTab(url: url("a"), select: false, load: false) }
        XCTAssertTrue(ids().contains("close-duplicates")); XCTAssertTrue(ids().contains("sort-tabs-site"))
    }

    func testTheLibraryListsEarlierDays() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("earlier-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = BrowserProfile.personal.directory(in: root)
        let open = TabRecord(title: "Tide tables", url: url("tides"))
        try SessionFileStore(fileURL: folder.appendingPathComponent("session.json")).save(BrowserSnapshot(tabs: [open]), discardPrevious: true)
        let store = TabBackupStore(directory: folder.appendingPathComponent("Earlier Tabs"))
        let titles = ["Tide tables", "A slower way to walk a coast", "Olive oil lemon cake", "City lines, live"]
        for (days, count) in [(1, 4), (2, 2), (4, 1)] {
            let tabs = titles.prefix(count).enumerated().map { index, title in
                TabRecord(title: title, url: index == 0 ? open.url : url("page\(index)"))
            }
            let date = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -days, to: .now))
            try store.save(XCTUnwrap(TabBackup(savedAt: date, tabs: tabs)))
        }
        for appearance in [BrowserAppearance.light, .dark] {
            let c = BrowserController(rootDirectory: root, testing: true); defer { c.shutdown() }
            let days = await c.session.earlierTabs()
            XCTAssertEqual(days.map(\.tabs.count), [4, 2, 1])
            let host = NSHostingView(rootView: LibraryView(controller: c, section: .earlier).browserAppearance(appearance))
            let w = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 760, height: 540), styleMask: [.titled], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false; defer { w.close() }
            w.contentView = host
            BackgroundUIMode.show(w, key: false)
            // Reading the files and drawing the rows happen after the first frame.
            try await Task.sleep(for: .seconds(1))
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let shot = XCTAttachment(data: try XCTUnwrap(rep.representation(using: .png, properties: [:])), uniformTypeIdentifier: "public.png")
            shot.name = "earlier-\(appearance == .dark ? "dark" : "light")"; shot.lifetime = .keepAlways; add(shot)
        }
    }
}
