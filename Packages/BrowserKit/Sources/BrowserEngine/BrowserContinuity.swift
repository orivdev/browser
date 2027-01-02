import BrowserCore
import Foundation
import Observation

@MainActor public final class ContinuitySource {
    public let session: BrowserSession
    public let preferences: () -> [String: String]
    public let applyPreferences: ([String: String]) -> Void
    public init(session: BrowserSession, preferences: @escaping () -> [String: String], applyPreferences: @escaping ([String: String]) -> Void) {
        self.session = session; self.preferences = preferences; self.applyPreferences = applyPreferences
    }
}

@MainActor @Observable public final class BrowserContinuity {
    public private(set) var state: ContinuityReplica
    public private(set) var status = "Sync is off on this device."
    public private(set) var isSyncing = false
    public private(set) var canSave = true
    public private(set) var accountVerified = false
    public let isConfigured: Bool
    public let activityType: String
    public private(set) var notice: String?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored public var didOpenRequest: ((UUID, UUID) -> Void)?
    /// Whether a page sent here is selected at once. If not, `didOpenRequest` selects it later.
    @ObservationIgnored public var selectsOpenedPage: () -> Bool = { true }
    @ObservationIgnored private let store: (any ContinuityReplicaStore)?
    @ObservationIgnored let writer = OrderedFileWriter()
    /// Changes that keep coming, like a page renaming itself every second, can't hold these back for long.
    @ObservationIgnored private(set) lazy var persistenceDelay = ChangeDelay(pause: .seconds(2), limit: .seconds(10)) { [weak self] in
        guard let self else { return }
        if self.state.enabled { self.requestSync() }
        else { self.perform { try self.persist() } }
    }
    @ObservationIgnored private(set) lazy var syncDelay = ChangeDelay(pause: .seconds(2), limit: .seconds(10)) { [weak self] in
        self?.startSync()
    }
    @ObservationIgnored var retryTimer = DelayTimer.system
    @ObservationIgnored private var stopRetry: (@MainActor () -> Void)?
    @ObservationIgnored private var failedUploads = 0
    @ObservationIgnored private var replicaTouched = false
    /// The file on disk may still hold received records marked as not applied yet. A relaunch replays them.
    @ObservationIgnored private var unfinishedJournal = false
    /// The last change to the records that is on disk, with the session it describes. Changes that don't
    /// count there, like another device's tabs or the account, are numbered in `otherChanges`.
    @ObservationIgnored private var savedCounter: Int64 = 0
    @ObservationIgnored private var otherChanges = 0
    @ObservationIgnored private var savedOtherChanges = 0
    /// A session tells of a change before it saves it, so a write made here meanwhile can be ahead of it.
    @ObservationIgnored private var isHearingChange = false
    /// Erased history that is in `state` and still listed in its session's database.
    @ObservationIgnored private var recordedErasures: [UUID: Set<UUID>] = [:]
    /// Open profiles whose erased history has all been taken over since they opened here.
    @ObservationIgnored private var readErasures: Set<UUID> = []
    @ObservationIgnored private var pendingProfiles: Set<UUID> = []
    @ObservationIgnored private var captured: [UUID: BrowserSnapshot] = [:]
    @ObservationIgnored private var capturedPreferences: [UUID: [String: String]] = [:]
    @ObservationIgnored private var nextHeartbeat = Date.distantPast
    @ObservationIgnored private var pendingDeliveryProfiles: Set<UUID> = []
    @ObservationIgnored private var nextExpiry: Date?
    @ObservationIgnored private let transportFactory: () -> any ContinuityTransport
    @ObservationIgnored private var transport: (any ContinuityTransport)?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var sourcesPrepared = false
    /// The replica on disk still says that a reopened profile's erasures are known.
    @ObservationIgnored private var hasUnsavedReopening = false
    @ObservationIgnored private var sources: [UUID: ContinuitySource] = [:]
    @ObservationIgnored private var getProfiles: () -> [BrowserProfile] = { [] }
    @ObservationIgnored private var obtainSource: (BrowserProfile) throws -> ContinuitySource? = { _ in nil }
    @ObservationIgnored private var importProfiles: ([ContinuityProfile]) throws -> Void = { _ in }
    @ObservationIgnored private var applying = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var foreground = false
    @ObservationIgnored private var needsSync = false
    @ObservationIgnored private var immediateSyncNeeded = false
    @ObservationIgnored private var observedSources: Set<UUID> = []
    @ObservationIgnored private let containerIdentifier: String
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let pushCompletionTimeout: Duration
    /// Records in one upload, as many as the transport puts in one request.
    private static let uploadSize = 100
    @ObservationIgnored private var pushHealth = ContinuityPushHealth()
    @ObservationIgnored private var registerForPush: (() -> Void)?
    @ObservationIgnored private var registrationRequested = false
    @ObservationIgnored private var scheduledImmediate = false
    @ObservationIgnored private var pendingPushProof: (account: String, date: Date)?
    @ObservationIgnored private var pushCompletions: [UUID: (ContinuityPushFetchResult) -> Void] = [:]
    @ObservationIgnored private var pushDeadlines: [UUID: Task<Void, Never>] = [:]
    public init(root: URL?, deviceName: String, containerIdentifier: String? = nil, activityType: String? = nil,
                transportFactory: (() -> any ContinuityTransport)? = nil, replicaStore: (any ContinuityReplicaStore)? = nil,
                now: @escaping () -> Date = { .now }, pushCompletionTimeout: Duration = .seconds(25)) {
        store = replicaStore ?? root.map { ContinuityStore(url: $0.appendingPathComponent("continuity/replica.json")) }
        let identifier = containerIdentifier ?? Bundle.main.object(forInfoDictionaryKey: "OrivContinuityContainer") as? String ?? ""
        isConfigured = !identifier.isEmpty || transportFactory != nil
        self.containerIdentifier = identifier; self.now = now; self.pushCompletionTimeout = pushCompletionTimeout
        // The type each build declares in NSUserActivityTypes; publishing any other is ignored.
        self.activityType = activityType ?? Self.declaredActivityType
        self.transportFactory = transportFactory ?? { ContinuityCloudTransport(containerIdentifier: identifier) }
        var initial = ContinuityReplica(deviceName: deviceName)
        do { if let saved = try store?.load() { initial = saved; replicaTouched = true; unfinishedJournal = saved.pendingApplication } }
        catch { canSave = false; status = error.localizedDescription }
        state = initial
        savedCounter = initial.counter
        updateOtherDevices()
        updateMaintenance()
        if canSave && !isConfigured { status = ContinuityError.unavailable.localizedDescription }
    }
    public func configure(profiles: @escaping () -> [BrowserProfile], source: @escaping (BrowserProfile) throws -> ContinuitySource?, importProfiles: @escaping ([ContinuityProfile]) throws -> Void) {
        getProfiles = profiles; obtainSource = source; self.importProfiles = importProfiles
    }
    public func setEnabled(_ enabled: Bool) {
        guard canSave, !enabled || isConfigured else { return }
        generation += 1; cancelScheduledSync()
        state.enabled = enabled
        if !enabled {
            accountVerified = false; transport?.cancel(); transport = nil
            pushHealth.bind(nil); pendingPushProof = nil; finishPushes(Set(pushCompletions.keys), result: .noData)
        }
        perform {
            try persist()
            if enabled { requestPushRegistration(); refreshLocal(); requestSync() }
            else { try writer.flush(); status = "Sync paused on this device. Local and iCloud copies are retained." }
        }
        scheduleForegroundPoll()
    }
    public func setHandoff(_ enabled: Bool) { guard canSave else { return }; state.handoffEnabled = enabled; perform { try persist() } }
    public func setDeviceName(_ value: String) {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSave, !name.isEmpty, name.count <= 80, name.rangeOfCharacter(from: .controlCharacters) == nil else { return }
        state.deviceName = name; nextHeartbeat = .distantPast; perform { try persist() }; refreshLocal(); requestSync()
    }
    public func setForeground(_ active: Bool) {
        foreground = active; timer?.cancel(); timer = nil
        if active {
            if state.enabled { requestPushRegistration(); requestSync(immediate: true) }
            // Sync won't run while it's paused, so finish what a crash interrupted before more is changed here.
            else if state.pendingApplication { refreshLocal() }
            scheduleForegroundPoll()
        } else {
            for source in sources.values { source.session.saveNow(); source.session.flushPersistence() }
            refreshLocal(); flushPersistence()
        }
    }
    public var isPushHealthy: Bool { state.enabled && accountVerified && pushHealth.isHealthy(at: now()) }
    public var isForeground: Bool { foreground }
    public var foregroundPollInterval: TimeInterval { isPushHealthy ? 300 : 30 }
    private func scheduleForegroundPoll() {
        timer?.cancel(); timer = nil
        guard foreground, state.enabled else { return }
        let delay = isPushHealthy ? pushHealth.nextPollDelay(at: now()) : 30
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, self.foreground, self.state.enabled else { return }
            self.timer = nil
            await self.pollNow()
        }
    }
    /// The app supplies the platform registration call only after launch. No alert authorization.
    public func configurePushRegistration(_ register: @escaping () -> Void) {
        registerForPush = register; requestPushRegistration()
    }
    private func requestPushRegistration() {
        guard state.enabled, isConfigured, !registrationRequested, let registerForPush else { return }
        registrationRequested = true; registerForPush()
    }
    public func remoteNotificationRegistration(succeeded: Bool) {
        registrationRequested = succeeded; pushHealth.registration(succeeded); scheduleForegroundPoll()
        if succeeded { requestSync(immediate: true) }
    }
    /// Returns false for another app/container/database/zone/subscription, or when opted out.
    @discardableResult public func receiveRemoteNotification(_ userInfo: [AnyHashable: Any],
        completion: @escaping (ContinuityPushFetchResult) -> Void = { _ in }) -> Bool {
        guard let push = ContinuityCloudTransport.continuityNotification(userInfo, containerIdentifier: containerIdentifier) else { completion(.noData); return false }
        return receiveContinuityPush(accountID: push.accountID, completion: completion)
    }
    @discardableResult func receiveContinuityPush(accountID: String? = nil, completion: @escaping (ContinuityPushFetchResult) -> Void = { _ in }) -> Bool {
        guard state.enabled, canSave, isConfigured else { completion(.noData); return false }
        // A cold-start push can prove delivery only after verifying its persisted account binding.
        if let accountID { pendingPushProof = (accountID, now()) }
        let id = UUID()
        pushCompletions[id] = completion
        pushDeadlines[id] = Task { [weak self, pushCompletionTimeout] in
            do { try await Task.sleep(for: pushCompletionTimeout) } catch { return }
            guard let self, self.pushCompletions[id] != nil else { return }
            self.finishPushes([id], result: .failed)
            if !self.foreground {
                // Invalidate responses after the bounded background opportunity expires.
                self.generation += 1; self.cancelScheduledSync()
                self.needsSync = false; self.immediateSyncNeeded = false
                self.transport?.cancel(); self.transport = nil
                self.accountVerified = false; self.pendingPushProof = nil
                self.finishPushes(Set(self.pushCompletions.keys), result: .failed)
            }
        }
        requestSync(immediate: true)
        return true
    }
    private func finishPushes(_ ids: Set<UUID>, result: ContinuityPushFetchResult) {
        for id in ids {
            pushDeadlines.removeValue(forKey: id)?.cancel()
            pushCompletions.removeValue(forKey: id)?(result)
        }
    }
    /// Kept apart from the records, which also hold all of history: menus and the browser bar ask for
    /// this whenever they draw. Another device's own record arrives only by `merge`.
    public private(set) var otherDevices: [ContinuityDevice] = []
    private func updateOtherDevices() {
        let devices = state.devices.filter { $0.id != state.deviceID }
        if otherDevices != devices { otherDevices = devices }
    }
    public var canSendPage: Bool { state.enabled && isConfigured && canSave && accountVerified && !otherDevices.isEmpty }
    @discardableResult public func sendPage(_ page: ContinuityPage, to deviceID: UUID) -> Bool {
        guard !state.isProfileDeleted(page.profile.id) else { return false }
        guard canSendPage, getProfiles().contains(where: { $0.id == page.profile.id }),
              let device = otherDevices.first(where: { $0.id == deviceID }) else { return false }
        do {
            let request = ContinuityOpenRequest(targetDeviceID: deviceID, sourceDeviceID: state.deviceID,
                sourceDeviceName: state.deviceName, url: page.url, title: page.title, profileID: page.profile.id)
            try state.put(ContinuityRecord.openRequestKey(request.id), .openRequest(request)); updateMaintenance(); try persist()
            showNotice("Sent to \(device.name)")
            // A send bypasses the normal two-second local-edit debounce.
            requestSync(immediate: true)
            return true
        } catch { status = error.localizedDescription; return false }
    }
    private func showNotice(_ text: String) {
        notice = text; noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            self?.notice = nil
        }
    }
    public func requestSync(immediate: Bool = false) {
        guard state.enabled, canSave, isConfigured else { return }
        if isSyncing { needsSync = true; immediateSyncNeeded = immediateSyncNeeded || immediate; return }
        if scheduledImmediate { return }
        if immediate { cancelScheduledSync(); startSync() } else { syncDelay.schedule() }
    }
    private func startSync() {
        scheduledImmediate = true
        task = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            self.task = nil; self.scheduledImmediate = false
            await self.syncNow()
        }
    }
    private func cancelScheduledSync() {
        task?.cancel(); task = nil; scheduledImmediate = false
        syncDelay.cancel(); stopRetry?(); stopRetry = nil
    }
    /// iCloud can refuse uploads for hours, as when its storage is full. Trying every two seconds
    /// would keep the device awake for nothing. A new change, or a poll, still tries sooner.
    private func retryUploadLater() {
        failedUploads += 1
        let wait = min(300, 2 << min(failedUploads, 8))
        stopRetry?()
        stopRetry = retryTimer.after(.seconds(wait)) { [weak self] in self?.requestSync(immediate: true) }
    }
    public func deleteProfile(_ id: UUID) throws {
        guard canSave else { throw ContinuityError.invalidData }
        let previous = state
        do {
            try state.deleteProfile(id)
            // Journal the deletion before the profile's data goes, so a crash can't bring it back.
            try writeAndWait()
        } catch {
            state = previous
            throw error
        }
        detachSource(id)
        requestSync(immediate: true)
    }

    private func detachSource(_ id: UUID) {
        if !state.isProfileDeleted(id), (try? captureErasures(id)) != nil, readErasures.contains(id), sources[id]?.session.hasLostHistory != true {
            state.settledProfiles = (state.settledProfiles ?? []).union([id]); otherChanges += 1
        }
        readErasures.remove(id)
        if let source = sources.removeValue(forKey: id) {
            source.session.onContinuitySnapshotChange = nil
            source.session.onContinuityChange = nil
            source.session.onContinuityHistoryRemoved = nil
            source.session.onContinuityHistoryCleared = nil
        }
        pendingProfiles.remove(id)
        observedSources.remove(id)
        captured.removeValue(forKey: id)
        capturedPreferences.removeValue(forKey: id)
        recordedErasures.removeValue(forKey: id)
    }

    public func profilesChanged() {
        guard !applying, canSave, state.enabled || state.accountID != nil else { return }
        perform { try prepareSources() }
        refreshLocal(); requestSync()
    }
    /// Explicit notification for non-observable preference providers and profile-local edits.
    public func refreshLocal(profileID: UUID) { localChanged(profileID, preferencesChanged: true) }
    public func refreshLocal() {
        guard !applying, canSave, state.enabled || state.accountID != nil else { return }
        perform {
            if !sourcesPrepared { try prepareSources() }
            try capture(getProfiles().filter {
                pendingProfiles.contains($0.id) || state.records[ContinuityRecord.profileKey($0.id)]?.payload != .profile(ContinuityProfile($0))
            })
            try captureHeartbeat()
            schedulePersistence()
            if unfinishedJournal { try writeAndWait() }
        }
    }
    private func prepareSources() throws {
        sourcesPrepared = true
        let profiles = getProfiles()
        let active = Set(profiles.map(\.id))
        for id in Array(sources.keys) where !active.contains(id) {
            detachSource(id)
            let keys = state.records.values.compactMap { record -> String? in
                if case .tab(let profile, let device, _, _) = record.payload, profile == id, device == state.deviceID { return record.id }
                return nil
            }
            for key in keys { try state.put(key, nil) }
        }
        // A reopened profile can erase again, so it counts as unread from here on. On disk too, before it's attached.
        if let settled = state.settledProfiles, !settled.isDisjoint(with: active) {
            state.settledProfiles = settled.subtracting(active); otherChanges += 1
            hasUnsavedReopening = true
        }
        if hasUnsavedReopening {
            do { try writeAndWait() } catch { sourcesPrepared = false; throw error }
            hasUnsavedReopening = false
        }
        for profile in profiles where sources[profile.id] == nil {
            guard let source = try obtainSource(profile) else { continue }
            sources[profile.id] = source
            pendingProfiles.insert(profile.id)
            observeSource(profile.id)
        }
        if state.pendingApplication { try applyIncoming(journal: state.journalID); try finishJournal() }
    }
    private func observePreferences(_ profile: UUID) {
        guard let source = sources[profile] else { return }
        withObservationTracking { _ = source.preferences() } onChange: { [weak self] in
            Task { @MainActor in self?.localChanged(profile, preferencesChanged: true); self?.observePreferences(profile) }
        }
    }
    private func observeSource(_ id: UUID) {
        guard let source = sources[id] else { return }
        source.session.onContinuitySnapshotChange = { [weak self] in self?.localChanged(id) }
        source.session.onContinuityChange = { [weak self] in self?.localChanged(id) }
        source.session.onContinuityHistoryRemoved = { [weak self] _ in
            guard let self, !self.applying else { return }
            // The database has listed the deletion already, so a crash before this write can't undo it.
            self.hearChange { try self.captureErasures(id); try self.writeAndWait(); self.requestSync() }
        }
        source.session.onContinuityHistoryCleared = { [weak self] _ in
            guard let self, !self.applying else { return }
            self.hearChange { try self.captureErasures(id); try self.writeAndWait(); self.requestSync() }
        }
        if observedSources.insert(id).inserted { observePreferences(id) }
    }
    private func localChanged(_ id: UUID, preferencesChanged: Bool = false) {
        guard !applying, canSave, state.enabled || state.accountID != nil, let profile = getProfiles().first(where: { $0.id == id }) else { return }
        hearChange {
            let before = state.counter
            try capture(profile, readPreferences: preferencesChanged)
            guard state.counter != before else { return }
            schedulePersistence(); requestSync()
            // The session is about to save this change. A relaunch replays the journal on disk, which would
            // undo it, so the journal has to know first.
            if unfinishedJournal { try writeAndWait() }
        }
    }
    /// A damaged profile doesn't keep the others from being read.
    private func capture(_ profiles: [BrowserProfile]) throws {
        var failure: (any Error)?
        for profile in profiles { do { try capture(profile) } catch { failure = failure ?? error } }
        if let failure { throw failure }
    }
    /// Until a profile has been read, nobody knows which of its visits it erased. After its list of them was
    /// lost, nobody ever will, so older visits that weren't sent yet stay here.
    private var recordsToSend: [ContinuityRecord] {
        let known = readErasures.union(state.settledProfiles ?? [])
        return state.dirtyRecords.filter {
            guard case .history(let profile, let visit) = $0.payload else { return true }
            return known.contains(profile) && sources[profile]?.session.mayHaveErased(visit) != true
        }
    }
    private func capture(_ profile: BrowserProfile, readPreferences: Bool = true) throws {
        guard let source = sources[profile.id] else { return }
        guard source.session.canSync else { throw ContinuityError.invalidData }
        try captureErasures(profile.id)
        let snapshot = source.session.continuitySnapshot()
        let preferences = readPreferences ? source.preferences() : (capturedPreferences[profile.id] ?? source.preferences())
        // Selection and receipt changes are local-only and do not dirty continuity records.
        let previous = captured[profile.id]
        if previous?.tabs == snapshot.tabs, previous?.bookmarks == snapshot.bookmarks,
           previous?.history == snapshot.history, capturedPreferences[profile.id] == preferences,
           state.records[ContinuityRecord.profileKey(profile.id)]?.payload == .profile(ContinuityProfile(profile)) { return }
        // Received earlier, but not yet noted as being in this session.
        let observed = Set(state.observedBookmarks[profile.id, default: []].map(\.id))
        let isBehind = previous?.bookmarks != snapshot.bookmarks && snapshot.bookmarks.contains {
            !observed.contains($0.id) && state.records[ContinuityRecord.bookmarkKey(profile.id, $0.id)]?.payload != nil
        }
        try state.capture(profile: profile, bookmarks: snapshot.bookmarks, history: snapshot.history,
                          regularTabs: snapshot.tabs, preferences: preferences, previous: previous,
                          previousPreferences: capturedPreferences[profile.id])
        captured[profile.id] = snapshot; capturedPreferences[profile.id] = preferences
        pendingProfiles.remove(profile.id)
        // Without that note, deleting one of them later would look like it never arrived.
        if isBehind { try writeAndWait() }
    }
    /// Takes over the history a session erased. Its database lists every deletion until the replica has it,
    /// so one that a crash, a failed write or a pause kept from sync is found here.
    private func captureErasures(_ id: UUID) throws {
        guard let session = sources[id]?.session else { return }
        readErasures.remove(id)
        guard session.canSync else { throw ContinuityError.invalidData }
        try state.captureSiteHistoryDeletions(profile: id, deletions: session.siteHistoryDeletions)
        let erased = session.historyDeletions.filter { recordedErasures[id]?.contains($0.key) != true }
        guard !erased.isEmpty else { readErasures.insert(id); return }
        if state.observedBookmarks[id] == nil {
            // Erased before this profile joined sync, which must not erase the other devices' history.
            let before = state.counter
            try state.dropErasedHistory(profile: id, deletions: erased)
            if state.counter != before { try writeAndWait() }
            try session.finishHistoryDeletions(Set(erased.keys))
        } else {
            try state.captureHistoryDeletions(profile: id, deletions: erased)
            recordedErasures[id, default: []].formUnion(erased.keys)
        }
        readErasures.insert(id)
    }
    private func captureHeartbeat() throws {
        if Date.now >= nextHeartbeat {
            try state.put(ContinuityRecord.deviceKey(state.deviceID), .device(ContinuityDevice(id: state.deviceID, name: state.deviceName)))
            updateMaintenance()
        }
    }
    private func updateMaintenance() {
        if case .device(let device) = state.records[ContinuityRecord.deviceKey(state.deviceID)]?.payload,
           device.name == state.deviceName { nextHeartbeat = device.updatedAt.addingTimeInterval(300) }
        else { nextHeartbeat = .distantPast }
        pendingDeliveryProfiles = Set(state.openRequests(targeting: state.deviceID).map(\.profileID))
        nextExpiry = state.records.values.compactMap { record -> Date? in
            if case .openRequest(let request) = record.payload { return request.createdAt.addingTimeInterval(7 * 24 * 60 * 60) }
            return nil
        }.min()
    }
    private var hasReadyOpenRequests: Bool {
        getProfiles().contains { pendingDeliveryProfiles.contains($0.id) && sources[$0.id] != nil }
    }
    public func syncNow() async { await syncNow(polling: false) }
    func pollNow() async { await syncNow(polling: true) }
    private func syncNow(polling: Bool) async {
        guard state.enabled, canSave, isConfigured, !isSyncing else { return }
        cancelScheduledSync()
        let pushBatch = Set(pushCompletions.keys)
        let pushProof = pendingPushProof; pendingPushProof = nil
        var pushResult = ContinuityPushFetchResult.failed
        isSyncing = true; needsSync = false
        defer {
            isSyncing = false
            finishPushes(pushBatch, result: pushResult)
            scheduleForegroundPoll()
            if needsSync {
                let immediate = immediateSyncNeeded; immediateSyncNeeded = false
                requestSync(immediate: immediate)
            }
        }
        let epoch = generation
        status = "Syncing with iCloud…"
        do {
            persistenceDelay.cancel()
            if !sourcesPrepared { try prepareSources(); try capture(getProfiles()) }
            if transport == nil {
                let created = transportFactory()
                created.watchAccountChanges { [weak self] in
                    guard let self else { return }
                    self.accountVerified = false; self.generation += 1; self.cancelScheduledSync()
                    self.pushHealth.bind(nil); self.pendingPushProof = nil; self.transport?.invalidatePushSubscription()
                    self.finishPushes(Set(self.pushCompletions.keys), result: .failed); self.scheduleForegroundPoll()
                    self.transport?.cancel(); self.transport = nil
                    self.status = ContinuityError.accountChanged.localizedDescription; self.requestSync()
                }
                transport = created
            }
            guard let transport else { return }
            // No-change cycles need only this lookup; validate again before importing or uploading.
            let account = try await transport.accountIdentifier()
            guard state.enabled, generation == epoch else { return }
            if state.accountID == nil { otherChanges += 1 }
            try state.bindAccount(account); accountVerified = true
            pushHealth.bind(account)
            if let pushProof, pushProof.account == account { pushHealth.receivedPush(account: account, at: pushProof.date) }
            let remote = try await transport.fetch(allowZoneCreation: state.lastSync == nil)
            guard state.enabled, generation == epoch else { return }
            let changedRemote = remote.contains { state.records[$0.id] != $0 }
            if pushHealth.fetched(remoteChanges: changedRemote, polling: polling, at: now()) { transport.invalidatePushSubscription() }
            // Subscription failures never block ordinary reconciliation or uploads.
            let subscriptionSaved: Bool
            do { subscriptionSaved = try await transport.ensurePushSubscription(accountID: account) }
            catch { subscriptionSaved = false }
            guard state.enabled, generation == epoch else { return }
            pushHealth.subscription(subscriptionSaved)
            guard !remote.isEmpty || !state.dirtyKeys.isEmpty || state.pendingApplication || hasReadyOpenRequests ||
                    otherChanges != savedOtherChanges || unfinishedJournal ||
                    Date.now >= nextHeartbeat || nextExpiry.map({ Date.now >= $0 }) == true else {
                state.lastSync = .now; status = "Up to date"; pushResult = .noData; return
            }
            var needsApplying = !remote.isEmpty, reachesSessions = false
            if !remote.isEmpty {
                // The account may change while a fetch is in flight. Validate before importing its data.
                let fetchedAccount = try await transport.accountIdentifier()
                guard state.enabled, generation == epoch else { return }
                try state.bindAccount(fetchedAccount)
                reachesSessions = try merge(remote)
            }
            try captureHeartbeat(); try state.expireOpenRequests()
            // Applied before the upload, so while iCloud answers, the files agree with what is on screen.
            if reachesSessions || state.pendingApplication || hasReadyOpenRequests { try applyReceived(); needsApplying = false }
            let changed = recordsToSend
            var uploadError: (any Error)?
            var conflicts: [ContinuityRecord] = []
            if !changed.isEmpty {
                // Whatever iCloud has from this device, and the account it went to, must be on disk here
                // first. Otherwise a crash could forget that an item was sent, and iCloud would bring it
                // back after it's deleted, or send everything again to another account.
                if state.counter != savedCounter || otherChanges != savedOtherChanges || unfinishedJournal {
                    try await save(confirmingSessions: true)
                    guard state.enabled, generation == epoch else { return }
                }
                // Check the account again immediately before uploading.
                let uploadAccount = try await transport.accountIdentifier()
                guard state.enabled, generation == epoch else { return }
                try state.bindAccount(uploadAccount)
                // One request at a time. The person can delete something during any wait, here and above, and
                // what it held must not be sent then. Its replacement isn't on disk yet: the next sync has it.
                for start in stride(from: 0, to: changed.count, by: Self.uploadSize) {
                    let dirty = state.dirtyKeys
                    let current = changed[start..<min(start + Self.uploadSize, changed.count)].filter { dirty.contains($0.id) && state.records[$0.id] == $0 }
                    guard !current.isEmpty else { continue }
                    var refused: [ContinuityRecord] = []
                    do { refused = try await transport.push(current) }
                    catch { uploadError = error }
                    guard state.enabled, generation == epoch else { return }
                    guard uploadError == nil else { break }
                    // Not worth a write: the download after a relaunch shows what iCloud has.
                    let refusedKeys = Set(refused.map(\.id))
                    state.acknowledge(current.filter { !refusedKeys.contains($0.id) })
                    conflicts += refused
                }
            }
            if !conflicts.isEmpty {
                needsApplying = true
                reachesSessions = try merge(conflicts); try state.expireOpenRequests()
                if reachesSessions { try applyReceived(); needsApplying = false }
            }
            if uploadError == nil, conflicts.isEmpty {
                if state.lastSync == nil { otherChanges += 1 }
                state.seedKeys = []; state.lastSync = .now
            }
            if needsApplying {
                // Nothing new, unless a profile was archived when something arrived for it.
                let observed = state.observedBookmarks
                state.pendingApplication = true; try applyIncoming(allowOpenRequests: true)
                if state.observedBookmarks != observed { try writeAndWait() }
            }
            // Changes made meanwhile are saved with the next upload.
            if otherChanges != savedOtherChanges || unfinishedJournal {
                try await save()
                guard state.enabled, generation == epoch else { return }
            }
            updateMaintenance()
            if let uploadError { retryUploadLater(); throw uploadError }
            failedUploads = 0
            if !recordsToSend.isEmpty { needsSync = true }
            status = conflicts.isEmpty ? (needsSync ? "Local changes waiting to sync…" : "Up to date") : "Changes merged. Finishing sync…"
            pushResult = changedRemote ? .newData : .noData

        } catch {
            guard generation == epoch else { return }
            // Received changes whose journal couldn't be written are tried again by the next sync. Until then
            // the older file is the one that agrees with the sessions, and it finds local changes again.
            let isUnapplied = state.pendingApplication && !unfinishedJournal
            if !isUnapplied, state.counter != savedCounter || otherChanges != savedOtherChanges || unfinishedJournal {
                var saveError: (any Error)?
                do { try await save() } catch { saveError = error }
                guard generation == epoch else { return }
                if let saveError { status = saveError.localizedDescription; accountVerified = false; return }
            }
            status = error.localizedDescription
            accountVerified = false
            if case ContinuityError.accountChanged = error {
                pushHealth.bind(nil); transport?.invalidatePushSubscription(); transport?.cancel(); transport = nil
            }
            if case ContinuityError.remoteReset = error { pushHealth.subscription(false); transport?.invalidatePushSubscription() }
        }
    }
    /// Returns whether a session has to change. Other devices' tabs and names are only listed here, and
    /// iCloud also returns this device's own uploads.
    private func merge(_ records: [ContinuityRecord]) throws -> Bool {
        let news = records.filter { record in
            guard let known = state.records[record.id] else { return true }
            return known != record && (state.seedKeys.contains(record.id) || record.supersedes(known))
        }
        if !news.isEmpty { otherChanges += 1 }
        // Also when the merge fails part way: by then the records can hold the device, and it isn't news again.
        defer { if news.contains(where: { $0.id.hasPrefix("device.") }) { updateOtherDevices() } }
        try state.merge(records)
        return news.contains { !$0.id.hasPrefix("tab.") && !$0.id.hasPrefix("device.") }
    }
    /// Received changes are a transaction. They're on disk before they reach a session, or a crash in
    /// between could leave a page the session has and the replica doesn't know, or the reverse, which
    /// reads as a deletion. Until they're marked done on disk, a relaunch applies them again, which would
    /// undo changes made since. So the main actor waits for both writes and admits no changes meanwhile.
    private func applyReceived() throws {
        let journal = UUID()
        state.pendingApplication = true; state.journalID = journal
        try writeAndWait(confirmingSessions: true)
        try applyIncoming(allowOpenRequests: true, journal: journal)
        try finishJournal()
    }
    private func finishJournal() throws {
        do { try writeAndWait(confirmingSessions: true) }
        catch {
            // A relaunch finds the journal unfinished. The sessions say now that they have it, so what
            // changes from here on, settings included, isn't taken for something it still has to bring.
            for source in sources.values { source.session.saveNow(); source.session.flushPersistence() }
            throw error
        }
    }
    /// `journal` names the changes if they're on disk as unfinished.
    private func applyIncoming(allowOpenRequests: Bool = false, journal: UUID? = nil) throws {
        guard !applying else { return }
        applying = true; defer { applying = false }
        for id in Array(sources.keys) where state.isProfileDeleted(id) { detachSource(id) }
        // Profiles come first, so if any session has these changes, the list of profiles has them too.
        let isReplay = !allowOpenRequests
        if !isReplay || !sources.values.contains(where: { hasApplied(journal, $0.session) }) { try importProfiles(state.profiles) }
        for profile in getProfiles() {
            if sources[profile.id] == nil, let source = try obtainSource(profile) { sources[profile.id] = source }
            guard let source = sources[profile.id] else { continue }
            guard source.session.canSync else { throw ContinuityError.invalidData }
            try captureErasures(profile.id)
            if isReplay { try captureEdits(profile, from: source, journal: journal) }
            let changes = state.historyChanges(for: profile.id)
            // Before the session, whose file says that all of it was applied.
            source.applyPreferences(state.preferences(for: profile.id))
            // Each part moves on as soon as it's applied. If a later one fails, what the person changes next
            // still differs from what they were given.
            if !isReplay, capturedPreferences[profile.id] != nil { capturedPreferences[profile.id] = source.preferences() }
            try source.session.applyContinuity(bookmarks: state.bookmarks(for: profile.id), history: state.history(for: profile.id),
                                               removedIDs: changes.removed, clearRanges: changes.cleared,
                                               siteDeletions: state.siteHistoryDeletions(for: profile.id), journal: journal)
            state.observedBookmarks[profile.id] = source.session.bookmarks
            if !isReplay, captured[profile.id] != nil {
                // Its tabs are compared below, once every profile is done.
                let snapshot = source.session.continuitySnapshot()
                captured[profile.id]?.bookmarks = snapshot.bookmarks; captured[profile.id]?.history = snapshot.history
            }
        }
        // Requests are only applied after this sync has verified the bound account. A recovered
        // metadata journal may be replayed earlier, but must not navigate before verification.
        if allowOpenRequests && accountVerified && state.enabled {
            try state.expireOpenRequests()
            for request in state.openRequests(targeting: state.deviceID) {
                // Same rule as Other Devices: import missing identities from synced profiles;
                // an archived profile stays archived, with delivery pending until restored/expired.
                guard getProfiles().contains(where: { $0.id == request.profileID }),
                      let source = sources[request.profileID] else { continue }
                try open(request, in: source.session)
            }
        }
        state.pendingApplication = false; state.observedPreferences = nil
        // Newly received profiles get normal observers and a baseline for incremental capture.
        for profile in getProfiles() {
            guard let source = sources[profile.id] else { continue }
            guard allowOpenRequests else {
                // After a relaunch, closed tabs and later visits are still to be compared.
                captured[profile.id] = nil; capturedPreferences[profile.id] = nil
                pendingProfiles.insert(profile.id)
                observeSource(profile.id)
                continue
            }
            let snapshot = source.session.continuitySnapshot()
            let previous = captured[profile.id]
            captured[profile.id] = snapshot
            if previous?.tabs != snapshot.tabs {
                try state.capture(profile: profile, bookmarks: snapshot.bookmarks, history: snapshot.history,
                                  regularTabs: snapshot.tabs, preferences: source.preferences(), previous: previous,
                                  previousPreferences: capturedPreferences[profile.id])
            }
            capturedPreferences[profile.id] = source.preferences()
            observeSource(profile.id)
        }
    }
    func open(_ request: ContinuityOpenRequest, in session: BrowserSession) throws {
        let opened = try session.applyOpenRequest(request, select: selectsOpenedPage())
        try state.put(ContinuityRecord.openRequestKey(request.id), nil)
        if opened, let tab = session.tabs.last { didOpenRequest?(request.profileID, tab.id); showNotice("Opened from \(request.sourceDeviceName)") }
    }
    private func hasApplied(_ journal: UUID?, _ session: BrowserSession) -> Bool { journal != nil && session.appliedJournal == journal }
    /// Takes over what the person changed since the interrupted journal was written, so that replaying keeps it.
    private func captureEdits(_ profile: BrowserProfile, from source: ContinuitySource, journal: UUID?) throws {
        let session = source.session
        // If its file has the journal's bookmarks and settings, whatever differs from those is the person's
        // doing. If not, whatever differs from the last ones seen here is.
        let isApplied = hasApplied(journal, session)
        if isApplied { state.observedBookmarks[profile.id] = state.bookmarks(for: profile.id) }
        var snapshot = session.continuitySnapshot(), previous = snapshot
        previous.bookmarks = state.observedBookmarks[profile.id, default: []]; previous.history = []
        // An older version's journal doesn't tell which of the two it is. A missing bookmark may not have
        // arrived yet, so only additions are certain.
        if journal == nil {
            snapshot.bookmarks = previous.bookmarks + snapshot.bookmarks.filter { state.records[ContinuityRecord.bookmarkKey(profile.id, $0.id)] == nil }
        }
        let observed = isApplied ? [:] : journal == nil ? nil : state.observedPreferences?[profile.id]
        let preferences = observed.map { observed in source.preferences().filter { observed[$0.key] != $0.value } } ?? [:]
        // The history database is saved after that file, so a known visit can still have the title that the
        // journal replaces.
        snapshot.history.removeAll { state.records[ContinuityRecord.historyKey(profile.id, $0.id)] != nil }
        try state.capture(profile: profile, bookmarks: snapshot.bookmarks, history: snapshot.history, regularTabs: snapshot.tabs,
                          preferences: preferences, previous: previous, previousPreferences: [:])
    }
    /// What goes to disk: an unfinished journal also has the settings it was written with.
    private var replicaToSave: ContinuityReplica {
        guard state.pendingApplication else { return state }
        var replica = state
        replica.observedPreferences = (state.observedPreferences ?? [:]).merging(capturedPreferences) { _, new in new }
            .filter { !state.isProfileDeleted($0.key) }
        return replica
    }
    private func persist() throws {
        // Explicit controls and sends are independent transactions, including in-flight sync.
        replicaTouched = true
        guard let store else { return }
        let snapshot = replicaToSave
        if snapshot.pendingApplication { unfinishedJournal = true }
        writer.enqueue { try store.save(snapshot) }
    }
    private func schedulePersistence() {
        guard !state.enabled else { return }
        persistenceDelay.schedule()
    }
    /// One write of the replica as it is now. Encoding and IO run on the worker, as do receipts.
    ///
    /// The sessions' own saves go first. A replica ahead of a session would take a bookmark whose save
    /// was still queued for a deleted one. `finish` runs once the write is on disk.
    private func preparedWrite(confirmingSessions: Bool) -> (write: @Sendable () throws -> Void, finish: @MainActor () -> Void) {
        replicaTouched = true
        if confirmingSessions { for source in sources.values { source.session.saveAgainIfFailed() } }
        let store = store, snapshot = replicaToSave, others = otherChanges, erasures = recordedErasures
        let isAhead = isHearingChange, sessions = sources.values.compactMap(\.session.writer), confirmed = SessionsConfirmed()
        return ({
            do {
                for session in sessions { try session.confirmLatest() }
                confirmed.value = !isAhead
            } catch { if confirmingSessions { throw error } }
            try store?.save(snapshot)
        }, { [self] in
            unfinishedJournal = snapshot.pendingApplication
            if confirmed.value { savedCounter = snapshot.counter; savedOtherChanges = others }
            for (id, ids) in erasures {
                guard let session = sources[id]?.session, (try? session.finishHistoryDeletions(ids)) != nil else { continue }
                recordedErasures[id]?.subtract(ids)
            }
        })
    }
    private func writeAndWait(confirmingSessions: Bool = false) throws {
        let prepared = preparedWrite(confirmingSessions: confirmingSessions)
        try writer.writeAndWait(replacingPrevious: true, prepared.write)
        prepared.finish()
    }
    /// Waits for the disk without holding up the main actor, where changes go on meanwhile. A relaunch would
    /// undo those while an unfinished journal is on disk, so finishing one does hold it up.
    private func save(confirmingSessions: Bool = false) async throws {
        if state.pendingApplication || unfinishedJournal { return try writeAndWait(confirmingSessions: confirmingSessions) }
        let prepared = preparedWrite(confirmingSessions: confirmingSessions)
        try await writer.write(replacingPrevious: true, prepared.write)
        prepared.finish()
    }
    /// Lets a test look at the file after a cycle that didn't wait for it.
    func waitForWrites() throws { try writer.flush() }
    public func flushPersistence() {
        guard canSave, replicaTouched || state.enabled || state.accountID != nil else { return }
        persistenceDelay.cancel()
        perform {
            // Also commit what iCloud has acknowledged.
            try writeAndWait()
        }
    }
    private func hearChange(_ action: () throws -> Void) {
        let outer = isHearingChange
        isHearingChange = true; defer { isHearingChange = outer }
        perform(action)
    }
    private func perform(_ action: () throws -> Void) {
        do { try action() } catch { status = error.localizedDescription }
    }
    public func shutdown() {
        refreshLocal(); flushPersistence()
        generation += 1; cancelScheduledSync(); timer?.cancel(); noticeTask?.cancel(); timer = nil; transport?.cancel(); transport = nil
        pushHealth.bind(nil); pendingPushProof = nil; finishPushes(Set(pushCompletions.keys), result: .failed)
        for source in sources.values {
            source.session.onContinuitySnapshotChange = nil; source.session.onContinuityChange = nil; source.session.onContinuityHistoryRemoved = nil; source.session.onContinuityHistoryCleared = nil
        }
    }
    nonisolated static var declaredActivityType: String {
        (Bundle.main.object(forInfoDictionaryKey: "NSUserActivityTypes") as? [String])?
            .first { $0.hasSuffix(".browsing") } ?? "com.santhoshbalaji.oriv.dev.browsing"
    }
    public var canHandoff: Bool { state.enabled && state.handoffEnabled && isConfigured && canSave && accountVerified }
    /// Handoff is on, but sync hasn't confirmed the iCloud account yet, as just after launch.
    public var awaitsHandoffAccount: Bool { state.enabled && state.handoffEnabled && isConfigured && canSave && !accountVerified }
}

/// Written on the writer's queue, and read only after that write.
private final class SessionsConfirmed: @unchecked Sendable { var value = false }
