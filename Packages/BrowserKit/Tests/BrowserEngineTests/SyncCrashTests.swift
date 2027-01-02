#if os(macOS) && DEBUG
import AppKit
@testable import BrowserCore
@testable import BrowserEngine
import WebKit
import XCTest

/// Oriv keeps a session, a history database and a sync replica in separate files, and iCloud is a
/// fourth copy. These tests stop Oriv between any two writes, open it again from exactly the files
/// there were, and check that nothing deleted comes back and nothing added is lost.
@MainActor final class SyncCrashTests: XCTestCase {
    override func setUp() async throws { _ = NSApplication.shared }
    override func tearDown() async throws { OrderedFileWriter.probe = nil; VisitHistoryStore.probe = nil }

    private func world() async -> CrashWorld {
        let world = CrashWorld()
        addTeardownBlock { @MainActor in world.finish() }
        await world.join()
        return world
    }

    // MARK: Uploads

    func testWhatIsDeletedAfterItsUploadStaysDeleted() async throws {
        let kinds: [(String, (CrashWorld) -> () -> Void)] = [
            ("bookmark", { world in let id = world.addBookmark(); return { world.removeBookmark(id) } }),
            ("visit", { world in let id = world.visit(); return { world.removeVisit(id) } }),
            ("tab", { world in let id = world.openTab(); return { world.session.closeTab(id) } }),
            ("preference", { world in world.setPreference("first"); return { world.setPreference("second") } }),
        ]
        for (name, add) in kinds {
            let world = await world()
            world.context = name
            let delete = add(world)
            world.session.saveNow(); world.land(.session)
            // Leaves the replica's next write waiting for the disk.
            await world.cycle(landingReplica: false)
            delete()
            world.session.saveNow(); world.land(.session); world.settle("deleted")
            world.land(.replica)
            await world.cycle()
            try await world.check()
            world.finish()
        }
    }

    func testAnUploadedBookmarkIsInTheSavedSession() async throws {
        let world = await world()
        world.addBookmark()
        // The session's own write is still waiting for the disk.
        await world.cycle()
        world.land(.replica); world.settle("sent")
        try await world.check()
    }

    // MARK: Received changes

    func testChangesMadeAfterReceivingSurvive() async throws {
        let world = await world()
        let received = world.cloud.remoteBookmark()
        world.cloud.remotePreference()
        await world.cycle(landingReplica: false)
        world.addBookmark()
        world.land(.session); world.settle("added")
        world.removeBookmark(received)
        world.land(.session); world.settle("removed")
        world.setPreference("mine"); world.settle("chosen")
        try await world.check()
    }

    func testChangesSurviveWhenTheReceivedOnesCouldNotBeSaved() async throws {
        // Before they're applied, and when they should be marked as done.
        for failing in [FailingReplicaStore.Failing.first, .second] {
            let world = await world()
            world.context = "after \(failing.skip)"
            world.setPreference("theirs"); await world.cycle()
            let received = world.cloud.remoteBookmark()
            world.replica.failing = failing
            await world.cycle()
            world.replica.failing = .none
            world.setPreference("mine"); world.addBookmark(); world.visit()
            world.land(.session); world.settle("added")
            await world.cycle()
            XCTAssertTrue(world.session.bookmarks.contains { $0.id == received })
            try await world.check()
            world.finish()
        }
    }

    func testADeletionSurvivesWhileTheReplicaKeepsFailing() async throws {
        let world = await world()
        let older = world.addBookmark(), oldVisit = world.visit()
        world.setPreference("theirs"); await world.cycle()
        let received = world.cloud.remoteBookmark(), receivedVisit = world.cloud.remoteVisit(), kept = world.cloud.remoteBookmark()
        // The journal is saved. Nothing after it is, also after the next launch.
        world.replica.failing = .init(skip: 1, count: .max)
        await world.cycle()
        world.removeBookmark(received); world.land(.session); world.settle("received one removed")
        world.setPreference("mine"); world.removeVisit(receivedVisit); world.settle("setting and visit")
        await world.relaunch()
        XCTAssertFalse(world.session.bookmarks.contains { $0.id == received })
        world.removeBookmark(older); world.removeVisit(oldVisit); world.addBookmark()
        world.land(.session); world.settle("more removed")
        await world.relaunch()
        XCTAssertEqual(world.session.bookmarks.count, 2)
        XCTAssertTrue(world.session.bookmarks.contains { $0.id == kept })
        world.replica.failing = .none
        try await world.check()
    }

    func testASettingSurvivesAJournalThatNeverReachedTheSession() async throws {
        let world = await world()
        world.setPreference("theirs"); await world.cycle()
        // One journal is applied but not marked done. The next is only saved, after its first write fails.
        world.cloud.remoteBookmark()
        world.replica.failing = .init(skip: 1, count: 2)
        await world.cycle()
        world.cloud.remotePreference()
        world.replica.failing = .first
        await world.cycle()
        let saved = try XCTUnwrap(ContinuityStore(url: world.folder.appendingPathComponent("continuity/replica.json")).load())
        XCTAssertTrue(saved.pendingApplication)
        world.replica.failing = .always
        world.setPreference("mine"); world.settle("setting")
        world.replica.failing = .none
        try await world.check()
    }

    func testAnOlderVersionsUnfinishedJournalKeepsWhatWasAdded() async throws {
        let world = await world()
        let received = world.cloud.remoteBookmark()
        world.replica.failing = .init(skip: 1, count: .max)
        await world.cycle()
        let added = world.addBookmark(), visit = world.visit()
        world.land(.session)
        let file = ContinuityStore(url: world.folder.appendingPathComponent("continuity/replica.json"))
        var journal = try XCTUnwrap(file.load())
        XCTAssertTrue(journal.pendingApplication)
        journal.journalID = nil
        try file.save(journal)
        world.replica.failing = .none
        await world.relaunch(); await world.cycle()
        XCTAssertEqual(Set(world.session.bookmarks.map(\.id)), [received, added])
        XCTAssertEqual(world.session.history.map(\.id), [visit])
    }

