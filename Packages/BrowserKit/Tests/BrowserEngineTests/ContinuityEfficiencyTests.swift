import AppKit
import XCTest
@testable import BrowserCore
@testable import BrowserEngine

@MainActor final class ContinuityEfficiencyTests: XCTestCase {
    func testShutdownRetriesTheLatestReplicaAfterAQueuedWriteFailed() throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = ContinuityStore(url: root.appendingPathComponent("replica.json"))
        let store = EfficiencyReplicaStore(disk: disk, failFirstSave: true)
        let sync = BrowserContinuity(root: nil, deviceName: "Test device", replicaStore: store)
        sync.setHandoff(true)
        sync.shutdown()
        XCTAssertEqual(try disk.load()?.handoffEnabled, true)
    }

    /// The browser bar asks for the devices on every redraw.
    func testAskingForDevicesDoesNotReadTheRecords() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let profile = BrowserProfile.personalID, cloud = EfficiencyTransport(), store = ContinuityStore(url: root.appendingPathComponent("replica.json"))
        var saved = ContinuityReplica(deviceName: "Test device")
        saved.enabled = true
        for number in 0..<5_000 {
            let entry = HistoryEntry(title: "Page \(number)", url: URL(string: "https://example.test/\(number)")!)
            try saved.put(ContinuityRecord.historyKey(profile, entry.id), .history(profile, entry), seed: true)
        }
        let mac = ContinuityDevice(id: UUID(), name: "Example Mac"), key = ContinuityRecord.deviceKey(mac.id)
        try saved.put(key, .device(mac))
        try store.save(saved)
        let session = BrowserSession(dataStore: .nonPersistent(), adBlocker: AdBlocker(defaults: nil), settings: BrowserSettings(defaults: nil))
        let sync = BrowserContinuity(root: nil, deviceName: "Test device", transportFactory: { cloud }, replicaStore: store)
        sync.configure(profiles: { [.personal] }, source: { _ in ContinuitySource(session: session, preferences: { [:] }, applyPreferences: { _ in }) }, importProfiles: { _ in })
        defer { sync.shutdown(); session.shutdown() }
        let counter = ContinuityReplica.VisitCounter()
        ContinuityReplica.$visitCounter.withValue(counter) {
            for _ in 0..<100 {
                XCTAssertEqual(sync.otherDevices.map(\.name), ["Example Mac"])
                _ = sync.canSendPage
            }
        }
        XCTAssertEqual(counter.visits, 0, "Drawing a menu must not look through history")

        // A new name and a removal still arrive.
        await sync.syncNow()
        let writer = UUID()
        cloud.incoming = [ContinuityRecord(id: key, counter: 50_000, writer: writer, payload: .device(ContinuityDevice(id: mac.id, name: "Studio Mac")))]
        await sync.syncNow()
        XCTAssertEqual(sync.otherDevices.map(\.name), ["Studio Mac"])
        XCTAssertTrue(sync.canSendPage)
        cloud.incoming = [ContinuityRecord(id: key, counter: 50_001, writer: writer, payload: nil)]
        await sync.syncNow()
        XCTAssertTrue(sync.otherDevices.isEmpty)
        XCTAssertFalse(sync.canSendPage)
    }

    /// The list is kept apart from the records, so it has to follow every way they can change.
    func testOtherDevicesFollowEveryChange() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cloud = EfficiencyTransport(), store = ContinuityStore(url: root.appendingPathComponent("replica.json"))
        func open() -> BrowserContinuity {
            let sync = BrowserContinuity(root: nil, deviceName: "Test iPhone", transportFactory: { cloud }, replicaStore: store)
            sync.configure(profiles: { [] }, source: { _ in nil }, importProfiles: { _ in })
            return sync
        }
        func record(_ id: UUID, _ name: String?, _ counter: Int64) -> ContinuityRecord {
            ContinuityRecord(id: ContinuityRecord.deviceKey(id), counter: counter, writer: id,
                             payload: name.map { .device(ContinuityDevice(id: id, name: $0, updatedAt: Date(timeIntervalSince1970: 1_000))) })
        }
        func check(_ sync: BrowserContinuity, _ names: [String], canSend: Bool, _ when: String, line: UInt = #line) {
            XCTAssertEqual(sync.otherDevices.map(\.name), names, when, line: line)
            XCTAssertEqual(sync.otherDevices, sync.state.devices.filter { $0.id != sync.state.deviceID }, when, line: line)
            XCTAssertEqual(sync.canSendPage, canSend, when, line: line)
        }
        let mac = UUID(), pad = UUID()
        let sync = open()
        check(sync, [], canSend: false, "Sync has never been on")
        sync.setEnabled(true)
        check(sync, [], canSend: false, "Before the first sync")
        cloud.records[ContinuityRecord.deviceKey(mac)] = record(mac, "Example Mac", 1)
        await sync.syncNow()
        check(sync, ["Example Mac"], canSend: true, "The first sync found one")
        cloud.incoming = [record(pad, "Example iPad", 100)]
        await sync.syncNow()
        check(sync, ["Example Mac", "Example iPad"].sorted(), canSend: true, "Another arrived")
        cloud.incoming = [record(mac, "Studio Mac", 101)]
        await sync.syncNow()
        check(sync, ["Example iPad", "Studio Mac"], canSend: true, "One was renamed")
        cloud.incoming = [record(mac, "Older Mac", 50)]
        await sync.syncNow()
        check(sync, ["Example iPad", "Studio Mac"], canSend: true, "An older record changes nothing")
        sync.setDeviceName("Renamed iPhone")
        await sync.syncNow()
        check(sync, ["Example iPad", "Studio Mac"], canSend: true, "This device never lists itself")
        sync.setHandoff(!sync.state.handoffEnabled)
        check(sync, ["Example iPad", "Studio Mac"], canSend: true, "Handoff has no part in it")
        cloud.incoming = [record(pad, nil, 200)]
        await sync.syncNow()
        check(sync, ["Studio Mac"], canSend: true, "One was removed")

        sync.setEnabled(false)
        check(sync, ["Studio Mac"], canSend: false, "Sync is paused")
        sync.setEnabled(true)
        check(sync, ["Studio Mac"], canSend: false, "The account isn't verified again yet")
        sync.setDeviceName("Test iPhone")
        cloud.conflicts = [record(pad, "Returned iPad", 300)]
        await sync.syncNow()
        check(sync, ["Returned iPad", "Studio Mac"], canSend: true, "One came back as an upload's conflict")
        cloud.notifyAccountChanged()
        check(sync, ["Returned iPad", "Studio Mac"], canSend: false, "The iCloud account may have changed")
        sync.shutdown()

        let relaunched = open(); defer { relaunched.shutdown() }
        check(relaunched, ["Returned iPad", "Studio Mac"], canSend: false, "After a relaunch, before its first sync")
        await relaunched.syncNow()
        check(relaunched, ["Returned iPad", "Studio Mac"], canSend: true, "After its first sync")

        // The records take the device before this fails, and the next download has nothing new to say about it.
        let visit = HistoryEntry(title: "Example", url: URL(string: "https://example.test/")!, visitedAt: Date(timeIntervalSince1970: 500))
        let profile = BrowserProfile.personalID, writer = UUID(), last = Int64.max - 100_001
        cloud.incoming = [record(mac, "Last Mac", last),
                          ContinuityRecord(id: ContinuityRecord.historyKey(profile, visit.id), counter: 400, writer: writer, payload: .history(profile, visit)),
                          ContinuityRecord(id: "clear.\(profile).\(UUID())", counter: 401, writer: writer,
                                           payload: .historyClear(profile, since: Date(timeIntervalSince1970: 0), through: Date(timeIntervalSince1970: 1_000)))]
        await relaunched.syncNow()
        XCTAssertEqual(relaunched.status, ContinuityError.storageFull.localizedDescription)
        check(relaunched, ["Last Mac", "Returned iPad"], canSend: false, "The merge failed after it took the new name")
    }

    func testNoChangeCycleWithFiveThousandRecordsAndSessionSavePerformance() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let profile = BrowserProfile.personalID
        let bookmarks = (0..<200).map { Bookmark(title: "Bookmark \($0)", url: URL(string: "https://example.test/bookmark/\($0)")!) }
        let history = (0..<500).map { HistoryEntry(title: "History \($0)", url: URL(string: "https://example.test/history/\($0)")!) }
        let disk = SessionFileStore(fileURL: root.appendingPathComponent("session.json"))
        try disk.save(BrowserSnapshot(tabs: (0..<20).map { _ in TabRecord() }, bookmarks: bookmarks, history: history))
        let session = BrowserSession(store: disk, dataStore: .nonPersistent(), adBlocker: AdBlocker(defaults: nil), settings: BrowserSettings(defaults: nil))
        session.setProfileActive(false)
        let cloud = EfficiencyTransport()
        for b in bookmarks { let key = ContinuityRecord.bookmarkKey(profile, b.id); cloud.records[key] = ContinuityRecord(id: key, counter: 1, writer: UUID(), payload: .bookmark(profile, b)) }
        for h in history { let key = ContinuityRecord.historyKey(profile, h.id); cloud.records[key] = ContinuityRecord(id: key, counter: 1, writer: UUID(), payload: .history(profile, h)) }
        for _ in 0..<4300 { let key = ContinuityRecord.bookmarkKey(profile, UUID()); cloud.records[key] = ContinuityRecord(id: key, counter: 1, writer: UUID(), payload: nil) }
        let spy = EfficiencyReplicaStore(disk: ContinuityStore(url: root.appendingPathComponent("continuity/replica.json")))
        let sync = BrowserContinuity(root: root, deviceName: "Test device", transportFactory: { cloud }, replicaStore: spy)
        var applies = 0, captures = 0
        sync.configure(profiles: { [.personal] }, source: { _ in ContinuitySource(session: session, preferences: { captures += 1; return [:] }, applyPreferences: { _ in }) }, importProfiles: { _ in applies += 1 })
        defer { sync.shutdown(); session.shutdown() }
        sync.setEnabled(true); await sync.syncNow(); await sync.syncNow()
        XCTAssertTrue(sync.state.dirtyKeys.isEmpty)
        var cycles: [Double] = [], saves: [Double] = [], durableSaves: [Double] = [], unchanged: [Double] = []
        for i in 0..<7 {
            let fetches = cloud.fetches, pushes = cloud.pushes, accounts = cloud.accountChecks
            let persists = spy.saves, applied = applies, captured = captures
            var start = ContinuousClock.now
            await sync.syncNow()
            XCTAssertEqual(cloud.fetches - fetches, 1)
            XCTAssertEqual(cloud.accountChecks - accounts, 1)
            XCTAssertEqual(cloud.pushes - pushes, 0)
            XCTAssertEqual(spy.saves - persists, 0)
            XCTAssertEqual(applies - applied, 0)
            XCTAssertEqual(captures - captured, 0)
            cycles.append(milliseconds(start.duration(to: .now)))
            start = .now
            session.saveNow()
            unchanged.append(milliseconds(start.duration(to: .now)))
            session.selectTab(session.tabs[i % 2].id)
            start = .now
            session.saveNow()
            saves.append(milliseconds(start.duration(to: .now)))
            session.flushPersistence()
            durableSaves.append(milliseconds(start.duration(to: .now)))
        }
        XCTAssertLessThan(try XCTUnwrap(cycles.max()), 5, "No-change main-actor work must stay below 5 ms")
        session.flushPersistence()
        print("PHASE_A_MEASURE records=\(sync.state.records.count) tabs=20 bookmarks=200 history=500 median_cycle_ms=\(cycles.sorted()[3]) median_changed_save_ms=\(saves.sorted()[3]) median_unchanged_save_ms=\(unchanged.sorted()[3]) median_durable_save_ms=\(durableSaves.sorted()[3])")
    }
    func testSidebarDropCoalescesContinuityCaptureAndSyncsFinalOrder() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionFileStore(fileURL: root.appendingPathComponent("session.json"))
        let records = (0..<100).map {
            TabRecord(title: "Tab \($0)", url: URL(string: "https://example.test/\($0)"), isPinned: $0 == 0)
        }
        try store.save(BrowserSnapshot(tabs: records, selectedTabID: records[0].id))
        let session = BrowserSession(store: store, dataStore: .nonPersistent(), adBlocker: AdBlocker(defaults: nil),
                                     settings: BrowserSettings(defaults: nil))
        let cloud = EfficiencyTransport()
        let sync = BrowserContinuity(root: nil, deviceName: "Test device", transportFactory: { cloud })
        sync.configure(profiles: { [.personal] }, source: { _ in
            ContinuitySource(session: session, preferences: { [:] }, applyPreferences: { _ in })
        }, importProfiles: { _ in })
        defer { sync.shutdown(); session.shutdown() }
        sync.setEnabled(true)
        await sync.syncNow()
        XCTAssertTrue(sync.state.dirtyKeys.isEmpty)

        let counter = sync.state.counter
        session.placeSidebarTab(records[0].id, pinned: false, relativeTo: records[2].id, after: true)
        session.placeSidebarTab(records[0].id, pinned: false, relativeTo: records[5].id, after: true)
        XCTAssertEqual(sync.state.counter, counter, "The drop must not synchronously capture the replica")
        session.saveNow()
        session.flushPersistence()
        await sync.syncNow()

        let expected = Array(records[1...5].map(\.id)) + [records[0].id] + records.dropFirst(6).map(\.id)
        let positions = cloud.records.values.compactMap { record -> (id: UUID, position: Int, pinned: Bool)? in
            guard case .tab(_, let device, let tab, let position) = record.payload, device == sync.state.deviceID else { return nil }
            return (tab.id, position, tab.isPinned)
        }
        XCTAssertEqual(positions.sorted { $0.position < $1.position }.map(\.id), expected)
        XCTAssertFalse(positions.contains(where: \.pinned))
    }

    func testOnlyChangedKeysAndDeletionTombstonesArePushed() async throws {
        _ = NSApplication.shared
        let session = BrowserSession(dataStore: .nonPersistent(), adBlocker: AdBlocker(defaults: nil), settings: BrowserSettings(defaults: nil))
        session.setProfileActive(false)
        let cloud = EfficiencyTransport()
        let sync = BrowserContinuity(root: nil, deviceName: "Test device", transportFactory: { cloud })
        sync.configure(profiles: { [.personal] }, source: { _ in ContinuitySource(session: session, preferences: { [:] }, applyPreferences: { _ in }) }, importProfiles: { _ in })
        defer { sync.shutdown(); session.shutdown() }
        sync.setEnabled(true); await sync.syncNow()
        let bookmark = Bookmark(title: "Changed", url: URL(string: "https://example.test/changed")!)
        session.importBookmarks([bookmark])
        let key = ContinuityRecord.bookmarkKey(BrowserProfile.personalID, bookmark.id)
        XCTAssertEqual(sync.state.dirtyKeys, [key])
        cloud.failPush = true; await sync.syncNow()
        XCTAssertEqual(sync.state.dirtyKeys, [key])
        cloud.failPush = false; await sync.syncNow()
        XCTAssertEqual(cloud.lastPushed.map(\.id), [key]); XCTAssertTrue(sync.state.dirtyKeys.isEmpty)
        session.removeBookmark(bookmark.id); await sync.syncNow()
        XCTAssertEqual(cloud.lastPushed.map(\.id), [key]); XCTAssertNil(cloud.lastPushed.first?.payload)
        XCTAssertTrue(sync.state.dirtyKeys.isEmpty)
    }
    func testAccountNotificationDuringFetchPreventsImportAndUpload() async throws {
        _ = NSApplication.shared
        let session = BrowserSession(dataStore: .nonPersistent(), adBlocker: AdBlocker(defaults: nil), settings: BrowserSettings(defaults: nil))
        session.setProfileActive(false)
        let cloud = EfficiencyTransport()
        let sync = BrowserContinuity(root: nil, deviceName: "Test device", transportFactory: { cloud })
        var applies = 0
        sync.configure(profiles: { [.personal] }, source: { _ in ContinuitySource(session: session, preferences: { [:] }, applyPreferences: { _ in }) }, importProfiles: { _ in applies += 1 })
        defer { sync.shutdown(); session.shutdown() }
        sync.setEnabled(true)
        cloud.duringFetch = { cloud.notifyAccountChanged() }
        await sync.syncNow()
        XCTAssertEqual(cloud.accountChecks, 1); XCTAssertEqual(cloud.pushes, 0)
        XCTAssertEqual(applies, 0); XCTAssertFalse(sync.accountVerified)
    }
    func testAccountSwitchDuringFetchWithoutNotificationPreventsMergeAndUpload() async throws {
        let cloud = EfficiencyTransport()
        let bookmark = Bookmark(title: "Other account", url: URL(string: "https://example.test/other-account")!)
        let key = ContinuityRecord.bookmarkKey(BrowserProfile.personalID, bookmark.id)
        cloud.records[key] = ContinuityRecord(id: key, counter: 1, writer: UUID(), payload: .bookmark(BrowserProfile.personalID, bookmark))
        let sync = BrowserContinuity(root: nil, deviceName: "Test device", transportFactory: { cloud })
        var applies = 0
        sync.configure(profiles: { [] }, source: { _ in nil }, importProfiles: { _ in applies += 1 })
        defer { sync.shutdown() }
        sync.setEnabled(true)
        let records = sync.state.records
        cloud.duringFetch = { cloud.accountID = "other-account" }
        await sync.syncNow()
        XCTAssertEqual(cloud.accountChecks, 2); XCTAssertEqual(cloud.fetches, 1)
        XCTAssertEqual(sync.state.records, records); XCTAssertEqual(applies, 0)
        XCTAssertEqual(cloud.pushes, 0); XCTAssertTrue(cloud.lastPushed.isEmpty)
        XCTAssertEqual(sync.state.accountID, "synthetic-account")
        XCTAssertEqual(sync.status, ContinuityError.accountChanged.localizedDescription)
        XCTAssertFalse(sync.accountVerified); XCTAssertNil(sync.state.lastSync)
    }
    func testAccountSwitchBeforePushWithoutNotificationRetainsDirtyRecords() async throws {
        let cloud = EfficiencyTransport()
        let device = ContinuityDevice(id: UUID(), name: "Remote device")
        let key = ContinuityRecord.deviceKey(device.id)
        cloud.records[key] = ContinuityRecord(id: key, counter: 1, writer: device.id, payload: .device(device))
        let sync = BrowserContinuity(root: nil, deviceName: "Test device", transportFactory: { cloud })
        var applies = 0
        sync.configure(profiles: { [] }, source: { _ in nil }, importProfiles: { _ in applies += 1 })
        defer { sync.shutdown() }
        sync.setEnabled(true)
        let dirtyKeys = sync.state.dirtyKeys
        XCTAssertFalse(dirtyKeys.isEmpty)
        cloud.duringAccountCheck = { if cloud.accountChecks == 3 { cloud.accountID = "other-account" } }
        await sync.syncNow()
        XCTAssertEqual(cloud.accountChecks, 3); XCTAssertEqual(cloud.fetches, 1)
        XCTAssertEqual(sync.state.records[key], cloud.records[key])
        XCTAssertEqual(cloud.pushes, 0); XCTAssertTrue(cloud.lastPushed.isEmpty)
        XCTAssertEqual(sync.state.dirtyKeys, dirtyKeys); XCTAssertEqual(applies, 0)
        XCTAssertEqual(sync.state.accountID, "synthetic-account")
        XCTAssertEqual(sync.status, ContinuityError.accountChanged.localizedDescription)
        XCTAssertFalse(sync.accountVerified); XCTAssertNil(sync.state.lastSync)
    }
    func testLocalChangeReadsOnlyItsProfileAndDoesNotObtainAnotherSource() async throws {
        _ = NSApplication.shared
        let session = BrowserSession(dataStore: .nonPersistent(), adBlocker: AdBlocker(defaults: nil), settings: BrowserSettings(defaults: nil))
        session.setProfileActive(false)
        let cloud = EfficiencyTransport(), unloaded = BrowserProfile(name: "Unloaded")
        let sync = BrowserContinuity(root: nil, deviceName: "Test device", transportFactory: { cloud })
        var obtains = 0, reads = 0
        sync.configure(profiles: { [.personal, unloaded] }, source: { profile in
            obtains += 1
            guard profile.isPersonal else { return nil }
            return ContinuitySource(session: session, preferences: { reads += 1; return [:] }, applyPreferences: { _ in })
        }, importProfiles: { _ in })
        defer { sync.shutdown(); session.shutdown() }
        sync.setEnabled(true); await sync.syncNow()
        let before = obtains
        session.importBookmarks([Bookmark(title: "Changed", url: URL(string: "https://example.test/local")!)])
        XCTAssertEqual(obtains, before)
        let captured = reads
        sync.refreshLocal()
        XCTAssertEqual(obtains, before); XCTAssertEqual(reads, captured)
    }
    func testPendingRequestDeliversAfterProfileRestorationWithoutRemoteChanges() async throws {
        _ = NSApplication.shared
        let session = BrowserSession(dataStore: .nonPersistent(), adBlocker: AdBlocker(defaults: nil), settings: BrowserSettings(defaults: nil))
        session.setProfileActive(false)
        let cloud = EfficiencyTransport(), work = BrowserProfile(name: "Work")
        var profiles: [BrowserProfile] = [.personal]
        let sync = BrowserContinuity(root: nil, deviceName: "Test device", transportFactory: { cloud })
        sync.configure(profiles: { profiles }, source: { _ in ContinuitySource(session: session, preferences: { [:] }, applyPreferences: { _ in }) }, importProfiles: { _ in })
        defer { sync.shutdown(); session.shutdown() }
        sync.setEnabled(true); await sync.syncNow()
        let request = ContinuityOpenRequest(targetDeviceID: sync.state.deviceID, sourceDeviceID: UUID(), sourceDeviceName: "Test source", url: URL(string: "https://example.test/pending")!, title: "Pending", profileID: work.id)
        cloud.incoming = [ContinuityRecord(id: ContinuityRecord.openRequestKey(request.id), counter: 500, writer: request.sourceDeviceID, payload: .openRequest(request))]
        await sync.syncNow()
        XCTAssertNil(session.selectedTab?.url)
        profiles = [work]; sync.profilesChanged()
        await sync.syncNow()
        XCTAssertEqual(session.selectedTab?.url, request.url)
        XCTAssertNil(sync.state.records[ContinuityRecord.openRequestKey(request.id)]?.payload)
    }
    func testSendPageBypassesTheTwoSecondDebounce() async throws {
        _ = NSApplication.shared
        let session = BrowserSession(dataStore: .nonPersistent(), adBlocker: AdBlocker(defaults: nil), settings: BrowserSettings(defaults: nil))
        session.setProfileActive(false)
        let cloud = EfficiencyTransport()
        let target = ContinuityDevice(id: UUID(), name: "Test target")
        let key = ContinuityRecord.deviceKey(target.id)
        cloud.records[key] = ContinuityRecord(id: key, counter: 1, writer: target.id, payload: .device(target))
        let sync = BrowserContinuity(root: nil, deviceName: "Test device", transportFactory: { cloud })
        sync.configure(profiles: { [.personal] }, source: { _ in ContinuitySource(session: session, preferences: { [:] }, applyPreferences: { _ in }) }, importProfiles: { _ in })
        defer { sync.shutdown(); session.shutdown() }
        sync.setEnabled(true); await sync.syncNow()
        let page = try XCTUnwrap(ContinuityPage(url: URL(string: "https://example.test/immediate"), title: "Immediate", profile: .personal, isPrivate: false))
        let before = cloud.pushes, start = ContinuousClock.now
        XCTAssertTrue(sync.sendPage(page, to: target.id))
        while cloud.pushes == before, start.duration(to: .now) < .seconds(1) { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertGreaterThan(cloud.pushes, before)
        XCTAssertLessThan(milliseconds(start.duration(to: .now)), 1000)
        XCTAssertTrue(cloud.lastPushed.contains { if case .openRequest = $0.payload { return true }; return false })
    }
    func testReplicaPersistsOnceForAChangedCycleAndOffStateDoesNotCreateAStore() async throws {
        _ = NSApplication.shared
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = ContinuityStore(url: root.appendingPathComponent("continuity/replica.json"))
        let spy = EfficiencyReplicaStore(disk: disk), cloud = EfficiencyTransport()
        let session = BrowserSession(dataStore: .nonPersistent(), adBlocker: AdBlocker(defaults: nil), settings: BrowserSettings(defaults: nil))
        session.setProfileActive(false)
        let off = BrowserContinuity(root: root, deviceName: "Test device", transportFactory: { cloud })
        var obtains = 0
        off.configure(profiles: { [.personal] }, source: { _ in obtains += 1; return nil }, importProfiles: { _ in })
        off.profilesChanged(); off.setForeground(false); off.shutdown()
        XCTAssertEqual(obtains, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: disk.url.path))
        let sync = BrowserContinuity(root: root, deviceName: "Test device", transportFactory: { cloud }, replicaStore: spy)
        sync.configure(profiles: { [.personal] }, source: { _ in ContinuitySource(session: session, preferences: { [:] }, applyPreferences: { _ in }) }, importProfiles: { _ in })
        defer { sync.shutdown(); session.shutdown() }
        sync.setEnabled(true); await sync.syncNow()
        let before = spy.saves
        session.importBookmarks([Bookmark(title: "Changed", url: URL(string: "https://example.test/one-write")!)])
        await sync.syncNow()
        // What iCloud acknowledges isn't worth a second write.
        try sync.waitForWrites()
        XCTAssertEqual(spy.saves - before, 1)
    }
    func testHistoryDeletionJournalIsDurableBeforeTheNextSync() async throws {
        _ = NSApplication.shared
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = ContinuityStore(url: root.appendingPathComponent("continuity/replica.json"))
        let session = BrowserSession(dataStore: .nonPersistent(), adBlocker: AdBlocker(defaults: nil), settings: BrowserSettings(defaults: nil))
        session.setProfileActive(false)
        let cloud = EfficiencyTransport()
        let history = HistoryEntry(title: "Erase", url: URL(string: "https://example.test/erase")!)
        let key = ContinuityRecord.historyKey(BrowserProfile.personalID, history.id)
        cloud.records[key] = ContinuityRecord(id: key, counter: 1, writer: UUID(), payload: .history(BrowserProfile.personalID, history))
        let sync = BrowserContinuity(root: root, deviceName: "Test device", transportFactory: { cloud })
        sync.configure(profiles: { [.personal] }, source: { _ in ContinuitySource(session: session, preferences: { [:] }, applyPreferences: { _ in }) }, importProfiles: { _ in })
        defer { sync.shutdown(); session.shutdown() }
        sync.setEnabled(true); await sync.syncNow()
        XCTAssertEqual(session.history, [history])
        session.clearHistory()
        let durable = try XCTUnwrap(disk.load())
        XCTAssertNil(durable.records[key]?.payload)
        XCTAssertTrue(durable.historyWasCleared(BrowserProfile.personalID, history.visitedAt))
        XCTAssertTrue(durable.dirtyKeys.contains(key))
    }
    func testPausingDuringFetchPersistsTheOptOutBeforeReturning() async throws {
        _ = NSApplication.shared
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = ContinuityStore(url: root.appendingPathComponent("continuity/replica.json"))
        let cloud = EfficiencyTransport()
        let sync = BrowserContinuity(root: root, deviceName: "Test device", transportFactory: { cloud })
        defer { sync.shutdown() }
        sync.setEnabled(true); await sync.syncNow()
        let pushes = cloud.pushes
        cloud.duringFetch = { sync.setEnabled(false) }
        await sync.syncNow()
        XCTAssertFalse(try XCTUnwrap(disk.load()).enabled)
        XCTAssertEqual(cloud.pushes, pushes)
    }
    private func milliseconds(_ duration: Duration) -> Double { Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15 }
}

