import Foundation
import Observation
import BrowserCore
import BrowserEngine

@MainActor @Observable final class MobileProfiles {
    let continuity: BrowserContinuity
    private(set) var current: MobileController
    /// Files are arriving in any open profile.
    var isDownloading: Bool { openControllers.contains { $0.activeDownloads > 0 } }
    private var storedProfiles: [BrowserProfile]
    var profiles: [BrowserProfile] { storedProfiles.filter { !continuity.state.isProfileDeleted($0.id) } }
    @ObservationIgnored private var deleting: Set<UUID> = []
    private(set) var externalPrivate: MobileController?
    private(set) var lastRegularProfileID: UUID
    var externalBannerVisible = true
    var externalMoveProfileID = BrowserProfile.personalID
    var openExternalLinksPrivately: Bool {
        didSet { if !isEphemeral { UserDefaults.standard.set(openExternalLinksPrivately, forKey: ExternalLinkRouting.defaultsKey) } }
    }
    @ObservationIgnored private let isEphemeral: Bool
    private let privateTabIsolation: PrivateTabIsolation
    @ObservationIgnored private var controllers: [UUID: MobileController] = [:]
    private let registryDefaults: UserDefaults?
    private let canEditProfiles: Bool

    init(forceEphemeral: Bool = false, registryDefaults: UserDefaults? = nil) {
        #if DEBUG && targetEnvironment(simulator)
        let liveCapture = ChromeVisualFixture.liveURL != nil
        #else
        let liveCapture = false
        #endif
        let testing = forceEphemeral || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || ProcessInfo.processInfo.environment["BROWSER_TESTING"] == "1" || ChromeVisualFixture.mode != nil || liveCapture
        isEphemeral = testing
        privateTabIsolation = PrivateTabIsolation(defaults: testing ? nil : .standard)
        openExternalLinksPrivately = ExternalLinkRouting.opensPrivately(defaults: testing ? nil : .standard)
        continuity = BrowserContinuity(root: testing ? nil : URL.applicationSupportDirectory.appendingPathComponent("Oriv"), deviceName: "iPhone")
        // Compatibility with the earlier mobile profile-name list, without accessing any cloud service.
        struct LegacyProfile: Decodable { let id: UUID; let name: String }
        let defaults = registryDefaults ?? (testing ? nil : UserDefaults.standard)
        self.registryDefaults = defaults
        // Only fall back to the legacy list on first migration. A failed decode must
        // never turn the next profile selection into an overwrite of either list.
        let saved: [BrowserProfile]
        do {
            if let data = defaults?.data(forKey: "OrivMobileProfiles") {
                saved = try JSONDecoder().decode([BrowserProfile].self, from: data)
            } else if let data = defaults?.data(forKey: "OrivMobileLibraries") {
                saved = try JSONDecoder().decode([LegacyProfile].self, from: data).map { BrowserProfile(id: $0.id, name: $0.name) }
            } else { saved = [] }
            canEditProfiles = true
        } catch {
            saved = []
            canEditProfiles = false
        }
        var seen: Set<UUID> = [BrowserProfile.personalID]
        let personal = saved.first { $0.isPersonal } ?? .personal
        let known: [BrowserProfile] = [personal] + saved.filter { ProfileRegistry.validName($0.name) && seen.insert($0.id).inserted }
        let selected = (defaults?.string(forKey: "BrowserProfileID") ?? defaults?.string(forKey: "WorkspaceProfileID")).flatMap(UUID.init(uuidString:))
        storedProfiles = ChromeVisualFixture.mode != nil ? [.personal, BrowserProfile(name: "Work")] : known
        let replica = continuity.state
        if !testing {
            SessionFactory.prepareCNAMEAtLaunch(
                profiles: known.filter { !replica.isProfileDeleted($0.id) },
                bundleID: Bundle.main.bundleIdentifier ?? "OrivMobile"
            )
        }
        let initialProfile = known.first { $0.id == selected && $0.archivedAt == nil && !replica.isProfileDeleted($0.id) } ?? .personal
        lastRegularProfileID = initialProfile.id
        current = MobileController(profile: initialProfile, privateTabIsolation: privateTabIsolation, forceEphemeral: forceEphemeral)
        controllers[current.profileID!] = current
        current.profiles = self
        if !canEditProfiles { current.fail("open your profiles", ProfileError.invalidRegistry) }
        continuity.configure(profiles: { [weak self] in self?.profiles.filter { $0.archivedAt == nil } ?? [] }, source: { [weak self] profile in
            guard let self else { return nil }
            return self.obtain(profile).continuitySource
        }, importProfiles: { [weak self] incoming in
            guard let self else { return }
            guard self.canEditProfiles else { throw ProfileError.invalidRegistry }
            self.finishDeletedProfiles()
            let registry = ProfileRegistry(profiles: self.storedProfiles, activeID: self.lastRegularProfileID)
            let updated = try registry.importingContinuity(incoming).profiles
            if updated != self.storedProfiles { self.storedProfiles = updated; self.persist() }
        })
        continuity.didOpenRequest = { [weak self] profileID, tabID in
            guard let self, self.continuity.isForeground || self.isWriting else { return }
            self.showFromOutside { [weak self] in
                guard let self, let profile = self.profiles.first(where: { $0.id == profileID }) else { return }
                if self.continuity.isForeground { self.current.sheet = nil; self.select(profile) }
                self.controllers[profileID]?.session.selectTab(tabID)
            }
        }
        continuity.selectsOpenedPage = { [weak self] in self?.isWriting != true }
        finishDeletedProfiles()
    }
    /// Profiles another device deleted.
    func finishDeletedProfiles() {
        if continuity.state.isProfileDeleted(lastRegularProfileID) { select(.personal) }
        for profile in storedProfiles where continuity.state.isProfileDeleted(profile.id) {
            controllers.removeValue(forKey: profile.id)?.shutdown()
            Task { [weak self] in
                guard let self else { return }
                do { try await self.eraseProfileData(profile) }
                catch { self.current.fail("delete the profile", error) }
            }
        }
    }