    /// The journal is one file and each profile's session another, so a crash can fall between two profiles.
    func testEachProfileKeepsItsOwnChangesWhenTheJournalStaysUnfinished() async throws {
        for reachesBoth in [true, false] {
            let label = reachesBoth ? "both" : "only the first"
            let root = URL.temporaryDirectory.appendingPathComponent("SyncCrashTests-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: root) }
            let cloud = CrashCloud(), work = BrowserProfile(name: "Work")
            let first = ProfilePair(root, work, cloud)
            first.sync.setEnabled(true); await first.sync.syncNow()
            let old = Bookmark(title: "Old", url: URL(string: "https://example.test/old")!)
            for session in [first.personal, first.work] { session.importBookmarks([old]) }
            await first.sync.syncNow()
            for session in [first.personal, first.work] { session.saveNow(); session.flushPersistence() }
            let here = cloud.remoteBookmark(), there = cloud.remoteBookmark(in: work.id), kept = cloud.remoteBookmark(in: work.id)
            first.replica.failing = .init(skip: 1, count: .max)
            let locked = root.appendingPathComponent("work/session.json")
            if !reachesBoth { try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: locked.path) }
            await first.sync.syncNow()
            try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: locked.path)
            XCTAssertTrue(try XCTUnwrap(ContinuityStore(url: root.appendingPathComponent("replica.json")).load()).pendingApplication, label)
            XCTAssertEqual(first.work.bookmarks.contains { $0.id == there }, reachesBoth, label)
            first.personal.removeBookmark(here); first.personal.removeBookmark(old.id); first.personal.flushPersistence()
            if reachesBoth { first.work.removeBookmark(there) } else { first.work.removeBookmark(old.id) }
            first.work.flushPersistence()

            // The first process saves nothing more: its replica still fails, and its sessions have no more changes.
            let second = ProfilePair(root, work, cloud)
            for _ in 0..<3 { await second.sync.syncNow() }
            XCTAssertEqual(second.personal.bookmarks.map(\.id), [], label)
            XCTAssertEqual(Set(second.work.bookmarks.map(\.id)), reachesBoth ? [old.id, kept] : [there, kept], label)
            for (session, id) in [(second.personal, BrowserProfile.personalID), (second.work, work.id)] {
                let shared = cloud.records.values.compactMap { if case .bookmark(id, let bookmark) = $0.payload { bookmark.id } else { nil } }
                XCTAssertEqual(Set(shared), Set(session.bookmarks.map(\.id)), label)
            }
            first.finish(); second.finish()
        }
    }

    func testASyncAfterAFailedSessionSaveSavesItAgain() async throws {
        for receives in [true, false] {
            let label = receives ? "while receiving" : "by itself", root = URL.temporaryDirectory.appendingPathComponent("SyncCrashTests-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: root) }
            let cloud = CrashCloud(), work = BrowserProfile(name: "Work"), pair = ProfilePair(root, work, cloud)
            defer { pair.finish() }
            try await pair.join()
            try pair.lockWork(true)
            var expected: UUID
            if receives { expected = cloud.remoteBookmark(in: work.id) }
            else {
                let own = Bookmark(title: "Own", url: URL(string: "https://example.test/own")!)
                expected = own.id
                pair.work.importBookmarks([own]); pair.work.saveNow(); pair.work.flushPersistence()
            }
            await pair.sync.syncNow()
            XCTAssertNotEqual(pair.sync.status, "Up to date", label)
            try pair.lockWork(false)
            let other = cloud.remoteBookmark()
            await pair.sync.syncNow()
            XCTAssertEqual(pair.sync.status, "Up to date", label)
            XCTAssertTrue(pair.personal.bookmarks.contains { $0.id == other }, label)
            XCTAssertTrue(pair.work.bookmarks.contains { $0.id == expected }, label)
            XCTAssertTrue(cloud.isAlive(ContinuityRecord.bookmarkKey(work.id, expected)), label)
            let saved = try SessionFileStore(fileURL: root.appendingPathComponent("work/session.json")).load().snapshot
            XCTAssertEqual(saved?.bookmarks.contains { $0.id == expected }, true, label)
        }
    }

    func testChangesSurviveWhenAnotherProfileCouldNotTakeTheReceivedOnes() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent("SyncCrashTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let cloud = CrashCloud(), work = BrowserProfile(name: "Work"), pair = ProfilePair(root, work, cloud)
        let personal = BrowserProfile.personalID
        defer { pair.finish() }
        pair.preferences = [personal: ["searchEngine": "mine"], work.id: ["searchEngine": "mine"]]
        try await pair.join()
        let received = cloud.remoteBookmark(), visit = cloud.remoteVisit(), there = cloud.remoteBookmark(in: work.id)
        for owner in [personal, work.id] { cloud.remotePreference(in: owner) }
        try pair.lockWork(true)
        await pair.sync.syncNow()
        XCTAssertTrue(pair.personal.bookmarks.contains { $0.id == received })
        XCTAssertFalse(pair.work.bookmarks.contains { $0.id == there })
        pair.personal.removeBookmark(received); pair.personal.removeHistory(visit)
        for owner in [personal, work.id] {
            XCTAssertNotEqual(pair.preferences[owner], ["searchEngine": "mine"])
            pair.preferences[owner] = ["searchEngine": "mine"]; pair.sync.refreshLocal(profileID: owner)
        }
        try pair.lockWork(false)
        for _ in 0..<3 { await pair.sync.syncNow() }
        XCTAssertEqual(pair.sync.status, "Up to date")
        XCTAssertFalse(pair.personal.bookmarks.contains { $0.id == received })
        XCTAssertFalse(pair.personal.history.contains { $0.id == visit })
        XCTAssertTrue(pair.work.bookmarks.contains { $0.id == there })
        XCTAssertFalse(cloud.isAlive(ContinuityRecord.bookmarkKey(personal, received)))
        XCTAssertFalse(cloud.isAlive(ContinuityRecord.historyKey(personal, visit)))
        for owner in [personal, work.id] {
            XCTAssertEqual(pair.preferences[owner], ["searchEngine": "mine"])
            XCTAssertEqual(cloud.records[ContinuityRecord.preferenceKey(owner, "searchEngine")]?.payload, .preference(owner, key: "searchEngine", value: "mine"))
        }
    }

    /// The session's file is saved just before the history database is.
    func testACorrectedTitleSurvivesAStopBetweenTheSessionAndItsHistory() async throws {
        let world = await world()
        let visit = world.visit(); await world.cycle()
        world.cloud.remoteTitle(visit); world.cloud.remoteBookmark()
        await world.cycle()
        XCTAssertEqual(world.session.history.first { $0.id == visit }?.title, world.cloud.title(visit))
        try await world.check()
    }

    // MARK: Changes while uploading

    func testWhatIsDeletedWhileAnUploadWaitsIsNeverSent() async throws {
        for stage in [CrashCloud.Stage.disk, .account] {
            for kind in ["bookmark", "visit", "history", "profile"] {
                let root = URL.temporaryDirectory.appendingPathComponent("SyncCrashTests-\(UUID().uuidString)")
                defer { try? FileManager.default.removeItem(at: root) }
                let cloud = CrashCloud(), work = BrowserProfile(name: "Work"), label = "\(kind) during \(stage)"
                let pair = ProfilePair(root, work, cloud)
                defer { pair.finish() }
                pair.sync.setEnabled(true); await pair.sync.syncNow()
                let page = Bookmark(title: "Deleted", url: URL(string: "https://example.test/deleted")!)
                let visit = HistoryEntry(title: "Deleted", url: page.url)
                let session = kind == "profile" ? pair.work : pair.personal, owner = kind == "profile" ? work.id : BrowserProfile.personalID
                session.importBookmarks([page]); session.selectedTab?.recordHistoryVisit?(visit, true)
                let other = Bookmark(title: "Kept", url: URL(string: "https://example.test/kept")!)
                pair.personal.importBookmarks([other])
                let sent = cloud.received.count
                let deletion = Once {
                    switch kind {
                    case "bookmark": session.removeBookmark(page.id)
                    case "visit": session.removeHistory(visit.id)
                    case "history": session.clearHistory()
                    default: do { try pair.sync.deleteProfile(work.id) } catch { XCTFail("\(label): \(error)") }
                    }
                }
                if stage == .disk { pair.replica.whenSaving = { DispatchQueue.main.async { MainActor.assumeIsolated { deletion.run() } } } }
                else {
                    var checks = 0
                    // The first check starts the sync and the second follows the download. The third is right before the upload.
                    cloud.during = { if $0 == .account { checks += 1; if checks == 3 { deletion.run() } } }
                }
                await pair.sync.syncNow()
                pair.replica.whenSaving = nil; cloud.during = nil
                XCTAssertTrue(deletion.isDone, label)
                let gone = kind == "bookmark" ? [page.id] : kind == "profile" ? [page.id, visit.id] : [visit.id]
                func leaked() -> [String] {
                    cloud.received.dropFirst(sent).filter { record in record.payload != nil && gone.contains { record.id.hasSuffix($0.uuidString) } }.map(\.id)
                }
                XCTAssertEqual(leaked(), [], label)
                if kind == "profile" { XCTAssertFalse(cloud.received.dropFirst(sent).contains { $0.payload != nil && $0.id.contains(owner.uuidString) }, label) }
                XCTAssertTrue(cloud.isAlive(ContinuityRecord.bookmarkKey(BrowserProfile.personalID, other.id)), label)
                // What was left out is sent by a sync that starts by itself.
                XCTAssertFalse(pair.sync.state.dirtyKeys.isEmpty, label)
                for _ in 0..<200 where !pair.sync.state.dirtyKeys.isEmpty || pair.sync.isSyncing {
                    pair.clock.advance(by: .seconds(2)); try await Task.sleep(for: .milliseconds(1))
                }
                XCTAssertTrue(pair.sync.state.dirtyKeys.isEmpty, label)
                XCTAssertEqual(leaked(), [], label)
            }
        }
    }

    func testWhatIsDeletedDuringALargeUploadIsNotSentInALaterRequest() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent("SyncCrashTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let cloud = CrashCloud(), pair = ProfilePair(root, BrowserProfile(name: "Work"), cloud)
        defer { pair.finish() }
        pair.sync.setEnabled(true); await pair.sync.syncNow()
        pair.personal.importBookmarks((0..<250).map { Bookmark(title: "Page", url: URL(string: "https://example.test/\($0)")!) })
        var deleted: Bookmark?
        cloud.during = { stage in
            guard stage == .pushed, deleted == nil else { return }
            deleted = pair.personal.bookmarks.first { !cloud.isAlive(ContinuityRecord.bookmarkKey(BrowserProfile.personalID, $0.id)) }
            if let deleted { pair.personal.removeBookmark(deleted.id) }
        }
        await pair.sync.syncNow()
        cloud.during = nil
        let gone = try XCTUnwrap(deleted)
        for _ in 0..<2 { await pair.sync.syncNow() }
        XCTAssertFalse(cloud.received.contains { $0.payload != nil && $0.id.hasSuffix(gone.id.uuidString) })
        XCTAssertEqual(pair.personal.bookmarks.filter { cloud.isAlive(ContinuityRecord.bookmarkKey(BrowserProfile.personalID, $0.id)) }.count, 249)
    }

    // MARK: Erased history

    func testAVisitFromAFastClockStaysErased() async throws {
        for isSite in [false, true] {
            let world = await world()
            world.context = isSite ? "site" : "all"
            let future = world.cloud.remoteVisit(aheadBy: 3_600)
            world.visit()
            await world.cycle()
            XCTAssertTrue(world.session.history.contains { $0.id == future })
            if isSite { try await world.session.forgetSite(try XCTUnwrap(BrowserSite(host: "example.org"))) } else { world.session.clearHistory() }
            world.settle("erased")
            XCTAssertNil(world.sync.state.records[ContinuityRecord.historyKey(BrowserProfile.personalID, future)]?.payload)
            await world.cycle()
            XCTAssertFalse(world.session.history.contains { $0.id == future })
            XCTAssertFalse(world.cloud.isAlive(ContinuityRecord.historyKey(BrowserProfile.personalID, future)))
            // Later visits aren't erased as well.
            let next = world.visit(); await world.cycle()
            XCTAssertTrue(world.session.history.contains { $0.id == next })
            try await world.check()
            world.finish()
        }
    }

    func testErasedHistoryStaysErased() async throws {
        let world = await world()
        let removed = world.visit()
        for _ in 0..<3 { world.visit() }
        await world.cycle(); world.land(.replica)
        world.removeVisit(removed); world.settle("removed")
        world.session.clearHistory(); world.settle("cleared")
        try await world.check()
    }

    func testErasedHistoryStaysErasedWhenTheReplicaCannotBeSaved() async throws {
        let world = await world()
        let removed = world.visit()
        for _ in 0..<3 { world.visit() }
        await world.cycle(); world.land(.replica)
        world.replica.failing = .always
        world.removeVisit(removed); world.settle("removed")
        world.session.clearHistory(); world.settle("cleared")
        world.replica.failing = .none
        try await world.check()
    }

    func testHistoryErasedWhileSyncIsPausedStaysErasedAfterARelaunch() async throws {
        let world = await world()
        for _ in 0..<3 { world.visit() }
        await world.cycle()
        world.sync.setEnabled(false); world.settle("paused")
        // Nothing has asked sync about this session yet.
        await world.relaunch()
        world.session.removeHistory(try XCTUnwrap(world.session.history.first).id); world.settle("removed")
        world.session.clearHistory(); world.settle("cleared")
        await world.relaunch(); world.settle("relaunched")
        try await world.check()
    }

    /// A visit waits to be sent, it's erased, and Oriv stops before sync hears of that. At the next launch
    /// that profile, or the one before it, can't be read.
    func testAnErasedVisitIsNotSentWhileAProfileIsDamaged() async throws {
        for damaged in ["personal", "work"] {
            for clears in [false, true] {
                let label = "\(damaged), \(clears ? "cleared" : "removed")"
                let root = URL.temporaryDirectory.appendingPathComponent("SyncCrashTests-\(UUID().uuidString)")
                defer { try? FileManager.default.removeItem(at: root) }
                let cloud = CrashCloud(), work = BrowserProfile(name: "Work"), first = ProfilePair(root, work, cloud)
                try await first.join()
                let visit = HistoryEntry(title: "Erased", url: URL(string: "https://example.test/erased")!), key = ContinuityRecord.historyKey(work.id, visit.id)
                first.work.selectedTab?.recordHistoryVisit?(visit, true)
                let kept = Bookmark(title: "Kept", url: URL(string: "https://example.test/kept")!)
                first.work.importBookmarks([kept])
                for session in [first.personal, first.work] { session.saveNow(); session.flushPersistence() }
                first.sync.flushPersistence()
                first.replica.failing = .always
                if clears { first.work.clearHistory() } else { first.work.removeHistory(visit.id) }
                first.finish()
                let journal = try XCTUnwrap(ContinuityStore(url: root.appendingPathComponent("replica.json")).load())
                XCTAssertTrue(journal.dirtyRecords.contains { $0.id == key && $0.payload != nil }, label)

                let file = root.appendingPathComponent("\(damaged)/session.json"), backup = file.appendingPathExtension("backup")
                let whole = try Data(contentsOf: file)
                for url in [file, backup] { try Data("damaged".utf8).write(to: url) }
                let second = ProfilePair(root, work, cloud)
                XCTAssertFalse((damaged == "work" ? second.work : second.personal).canPersist, label)
                second.sync.refreshLocal()
                for _ in 0..<3 { await second.sync.syncNow() }
                func isSent() -> Bool { cloud.received.contains { $0.id == key && $0.payload != nil } }
                XCTAssertFalse(isSent(), label)
                XCTAssertTrue(cloud.isAlive(ContinuityRecord.bookmarkKey(work.id, kept.id)), "\(label): everything else is still sent")
                second.finish()

                try whole.write(to: file); try FileManager.default.removeItem(at: backup)
                let third = ProfilePair(root, work, cloud)
                for _ in 0..<3 { await third.sync.syncNow() }
                XCTAssertFalse(isSent(), label)
                XCTAssertTrue(third.sync.state.dirtyKeys.isEmpty, "\(label): nothing is left waiting")
                XCTAssertFalse(third.work.history.contains { $0.id == visit.id }, label)
                third.finish()
            }
        }
    }

    /// The database that listed what was erased is damaged before sync has heard of it. Neither this device's
    /// own unsent visit nor the one iCloud still has may come back, and the other devices keep theirs.
    func testErasedHistoryStaysErasedWhenItsListIsDamaged() async throws {
        for archives in [false, true] {
            let label = archives ? "archived" : "open"
            let root = URL.temporaryDirectory.appendingPathComponent("SyncCrashTests-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: root) }
            let cloud = CrashCloud(), work = BrowserProfile(name: "Work"), first = ProfilePair(root, work, cloud)
            try await first.join()
            func entry(_ name: String) -> HistoryEntry { HistoryEntry(title: name, url: URL(string: "https://example.test/\(name)")!) }
            func key(_ visit: HistoryEntry) -> String { ContinuityRecord.historyKey(work.id, visit.id) }
            let sent = entry("sent"), unsent = entry("unsent")
            first.work.selectedTab?.recordHistoryVisit?(sent, true)
            for _ in 0..<2 { await first.sync.syncNow() }
            XCTAssertTrue(cloud.isAlive(key(sent)), label)
            first.work.selectedTab?.recordHistoryVisit?(unsent, true)
            for session in [first.personal, first.work] { session.saveNow(); session.flushPersistence() }
            first.sync.flushPersistence()
            first.replica.failing = .always
            first.work.removeHistory(unsent.id); first.work.removeHistory(sent.id)
            first.finish()
            try Data("damaged".utf8).write(to: root.appendingPathComponent("work/history.sqlite"))

            let second = ProfilePair(root, work, cloud)
            XCTAssertTrue(second.work.canPersist, label)
            second.sync.refreshLocal()
            if archives { second.isWorkArchived = true; second.sync.profilesChanged() }
            for _ in 0..<3 { await second.sync.syncNow() }
            second.isWorkArchived = false
            second.sync.profilesChanged()
            for _ in 0..<3 { await second.sync.syncNow() }
            XCTAssertEqual(second.work.history, [], label)
            XCTAssertFalse(cloud.received.contains { $0.id == key(unsent) && $0.payload != nil }, "\(label): it was sent")
            XCTAssertTrue(cloud.isAlive(key(sent)), "\(label): a lost list mustn't erase other devices' history")
            // What's visited from now on is shared as before.
            let next = entry("next")
            second.work.selectedTab?.recordHistoryVisit?(next, true)
            for _ in 0..<2 { await second.sync.syncNow() }
            XCTAssertTrue(cloud.isAlive(key(next)), label)
            for session in [second.personal, second.work] { session.saveNow(); session.flushPersistence() }
            second.sync.flushPersistence(); second.finish()

            let third = ProfilePair(root, work, cloud)
            for _ in 0..<3 { await third.sync.syncNow() }
            XCTAssertEqual(third.work.history.map(\.id), [next.id], "\(label): nor at a later launch")
            XCTAssertFalse(cloud.received.contains { $0.id == key(unsent) && $0.payload != nil }, label)
            third.finish()
        }
    }

    /// Archived, a profile isn't read at the next launch either. Whether its erased visits are known has to be remembered.
    func testAnArchivedProfilesHistoryIsSentOnlyIfItsErasuresWereRead() async throws {
        for isDamaged in [true, false] {
            for syncsBeforeRelaunch in [true, false] {
                let label = "\(isDamaged ? "damaged" : "readable"), \(syncsBeforeRelaunch ? "same launch" : "next launch")"
                let root = URL.temporaryDirectory.appendingPathComponent("SyncCrashTests-\(UUID().uuidString)")
                defer { try? FileManager.default.removeItem(at: root) }
                let cloud = CrashCloud(), work = BrowserProfile(name: "Work"), first = ProfilePair(root, work, cloud)
                try await first.join()
                let visit = HistoryEntry(title: "Visit", url: URL(string: "https://example.test/visit")!), key = ContinuityRecord.historyKey(work.id, visit.id)
                first.work.selectedTab?.recordHistoryVisit?(visit, true)
                for session in [first.personal, first.work] { session.saveNow(); session.flushPersistence() }
                first.sync.flushPersistence()
                first.replica.failing = .always
                if isDamaged { first.work.removeHistory(visit.id) }
                first.finish()

                let file = root.appendingPathComponent("work/session.json"), backup = file.appendingPathExtension("backup"), whole = try Data(contentsOf: file)
                if isDamaged { for url in [file, backup] { try Data("damaged".utf8).write(to: url) } }
                func isSent() -> Bool { cloud.received.contains { $0.id == key && $0.payload != nil } }
                let second = ProfilePair(root, work, cloud)
                second.sync.refreshLocal()
                second.isWorkArchived = true
                second.sync.profilesChanged()
                if syncsBeforeRelaunch {
                    for _ in 0..<3 { await second.sync.syncNow() }
                    XCTAssertEqual(isSent(), !isDamaged, label)
                }
                second.sync.flushPersistence(); second.finish()

                let third = ProfilePair(root, work, cloud)
                third.isWorkArchived = true
                for _ in 0..<3 { await third.sync.syncNow() }
                XCTAssertEqual(isSent(), !isDamaged, label)
                third.sync.flushPersistence(); third.finish()

                // Restored, it can erase again, so what was known no longer counts.
                if isDamaged { try whole.write(to: file); try? FileManager.default.removeItem(at: backup) }
                let fourth = ProfilePair(root, work, cloud)
                for _ in 0..<3 { await fourth.sync.syncNow() }
                XCTAssertEqual(isSent(), !isDamaged, label)
                XCTAssertTrue(fourth.sync.state.dirtyKeys.isEmpty, "\(label): nothing is left waiting")
                XCTAssertNotEqual(fourth.sync.state.settledProfiles?.contains(work.id), true, label)
                fourth.finish()
            }
        }
    }

    /// Nothing listens to a profile that couldn't be attached again, so what it erases then is unknown.
    func testAProfileArchivedAgainAfterAFailedRestoreCountsAsUnread() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent("SyncCrashTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let cloud = CrashCloud(), work = BrowserProfile(name: "Work"), first = ProfilePair(root, work, cloud)
        try await first.join()
        let visit = HistoryEntry(title: "Visit", url: URL(string: "https://example.test/visit")!), key = ContinuityRecord.historyKey(work.id, visit.id)
        first.work.selectedTab?.recordHistoryVisit?(visit, true)
        for session in [first.personal, first.work] { session.saveNow(); session.flushPersistence() }
        first.sync.refreshLocal()
        first.isWorkArchived = true
        first.sync.profilesChanged()
        first.sync.flushPersistence(); first.finish()

        let second = ProfilePair(root, work, cloud)
        second.isWorkArchived = true
        second.sync.refreshLocal()
        XCTAssertEqual(second.sync.state.settledProfiles, [work.id])
        XCTAssertTrue(second.sync.state.dirtyKeys.contains(key), "The visit still waits to be sent")
        second.replica.failing = .always
        second.isWorkArchived = false
        second.sync.profilesChanged()
        second.work.removeHistory(visit.id)
        for session in [second.personal, second.work] { session.saveNow(); session.flushPersistence() }
        second.isWorkArchived = true
        second.sync.profilesChanged()
        second.replica.failing = .none
        func isSent() -> Bool { cloud.received.contains { $0.id == key && $0.payload != nil } }
        for _ in 0..<3 { await second.sync.syncNow() }
        XCTAssertFalse(isSent())
        second.sync.flushPersistence(); second.finish()

        let third = ProfilePair(root, work, cloud)
        third.isWorkArchived = true
        for _ in 0..<3 { await third.sync.syncNow() }
        XCTAssertFalse(isSent(), "Nor at the next launch")
        third.isWorkArchived = false
        third.sync.profilesChanged()
        for _ in 0..<3 { await third.sync.syncNow() }
        XCTAssertFalse(isSent())
        XCTAssertTrue(third.sync.state.dirtyKeys.isEmpty, "Read again, nothing is left waiting")
        third.finish()
    }

    func testClearingHistoryBeforeJoiningLeavesOtherDevicesAlone() async throws {
        let world = CrashWorld()
        addTeardownBlock { @MainActor in world.finish() }
        let other = world.cloud.remoteVisit()
        world.visit(); world.session.clearHistory()
        await world.join()
        await world.cycle()
        XCTAssertEqual(world.session.history.map(\.id), [other])
        XCTAssertNotNil(world.cloud.records[ContinuityRecord.historyKey(BrowserProfile.personalID, other)]?.payload)
    }

    // MARK: Accounts, pausing and failures

    func testTheAccountIsOnDiskBeforeAnythingIsSentToIt() async throws {
        let world = CrashWorld()
        addTeardownBlock { @MainActor in world.finish() }
        world.addBookmark(); world.visit(); world.land(.session); world.settle("start")
        await world.join()
        try await world.check(onAnotherAccount: true)
    }

    func testNothingIsSentWhenTheAccountCannotBeSaved() async throws {
        let world = CrashWorld()
        addTeardownBlock { @MainActor in world.finish() }
        world.addBookmark()
        world.replica.failing = .always
        await world.join()
        XCTAssertTrue(world.cloud.records.isEmpty)
        XCTAssertFalse(world.sync.accountVerified)
        world.replica.failing = .none
        await world.cycle()
        XCTAssertFalse(world.cloud.records.isEmpty)
        XCTAssertTrue(world.sync.accountVerified)
    }

    func testAChangeMadeAfterPausingDuringASyncIsJournaled() async throws {
        let world = await world()
        var bookmark: UUID?
        world.cloud.during = { stage in
            guard stage == .fetch, bookmark == nil else { return }
            world.sync.setEnabled(false)
            bookmark = world.addBookmark()
        }
        await world.cycle()
        world.cloud.during = nil
        world.clock.advance(by: .seconds(10))
        world.land(.replica)
        let saved = try XCTUnwrap(ContinuityStore(url: world.folder.appendingPathComponent("continuity/replica.json")).load())
        XCTAssertEqual(saved.bookmarks(for: BrowserProfile.personalID).map(\.id), [try XCTUnwrap(bookmark)])
    }

    func testAnOlderFailedWriteDoesNotHideANewerGoodOne() async throws {
        let world = await world()
        world.replica.failing = .first
        world.addBookmark(); await world.cycle(landingReplica: false)
        world.addBookmark(); await world.cycle(landingReplica: false)
        world.land(.replica)
        await world.idle()
        world.clock.advance(by: .seconds(2)); await world.idle()
        XCTAssertTrue(world.sync.accountVerified, world.sync.status)
        XCTAssertNotEqual(world.sync.status, CocoaError(.fileWriteOutOfSpace).localizedDescription)
    }

    // MARK: Everything together

    /// Random use, stopped at every write. Each stop is a relaunch, so a run checks a sample of them.
    /// SYNC_CRASH_SEEDS tries more after a change to sync.
    func testStoppingAtAnyWriteLosesAndRestoresNothing() async throws {
        let start = ContinuousClock.now
        let seeds = ProcessInfo.processInfo.environment["SYNC_CRASH_SEEDS"].flatMap(UInt64.init) ?? 10
        var stops = 0, checked = 0, failed = 0
        for seed in UInt64(20_261_226)..<20_261_226 + seeds {
            let world = CrashWorld(hasWork: true), random = Dice(seed: seed)
            world.context = "seed \(seed)"
            await world.join(during: random)
            for _ in 0..<45 { await world.step(random) }
            await world.cycle(during: random)
            stops += world.recorder.points.count
            checked += try await world.check(sample: 16, random)
            world.finish()
            if world.hasFailed { failed += 1 }
            if failed == 6 { break }
        }
        print("SYNC_CRASHES seeds=\(seeds) failed=\(failed) stops=\(stops) relaunched=\(checked) time=\(start.duration(to: .now))")
    }
}

// MARK: - World

/// One device with real files, a second device that changes iCloud, and a disk that writes only when told to.
@MainActor private final class CrashWorld {
    let root = URL.temporaryDirectory.appendingPathComponent("SyncCrashTests-\(UUID().uuidString)")
    let cloud = CrashCloud(), recorder = Recorder(), held = HeldWrites()
    /// Timers end with the process that set them.
    private(set) var clock = ManualClock()
    private(set) var folder: URL
    /// Everything happens in the first profile. A second one, if there is one, has bookmarks.
    private(set) var session: BrowserSession!, work: BrowserSession?, sync: BrowserContinuity!, replica: FailingReplicaStore!
    private var launches = 0, number = 0, lastRemoved: (session: BrowserSession, id: UUID)?, locked: URL?
    private let hasWork: Bool, workProfile = BrowserProfile(name: "Work")
    private var transport: CrashTransport?
    private var retired: [(BrowserContinuity, [BrowserSession])] = []
    private var sessions: [BrowserSession] { [session] + (work.map { [$0] } ?? []) }
    private var bookmarks: Set<UUID> { Set(sessions.flatMap(\.bookmarks).map(\.id)) }
    private func owner(_ session: BrowserSession) -> UUID { session === work ? workProfile.id : profile }
    var context = "", hasFailed = false
    private let hosts = ["example.test", "example.com", "example.org"]
    private let profile = BrowserProfile.personalID

    init(hasWork: Bool = false) {
        folder = root; self.hasWork = hasWork
        recorder.cloud = cloud.box
        held.landed = { [recorder] in recorder.capture() }
        OrderedFileWriter.probe = held
        VisitHistoryStore.probe = { [recorder] in recorder.capture() }
        cloud.sending = { [unowned self] records in
            guard recorder.isRecording else { return }
            let bookmarks = self.bookmarks, visits = Set(session.history.map(\.id))
            let deleted = records.filter {
                switch $0.payload {
                case .bookmark(_, let bookmark): !bookmarks.contains(bookmark.id)
                case .history(_, let visit): !visits.contains(visit.id)
                default: false
                }
            }
            if !deleted.isEmpty { hasFailed = true; XCTFail("\(context): sent \(deleted.count) items deleted before") }
        }
        launch()
    }

    private var isFinished = false
    func finish() {
        guard !isFinished else { return }
        isFinished = true
        held.releaseAll()
        lock(nil)
        for (sync, sessions) in retired + [(sync!, sessions)] { sync.shutdown(); sessions.forEach { $0.shutdown() } }
        retired = []
        OrderedFileWriter.probe = nil; VisitHistoryStore.probe = nil
        try? FileManager.default.removeItem(at: root)
    }

    /// Opens Oriv on the files in a new folder, which hold what the last one had on disk.
    private func launch(_ files: [String: Data] = [:], held isHeld: Bool = true) {
        launches += 1; clock = ManualClock(); lastRemoved = nil
        folder = root.appendingPathComponent("\(launches)")
        for (name, data) in files {
            let file = folder.appendingPathComponent(name)
            try! FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try! data.write(to: file)
        }
        try! FileManager.default.createDirectory(at: folder.appendingPathComponent("continuity"), withIntermediateDirectories: true)
        replica = FailingReplicaStore(folder.appendingPathComponent("continuity/replica.json"))
        func open(_ name: String) -> BrowserSession {
            let session = BrowserSession(store: SessionFileStore(fileURL: folder.appendingPathComponent(name)), dataStore: .nonPersistent(),
                                         adBlocker: AdBlocker(defaults: nil), settings: BrowserSettings(defaults: nil))
            session.setProfileActive(false)
            session.saveDelay.timer = clock.timer; session.titleDelay.timer = clock.timer
            return session
        }
        session = open("session.json"); work = hasWork ? open("work/session.json") : nil
        transport?.isOver = true
        let transport = cloud.transport(), session = session!, work = work, recorder = recorder
        self.transport = transport
        sync = BrowserContinuity(root: nil, deviceName: "Test device", transportFactory: { transport }, replicaStore: replica)
        sync.syncDelay.timer = clock.timer; sync.persistenceDelay.timer = clock.timer; sync.retryTimer = clock.timer
        let profiles = hasWork ? [.personal, workProfile] : [BrowserProfile.personal]
        sync.configure(profiles: { profiles }, source: {
            if !$0.isPersonal, let work { return ContinuitySource(session: work, preferences: { [:] }, applyPreferences: { _ in }) }
            return ContinuitySource(session: session, preferences: { recorder.preferences }, applyPreferences: { recorder.preferences.merge($0) { _, new in new } })
        }, importProfiles: { _ in })
        recorder.folder = isHeld ? folder : nil
        if isHeld { held.hold(sessions: sessions.map { $0.writer!.writer }, replica: sync.writer) }
    }

    /// The process ends now. What it had on disk stays; what it still had to write is lost.
    func relaunch() async {
        settle("relaunch")
        let point = recorder.points.last!
        lock(nil)
        retired.append((sync, sessions))
        held.releaseAll()
        let failing = replica.failing
        launch(point.files)
        replica.failing = failing
        // As both apps do at launch, before anyone can change anything.
        sync.setForeground(true)
        if sync.state.pendingApplication { await idle() }
        settle("relaunched")
    }

    func join(during random: Dice? = nil) async {
        recorder.label = "join"
        sync.setEnabled(true)
        await cycle(during: random)
        settle("joined")
    }

    // MARK: This device

    @discardableResult func addBookmark(in session: BrowserSession? = nil) -> UUID {
        number += 1
        let bookmark = Bookmark(title: "Bookmark \(number)", url: page("bookmark"))
        (session ?? self.session!).importBookmarks([bookmark]); return bookmark.id
    }
    func removeBookmark(_ id: UUID) {
        guard let session = sessions.first(where: { $0.bookmarks.contains { $0.id == id } }) else { return }
        recorder.removed.insert(id); session.removeBookmark(id); lastRemoved = (session, id)
    }
    @discardableResult func visit() -> UUID {
        number += 1
        let entry = HistoryEntry(title: "Visit \(number)", url: page("visit"), visitedAt: .now)
        session.selectedTab?.recordHistoryVisit?(entry, true)
        recorder.visits[entry.id] = entry
        return entry.id
    }
    func removeVisit(_ id: UUID) { session.removeHistory(id) }
    @discardableResult func openTab() -> UUID { number += 1; return session.addTab(url: page("tab"), load: false).id }
    func setPreference(_ value: String) {
        recorder.preferences["appearance"] = value
        sync.refreshLocal(profileID: profile)
    }
    private func page(_ kind: String) -> URL { URL(string: "https://\(hosts[number % 3])/\(kind)/\(number)")! }
    private func clearHistory(since date: Date) {
        recorder.localClears.append((nil, date, .distantFuture))
        session.clearHistory(since: date)
        recorder.localClears[recorder.localClears.count - 1].through = .now
    }

    // MARK: Disk

    func land(_ kind: HeldWrites.Kind) {
        // The main actor waits here, so the files don't change while they're looked at.
        for writer in kind == .replica ? [sync.writer] : sessions.map({ $0.writer!.writer }) { try? writer.afterQueued {} }
    }
    /// Makes saving one session fail, or none.
    private func lock(_ session: BrowserSession?) {
        if let locked { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: locked.path) }
        locked = session.map { folder.appendingPathComponent($0 === work ? "work/session.json" : "session.json") }
        if let locked { try? FileManager.default.setAttributes([.immutable: true], ofItemAtPath: locked.path) }
    }

    /// Runs a sync to its end. While it waits for the disk or iCloud, the person goes on using Oriv.
    func cycle(landingReplica: Bool = true, during random: Dice? = nil) async {
        if let random { cloud.during = { [unowned self] _ in if random.roll(25) { self.use(random) } } }
        defer { if random != nil { cloud.during = nil } }
        var finished = false
        Task { await sync.syncNow(); finished = true }
        await run(landingReplica: landingReplica, during: random) { finished && !self.sync.isSyncing }
        settle("synced")
    }
    func idle() async {
        for _ in 0..<20 { await Task.yield() }
        await run(landingReplica: true, during: nil) { !self.sync.isSyncing }
    }
    private func run(landingReplica: Bool, during random: Dice?, until finished: () -> Bool) async {
        let start = ContinuousClock.now
        while !finished() {
            guard start.duration(to: .now) < .seconds(20) else { hasFailed = true; return XCTFail("\(context): sync never finished") }
            if held.isHeld(.replica), sync.isSyncing {
                if let random, random.roll(50) { use(random) }
                if !landingReplica { return }
                land(.replica)
            }
            try? await Task.sleep(for: .microseconds(100))
        }
    }

    /// Ends a step: what the person sees now decides what every stop since the last step must keep.
    func settle(_ label: String) {
        recorder.visits.merge(cloud.visits) { known, _ in known }
        recorder.capture()
        recorder.settle(bookmarks: bookmarks, visits: Set(session.history.map(\.id)), label: "\(context) \(label)")
    }

    // MARK: Random use

    /// Something a person can do at any moment, also in the middle of a sync.
    private func use(_ random: Dice) {
        settle("before use")
        let label: String
        switch random.next(100) {
        case 0..<24: label = "add bookmark"; addBookmark(in: random.pick(sessions))
        case 24..<36: label = "remove bookmark"; if let bookmark = random.pick(sessions.flatMap(\.bookmarks)) { removeBookmark(bookmark.id) }
        case 36..<39: label = "undo"; if let lastRemoved, !recorder.gone.contains(lastRemoved.id) { lastRemoved.session.undoBookmarkRemoval() }
        case 39..<56: label = "visit"; visit()
        case 56..<63: label = "remove visit"; if let visit = random.pick(session.history) { removeVisit(visit.id) }
        case 63..<66: label = "clear history"; clearHistory(since: .distantPast)
        case 66..<69: label = "clear recent history"; if let visit = random.pick(session.history) { clearHistory(since: visit.visitedAt) }
        case 69..<77: label = "open tab"; openTab()
        case 77..<82: label = "close tab"; if session.tabs.count > 1, let tab = random.pick(session.tabs) { session.closeTab(tab.id) }
        case 82..<90: label = "preference"; number += 1; setPreference("choice \(number)")
        case 90..<92: label = "pause"; sync.setEnabled(false)
        default: label = "save"; sessions.forEach { $0.saveNow() }; land(.session)
        }
        settle(label)
    }

    func step(_ random: Dice) async {
        switch random.next(100) {
        case 0..<40: use(random)
        case 40..<56: remote(random)
        case 56..<78: await cycle(during: random)
        case 78..<82: land(.session); settle("session saved")
        case 82..<85: land(.replica); settle("replica saved")
        case 85..<89:
            clock.advance(by: .seconds(random.next(12)))
            await idle(); settle("time passes")
        case 89..<92: await relaunch()
        case 92..<94: sync.setForeground(false); settle("background")
        case 94..<96: replica.failing = .init(skip: random.next(4), count: 1 + random.next(random.roll(50) ? 2 : 12))
        case 96:
            cloud.switchAccount("other"); await cycle(during: random)
            cloud.switchAccount("main"); await idle(); settle("account changed and back")
        case 97:
            let site = BrowserSite(host: hosts[random.next(3)])!
            recorder.localClears.append((site, .distantPast, .distantFuture))
            try? await session.forgetSite(site)
            recorder.localClears[recorder.localClears.count - 1].through = .now
            settle("forget site")
        default: lock(random.pick(sessions))
        }
        if locked != nil, random.roll(20) { lock(nil) }
        if !sync.state.enabled, random.roll(40) { sync.setEnabled(true); await idle(); settle("resume") }
    }

    private func remote(_ random: Dice) {
        settle("before remote")
        switch random.next(100) {
        case 0..<35: cloud.remoteBookmark(in: owner(random.pick(sessions)!))
        case 35..<50:
            // One both devices have, and that this device isn't also deleting.
            let shared = sessions.flatMap { session in session.bookmarks.map { (id: $0.id, key: ContinuityRecord.bookmarkKey(owner(session), $0.id)) } }
            if let bookmark = random.pick(shared.filter { cloud.isAlive($0.key) }) { recorder.gone.insert(bookmark.id); cloud.remoteDelete(bookmark.key) }
        case 50..<70: cloud.remoteVisit(aheadBy: random.roll(20) ? 3_600 : 0)
        case 70..<78:
            let shared = session.history.filter { cloud.isAlive(ContinuityRecord.historyKey(profile, $0.id)) }
            if let visit = random.pick(shared) { recorder.gone.insert(visit.id); cloud.remoteDelete(ContinuityRecord.historyKey(profile, visit.id)) }
        case 78..<81: cloud.remoteClear()
        case 81..<84: cloud.remoteForget(hosts[random.next(3)])
        case 84..<90: cloud.remotePreference()
        case 90..<95: if let visit = random.pick(session.history.filter { cloud.isAlive(ContinuityRecord.historyKey(profile, $0.id)) }) { cloud.remoteTitle(visit.id) }
        default: cloud.remoteHeartbeat()
        }
        settle("remote change")
    }

    // MARK: Checking

    /// Relaunches from each recorded stop, or a sample of them, and lets sync finish.
    @discardableResult func check(sample: Int = .max, _ random: Dice? = nil, onAnotherAccount: Bool = false) async throws -> Int {
        recorder.isRecording = false
        lock(nil)
        retired.append((sync, sessions)); held.releaseAll()
        var points = recorder.points
        if let random, points.count > sample { points = (0..<sample).map { _ in random.pick(points)! } }
        let live = cloud.state
        for (index, point) in points.enumerated() {
            if onAnotherAccount || index % 8 == 7 { await checkAnotherAccount(point) }
            cloud.state = point.cloud; cloud.state.account = "main"
            recorder.preferences = point.preferences
            launch(point.files, held: false)
            let savedBookmarks = bookmarks, savedVisits = Set(session.history.map(\.id))
            await converge()
            let problems = problems(at: point, savedBookmarks, savedVisits)
            if !problems.isEmpty { hasFailed = true; XCTFail("\(point.label), stop \(index): \(problems.joined(separator: "; "))") }
            sync.shutdown(); sessions.forEach { $0.shutdown() }
            // The first of a random run is enough to look into.
            if !problems.isEmpty, random != nil { break }
        }
        cloud.state = live
        launch(held: false)
        return points.count
    }
    private func converge() async {
        if !sync.state.enabled { sync.setEnabled(true) }
        for _ in 0..<4 {
            await sync.syncNow()
            while sync.isSyncing { await Task.yield() }
        }
    }

    private func problems(at point: Recorder.Point, _ savedBookmarks: Set<UUID>, _ savedVisits: Set<UUID>) -> [String] {
        var problems: [String] = []
        let records = point.cloud.accounts["main", default: [:]]
        func alive(_ records: [String: ContinuityRecord], _ kind: String) -> Set<UUID> {
            Set(records.values.compactMap { $0.payload != nil && $0.id.hasPrefix("\(kind).") ? UUID(uuidString: String($0.id.split(separator: ".").last!)) : nil })
        }
        func compare(_ name: String, now: Set<UUID>, cloud: Set<UUID>, must: Set<UUID>, mustNot: Set<UUID>) {
            for id in must.subtracting(now) {
                let saved = try? JSONDecoder().decode(ContinuityReplica.self, from: point.files["continuity/replica.json"] ?? Data())
                let record = saved?.records.values.first { $0.id.hasSuffix(id.uuidString) }
                problems.append("""
                    \(name) lost one: in the session file \((savedBookmarks.union(savedVisits)).contains(id)), on screen \(point.after.bookmarks.union(point.after.visits).contains(id)), \
                    in iCloud \(records.values.contains { $0.payload != nil && $0.id.hasSuffix(id.uuidString) }), \
                    in the replica \(record.map { $0.payload == nil ? "deleted" : "yes" } ?? "no"), \
                    observed \(saved?.observedBookmarks[profile]?.contains { $0.id == id } == true), journal pending \(saved?.pendingApplication == true)
                    """)
            }
            if !mustNot.isDisjoint(with: now) { problems.append("\(name) came back: \(mustNot.intersection(now).count)") }
            if now != cloud { problems.append("\(name) differ from iCloud by \(now.symmetricDifference(cloud).count)") }
        }
        let onScreen = self.bookmarks, bookmarks = alive(records, "bookmark"), history = alive(records, "history")
        compare("Bookmarks", now: onScreen, cloud: alive(cloud.records, "bookmark"),
                must: savedBookmarks.intersection(point.after.bookmarks)
                    // An undo is only as good as the session file: before that has it, the deletion stands.
                    .union(bookmarks.filter { point.after.bookmarks.contains($0) || !point.seenBookmarks.contains($0) }.subtracting(point.removed))
                    .subtracting(point.gone),
                mustNot: point.seenBookmarks.subtracting(savedBookmarks).subtracting(point.after.bookmarks).union(point.gone))
        let clears = records.values.compactMap { record -> (BrowserSite?, Date, Date)? in
            switch record.payload {
            case .historyClear(_, let since, let through): (nil, since, through)
            case .siteHistoryClear(_, let domain, let through): (BrowserSite(host: domain), .distantPast, through)
            default: nil
            }
        }
        func covered(_ id: UUID, by clears: [(site: BrowserSite?, since: Date, through: Date)]) -> Bool {
            guard let visit = point.visits[id] else { return false }
            return clears.contains { $0.since <= visit.visitedAt && visit.visitedAt <= $0.through && ($0.site?.contains(visit.url) ?? true) }
        }
        // Clearing there also erases each visit it knows, whatever its date.
        let erasedThere = records.values.filter { $0.payload == nil && $0.writer == CrashCloud.otherDevice && $0.id.hasPrefix("history.") }
            .compactMap { UUID(uuidString: String($0.id.split(separator: ".").last!)) }
        let gone = point.gone.union(erasedThere).union(point.visits.keys.filter { covered($0, by: clears) })
        compare("Visits", now: Set(session.history.map(\.id)), cloud: alive(cloud.records, "history"),
                must: savedVisits.intersection(point.after.visits)
                    .union(history.filter { point.after.visits.contains($0) || (!point.seenVisits.contains($0) && !covered($0, by: point.localClears)) })
                    .subtracting(gone),
                mustNot: point.seenVisits.subtracting(savedVisits).subtracting(point.after.visits).union(gone))
        for visit in session.history {
            let key = ContinuityRecord.historyKey(profile, visit.id)
            // Titles only change on the other device, so iCloud's is the right one.
            guard case .history(_, let known) = records[key]?.payload else { continue }
            if visit.title != known.title || cloud.title(visit.id) != known.title { problems.append("\(known.title) is \(visit.title), \(cloud.title(visit.id) ?? "missing") in iCloud") }
        }
        let tabs = Set(sessions.flatMap(\.tabs).filter { $0.url != nil }.map(\.id))
        if tabs != alive(cloud.records, "tab") { problems.append("Tabs differ from iCloud by \(tabs.symmetricDifference(alive(cloud.records, "tab")).count)") }
        for key in ["appearance", "searchEngine"] {
            guard let expected = key == "appearance" ? point.preferences[key] : (records[ContinuityRecord.preferenceKey(profile, key)]?.payload.flatMap(Self.value) ?? point.preferences[key]) else { continue }
            let shared = cloud.records[ContinuityRecord.preferenceKey(profile, key)]?.payload.flatMap(Self.value)
            if recorder.preferences[key] != expected || shared != expected {
                let saved = try? JSONDecoder().decode(ContinuityReplica.self, from: point.files["continuity/replica.json"] ?? Data())
                problems.append("journal pending \(saved?.pendingApplication == true), replica has \(saved?.preferences(for: profile)[key] ?? "none"), iCloud had \(records[ContinuityRecord.preferenceKey(profile, key)]?.payload.flatMap(Self.value) ?? "none"): \(key) is \(recorder.preferences[key] ?? "missing"), \(shared ?? "missing") in iCloud, not \(expected)")
            }
        }
        return problems
    }
    private static func value(_ payload: ContinuityPayload) -> String? {
        if case .preference(_, _, let value) = payload { value } else { nil }
    }

    /// The iCloud account changed while Oriv was closed. Nothing sent to the first may reach the second.
    private func checkAnotherAccount(_ point: Recorder.Point) async {
        let sent = point.cloud.accounts["main", default: [:]].values.contains { $0.writer != CrashCloud.otherDevice }
        guard sent else { return }
        cloud.state = point.cloud; cloud.state.account = "second"
        recorder.preferences = point.preferences
        launch(point.files, held: false)
        await converge()
        if !cloud.records.isEmpty { hasFailed = true; XCTFail("\(point.label): sent \(cloud.records.count) records to a second account") }
        sync.shutdown(); sessions.forEach { $0.shutdown() }
    }
}

