import Foundation
import Observation
import SwiftUI
import UIKit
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
        current = MobileController(profile: initialProfile, privateTabIsolation: privateTabIsolation, forceEphemeral: forceEphemeral)
        controllers[current.profileID] = current
        current.profiles = self
        if !canEditProfiles { current.fail("open your profiles", ProfileError.invalidRegistry) }
        continuity.configure(profiles: { [weak self] in self?.profiles.filter { $0.archivedAt == nil } ?? [] }, source: { [weak self] profile in
            guard let self else { return nil }
            return self.obtain(profile).continuitySource
        }, importProfiles: { [weak self] incoming in
            guard let self else { return }
            guard self.canEditProfiles else { throw ProfileError.invalidRegistry }
            self.finishDeletedProfiles()
            let registry = ProfileRegistry(profiles: self.storedProfiles, activeID: self.current.profileID)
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
        if continuity.state.isProfileDeleted(current.profileID) { select(.personal) }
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
        guard !profile.isPersonal, profile.id != current.profileID,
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
                var registry = ProfileRegistry(); registry.profiles = storedProfiles; registry.activeID = current.profileID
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
        guard id != current.profileID, id != BrowserProfile.personalID else { throw ProfileError.protectedProfile }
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
    var openControllers: [MobileController] { Array(controllers.values) }
    /// Control Centre, Notification Centre and system questions only make Oriv inactive, so a call or a video goes on.
    func phaseChanged(to phase: ScenePhase) {
        switch phase {
        case .active: foreground()
        case .background: background()
        // The app switcher starts here too, and Oriv can be closed from it.
        default: openControllers.forEach { $0.session.saveNow() }
        }
    }
    func foreground() { current.foreground(); continuity.setForeground(true) }
    func background() { controllers.values.forEach { $0.background() }; continuity.setForeground(false) }
    func route(_ url: URL) {
        guard let url = ExternalLinkRouting.address(of: url) else {
            guard ExternalLinkRouting.isWebLink(url) else { return }
            showFromOutside { [weak self] in
                self?.current.sheet = nil
                self?.current.notice = OrivNotice(message: OrivStrings.linkAddressProblem, tone: .danger)
            }
            return
        }
        if openExternalLinksPrivately, SignInLink.isLikely(url) { linkQuestions.add(LinkQuestion(url: url)); return }
        let isPrivate = openExternalLinksPrivately, profile = current.profileID
        showFromOutside { [weak self] in self?.show(url, isPrivate: isPrivate, profile: profile) }
    }
    /// Links that ask where to open.
    @ObservationIgnored private(set) lazy var linkQuestions = LinkQuestions { [weak self] in await self?.ask($0) } open: { [weak self] question, answer in
        guard let self else { return }
        switch answer {
        case .cancelled: break
        case .privately: show(question.url, isPrivate: true, profile: current.profileID)
        case .profile(let id): show(question.url, isPrivate: false, profile: id)
        }
    }
    private func ask(_ question: LinkQuestion) async -> LinkQuestions.Answer? {
        // Like a link that opens at once, it waits for what is being written and closes any other sheet.
        guard !isWriting else { return nil }
        if current.sheet != nil { current.sheet = nil }
        guard let presenter = MobileWebDelegate.idlePresenter else { return nil }
        let alert = UIAlertController(title: question.title, message: question.detail, preferredStyle: .alert)
        let others = profiles.filter { $0.archivedAt == nil && $0.id != current.profileID }
        let name = profiles.first { $0.id == current.profileID }?.name ?? BrowserProfile.personal.name
        var answer: LinkQuestions.Answer?
        func add(_ title: String, _ style: UIAlertAction.Style = .default, _ choice: LinkQuestions.Answer) -> UIAlertAction {
            let action = UIAlertAction(title: title, style: style) { _ in answer = choice }
            alert.addAction(action)
            return action
        }
        alert.preferredAction = add("Open in \(name)", .default, .profile(current.profileID))
        _ = add(OrivStrings.privateTab, .default, .privately)
        for profile in others { _ = add("Open in \(profile.name)", .default, .profile(profile.id)) }
        _ = add("Cancel", .cancel, .cancelled)
        presenter.present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
        // UIKit can take an alert away without an answer, and then the question comes back.
        while answer == nil, alert.presentingViewController != nil {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { alert.dismiss(animated: false); return nil }
        }
        // An action can run just after its alert has gone.
        for _ in 0..<10 where answer == nil || alert.presentingViewController != nil { try? await Task.sleep(for: .milliseconds(50)) }
        return answer
    }
    /// Where a link belongs is settled when it arrives, even if it has to wait.
    private func show(_ url: URL, isPrivate: Bool, profile id: UUID) {
        if current.profileID != id, let profile = profiles.first(where: { $0.id == id }) { select(profile) }
        // Archived or deleted by now. No other profile takes the link.
        guard current.profileID == id, !continuity.state.isProfileDeleted(id) else {
            current.sheet = nil
            current.notice = OrivNotice(message: OrivStrings.linkProfileGone, tone: .danger)
            return
        }
        if isPrivate {
            current.sheet = nil
            current.session.openPrivateLink(url, in: id)
        } else { current.route(url) }
    }

    func canMove(_ tab: BrowserTab, from source: MobileController, to profile: BrowserProfile, keepPrivate: Bool) -> Bool {
        current === source && !isWriting && source.session.isProfileActive && !source.leavingTabs.contains(tab.id)
            && (source.profileID != profile.id || (tab.isPrivate && !keepPrivate))
            && source.session.tabs.contains { $0 === tab } && ExternalLinkRouting.movableURL(tab.url) != nil
            && profile.archivedAt == nil && profiles.contains(profile) && (canEditProfiles || profile.isPersonal)
    }

    func open(_ url: URL, in profile: BrowserProfile, isPrivate: Bool) {
        guard ExternalLinkRouting.movableURL(url) != nil, profile.archivedAt == nil,
              !continuity.state.isProfileDeleted(profile.id) else { return }
        current.sheet = nil
        let target = obtain(profile)
        target.session.addTab(url: url, isPrivate: isPrivate, load: false)
        select(profile)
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