@MainActor private final class EfficiencyTransport: ContinuityTransport {
    var records: [String: ContinuityRecord] = [:]
    var incoming: [ContinuityRecord] = []
    var fetches = 0, pushes = 0, accountChecks = 0
    var lastPushed: [ContinuityRecord] = []
    var failPush = false
    /// Returned once by the next upload.
    var conflicts: [ContinuityRecord] = []
    var accountID = "synthetic-account"
    var duringAccountCheck: (() -> Void)?
    var duringFetch: (() -> Void)?
    private var accountChanged: (@MainActor () -> Void)?
    func watchAccountChanges(_ handler: @escaping @MainActor () -> Void) { accountChanged = handler }
    func notifyAccountChanged() { accountChanged?() }
    func accountIdentifier() async throws -> String {
        accountChecks += 1; duringAccountCheck?(); return accountID
    }
    private var fetched = false
    func fetch(allowZoneCreation: Bool) async throws -> [ContinuityRecord] {
        fetches += 1
        duringFetch?()
        defer { fetched = true; incoming = [] }
        return fetched ? incoming : Array(records.values)
    }
    func push(_ values: [ContinuityRecord]) async throws -> [ContinuityRecord] {
        pushes += 1; lastPushed = values
        if failPush { throw URLError(.networkConnectionLost) }
        for value in values { records[value.id] = value }
        defer { conflicts = [] }
        return conflicts
    }
}

private final class EfficiencyReplicaStore: ContinuityReplicaStore, @unchecked Sendable {
    let disk: ContinuityStore
    private let lock = NSLock()
    private var count = 0
    var saves: Int { lock.lock(); defer { lock.unlock() }; return count }
    private var failFirstSave: Bool
    init(disk: ContinuityStore, failFirstSave: Bool = false) { self.disk = disk; self.failFirstSave = failFirstSave }
    func load() throws -> ContinuityReplica? { try disk.load() }
    func save(_ state: ContinuityReplica) throws {
        XCTAssertFalse(Thread.isMainThread)
        if lock.withLock({ defer { failFirstSave = false }; return failFirstSave }) { throw CocoaError(.fileWriteOutOfSpace) }
        try disk.save(state)
        lock.lock(); count += 1; lock.unlock()
    }
}