/// The files at each stop, and what a relaunch from them must keep.
/// Used only while the main actor is the one running, or is waiting for the writer that is.
private final class Recorder: @unchecked Sendable {
    struct Point {
        var files: [String: Data], cloud: CrashCloud.State, preferences: [String: String]
        var gone: Set<UUID>, removed: Set<UUID>, localClears: [(site: BrowserSite?, since: Date, through: Date)]
        var label = "", visits: [UUID: HistoryEntry] = [:]
        var after: (bookmarks: Set<UUID>, visits: Set<UUID>) = ([], [])
        var seenBookmarks: Set<UUID> = [], seenVisits: Set<UUID> = []
        func hasSameDisk(as other: Point) -> Bool {
            files == other.files && preferences == other.preferences && cloud.version == other.cloud.version && cloud.account == other.cloud.account
        }
    }
    private(set) var points: [Point] = []
    private var settled = 0
    /// Two profiles' writers can land at the same moment.
    private let lock = NSLock()
    var folder: URL?, isRecording = true, label = ""
    var cloud: CrashCloud.StateBox!
    var preferences = ["appearance": "initial"]
    /// Deleted by the other device.
    var gone: Set<UUID> = []
    /// Deleted here at some time, and perhaps undone.
    var removed: Set<UUID> = []
    var localClears: [(site: BrowserSite?, since: Date, through: Date)] = []
    var visits: [UUID: HistoryEntry] = [:]
    private var seenBookmarks: Set<UUID> = [], seenVisits: Set<UUID> = []

