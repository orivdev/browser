import AppKit
import BrowserCore
@testable import BrowserEngine
import XCTest
@testable import PersonalBrowser

@MainActor final class TabArchiveTests: XCTestCase {
    private let day: TimeInterval = 24 * 3600

    private func page(_ session: BrowserSession, _ host: String, idle: TimeInterval) -> BrowserTab {
        let tab = session.addTab(url: URL(string: "https://\(host).example/"), select: false, load: false)
        tab.lastActiveAt = Date().addingTimeInterval(-idle)
        return tab
    }

    func testOnlyIdleBackgroundPagesAreArchivedNewestFirst() throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let session = controller.session
        let current = try XCTUnwrap(session.selectedTab)
        current.lastActiveAt = .distantPast
        let older = page(session, "older", idle: 3 * day)
        let old = page(session, "old", idle: 2 * day)
        let fresh = page(session, "fresh", idle: 3600)
        let pinned = page(session, "pinned", idle: 9 * day); session.togglePinned(pinned.id)
        let editing = page(session, "editing", idle: 9 * day); editing.recordFieldEdit()
        let privateTab = session.addTab(url: URL(string: "https://private.example/"), isPrivate: true, select: false, load: false)
        privateTab.lastActiveAt = .distantPast
        let blank = session.addTab(select: false, load: false); blank.lastActiveAt = .distantPast

