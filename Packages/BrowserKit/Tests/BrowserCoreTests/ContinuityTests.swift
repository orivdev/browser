import Foundation
import Testing
@testable import BrowserCore

struct ContinuityTests {
    private let profile = BrowserProfile.personal
    private func bookmark(_ path: String) -> Bookmark { Bookmark(title: path, url: URL(string: "https://example.test/\(path)")!) }
    private func capture(_ state: inout ContinuityReplica, _ bookmarks: [Bookmark], history: [HistoryEntry] = [], preferences: [String: String] = [:]) throws {
        try state.capture(profile: profile, bookmarks: bookmarks, history: history, regularTabs: [], preferences: preferences)
    }
    @Test func independentChangesAndConcurrentPreferencesConverge() throws {
        var mac = ContinuityReplica(deviceName: "Mac"), phone = ContinuityReplica(deviceName: "iPhone")
        let a = bookmark("a"), b = bookmark("b")
        try capture(&mac, [a], preferences: ["searchEngine": "Google"])
        try phone.merge(Array(mac.records.values)); phone.observedBookmarks[profile.id] = [a]
        mac.seedKeys = []; phone.seedKeys = []
        try capture(&mac, [a], preferences: ["searchEngine": "Brave"])
        try capture(&phone, [a, b], preferences: ["searchEngine": "Google", "defaultZoom": "1.25"])
        let left = Array(mac.records.values), right = Array(phone.records.values)
        try mac.merge(right); try phone.merge(left)
        #expect(mac.records == phone.records)
        #expect(Set(mac.bookmarks(for: profile.id).map(\.id)) == [a.id, b.id])
        #expect(mac.preferences(for: profile.id)["searchEngine"] == "Brave")
        #expect(mac.preferences(for: profile.id)["defaultZoom"] == "1.25")
    }
    @Test func joiningDeviceDefaultsCannotOverwriteEstablishedSettings() throws {
        var cloud = ContinuityReplica(deviceName: "Mac"), joining = ContinuityReplica(deviceName: "iPhone")
        try capture(&cloud, [], preferences: ["appearance": "Light", "searchEngine": "Brave"])
        try capture(&joining, (0..<200).map { bookmark("\($0)") }, preferences: ["appearance": "Dark", "searchEngine": "DuckDuckGo"])
        #expect(joining.counter > cloud.counter)
        try joining.merge(Array(cloud.records.values))
        #expect(joining.preferences(for: profile.id) == cloud.preferences(for: profile.id))
    }
    @Test func offlineBookmarkDeletionAndExplicitUndo() throws {
        let saved = bookmark("keep")
        var first = ContinuityReplica(deviceName: "Mac"), offline = ContinuityReplica(deviceName: "iPhone")
        try capture(&first, [saved]); try offline.merge(Array(first.records.values))
        offline.observedBookmarks[profile.id] = [saved]; first.seedKeys = []; offline.seedKeys = []
        try capture(&first, [])
        try capture(&offline, [saved] + (0..<100).map { bookmark("new\($0)") })
        try offline.merge(Array(first.records.values))
        #expect(!offline.bookmarks(for: profile.id).contains(saved))
        try first.merge(Array(offline.records.values))
        first.observedBookmarks[profile.id] = first.bookmarks(for: profile.id)
        try capture(&first, first.bookmarks(for: profile.id) + [saved])
        try offline.merge(Array(first.records.values))
        #expect(offline.bookmarks(for: profile.id).contains(saved))
    }
    @Test func historyClearRedactsUnseenOfflineVisitsButKeepsLaterVisits() throws {
        var first = ContinuityReplica(deviceName: "Mac"), offline = ContinuityReplica(deviceName: "iPhone")
        let old = HistoryEntry(title: "Old secret", url: URL(string: "https://example.test/secret")!, visitedAt: Date(timeIntervalSince1970: 100))
        let new = HistoryEntry(title: "New", url: URL(string: "https://example.test/new")!, visitedAt: Date(timeIntervalSince1970: 300))
        try capture(&offline, [], history: [old, new])
        try first.clearHistory(profile: profile.id, since: .distantPast, through: Date(timeIntervalSince1970: 200))
        try first.merge(Array(offline.records.values)); try offline.merge(Array(first.records.values))
        #expect(first.history(for: profile.id) == [new])
        #expect(offline.history(for: profile.id) == [new])
        let text = String(decoding: try JSONEncoder().encode(first), as: UTF8.self)
        #expect(!text.contains("Old secret")); #expect(!text.contains("example.test/secret"))
        try capture(&first, [], history: [old, new])
        #expect(first.history(for: profile.id) == [new])
    }
    @Test func siteClearRejectsUnseenOfflineVisitsAndPreservesLaterVisitsAndOtherProfiles() throws {
        var first = ContinuityReplica(deviceName: "Mac"), offline = ContinuityReplica(deviceName: "iPhone")
        let old = HistoryEntry(title: "Erased", url: URL(string: "https://a.example.co.uk/old")!, visitedAt: .distantPast)
        let later = HistoryEntry(title: "Later", url: URL(string: "https://example.co.uk/later")!, visitedAt: .distantFuture)
        let other = HistoryEntry(title: "Other", url: URL(string: "https://notexample.co.uk")!, visitedAt: .distantPast)
        let otherProfile = BrowserProfile(name: "Other")
        let saved = Bookmark(title: old.title, url: old.url)
        try capture(&offline, [saved], history: [old, later, other])
        try offline.capture(profile: otherProfile, bookmarks: [], history: [old], regularTabs: [], preferences: [:])
        let deletion = SiteHistoryDeletion(site: try #require(BrowserSite(url: old.url)), through: .now)
        let id = UUID()
        try first.captureSiteHistoryDeletions(profile: profile.id, deletions: [id: deletion])
        let marker = try #require(first.dirtyRecords.first)
        #expect(try ContinuityRecord.decodeIfKnown(from: JSONEncoder().encode(marker)) == marker)
        try first.merge(Array(offline.records.values))
        try offline.merge(Array(first.records.values))
        #expect(first.history(for: profile.id) == [later, other])
        #expect(offline.history(for: profile.id) == [later, other])
        #expect(offline.history(for: otherProfile.id) == [old])
        #expect(offline.bookmarks(for: profile.id) == [saved])
        #expect(offline.records[ContinuityRecord.historyKey(profile.id, old.id)]?.payload == nil)
    }
    @Test func mergeRejectsWholeUnknownBatchAndStoreFailsClosed() throws {
        var state = ContinuityReplica(deviceName: "Mac")
        let saved = bookmark("saved")
        try capture(&state, [saved])
        let original = state.records
        var future = ContinuityRecord(id: ContinuityRecord.bookmarkKey(profile.id, UUID()), counter: 100, writer: UUID(), payload: nil)
        future.version = 2
        #expect(throws: ContinuityError.self) { try state.merge([ContinuityRecord(id: ContinuityRecord.bookmarkKey(profile.id, saved.id), counter: 99, writer: UUID(), payload: nil), future]) }
        #expect(state.records == original)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ContinuityStore(url: root.appendingPathComponent("continuity.json"))
        state.pendingApplication = true; try store.save(state)
        #expect(try store.load()?.pendingApplication == true)
        try Data("invalid".utf8).write(to: store.url)
        #expect(throws: (any Error).self) { try store.load() }
        #expect(try String(contentsOf: store.url, encoding: .utf8) == "invalid")
    }
    @Test func pinnedFlagUsesExistingTabMetadataAllowlistAndRemoteOrder() throws {
        var source = ContinuityReplica(deviceName: "Source"), receiver = ContinuityReplica(deviceName: "Receiver")
        let regular = TabRecord(title: "Regular", url: URL(string: "https://example.test/regular")!)
        let pinned = TabRecord(title: "Pinned", url: URL(string: "https://example.test/pinned")!, isPinned: true)
        try source.capture(profile: profile, bookmarks: [], history: [], regularTabs: [regular, pinned], preferences: [:])
        try receiver.merge(Array(source.records.values))
        let tabs = receiver.tabs(for: profile.id, device: source.deviceID)
        #expect(tabs.map(\.id) == [pinned.id, regular.id])
        #expect(tabs.first?.isPinned == true)
        #expect(try JSONDecoder().decode(ContinuityReplica.self, from: JSONEncoder().encode(receiver)).tabs(for: profile.id, device: source.deviceID) == tabs)
    }
    @Test func regularTabOrderAndClosureAreOwnedByTheirDevice() throws {
        var mac = ContinuityReplica(deviceName: "Mac"), phone = ContinuityReplica(deviceName: "Phone")
        let first = TabRecord(title: "First", url: URL(string: "https://example.test/first")!)
        let second = TabRecord(title: "Second", url: URL(string: "https://example.test/second")!)
        try mac.capture(profile: profile, bookmarks: [], history: [], regularTabs: [second, first], preferences: [:])
        try phone.capture(profile: profile, bookmarks: [], history: [], regularTabs: [first], preferences: [:])
        try phone.merge(Array(mac.records.values)); try mac.merge(Array(phone.records.values))
        #expect(phone.tabs(for: profile.id, device: mac.deviceID).map(\.id) == [second.id, first.id])
        try mac.capture(profile: profile, bookmarks: [], history: [], regularTabs: [second], preferences: [:])
        try phone.merge(Array(mac.records.values))
        #expect(phone.tabs(for: profile.id, device: mac.deviceID).map(\.id) == [second.id])
        #expect(phone.tabs(for: profile.id, device: phone.deviceID).map(\.id) == [first.id])
    }
    @Test func historyRetentionRedactsSupersededAndEvictedURLs() throws {
        var state = ContinuityReplica(deviceName: "Mac")
        let entries = (0..<505).map { index in
            HistoryEntry(title: "Page \(index)", url: URL(string: "https://example.test/page/\(index)")!, visitedAt: Date(timeIntervalSince1970: Double(index)))
        }
        try capture(&state, [], history: entries)
        #expect(state.history(for: profile.id).count == 500)
        #expect(state.records[ContinuityRecord.historyKey(profile.id, entries[0].id)]?.payload == nil)
        try capture(&state, [], history: entries)
        #expect(state.history(for: profile.id).count == 500)
        let newer = HistoryEntry(title: "New visit", url: entries.last!.url, visitedAt: Date(timeIntervalSince1970: 600))
        try capture(&state, [], history: [newer])
        #expect(state.records[ContinuityRecord.historyKey(profile.id, entries.last!.id)]?.payload == nil)
        #expect(state.history(for: profile.id).first == newer)
    }
    @Test func correctedHistoryTitleUpdatesSameRecordAndConverges() throws {
        var mac = ContinuityReplica(deviceName: "Mac"), phone = ContinuityReplica(deviceName: "Phone")
        let entry = HistoryEntry(title: "example.test", url: URL(string: "https://example.test/late")!)
        try capture(&mac, [], history: [entry])
        try phone.merge(Array(mac.records.values))
        let key = ContinuityRecord.historyKey(profile.id, entry.id)
        let oldCounter = mac.records[key]!.counter
        var corrected = entry; corrected.title = "Late page title"
        try capture(&mac, [], history: [corrected])
        #expect(mac.records[key]!.counter > oldCounter)
        #expect(!mac.seedKeys.contains(key))
        try phone.merge(Array(mac.records.values))
        #expect(phone.history(for: profile.id) == [corrected])
        let counter = phone.counter
        try capture(&phone, [], history: [corrected])
        #expect(phone.counter == counter)
        try mac.merge(Array(phone.records.values))
        #expect(mac.history(for: profile.id) == [corrected])
    }
    @Test func correctedHistoryTitleCannotResurrectDeletedOrClearedVisit() throws {
        var state = ContinuityReplica(deviceName: "Mac")
        var entry = HistoryEntry(title: "Host", url: URL(string: "https://example.test/deleted")!)
        try capture(&state, [], history: [entry])
        try state.removeHistory(profile: profile.id, id: entry.id)
        entry.title = "Arrived after deletion"
        try capture(&state, [], history: [entry])
        #expect(state.history(for: profile.id).isEmpty)
        entry = HistoryEntry(title: "Before clear", url: entry.url)
        try capture(&state, [], history: [entry])
        try state.clearHistory(profile: profile.id, since: .distantPast)
        entry.title = "Arrived after clear"
        try capture(&state, [], history: [entry])
        #expect(state.history(for: profile.id).isEmpty)
    }
    @Test func appearanceIsAllowlistedAndSyncedIndependentlyPerProfile() throws {
        #expect(ContinuityRecord.preferenceKeys.contains("appearance"))
        let work = BrowserProfile(name: "Work")
        var mac = ContinuityReplica(deviceName: "Mac"), phone = ContinuityReplica(deviceName: "Phone")
        try capture(&mac, [], preferences: ["appearance": "Light"])
        try mac.capture(profile: work, bookmarks: [], history: [], regularTabs: [], preferences: ["appearance": "Dark"])
        try phone.merge(Array(mac.records.values))
        #expect(phone.preferences(for: profile.id)["appearance"] == "Light")
        #expect(phone.preferences(for: work.id)["appearance"] == "Dark")
        let key = ContinuityRecord.preferenceKey(work.id, "appearance")
        #expect(key == "preference.\(work.id).appearance")
        #expect(phone.records[key]?.payload == .preference(work.id, key: "appearance", value: "Dark"))
    }
    @Test func accountBindingNeverMovesDataBetweenAccounts() throws {
        var state = ContinuityReplica(deviceName: "Mac")
        try state.bindAccount("one"); try state.bindAccount("one")
        #expect(throws: ContinuityError.self) { try state.bindAccount("two") }
        #expect(state.accountID == "one")
    }
    @Test func profileCollisionsPreserveIdentitySelectionAndArchive() throws {
        let first = BrowserProfile(name: "Research"), second = BrowserProfile(name: "Research")
        var archived = BrowserProfile(name: "Archived"); archived.archivedAt = .now
        let local = ProfileRegistry(profiles: [profile, first, archived], activeID: first.id)
        let imported = try local.importingContinuity([ContinuityProfile(second), ContinuityProfile(archived)])
        #expect(imported.profiles.count == 4)
        #expect(Set(imported.profiles.map(\.name)).count == 4)
        #expect(imported.activeID == first.id)
        #expect(imported.profiles.first { $0.id == archived.id }?.archivedAt == archived.archivedAt)
        #expect(try imported.importingContinuity([ContinuityProfile(second)]) == imported)
    }
    @Test func syncedProfileIconsSurviveDevicesThatPredateThem() throws {
        var work = BrowserProfile(name: "Work", symbol: .work)
        let local = ProfileRegistry(profiles: [profile, work], activeID: profile.id)
        work.setIcon(try #require(ProfileIcon.emoji("🦊")))
        let withEmoji = try local.importingContinuity([ContinuityProfile(work)])
        #expect(withEmoji.profiles[1].displayIcon.kind == .emoji("🦊"))

        // An older device renames the profile and sends no icon: the emoji stays.
        var older = ContinuityProfile(work); older.icon = nil; older.name = "Job"
        let renamed = try withEmoji.importingContinuity([older])
        #expect(renamed.profiles[1].name == "Job")
        #expect(renamed.profiles[1].displayIcon.kind == .emoji("🦊"))

        // An older device picks another original symbol: that replaces the emoji.
        older.symbol = .study
        let changed = try renamed.importingContinuity([older])
        #expect(changed.profiles[1].displayIcon == ProfileIcon(.study))

        // A newer device switches back to the profile's original symbol.
        var back = changed.profiles[1]; back.setIcon(try #require(ProfileIcon.emoji("🎒")))
        let emojiAgain = try changed.importingContinuity([ContinuityProfile(back)])
        back.setIcon(ProfileIcon(.study))
        #expect(try emojiAgain.importingContinuity([ContinuityProfile(back)]).profiles[1].displayIcon == ProfileIcon(.study))

        // A record from an older device decodes without the icon key.
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(ContinuityProfile(work))) as? [String: Any])
        json["icon"] = nil
        let decoded = try JSONDecoder().decode(ContinuityProfile.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.icon == nil && decoded.symbol == .work)
    }
    @Test func handoffRejectsPrivateAndExecutableURLsAndPreservesProfile() throws {
        let url = URL(string: "https://example.test/page")!
        #expect(ContinuityPage(url: url, title: "Private", profile: profile, isPrivate: true) == nil)
        #expect(ContinuityPage(url: URL(string: "javascript:alert(1)"), title: "Script", profile: profile, isPrivate: false) == nil)
        let page = try #require(ContinuityPage(url: url, title: "Page", profile: profile, isPrivate: false))
        #expect(ContinuityPage(userInfo: page.userInfo) == page)
        var emojiProfile = profile; emojiProfile.setIcon(try #require(ProfileIcon.emoji("🦊")))
        let emojiPage = try #require(ContinuityPage(url: url, title: "Page", profile: emojiProfile, isPrivate: false))
        #expect(emojiPage.userInfo["profileIcon"] == "🦊")
        #expect(ContinuityPage(userInfo: emojiPage.userInfo) == emojiPage)
        var olderSender = emojiPage.userInfo; olderSender["profileIcon"] = nil
        #expect(ContinuityPage(userInfo: olderSender)?.profile.icon == nil)
        var bad = page.userInfo; bad["profileID"] = "broken"
        #expect(ContinuityPage(userInfo: bad) == nil)
        #expect(!page.userInfo.keys.contains("cookies")); #expect(!page.userInfo.keys.contains("form"))
    }

    // MARK: Cleared history

    /// How cleared visits were found before: every record, for every visit.
    private func wasCleared(_ entry: HistoryEntry, _ owner: UUID, in records: some Collection<ContinuityRecord>) -> Bool {
        records.contains { record in
            switch record.payload {
            case .historyClear(owner, let since, let through): (since...through).contains(entry.visitedAt)
            case .siteHistoryClear(owner, let domain, let through):
                BrowserSite(url: entry.url)?.domain == domain && entry.visitedAt <= through
            default: false
            }
        }
    }
    private func kept(_ entries: [HistoryEntry]) -> [HistoryEntry] {
        var urls = Set<URL>()
        return entries.sorted { $0.visitedAt == $1.visitedAt ? $0.id.uuidString < $1.id.uuidString : $0.visitedAt > $1.visitedAt }
            .filter { urls.insert($0.url).inserted }
    }

    @Test(arguments: 1...120) func collectingClearedRangesOnceMatchesCheckingEveryRecord(seed: UInt64) throws {
        var random = SeededGenerator(seed: seed)
        let owners = [BrowserProfile.personalID, random.uuid(), random.uuid()]
        // Few moments and few pages, so visits often fall exactly on the edge of a cleared range.
        func moment() -> Date { Date(timeIntervalSinceReferenceDate: Double(Int.random(in: 0..<30, using: &random))) }
        func visit() -> HistoryEntry {
            HistoryEntry(id: random.uuid(), title: "Page", url: URL(string: "https://\(["a.test", "b.test", "sub.a.test"].randomElement(using: &random)!)/\(Int.random(in: 0..<12, using: &random))")!, visitedAt: moment())
        }
        var state = ContinuityReplica(deviceName: "Test device")
        // `put` adds without erasing, so cleared visits are still there to be left out.
        for _ in 0..<60 {
            let owner = owners.randomElement(using: &random)!, entry = visit()
            try state.put(ContinuityRecord.historyKey(owner, entry.id), .history(owner, entry))
        }
        for _ in 0..<Int.random(in: 0..<6, using: &random) {
            let owner = owners.randomElement(using: &random)!, since = moment()
            let clear: ContinuityPayload = Bool.random(using: &random)
                ? .historyClear(owner, since: since, through: since + Double(Int.random(in: 0..<8, using: &random)))
                : .siteHistoryClear(owner, domain: ["a.test", "b.test"].randomElement(using: &random)!, through: since)
            try state.put("clear.\(owner).\(random.uuid())", clear)
        }
        func visits(_ owner: UUID, _ state: ContinuityReplica) -> [HistoryEntry] {
            state.records.values.compactMap { if case .history(owner, let entry) = $0.payload { entry } else { nil } }
        }
        let before = state.records.values
        for owner in owners {
            #expect(state.history(for: owner) == kept(visits(owner, state).filter { !wasCleared($0, owner, in: before) }))
        }
        // Recording this device's visits.
        var capturing = state
        let local = (0..<40).map { _ in visit() }
        try capturing.capture(profile: profile, bookmarks: [], history: local, regularTabs: [], preferences: [:])
        for entry in local {
            let recorded = capturing.records[ContinuityRecord.historyKey(profile.id, entry.id)] != nil
            #expect(recorded == !wasCleared(entry, profile.id, in: before))
        }
        // Receiving another device's records erases what they clear.
        let entry = visit()
        try state.merge([ContinuityRecord(id: ContinuityRecord.historyKey(owners[1], entry.id), counter: 9_000, writer: random.uuid(), payload: .history(owners[1], entry))])
        for owner in owners {
            let all = before.compactMap { if case .history(owner, let entry) = $0.payload { entry } else { nil } } + (owner == owners[1] ? [entry] : [])
            #expect(Set(visits(owner, state).map(\.id)) == Set(kept(all.filter { !wasCleared($0, owner, in: before) }).map(\.id)))
        }
    }

    #if DEBUG
    @Test func findingClearedHistoryReadsTheRecordsOnceForAllVisits() throws {
        var state = ContinuityReplica(deviceName: "Test device")
        let history = (0..<500).map { HistoryEntry(title: "Page", url: URL(string: "https://example.test/\($0)")!, visitedAt: Date(timeIntervalSinceReferenceDate: Double($0))) }
        let old = (0..<4_500).map { _ in ContinuityRecord(id: ContinuityRecord.bookmarkKey(profile.id, UUID()), counter: 1, writer: UUID(), payload: nil) }
        try state.merge(old)
        try state.clearHistory(profile: profile.id, since: .distantPast, through: Date(timeIntervalSinceReferenceDate: 9))
        func reads(_ body: () throws -> Void) rethrows -> Int {
            let counter = ContinuityReplica.VisitCounter()
            try ContinuityReplica.$visitCounter.withValue(counter, operation: body)
            return counter.visits
        }
        let capturing = try reads { try capture(&state, [], history: history) }
        let merging = try reads { try state.merge([ContinuityRecord(id: ContinuityRecord.bookmarkKey(profile.id, UUID()), counter: 1, writer: UUID(), payload: nil)]) }
        var shown: [HistoryEntry] = []
        let applying = reads { shown = state.history(for: profile.id) }
        let everyVisit = reads { for entry in history { _ = state.historyWasCleared(profile.id, entry.visitedAt) } }
        print("CLEARED_HISTORY_READS records=\(state.records.count) capture=\(capturing) merge=\(merging) apply=\(applying) one_visit_at_a_time=\(everyVisit)")
        #expect(shown.count == 490)
        #expect(max(capturing, merging, applying) <= state.records.count)
    }
    #endif
}

struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 }
    mutating func uuid() -> UUID {
        let high = next().bigEndian, low = next().bigEndian
        return withUnsafeBytes(of: (high, low)) { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