    func capture() {
        lock.lock(); defer { lock.unlock() }
        guard isRecording, let folder else { return }
        var files: [String: Data] = [:]
        for name in ["session.json", "session.json.backup", "history.sqlite", "history.sqlite-journal", "continuity/replica.json",
                     "work/session.json", "work/session.json.backup", "work/history.sqlite", "work/history.sqlite-journal"] {
            files[name] = try? Data(contentsOf: folder.appendingPathComponent(name))
        }
        let point = Point(files: files, cloud: cloud.value, preferences: preferences, gone: gone, removed: removed, localClears: localClears)
        if settled < points.count, let last = points.last, last.hasSameDisk(as: point) { return }
        points.append(point)
    }
    func settle(bookmarks: Set<UUID>, visits: Set<UUID>, label: String) {
        lock.lock(); defer { lock.unlock() }
        seenBookmarks.formUnion(bookmarks); seenVisits.formUnion(visits)
        for index in settled..<points.count {
            points[index].after = (bookmarks, visits); points[index].label = label; points[index].visits = self.visits
            points[index].seenBookmarks = seenBookmarks; points[index].seenVisits = seenVisits
        }
        // The same files are worth another relaunch only if more is now deleted or added.
        if settled > 0, points.count == settled + 1, points[settled].hasSameDisk(as: points[settled - 1]),
           points[settled].after == points[settled - 1].after { points.removeLast() }
        settled = points.count
    }
}