        let archived = session.archiveIdleTabs(unusedFor: day)
        XCTAssertEqual(Set(archived), [older.id, old.id])
        XCTAssertEqual(session.archivedTabs.map(\.id), [old.id, older.id], "Most recently used first")
        let open = Set(session.tabs.map(\.id))
        for kept in [current, fresh, pinned, editing, privateTab, blank] { XCTAssertTrue(open.contains(kept.id)) }
        XCTAssertFalse(open.contains(old.id))
        XCTAssertFalse(session.canReopenTab, "Archiving doesn't fill Recently Closed")
        XCTAssertEqual(session.selectedTabID, current.id)
        XCTAssertTrue(session.archiveIdleTabs(unusedFor: day).isEmpty, "Nothing left to archive")
    }

    func testReopeningRemovingAndClearingArchivedTabs() throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let session = controller.session
        let first = page(session, "first", idle: 2 * day), second = page(session, "second", idle: 2 * day)
        let third = page(session, "third", idle: 2 * day)
        session.archiveIdleTabs(unusedFor: day)
        let current = session.selectedTabID

        let behind = try XCTUnwrap(session.reopenArchivedTab(first.id, select: false))
        XCTAssertEqual(behind.url, first.url)
        XCTAssertEqual(session.selectedTabID, current, "Reopening behind keeps the current tab")
        let front = try XCTUnwrap(session.reopenArchivedTab(second.id))
        XCTAssertEqual(session.selectedTabID, front.id)
        XCTAssertEqual(session.archivedTabs.map(\.id), [third.id])
        XCTAssertNil(session.reopenArchivedTab(second.id), "Each archived tab reopens once")

        session.removeArchivedTab(third.id)
        XCTAssertTrue(session.archivedTabs.isEmpty)
        _ = page(session, "fourth", idle: 2 * day)
        session.archiveIdleTabs(unusedFor: day)
        session.clearArchivedTabs()
        XCTAssertTrue(session.archivedTabs.isEmpty)
    }

    func testIdleTimesAndTheArchiveAreSavedLocallyButNeverSynced() throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let session = controller.session
        let idle = page(session, "idle", idle: 2 * day)
        let kept = page(session, "kept", idle: 3600)
        session.archiveIdleTabs(unusedFor: day)
        let snapshot = session.snapshot()
        XCTAssertEqual(snapshot.archivedTabs?.map(\.id), [idle.id])
        let saved = try XCTUnwrap(snapshot.tabLastActive?[kept.id.uuidString])
        XCTAssertEqual(saved.timeIntervalSince1970, kept.lastActiveAt.timeIntervalSince1970, accuracy: 0.001)
        let synced = session.continuitySnapshot()
        XCTAssertNil(synced.archivedTabs)
        XCTAssertNil(synced.tabLastActive)

        // Sanitizing drops times for tabs no longer saved and caps the archive.
        var oversized = snapshot
        oversized.tabLastActive?["gone"] = .distantPast
        oversized.archivedTabs = (0..<(ArchivedTab.limit + 5)).map {
            ArchivedTab(record: TabRecord(title: "\($0)", url: URL(string: "https://a\($0).example")), archivedAt: Date())
        }
        let clean = oversized.sanitized()
        XCTAssertNil(clean.tabLastActive?["gone"])
        XCTAssertEqual(clean.archivedTabs?.count, ArchivedTab.limit)
    }

    func testRestoredTabsKeepTheirIdleTimeAndTabsWithoutOneCountAsUsedNow() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("archive-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let idle = TabRecord(title: "Idle", url: URL(string: "https://idle.example"))
        let unknown = TabRecord(title: "Unknown", url: URL(string: "https://unknown.example"))
        let home = TabRecord()
        let archived = ArchivedTab(record: TabRecord(title: "Old", url: URL(string: "https://old.example")), archivedAt: .distantPast)
        var snapshot = BrowserSnapshot(tabs: [home, idle, unknown], selectedTabID: home.id)
        snapshot.tabLastActive = [idle.id.uuidString: Date().addingTimeInterval(-2 * day)]
        snapshot.archivedTabs = [archived]
        try SessionFileStore(fileURL: BrowserProfile.personal.directory(in: root).appendingPathComponent("session.json"))
            .save(snapshot, discardPrevious: true)
        let controller = BrowserController(rootDirectory: root, testing: true); defer { controller.shutdown() }
        let session = controller.session
        XCTAssertEqual(session.archivedTabs.map(\.id), [archived.id])
        XCTAssertEqual(session.archiveIdleTabs(unusedFor: day), [idle.id],
                       "A tab saved without an idle time, as before this update, isn't archived at once")
    }

    func testClearingHistoryClearsArchivedTabs() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let session = controller.session
        _ = page(session, "one", idle: 2 * day)
        session.archiveIdleTabs(unusedFor: day)
        XCTAssertFalse(session.archivedTabs.isEmpty)
        session.clearHistory()
        XCTAssertTrue(session.archivedTabs.isEmpty, "Archived tabs are part of browsing history")
    }

    func testProfilesArchiveOnlyOnceAnIntervalIsChosen() throws {
        let profiles = BrowserProfiles(testing: true); defer { profiles.shutdown() }
        XCTAssertEqual(profiles.autoArchive, .never, "Off by default")
        let session = profiles.controller.session
        let idle = page(session, "idle", idle: 2 * day)
        XCTAssertEqual(profiles.archiveIdleTabs(), 0)
        XCTAssertTrue(session.tabs.contains { $0.id == idle.id })
        profiles.autoArchive = .oneWeek
        XCTAssertTrue(session.tabs.contains { $0.id == idle.id }, "Two days is less than a week")
        profiles.autoArchive = .oneDay
        XCTAssertFalse(session.tabs.contains { $0.id == idle.id }, "Choosing an interval archives at once")
        XCTAssertEqual(session.archivedTabs.map(\.id), [idle.id])
        profiles.autoArchive = .never
    }

    func testCommandBarFindsAndReopensArchivedTabs() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let session = controller.session
        let tab = page(session, "lighthouse", idle: 2 * day)
        session.archiveIdleTabs(unusedFor: day)
        let commands = OrivCommandRegistry.commands(OrivCommandContext(controller: controller, profiles: nil,
                                                                       openPrivateWindow: {}, openSettings: {}))
        XCTAssertTrue(commands.contains { $0.id == "archived-tabs" }, "Offered while the archive has tabs")
        let model = CommandBarModel()
        model.query = "lighthouse"
        await model.update(session: session, commands: commands, isPrivate: false)
        let row = try XCTUnwrap(model.rows.first { $0.group == .archived })
        XCTAssertEqual(row.verb, "Reopen")
        XCTAssertTrue(row.opensInBackground)
        controller.showCommandBar()
        let current = session.selectedTabID
        controller.runCommandBarRow(row, background: true)
        XCTAssertEqual(session.selectedTabID, current)
        XCTAssertEqual(session.tabs.last?.url, tab.url)
        XCTAssertTrue(session.archivedTabs.isEmpty)

        _ = page(session, "harbour", idle: 2 * day)
        session.archiveIdleTabs(unusedFor: day)
        model.query = "harbour"
        await model.update(session: session, commands: commands, isPrivate: true)
        XCTAssertFalse(model.rows.contains { $0.group == .archived }, "A private bar doesn't show archived tabs")
    }

    func testTheArchiveSweepRunsOnlyWhileAnIntervalIsChosen() {
        let profiles = BrowserProfiles(testing: true); defer { profiles.shutdown() }
        profiles.sweepsArchive = true
        XCTAssertFalse(profiles.isSweepingArchive, "Nothing wakes while archiving is off")
        profiles.autoArchive = .oneDay
        XCTAssertTrue(profiles.isSweepingArchive)
        profiles.autoArchive = .oneWeek
        XCTAssertTrue(profiles.isSweepingArchive)
        profiles.autoArchive = .never
        XCTAssertFalse(profiles.isSweepingArchive)
        profiles.autoArchive = .oneDay
        profiles.shutdown()
        XCTAssertFalse(profiles.isSweepingArchive)
    }

    func testArchivedTabSearchKeepsTheNewestMatchesInOrder() {
        let archived = (0..<ArchivedTab.limit).map {
            ArchivedTab(record: TabRecord(title: $0.isMultiple(of: 2) ? "Even \($0)" : "Odd \($0)",
                                          url: URL(string: "https://page\($0).example/")), archivedAt: Date())
        }
        XCTAssertEqual(CommandBarModel.archivedRows(archived, matching: "odd").map(\.title), ["Odd 1", "Odd 3", "Odd 5"])
        XCTAssertEqual(CommandBarModel.archivedRows(archived, matching: "PAGE199.").map(\.title), ["Odd 199"])
        XCTAssertTrue(CommandBarModel.archivedRows(archived, matching: "absent").isEmpty)
    }
}
