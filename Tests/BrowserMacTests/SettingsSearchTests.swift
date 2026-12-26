import AppKit
import SwiftUI
import XCTest
@testable import PersonalBrowser

@MainActor final class SettingsSearchTests: BackgroundUITestCase {
    private let entries = SettingsSearch.entries(SettingsAvailability())

    private func titles(_ query: String) -> [String] { SettingsSearch.matches(query, in: entries).map(\.title) }

    func testFindsSettingsByTitlePlaceAndOtherWords() {
        XCTAssertEqual(titles("zoom").first, "Default page zoom")
        XCTAssertEqual(titles("COOKIE").first, "Cookie banners")
        XCTAssertEqual(titles("cookies").first, "Cookie banners")
        XCTAssertEqual(titles("tab order"), ["Control-Tab order"])
        XCTAssertTrue(titles("camera").contains("Saved permissions"))
        XCTAssertTrue(titles("incognito").contains("Isolate each private tab"))
        XCTAssertTrue(titles("privacy youtube").contains("Skip ads that still start"))
        XCTAssertEqual(titles("mcp"), ["Let AI agents read pages you approve", "Let AI agents sign in for you"])
        // Every typed word has to match, from the start of a word.
        XCTAssertEqual(titles("zoom banana"), [])
        XCTAssertEqual(titles("oom"), [])
        XCTAssertEqual(titles("   "), [])
        XCTAssertEqual(titles("→…"), [])
    }

    /// Settings that got a new name are still found by the old one.
    func testOldNamesStillFindTheirSettings() {
        XCTAssertEqual(titles("control-tab order"), ["Control-Tab order"])
        XCTAssertTrue(titles("ad blocking").contains { $0 == "Mode" || $0 == OrivStrings.adAndTrackerBlocking })
        XCTAssertTrue(titles("blocking mode").contains { $0 == "Mode" || $0 == OrivStrings.adAndTrackerBlocking })
        XCTAssertFalse(titles("manage passwords").isEmpty)
        XCTAssertFalse(titles("reset all").isEmpty)
    }

    func testTitleMatchesComeFirst() {
        let results = titles("download")
        XCTAssertEqual(results.first, "Download and install updates automatically")
        XCTAssertTrue(results.contains("What isn’t synced"))
    }

    func testEntriesAreUniqueAndFollowWhatSettingsShows() {
        XCTAssertEqual(Set(entries.map(\.id)).count, entries.count)
        let bare = SettingsSearch.entries(SettingsAvailability(profiles: false, look: false, updates: false, agents: false))
        XCTAssertFalse(bare.contains { $0.pane == .profiles || $0.pane == .continuity })
        XCTAssertFalse(bare.contains { ["Look", "Updates", "Tabs", "External links"].contains($0.group) })
        XCTAssertTrue(bare.contains { $0.title == "Default page zoom" })
    }

    func testArrowKeysStayInsideTheResults() throws {
        let navigation = SettingsNavigation()
        navigation.query = "automatically"
        let results = SettingsSearch.matches(navigation.query, in: entries)
        XCTAssertGreaterThan(results.count, 1)
        XCTAssertEqual(navigation.selected(in: results), results.first)
        navigation.move(-1, in: results)
        XCTAssertEqual(navigation.selected(in: results), results.first)
        for _ in 0...results.count { navigation.move(1, in: results) }
        XCTAssertEqual(navigation.selected(in: results), results.last)
        // New words start again from the first result.
        navigation.query = "automatic"
        XCTAssertEqual(navigation.selected(in: results), results.first)
        navigation.move(1, in: [])
        XCTAssertNil(navigation.selected(in: []))
    }

    /// Opens every result in a real Settings window. A renamed or moved group fails here.
    func testEveryResultOpensItsPaneAndShowsItsGroup() async throws {
        let profiles = BrowserProfiles(testing: true)
        defer { profiles.shutdown() }
        let navigation = SettingsNavigation()
        let host = NSHostingController(rootView: AppearanceSettings(appearance: .constant(.light),
            controller: profiles.controller, profiles: profiles, navigation: navigation))
        host.sceneBridgingOptions = [.toolbars, .title]
        let window = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 800, height: 580),
            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = host
        BackgroundUIMode.show(window, key: false)
        defer { window.close() }
        try await eventually("Settings toolbar") { window.toolbar?.items.count == 10 }
        let toolbar = try XCTUnwrap(window.toolbar)

        func found(in view: NSView) -> NSView? {
            if view.identifier?.rawValue == "settingsFoundGroup", !view.bounds.isEmpty { return view }
            return view.subviews.lazy.compactMap(found).first
        }
        let shown = SettingsSearch.entries(SettingsAvailability(
            profiles: true, look: profiles.controller.sidebarProfileColor(in: profiles) != nil,
            updates: AppUpdater.shared.isAvailable, agents: OrivPasswords.shared.isReady))
        var opened = Set<String>()
        for entry in shown where opened.insert("\(entry.pane)/\(entry.group)").inserted {
            navigation.query = entry.title
            try await eventually("results for \(entry.title)") {
                host.view.layoutSubtreeIfNeeded()
                return found(in: host.view) == nil
            }
            navigation.open(entry)
            XCTAssertFalse(navigation.isSearching)
            try await eventually("\(entry.id) is on screen") {
                host.view.layoutSubtreeIfNeeded()
                guard toolbar.selectedItemIdentifier == entry.pane.identifier, let group = found(in: host.view) else { return false }
                // Part of the group must be inside the window, below the toolbar.
                return group.convert(group.bounds, to: nil).intersection(window.contentLayoutRect).height > 20
            }
        }
        try await eventually("the outline goes away") { navigation.target == nil && found(in: host.view) == nil }

        // Choosing a pane in the toolbar leaves the search.
        navigation.query = "zoom"
        let about = try XCTUnwrap(toolbar.items.first { $0.itemIdentifier == SettingsPane.about.identifier })
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(about.action), to: about.target, from: about))
        XCTAssertEqual(navigation.query, "")
        XCTAssertEqual(navigation.pane, .about)
    }
}