/// Holds each write until something waits for it or the test lets it through.
private final class HeldWrites: OrderedFileWriter.Probe, @unchecked Sendable {
    enum Kind { case session, replica }
    private let condition = NSCondition()
    private var waiters: [Kind: Int] = [:], holding: [Kind: Int] = [:], writers: [ObjectIdentifier: Kind] = [:]
    var landed: (() -> Void)?

    func hold(sessions: [OrderedFileWriter], replica: OrderedFileWriter) {
        condition.withLock {
            writers = [ObjectIdentifier(replica): .replica]
            for session in sessions { writers[ObjectIdentifier(session)] = .session }
        }
    }
    /// The writers of a process that has ended. Their files are no longer looked at.
    func releaseAll() { condition.withLock { writers = [:]; condition.broadcast() } }
    func isHeld(_ kind: Kind) -> Bool { condition.withLock { holding[kind, default: 0] > 0 } }
    func run(_ writer: OrderedFileWriter, _ operation: () throws -> Void) throws {
        let id = ObjectIdentifier(writer)
        condition.lock()
        guard let kind = writers[id] else { condition.unlock(); return try operation() }
        holding[kind, default: 0] += 1
        while waiters[kind, default: 0] == 0, writers[id] != nil { condition.wait() }
        holding[kind, default: 0] -= 1
        let isLive = writers[id] != nil
        condition.unlock()
        if isLive { landed?() }
        defer { if isLive { landed?() } }
        try operation()
    }
    func waiting(_ writer: OrderedFileWriter, _ wait: () -> Void) {
        condition.lock()
        let kind = writers[ObjectIdentifier(writer)]
        if let kind { waiters[kind, default: 0] += 1; condition.broadcast() }
        condition.unlock()
        wait()
        if let kind { condition.withLock { waiters[kind, default: 0] -= 1 } }
    }
}

