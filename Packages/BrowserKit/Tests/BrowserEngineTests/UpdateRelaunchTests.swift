import BrowserCore
@testable import BrowserEngine
import XCTest

/// "Relaunch to Update" with "Restore tabs" off.
@MainActor final class UpdateRelaunchTests: XCTestCase {
    private let personal = BrowserProfile.personal, work = BrowserProfile(name: "Work"), old = BrowserProfile(name: "Old")
    private var defaults: UserDefaults!
    private var suite = ""
    private var folder: URL!
    private var launch = Date(timeIntervalSince1970: 1_000_000)

    override func setUp() async throws {
        suite = "oriv.tests.update-relaunch.\(UUID())"
        defaults = UserDefaults(suiteName: suite)
        defaults.set(false, forKey: "browser.restoreTabs")
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        for profile in [personal, work, old] {
            let records = ["pin", "left", "right"].map { TabRecord(url: URL(string: "https://\($0).test"), isPinned: $0 == "pin") }
            var saved = BrowserSnapshot(tabs: records)
            saved.splits = [TabSplit(leading: records[1].id, trailing: records[2].id)]
            try store(profile).save(saved, discardPrevious: true)
        }
    }
    override func tearDown() async throws {
        UpdateRelaunch.begin(profiles: [], defaults)
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }
    private func store(_ profile: BrowserProfile) -> SessionFileStore {
        SessionFileStore(fileURL: folder.appendingPathComponent(profile.id.uuidString).appendingPathComponent("session.json"))
    }
    /// Loads a profile as the app does and closes it again. Returns how many tabs came back, and splits.
    private func load(_ profile: BrowserProfile) -> [Int] {
        let session = BrowserSession(store: store(profile), dataStore: .nonPersistent(), adBlocker: AdBlocker(defaults: nil),
                                     settings: BrowserSettings(defaults: defaults), reopensEveryTab: UpdateRelaunch.reopens(profile.id))
        defer { session.shutdown() }
        return [session.tabs.count, session.splits.count]
    }

    func testEveryProfileThatWasOpenGetsItsTabsBackHoweverLateItLoads() {
        UpdateRelaunch.mark(profiles: [personal.id, work.id], defaults, now: launch)
        UpdateRelaunch.begin(profiles: [personal.id, work.id, old.id], defaults, now: launch.addingTimeInterval(20))
        XCTAssertTrue(UpdateRelaunch.isThisLaunch)
        XCTAssertNil(defaults.object(forKey: UpdateRelaunch.key), "Decided once: the marker is gone before anything loads")
        XCTAssertEqual(load(personal), [3, 1])
        XCTAssertEqual(load(work), [3, 1])
        XCTAssertEqual(load(old), [1, 0], "It wasn't open, so its tabs ended when its last session did")
        XCTAssertEqual(load(work), [1, 0], "Only the first load belongs to the update")
    }

    func testAProfileStillWaitingSurvivesASecondUpdate() {
        UpdateRelaunch.mark(profiles: [personal.id, work.id], defaults, now: launch)
        UpdateRelaunch.begin(profiles: [], defaults, now: launch)
        XCTAssertEqual(load(personal), [3, 1])
        UpdateRelaunch.mark(profiles: [personal.id], defaults, now: launch)
        UpdateRelaunch.begin(profiles: [], defaults, now: launch)
        XCTAssertEqual(load(work), [3, 1])
    }

    func testUpdatingFromAVersionThatNamedNoProfilesReopensThemAll() {
        defaults.set(launch, forKey: UpdateRelaunch.key)
        UpdateRelaunch.begin(profiles: [personal.id, work.id], defaults, now: launch.addingTimeInterval(20))
        XCTAssertEqual(load(work), [3, 1])
    }

    func testTheNewVersionIsThatRelaunchHoweverLongItTookToInstall() {
        UpdateRelaunch.mark(profiles: [work.id], defaults, now: launch, version: "1")
        UpdateRelaunch.begin(profiles: [work.id], defaults, now: launch.addingTimeInterval(3600), version: "2")
        XCTAssertTrue(UpdateRelaunch.isThisLaunch)
        XCTAssertEqual(load(work), [3, 1])
        UpdateRelaunch.begin(profiles: [work.id], defaults, now: launch.addingTimeInterval(3700), version: "3")
        XCTAssertFalse(UpdateRelaunch.isThisLaunch, "Only once")
    }

    func testOnlyANewerVersionCountsLongAfterQuitting() {
        // The install failed, and Oriv was opened again later.
        UpdateRelaunch.mark(profiles: [work.id], defaults, now: launch, version: "115")
        UpdateRelaunch.begin(profiles: [work.id], defaults, now: launch.addingTimeInterval(3600), version: "115")
        XCTAssertFalse(UpdateRelaunch.isThisLaunch)
        // Opened at once, it still brings back what was open.
        UpdateRelaunch.mark(profiles: [work.id], defaults, now: launch, version: "115")
        UpdateRelaunch.begin(profiles: [work.id], defaults, now: launch.addingTimeInterval(20), version: "115")
        XCTAssertTrue(UpdateRelaunch.isThisLaunch)
        // Someone went back to an older version. 99 comes before 115.
        UpdateRelaunch.mark(profiles: [work.id], defaults, now: launch, version: "115")
        UpdateRelaunch.begin(profiles: [work.id], defaults, now: launch.addingTimeInterval(3600), version: "99")
        XCTAssertFalse(UpdateRelaunch.isThisLaunch)
        UpdateRelaunch.mark(profiles: [work.id], defaults, now: launch, version: "99")
        UpdateRelaunch.begin(profiles: [work.id], defaults, now: launch.addingTimeInterval(3600), version: "115")
        XCTAssertTrue(UpdateRelaunch.isThisLaunch)
    }

    func testAVersionLeftBehindWithoutItsTimeIsIgnored() {
        defaults.set("1", forKey: UpdateRelaunch.versionKey)
        defaults.set([work.id.uuidString], forKey: UpdateRelaunch.profilesKey)
        UpdateRelaunch.begin(profiles: [work.id], defaults, now: launch, version: "2")
        XCTAssertFalse(UpdateRelaunch.isThisLaunch)
        XCTAssertEqual(load(work), [1, 0])
        XCTAssertNil(defaults.object(forKey: UpdateRelaunch.versionKey), "And cleared")
    }

    func testAnOrdinaryLaunchFollowsTheSetting() {
        UpdateRelaunch.begin(profiles: [personal.id], defaults, now: launch)
        XCTAssertFalse(UpdateRelaunch.isThisLaunch)
        XCTAssertEqual(load(personal), [1, 0])
        UpdateRelaunch.mark(profiles: [work.id], defaults, now: launch)
        UpdateRelaunch.begin(profiles: [work.id], defaults, now: launch.addingTimeInterval(121))
        XCTAssertEqual(load(work), [1, 0], "Two minutes on, it's no longer that relaunch")
    }
}