    func delete(_ profile: BrowserProfile) async throws {
        guard !profile.isPersonal, profile.id != lastRegularProfileID,
              storedProfiles.contains(where: { $0.id == profile.id }) else { throw ProfileError.protectedProfile }
        guard (controllers[profile.id]?.downloads.activeCount ?? 0) == 0 else {
            throw MobileProfileError.activeDownloads
        }
        try continuity.deleteProfile(profile.id)
        controllers.removeValue(forKey: profile.id)?.shutdown()
        try await eraseProfileData(profile)
    }

    private func eraseProfileData(_ profile: BrowserProfile) async throws {
        guard deleting.insert(profile.id).inserted else { return }
        defer { deleting.remove(profile.id) }
        try await SessionFactory.removeProfileData(profile, bundleID: Bundle.main.bundleIdentifier ?? "OrivMobile", testing: isEphemeral)
        storedProfiles.removeAll { $0.id == profile.id }
        persist()
    }

    private func obtain(_ profile: BrowserProfile) -> MobileController {
        if let existing = controllers[profile.id] { return existing }
        let created = MobileController(profile: profile, privateTabIsolation: privateTabIsolation, forceEphemeral: isEphemeral); created.session.setProfileActive(false)
        created.profiles = self
        controllers[profile.id] = created; return created
    }
    /// A password is being added or edited. An editor can't be left without its sheet.
    private var isWriting: Bool { current.sheet != nil && current.passwordAssistant.isEditing }
    private func showFromOutside(_ show: @escaping () -> Void) {
        if isWriting { current.passwordAssistant.afterEditing(show) } else { show() }
    }
    func openContinuityPage(_ page: ContinuityPage) { showFromOutside { [weak self] in self?.show(page) } }
    private func show(_ page: ContinuityPage) {
        current.perform("open this page") {
            guard !continuity.state.isProfileDeleted(page.profile.id) else { throw ProfileError.missing }
            if !profiles.contains(where: { $0.id == page.profile.id }) {
                guard canEditProfiles else { throw ProfileError.invalidRegistry }
                var registry = ProfileRegistry(); registry.profiles = storedProfiles; registry.activeID = lastRegularProfileID
                storedProfiles = try registry.importingContinuity([page.profile]).profiles; persist()
            }
            guard let profile = profiles.first(where: { $0.id == page.profile.id }), profile.archivedAt == nil else { throw ProfileError.protectedProfile }
            current.sheet = nil; select(profile); current.session.addTab(url: page.url)
        }
    }
    func select(_ profile: BrowserProfile) {
        guard profile.archivedAt == nil, !continuity.state.isProfileDeleted(profile.id) else { return }
        guard canEditProfiles || profile.isPersonal else { return }
        current.background(leavingProfile: current.profileID != profile.id)
        if !profiles.contains(where: { $0.id == profile.id }) { storedProfiles.append(profile) }
        let next = obtain(profile)
        controllers[profile.id] = next; current = next
        lastRegularProfileID = profile.id
        if canEditProfiles { registryDefaults?.set(profile.id.uuidString, forKey: "BrowserProfileID") }
        persist()
        current.foreground()
    }
    func saveName(_ input: String, for id: UUID?) throws {
        guard canEditProfiles else { throw ProfileError.invalidRegistry }
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ProfileRegistry.validName(name) else { throw ProfileError.invalidName }
        guard !profiles.contains(where: { $0.id != id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else { throw ProfileError.duplicateName }
        if let id {
            guard let index = storedProfiles.firstIndex(where: { $0.id == id }), !storedProfiles[index].isPersonal else { throw ProfileError.protectedProfile }
            storedProfiles[index].name = name; persist()
        } else {
            guard profiles.count < 100 else { throw ProfileError.invalidRegistry }
            select(BrowserProfile(name: name))
        }
    }
    func archive(_ id: UUID) throws {
        guard id != lastRegularProfileID, id != BrowserProfile.personalID else { throw ProfileError.protectedProfile }
        guard !continuity.state.isProfileDeleted(id),
              let index = storedProfiles.firstIndex(where: { $0.id == id && $0.archivedAt == nil }) else { throw ProfileError.missing }
        if let loaded = controllers[id],
           loaded.downloads.activeCount > 0 || loaded.session.tabs.contains(where: \.hasEditedFields) || loaded.pendingTabClose != nil {
            throw MobileProfileError.unfinishedWork
        }
        storedProfiles[index].archivedAt = .now
        persist()
        controllers.removeValue(forKey: id)?.shutdown()
    }
    func restore(_ id: UUID) {
        guard !continuity.state.isProfileDeleted(id), let index = storedProfiles.firstIndex(where: { $0.id == id }) else { return }
        storedProfiles[index].archivedAt = nil; persist()
    }
    private func persist() {
        guard canEditProfiles, let registryDefaults else { return }
        if let data = try? JSONEncoder().encode(storedProfiles) {
            registryDefaults.set(data, forKey: "OrivMobileProfiles")
            registryDefaults.removeObject(forKey: "OrivMobileLibraries")
        }
        continuity.profilesChanged()
    }
    /// Every profile open in this run, for changes that reach all of their tabs.
    var openControllers: [MobileController] { Array(controllers.values) + (externalPrivate.map { [$0] } ?? []) }
    func foreground() { current.foreground(); continuity.setForeground(true) }
    func background() { controllers.values.forEach { $0.background() }; externalPrivate?.background(); continuity.setForeground(false) }
    func route(_ url: URL) {
        guard ExternalLinkRouting.accepts(url) else { return }
        let isPrivate = openExternalLinksPrivately, profile = lastRegularProfileID
        showFromOutside { [weak self] in self?.show(url, isPrivate: isPrivate, profile: profile) }
    }
    /// Where a link belongs is settled when it arrives, even if it has to wait.
    private func show(_ url: URL, isPrivate: Bool, profile id: UUID) {
        guard isPrivate else {
            // That profile can be gone by now. The one in use then takes the link, but never a private group.
            let isOpen = profiles.contains { $0.id == id && $0.archivedAt == nil } && !continuity.state.isProfileDeleted(id)
            let target = isOpen ? id : lastRegularProfileID
            if current.profileID != target, let profile = profiles.first(where: { $0.id == target }) { select(profile) }
            guard current.profileID == target else { return }
            current.route(url); return
        }
        current.sheet = nil; current.background(leavingProfile: current.profileID != nil)
        if externalPrivate == nil {
            let context = MobileController(profile: nil, privateTabIsolation: privateTabIsolation,
                                           forceEphemeral: isEphemeral, inheriting: controllers[lastRegularProfileID])
            let initial = context.session.selectedTabID
            context.session.addTab(url: url, isPrivate: true, load: false)
            if let initial { context.session.closeTab(initial) }
            externalPrivate = context
        } else { externalPrivate?.session.addTab(url: url, isPrivate: true, load: false) }
        current = externalPrivate!; current.foreground()
        externalMoveProfileID = lastRegularProfileID; externalBannerVisible = true
    }
    func showExternalPrivate() {
        guard let externalPrivate else { return }
        current.sheet = nil; current.background(leavingProfile: current !== externalPrivate); current = externalPrivate; current.foreground()
    }
    func moveExternalTab() {
        guard let context = externalPrivate, let tab = context.session.selectedTab,
              let url = ExternalLinkRouting.movableURL(tab.url),
              let profile = profiles.first(where: { $0.id == externalMoveProfileID && $0.archivedAt == nil }) else { return }
        context.close([tab.id], ifStillValid: { [weak self, weak context] in
            guard let self, let context else { return false }
            return tab.url == url && self.canMove(tab, from: context, to: profile)
        }, completion: { [weak self,weak context] in
            guard let self, self.profiles.contains(where: { $0.id == profile.id && $0.archivedAt == nil }) else { return }
            self.select(profile); self.current.session.addTab(url:url)
            if context?.session.tabs.isEmpty == true { context?.shutdown(); self.externalPrivate = nil }
        })
    }
    // A profile can disappear while a menu or a private close confirmation is open.
    func canMove(_ tab: BrowserTab, from source: MobileController, to profile: BrowserProfile) -> Bool {
        current === source && source.profileID != profile.id && source.session.tabs.contains { $0 === tab }
            && ExternalLinkRouting.movableURL(tab.url) != nil
            && profiles.contains { $0.id == profile.id && $0.archivedAt == nil }
    }

    /// Only the address moves. Private source closure must already be confirmed.
    /// Cookies, history and private data stores stay with their profile.
    func move(_ tab: BrowserTab, from source: MobileController, to profile: BrowserProfile) {
        guard source.profileID != profile.id, profile.archivedAt == nil,
              !continuity.state.isProfileDeleted(profile.id),
              (!tab.isPrivate || !source.session.tabs.contains { $0.id == tab.id }),
              let url = tab.url, ExternalLinkRouting.movableURL(url) != nil else { return }
        let target = obtain(profile)
        target.session.addTab(url: url, isPrivate: tab.isPrivate, load: false)
        source.session.closeTab(tab.id)
        if source === externalPrivate, source.session.tabs.isEmpty {
            source.shutdown(); externalPrivate = nil
        }
        source.sheet = nil
        select(profile)
    }
    func open(_ url: URL, in profile: BrowserProfile, isPrivate: Bool) {
        guard ExternalLinkRouting.movableURL(url) != nil, profile.archivedAt == nil,
              !continuity.state.isProfileDeleted(profile.id) else { return }
        current.sheet = nil
        let target = obtain(profile)
        target.session.addTab(url: url, isPrivate: isPrivate, load: false)
        select(profile)
    }
    func finishExternalGroupIfEmpty() {
        guard let context = externalPrivate, context.session.tabs.isEmpty else { return }
        if let profile = profiles.first(where: { $0.id == lastRegularProfileID }) { select(profile) }
        context.shutdown(); externalPrivate = nil
    }
}

private enum MobileProfileError: LocalizedError {
    case activeDownloads, unfinishedWork
    var errorDescription: String? {
        switch self {
        case .activeDownloads: "Finish or cancel this profile’s downloads before deleting it."
        case .unfinishedWork: "Finish or cancel this profile’s downloads and edited forms before archiving it."
        }
    }
}