private final class FailingReplicaStore: ContinuityReplicaStore, @unchecked Sendable {
    /// Which of the next writes find the disk full.
    struct Failing: Sendable {
        var skip = 0, count = 0
        static let none = Self(), first = Self(count: 1), second = Self(skip: 1, count: 1), always = Self(count: .max)
    }
    private let store: ContinuityStore, lock = NSLock()
    private var state = Failing.none, action: (@Sendable () -> Void)?
    var failing: Failing { get { lock.withLock { state } } set { lock.withLock { state = newValue } } }
    /// Runs on the writer's queue at the start of the next write, which it holds up shortly.
    var whenSaving: (@Sendable () -> Void)? { get { lock.withLock { action } } set { lock.withLock { action = newValue } } }
    init(_ url: URL) { store = ContinuityStore(url: url) }
    func load() throws -> ContinuityReplica? { try store.load() }
    func save(_ value: ContinuityReplica) throws {
        let fails = lock.withLock { () -> Bool in
            if state.skip > 0 { state.skip -= 1; return false }
            guard state.count > 0 else { return false }
            state.count -= 1
            return true
        }
        let whenSaving = lock.withLock { let next = action; action = nil; return next }
        if let whenSaving { whenSaving(); Thread.sleep(forTimeInterval: 0.02) }
        if fails { throw CocoaError(.fileWriteOutOfSpace) }
        try store.save(value)
    }
}

@MainActor private final class Once {
    private(set) var isDone = false
    private let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    func run() {
        guard !isDone else { return }
        isDone = true; action()
    }
}

/// Two profiles that share a replica, with nothing holding their writes back.
@MainActor private final class ProfilePair {
    let personal: BrowserSession, work: BrowserSession, sync: BrowserContinuity, replica: FailingReplicaStore
    let clock = ManualClock()
    var preferences: [UUID: [String: String]] = [:]
    /// Set before anything is asked of sync, or followed by `profilesChanged`.
    var isWorkArchived = false
    private let transport: CrashTransport, workFile: URL
    init(_ root: URL, _ profile: BrowserProfile, _ cloud: CrashCloud) {
        func open(_ name: String) -> BrowserSession {
            let session = BrowserSession(store: SessionFileStore(fileURL: root.appendingPathComponent("\(name)/session.json")), dataStore: .nonPersistent(),
                                         adBlocker: AdBlocker(defaults: nil), settings: BrowserSettings(defaults: nil))
            session.setProfileActive(false)
            return session
        }
        try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let personal = open("personal"), work = open("work"), transport = cloud.transport()
        replica = FailingReplicaStore(root.appendingPathComponent("replica.json"))
        sync = BrowserContinuity(root: nil, deviceName: "Test device", transportFactory: { transport }, replicaStore: replica)
        self.personal = personal; self.work = work; self.transport = transport
        workFile = root.appendingPathComponent("work/session.json")
        for session in [personal, work] { session.saveDelay.timer = clock.timer; session.titleDelay.timer = clock.timer }
        sync.syncDelay.timer = clock.timer; sync.persistenceDelay.timer = clock.timer; sync.retryTimer = clock.timer
        let sync = sync
        sync.configure(profiles: { [weak self, weak sync] in sync?.state.isProfileDeleted(profile.id) == true || self?.isWorkArchived == true ? [.personal] : [.personal, profile] }, source: { [weak self] profile in
            ContinuitySource(session: profile.isPersonal ? personal : work, preferences: { self?.preferences[profile.id] ?? [:] },
                             applyPreferences: { self?.preferences[profile.id, default: [:]].merge($0) { _, new in new } })
        }, importProfiles: { _ in })
    }
    /// Turns sync on, and leaves both sessions saved.
    func join() async throws {
        sync.setEnabled(true)
        for _ in 0..<2 { await sync.syncNow() }
        for session in [personal, work] { session.saveNow(); session.flushPersistence() }
    }
    /// Makes saving the second profile's session fail.
    func lockWork(_ locked: Bool) throws { try FileManager.default.setAttributes([.immutable: locked], ofItemAtPath: workFile.path) }
    func finish() { transport.isOver = true; sync.shutdown(); personal.shutdown(); work.shutdown() }
}

// MARK: - iCloud and the other device

@MainActor private final class CrashCloud {
    struct State: Sendable { var accounts: [String: [String: ContinuityRecord]] = [:], account = "main", version = 0 }
    final class StateBox: @unchecked Sendable { var value = State() }
    enum Stage { case disk, account, fetch, push, pushed }
    static let otherDevice = UUID()
    let box = StateBox()
    var state: State { get { box.value } set { box.value = newValue } }
    var records: [String: ContinuityRecord] { state.accounts[state.account, default: [:]] }
    var during: ((Stage) -> Void)?
    private(set) var visits: [UUID: HistoryEntry] = [:]
    /// Runs at the moment a device sends these.
    var sending: (([ContinuityRecord]) -> Void)?
    /// Everything a device ever sent, in order.
    fileprivate(set) var received: [ContinuityRecord] = []
    private var transports: [CrashTransport] = [], number = 0
    private let profile = BrowserProfile.personalID

    func transport() -> CrashTransport {
        let transport = CrashTransport(cloud: self)
        transports.append(transport); return transport
    }
    func isAlive(_ key: String) -> Bool { records[key]?.payload != nil }
    func accept(_ values: [ContinuityRecord]) {
        for value in values { state.accounts[state.account, default: [:]][value.id] = value }
        state.version += 1
        for transport in transports { transport.unread.formUnion(values.map(\.id)) }
    }
    func switchAccount(_ name: String) { state.account = name; for transport in transports where !transport.isOver { transport.accountChanged?() } }

    private func put(_ key: String, _ payload: ContinuityPayload?) {
        // The other device has seen everything here, so its change is the latest.
        accept([ContinuityRecord(id: key, counter: (records.values.map(\.counter).max() ?? 0) + 1, writer: Self.otherDevice, payload: payload)])
    }
    @discardableResult func remoteBookmark(in owner: UUID = BrowserProfile.personalID) -> UUID {
        number += 1
        let bookmark = Bookmark(title: "Received \(number)", url: URL(string: "https://example.com/received/\(number)")!)
        put(ContinuityRecord.bookmarkKey(owner, bookmark.id), .bookmark(owner, bookmark)); return bookmark.id
    }
    @discardableResult func remoteVisit(aheadBy seconds: TimeInterval = 0) -> UUID {
        number += 1
        let visit = HistoryEntry(title: "Received \(number)", url: URL(string: "https://example.org/received/\(number)")!, visitedAt: .now.addingTimeInterval(seconds))
        visits[visit.id] = visit
        put(ContinuityRecord.historyKey(profile, visit.id), .history(profile, visit)); return visit.id
    }
    func remoteDelete(_ key: String) { put(key, nil) }
    /// The other device corrects a visit's title.
    func remoteTitle(_ id: UUID) {
        guard case .history(_, var visit) = records[ContinuityRecord.historyKey(profile, id)]?.payload else { return }
        number += 1; visit.title = "Corrected \(number)"
        put(ContinuityRecord.historyKey(profile, id), .history(profile, visit))
    }
    func title(_ id: UUID) -> String? {
        if case .history(_, let visit) = records[ContinuityRecord.historyKey(profile, id)]?.payload { visit.title } else { nil }
    }
    func remotePreference(in owner: UUID = BrowserProfile.personalID) { number += 1; put(ContinuityRecord.preferenceKey(owner, "searchEngine"), .preference(owner, key: "searchEngine", value: "engine \(number)")) }
    func remoteHeartbeat() { put(ContinuityRecord.deviceKey(Self.otherDevice), .device(ContinuityDevice(id: Self.otherDevice, name: "Other device"))) }
    func remoteClear() {
        let now = Date.now
        put("clear.\(profile).\(UUID())", .historyClear(profile, since: .distantPast, through: now))
        for record in records.values { if case .history = record.payload { put(record.id, nil) } }
    }
    func remoteForget(_ host: String) {
        let site = BrowserSite(host: host)!
        put("clear.\(profile).\(UUID())", .siteHistoryClear(profile, domain: site.domain, through: .now))
        for record in records.values { if case .history(_, let visit) = record.payload, site.contains(visit.url) { put(record.id, nil) } }
    }
}

@MainActor private final class CrashTransport: ContinuityTransport {
    private unowned let cloud: CrashCloud
    var unread: Set<String>, accountChanged: (@MainActor () -> Void)?
    /// Its process has ended, so nothing it still does reaches iCloud.
    var isOver = false
    private var isFirst = true
    init(cloud: CrashCloud) { self.cloud = cloud; unread = [] }
    func watchAccountChanges(_ handler: @escaping @MainActor () -> Void) { accountChanged = handler }
    func accountIdentifier() async throws -> String {
        if isOver { throw CancellationError() }
        cloud.during?(.account)
        return cloud.state.account
    }
    func fetch(allowZoneCreation: Bool) async throws -> [ContinuityRecord] {
        if isOver { throw CancellationError() }
        // A new process has no change token, so its first fetch returns everything.
        let changed = isFirst ? Array(cloud.records.values) : unread.compactMap { cloud.records[$0] }
        isFirst = false; unread = []
        cloud.during?(.fetch)
        return changed
    }
    func push(_ values: [ContinuityRecord]) async throws -> [ContinuityRecord] {
        if isOver { throw CancellationError() }
        cloud.sending?(values)
        cloud.during?(.push)
        var conflicts: [ContinuityRecord] = []
        // CloudKit takes them in requests of a hundred, and other work goes on between two.
        for start in stride(from: 0, to: values.count, by: 100) {
            let request = values[start..<min(start + 100, values.count)]
            let refused = request.compactMap { value in cloud.records[value.id].flatMap { $0.supersedes(value) ? $0 : nil } }
            let keys = Set(refused.map(\.id))
            conflicts += refused
            cloud.received += request
            cloud.accept(request.filter { !keys.contains($0.id) })
            cloud.during?(.pushed)
        }
        return conflicts
    }
}

@MainActor private final class Dice {
    private var generator: SeededNumbers
    init(seed: UInt64) { generator = SeededNumbers(state: seed) }
    func next(_ limit: Int) -> Int { Int.random(in: 0..<limit, using: &generator) }
    func roll(_ percent: Int) -> Bool { next(100) < percent }
    func pick<T>(_ values: [T]) -> T? { values.randomElement(using: &generator) }
}
#endif
