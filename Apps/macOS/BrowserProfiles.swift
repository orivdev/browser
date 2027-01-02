import AppKit
import BrowserCore
import BrowserEngine
import Observation

/// Owns profile lifetimes independently of the currently displayed SwiftUI scene.
/// Keeping opened profiles alive preserves form state and in-progress downloads.
@MainActor @Observable final class BrowserProfiles {
    let continuity: BrowserContinuity
    let crashReports: CrashReports
    private let privateTabIsolation: PrivateTabIsolation
    private(set) var registry = ProfileRegistry()
    private(set) var canModify = true
    var error: String?
    var notice: String?
    var showManager = false
    var pendingSelection: UUID?
    private(set) var privateWindows: [UUID: BrowserController] = [:]
    /// Opens the main window's scene. A link or a handed-off page can launch Oriv before SwiftUI offers this.
    @ObservationIgnored var showRegularWindow: (() -> Void)? {
        didSet {
            guard showRegularWindow != nil, awaitsRegularWindow else { return }
            awaitsRegularWindow = false
            DispatchQueue.main.async { [weak self] in self?.presentRegularWindow() }
        }
    }
    @ObservationIgnored private var awaitsRegularWindow = false
    @ObservationIgnored private var handoff: Task<Void, Never>?
    @ObservationIgnored private let linkDefaults: UserDefaults?
    var openExternalLinksPrivately: Bool {
        didSet { linkDefaults?.set(openExternalLinksPrivately, forKey: ExternalLinkRouting.defaultsKey) }
    }
    private(set) var controller: BrowserController
    @ObservationIgnored private var controllers: [UUID: BrowserController] = [:]
    @ObservationIgnored private let registryWriter: ProfileRegistryWriter?
    @ObservationIgnored private let root: URL?
    @ObservationIgnored private let testing: Bool
    @ObservationIgnored private var deleting: Set<UUID> = []
    @ObservationIgnored private var selectionSave: Task<Void, Never>?
    @ObservationIgnored private var selectionRevision = 0
    @ObservationIgnored private var selectionNeedsSave = false
    private var profilePreviews: [UUID: ProfileSidebarPreview] = [:]
    let sidebarSwitch = ProfileSidebarSwitch()
    var profileSwipePreference: ProfileSwipePreference {
        didSet { linkDefaults?.set(profileSwipePreference.rawValue, forKey: ProfileSwipePreference.key) }
    }
    var controlTabOrder: ControlTabOrder {
        didSet { linkDefaults?.set(controlTabOrder.rawValue, forKey: ControlTabOrder.key) }
    }
    /// Links from other apps open in a compact window with only the page.
    var opensLinksInSmallWindow: Bool {
        didSet { linkDefaults?.set(opensLinksInSmallWindow, forKey: Self.smallWindowKey) }
    }
    static let smallWindowKey = "browser.openExternalLinksInSmallWindow"
    let smallWindows = SmallWindows()
    /// Where links from chosen apps and sites open, first match first. Kept on this Mac.
    var linkRules: [LinkRule] {
        didSet { LinkRules.save(linkRules, to: linkDefaults) }
    }
    /// Links that ask where to open, and the window they ask in.
    @ObservationIgnored private(set) lazy var linkQuestions = LinkQuestions { [weak self] question in
        guard let self else { return nil }
        return await LinkQuestionSheet.ask(question, profiles: available, current: active, in: linkQuestionWindow())
    } open: { [weak self] question, answer in self?.open(question, answer) }
    @ObservationIgnored lazy var linkQuestionWindow: @MainActor () -> NSWindow? = { [testing] in
        testing ? nil : NSApp.windows.first { $0.identifier?.rawValue == "browser" }
    }
    @ObservationIgnored var showPrivateWindow: ((UUID) -> Void)?
    /// Whether Shift-clicking a link shows it over the page, for every profile on this Mac.
    var previewsLinks: Bool {
        didSet {
            linkDefaults?.set(previewsLinks, forKey: Self.previewsLinksKey)
            allControllers.forEach { $0.session.previewsLinks = previewsLinks }
        }
    }
    static let previewsLinksKey = "previewLinksOnShiftClick"
    /// How long a tab may go unused before it's archived, for every profile on this Mac. Off by default.
    var autoArchive: AutoArchivePolicy {
        didSet {
            linkDefaults?.set(autoArchive.rawValue, forKey: AutoArchivePolicy.key)
            guard autoArchive != oldValue else { return }
            archiveIdleTabs()
            updateArchiveSweep()
        }
    }
    @ObservationIgnored private var archiveSweep: Task<Void, Never>?
    var isSweepingArchive: Bool { archiveSweep != nil }
    /// Off in tests, which archive by hand.
    @ObservationIgnored var sweepsArchive = false { didSet { updateArchiveSweep() } }
    var active: BrowserProfile { registry.profiles.first { $0.id == registry.activeID } ?? .personal }
    var available: [BrowserProfile] { registry.profiles.filter { $0.archivedAt == nil && !continuity.state.isProfileDeleted($0.id) } }
    var archived: [BrowserProfile] { registry.profiles.filter { $0.archivedAt != nil && !continuity.state.isProfileDeleted($0.id) } }
    var allControllers: [BrowserController] {
        Array(controllers.values) + Array(privateWindows.values)
            + smallWindows.privateControllers.filter { small in !privateWindows.values.contains { $0 === small } }
    }

    init(rootDirectory: URL? = nil, testing: Bool? = nil) {
        let isTesting = testing ?? (ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || ProcessInfo.processInfo.environment["BROWSER_TESTING"] == "1")
        self.testing = isTesting
        privateTabIsolation = PrivateTabIsolation(defaults: isTesting ? nil : .standard)
        linkDefaults = isTesting ? nil : .standard
        crashReports = CrashReports(defaults: linkDefaults)
        profileSwipePreference = linkDefaults?.string(forKey: ProfileSwipePreference.key)
            .flatMap(ProfileSwipePreference.init(rawValue:)) ?? .system
        controlTabOrder = linkDefaults?.string(forKey: ControlTabOrder.key).flatMap(ControlTabOrder.init(rawValue:)) ?? .recent
        autoArchive = linkDefaults?.string(forKey: AutoArchivePolicy.key).flatMap(AutoArchivePolicy.init(rawValue:)) ?? .never
        opensLinksInSmallWindow = linkDefaults?.bool(forKey: Self.smallWindowKey) ?? false
        linkRules = LinkRules.load(from: linkDefaults)
        previewsLinks = linkDefaults?.object(forKey: Self.previewsLinksKey) as? Bool ?? true
        openExternalLinksPrivately = ExternalLinkRouting.opensPrivately(defaults: isTesting ? nil : .standard)
        root = rootDirectory ?? (isTesting ? nil : URL.applicationSupportDirectory.appendingPathComponent("PersonalBrowser", isDirectory: true))
        continuity = BrowserContinuity(root: root, deviceName: "Mac")
        let store = root.map { ProfileRegistryStore(fileURL: $0.appendingPathComponent("profiles.json")) }
        registryWriter = store.map(ProfileRegistryWriter.init)
        var loaded = ProfileRegistry()
        var loadError: String?, recovered = false
        do { if let store { let result = try store.load(); loaded = result.registry; recovered = result.recovered } }
        catch { loadError = error.localizedDescription }
        registry = loaded
        if continuity.state.isProfileDeleted(loaded.activeID) { loaded.activeID = BrowserProfile.personalID; registry = loaded }
        if !isTesting, loadError == nil {
            let replica = continuity.state
            SessionFactory.prepareCNAMEAtLaunch(
                profiles: loaded.profiles.filter { !replica.isProfileDeleted($0.id) },
                bundleID: Bundle.main.bundleIdentifier ?? "local.personalbrowser.mac"
            )
        }
        if !isTesting { UpdateRelaunch.begin(profiles: loaded.profiles.map(\.id)) }
        let selected = loaded.profiles.first { $0.id == loaded.activeID } ?? .personal
        controller = BrowserController(profile: selected, rootDirectory: root, testing: isTesting, privateTabIsolation: privateTabIsolation)
        controller.session.previewsLinks = previewsLinks
        smallWindows.profiles = self
        controllers[selected.id] = controller
        if let loadError { canModify = false; notice = loadError }
        else if recovered { notice = "Your profile list was recovered from its last valid backup." }
        continuity.configure(profiles: { [weak self] in self?.available ?? [] }, source: { [weak self] profile in
            try self?.obtain(profile.id).continuitySource
        }, importProfiles: { [weak self] incoming in
            guard let self else { return }
            self.finishDeletedProfiles()
            let updated = try self.registry.importingContinuity(incoming)
            if updated != self.registry { try self.commit(updated) }
        })
        continuity.didOpenRequest = { [weak self] profileID, tabID in
            guard let self, self.continuity.isForeground else { return }
            self.perform {
                try self.select(profileID); self.controller.session.selectTab(tabID)
                self.showRegularWindow?()
                BackgroundUIMode.showBrowserWindow(NSApp.windows.first(where: { $0.identifier?.rawValue == "browser" }))
            }
        }
        finishDeletedProfiles()
        if !isTesting { sweepsArchive = true; updateArchiveSweep() }
    }

    /// Shortly after launch, then every few minutes, so tabs left idle while Oriv was closed are archived too.
    /// Nothing wakes while archiving is off.
    private func updateArchiveSweep() {
        guard sweepsArchive, autoArchive.interval != nil else {
            archiveSweep?.cancel(); archiveSweep = nil
            return
        }
        guard archiveSweep == nil else { return }
        archiveSweep = Task { @MainActor [weak self] in
            var pause = Duration.seconds(30)
            while (try? await Task.sleep(for: pause)) != nil, let self {
                archiveIdleTabs()
                pause = .seconds(300)
            }
        }
    }

    /// Archives tabs unused for the chosen time in every open profile, and returns how many.
    @discardableResult func archiveIdleTabs(now: Date = Date()) -> Int {
        guard let interval = autoArchive.interval else { return 0 }
        var sessions: [ObjectIdentifier: BrowserSession] = [:]
        for controller in Array(controllers.values) + [controller] { sessions[ObjectIdentifier(controller.session)] = controller.session }
        return sessions.values.reduce(0) { $0 + $1.archiveIdleTabs(unusedFor: interval, now: now).count }
    }

    private func finishDeletedProfiles() {
        if continuity.state.isProfileDeleted(active.id) {
            let old = controller
            sidebarSwitch.interruptForProfileChange()
            old.leaveProfile()
            registry.activeID = BrowserProfile.personalID
            if let personal = try? obtain(BrowserProfile.personalID) {
                personal.prepareForProfileSwitch()
                controller = personal
                personal.session.setProfileActive(true)
            }
            old.session.setProfileActive(false)
        }
        for profile in registry.profiles where continuity.state.isProfileDeleted(profile.id) {
            controllers.removeValue(forKey: profile.id)?.shutdown()
            Task { [weak self] in
                guard let self else { return }
                do { try await self.eraseProfileData(profile) }
                catch { self.error = error.localizedDescription }
            }
        }
    }

    func delete(_ profile: BrowserProfile) async throws {
        guard canModify, !profile.isPersonal, profile.id != active.id,
              registry.profiles.contains(where: { $0.id == profile.id }) else { throw ProfileError.protectedProfile }
        if let loaded = controllers[profile.id],
           loaded.downloads.items.contains(where: { !$0.isFinished || $0.isPaused || $0.isCancelling }) {
            throw BrowserProfileOperationError.unavailable("Finish or cancel this profile’s downloads before deleting it.")
        }
        try continuity.deleteProfile(profile.id)
        controllers.removeValue(forKey: profile.id)?.shutdown()
        try await eraseProfileData(profile)
    }

    private func eraseProfileData(_ profile: BrowserProfile) async throws {
        guard canModify, deleting.insert(profile.id).inserted else { return }
        defer { deleting.remove(profile.id) }
        try await SessionFactory.removeProfileData(profile, rootOverride: root,
            bundleID: Bundle.main.bundleIdentifier ?? "local.personalbrowser.mac", testing: testing)
        var next = registry
        next.profiles.removeAll { $0.id == profile.id }
        try registryWriter?.saveAndWait(next, preservingPrevious: false)
        selectionDidSave()
        registry = next
    }

    private func commit(_ next: ProfileRegistry) throws {
        guard canModify else { throw ProfileError.invalidRegistry }
        _ = try next.validated()
        try registryWriter?.saveAndWait(next)
        selectionDidSave()
        registry = next
        continuity.profilesChanged()
    }
    private func normalizedName(_ value: String, excluding id: UUID? = nil) throws -> String {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        guard ProfileRegistry.validName(name) else { throw ProfileError.invalidName }
        guard !registry.profiles.contains(where: { $0.id != id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else { throw ProfileError.duplicateName }
        return name
    }
    @discardableResult func create(name: String, color: ProfileColor, symbol: ProfileSymbol) throws -> BrowserProfile {
        try create(name: name, color: color, icon: ProfileIcon(symbol))
    }
    @discardableResult func create(name: String, color: ProfileColor, icon: ProfileIcon) throws -> BrowserProfile {
        let profile = BrowserProfile(name: try normalizedName(name), color: color, icon: icon)
        var next = registry; next.profiles.append(profile); try commit(next)
        return profile
    }
    func update(_ id: UUID, name: String, color: ProfileColor, symbol: ProfileSymbol) throws {
        try update(id, name: name, color: color, icon: ProfileIcon(symbol))
    }
    func update(_ id: UUID, name: String, color: ProfileColor, icon: ProfileIcon) throws {
        let name = try normalizedName(name, excluding: id)
        var next = registry
        guard let index = next.profiles.firstIndex(where: { $0.id == id }) else { throw ProfileError.missing }
        next.profiles[index].name = name; next.profiles[index].color = color; next.profiles[index].setIcon(icon)
        try commit(next)
    }
    var openProfileIDs: [UUID] { Array(controllers.keys) }
    func loadedController(_ id: UUID) -> BrowserController? { controllers[id] }
    func finishProfileSheet() {
        guard let id = pendingSelection else { return }
        pendingSelection = nil
        // SwiftUI's onDismiss runs before AppKit detaches the sheet. Wait for
        // that transition, retaining the normal guard against any other editor.
        Task { @MainActor [weak self] in
            guard let self else { return }
            for _ in 0..<20 {
                if testing || !NSApp.windows.contains(where: { $0.attachedSheet != nil }) {
                    perform { try select(id) }
                    return
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            perform { try select(id) }
        }
    }
    private func obtain(_ id: UUID) throws -> BrowserController {
        guard let profile = available.first(where: { $0.id == id }) else { throw ProfileError.missing }
        if let existing = controllers[id] { return existing }
        let created = BrowserController(profile: profile, rootDirectory: root, testing: testing, privateTabIsolation: privateTabIsolation)
        created.session.previewsLinks = previewsLinks
        let barrier = created.session.deactivateForProfileSwitch()
        registryWriter?.order(after: barrier)
        controllers[id] = created
        return created
    }
    var switchBlocker: String? {
        if controller.isExportingPage || controller.isPreparingReader {
            return "Wait for the current page operation to finish before switching profiles."
        }
        if !testing && NSApp.windows.contains(where: { $0.attachedSheet != nil }) {
            return "Finish or cancel the open dialog before switching profiles."
        }
        return nil
    }
    func canSwitchProfiles(from source: BrowserController) -> Bool {
        source === controller && !source.session.isExternalPrivate && source.profile != nil && available.count > 1
    }

    func swipeNeighbors(from source: BrowserController) -> (previous: BrowserProfile?, next: BrowserProfile?) {
        guard source === controller, !source.session.isExternalPrivate else { return (nil, nil) }
        let profiles = available
        guard let index = profiles.firstIndex(where: { $0.id == registry.activeID }) else { return (nil, nil) }
        return (index > 0 ? profiles[index - 1] : nil, index + 1 < profiles.count ? profiles[index + 1] : nil)
    }

    func relativeProfile(_ step: Int, wrapping: Bool) -> BrowserProfile? {
        let profiles = available
        guard profiles.count > 1, let index = profiles.firstIndex(where: { $0.id == active.id }) else { return nil }
        let next = index + step
        if wrapping { return profiles[(next + profiles.count) % profiles.count] }
        return profiles.indices.contains(next) ? profiles[next] : nil
    }

    func warmProfilePreviews() async {
        guard let root else { return }
        let adjacent = swipeNeighbors(from: controller)
        let neighbors = [adjacent.previous, adjacent.next].compactMap { $0 }
        profilePreviews = profilePreviews.filter { id, _ in neighbors.contains { $0.id == id } }
        for profile in neighbors where loadedController(profile.id) == nil {
            let directory = profile.directory(in: root)
            let read = Task.detached(priority: .utility) { await ProfileSidebarPreview.read(directory: directory) }
            let preview = await withTaskCancellationHandler { await read.value } onCancel: { read.cancel() }
            guard !Task.isCancelled else { return }
            profilePreviews[profile.id] = preview
        }
    }

    /// Tests substitute the store that holds an unloaded profile's saved preferences.
    @ObservationIgnored var savedPreferencesOverride: ((BrowserProfile) -> UserDefaults?)?

    /// A profile's own appearance and sidebar color, read without loading its session, so a
    /// profile switch previews the destination in its theme rather than the system default.
    func savedChrome(for profile: BrowserProfile) -> ProfileChrome {
        if let controller = loadedController(profile.id) {
            return ProfileChrome(appearance: controller.appearance, look: controller.sidebarLook)
        }
        let defaults = savedPreferences(for: profile)
        return ProfileChrome(appearance: BrowserAppearance.saved(defaults?.string(forKey: "browserAppearance")),
                             look: SidebarLook.saved(defaults, legacyGlass: testing ? nil : SidebarGlassOpacity.legacy))
    }

    /// Saves a profile's look and appearance, through its controller when it's loaded.
    func setChrome(_ chrome: ProfileChrome, for profile: BrowserProfile) {
        if let controller = loadedController(profile.id) {
            controller.sidebarLook = chrome.look
            if controller.appearance != chrome.appearance { controller.appearance = chrome.appearance }
            return
        }
        guard let defaults = savedPreferences(for: profile) else { return }
        chrome.look.save(to: defaults)
        defaults.set(chrome.appearance.rawValue, forKey: "browserAppearance")
    }

    private func savedPreferences(for profile: BrowserProfile) -> UserDefaults? {
        savedPreferencesOverride.map { $0(profile) }
            ?? (testing ? nil : SessionFactory.profileDefaults(for: profile, bundleID: Bundle.main.bundleIdentifier ?? "local.personalbrowser.mac"))
    }

    func preview(for profile: BrowserProfile) -> ProfileSidebarPreview {
        if let session = loadedController(profile.id)?.session { return ProfileSidebarPreview(session: session) }
        return profilePreviews[profile.id] ?? ProfileSidebarPreview()
    }

    func switchFromSidebar(_ id: UUID, source: BrowserController, direction: Int? = nil) {
        guard canSwitchProfiles(from: source), !source.sidebar.dragging,
              let target = available.first(where: { $0.id == id }) else { return }
        perform { try sidebarSwitch.select(target, profiles: self, source: source, direction: direction) }
    }

    func select(_ id: UUID, deferSelectionSave: Bool = false) throws {
        guard id != active.id else { return }
        if let reason = switchBlocker { throw BrowserProfileOperationError.unavailable(reason) }
        guard canModify else { throw ProfileError.invalidRegistry }
        let target = try obtain(id)
        var next = registry
        next.activeID = id
        if !deferSelectionSave {
            // Keep model-driven selection on the current profile if its
            // metadata write fails.
            try commit(next)
            sidebarSwitch.interruptForProfileChange()
        }
        controller.leaveProfile()
        let persistence = ProfileSidebarSwitch.signposter.beginInterval("DeactivateAndEnqueue")
        let barrier = controller.session.deactivateForProfileSwitch()
        registryWriter?.order(after: barrier)
        ProfileSidebarSwitch.signposter.endInterval("DeactivateAndEnqueue", persistence)
        if deferSelectionSave {
            registry = next
            scheduleSelectionSave()
        }
        target.prepareForProfileSwitch()
        controller = target
        target.session.setProfileActive(true)
    }

    private func scheduleSelectionSave() {
        guard let registryWriter else { return }
        selectionNeedsSave = true
        selectionSave?.cancel()
        selectionRevision += 1
        let revision = selectionRevision
        let snapshot = registry
        selectionSave = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            guard let self else { return }
            registryWriter.enqueue(snapshot) { [weak self] result in
                Task { @MainActor [weak self] in
                    guard let self, self.selectionRevision == revision else { return }
                    switch result {
                    case .success: self.selectionDidSave()
                    case .failure(let error): self.error = error.localizedDescription
                    }
                }
            }
        }
    }

    private func flushSelection() {
        guard selectionNeedsSave else { return }
        do {
            try registryWriter?.saveAndWait(registry)
            selectionDidSave()
        } catch { self.error = error.localizedDescription }
    }

    private func selectionDidSave() {
        selectionRevision += 1
        selectionNeedsSave = false
        selectionSave?.cancel()
        selectionSave = nil
    }

    func archive(_ id: UUID) throws {
        guard id != BrowserProfile.personalID, id != active.id, !continuity.state.isProfileDeleted(id) else { throw ProfileError.protectedProfile }
        if let loaded = controllers[id], loaded.downloads.items.contains(where: { !$0.isFinished || $0.isPaused }) || loaded.session.livePages.contains(where: \.hasEditedFields) {
            throw BrowserProfileOperationError.unavailable("Finish or cancel this profile’s downloads and edited forms before archiving it.")
        }
        var next = registry
        guard let index = next.profiles.firstIndex(where: { $0.id == id && $0.archivedAt == nil }) else { throw ProfileError.missing }
        next.profiles[index].archivedAt = .now; try commit(next)
        if let old = controllers.removeValue(forKey: id) { smallWindows.closeAll(using: old); old.shutdown() }
    }
    func restore(_ id: UUID) throws {
        guard !continuity.state.isProfileDeleted(id) else { throw ProfileError.missing }
        var next = registry
        guard let index = next.profiles.firstIndex(where: { $0.id == id }) else { throw ProfileError.missing }
        next.profiles[index].archivedAt = nil; try commit(next)
    }
    func perform(_ operation: () throws -> Void) {
        do { try operation() } catch { self.error = error.localizedDescription }
    }
    func saveAll(terminating: Bool = false) {
        flushSelection()
        allControllers.forEach { $0.saveSession(terminating: terminating) }
    }
    func shutdown() {
        sweepsArchive = false
        linkQuestions.stop()
        handoff?.cancel()
        flushSelection()
        continuity.shutdown()
        smallWindows.closeAll()
        allControllers.forEach { $0.shutdown() }
    }

    func openContinuityPage(_ page: ContinuityPage) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            // Let a Library sheet finish dismissing before changing its owning profile.
            for _ in 0..<30 {
                if testing || !NSApp.windows.contains(where: { $0.attachedSheet != nil }) { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            perform {
                guard !continuity.state.isProfileDeleted(page.profile.id) else { throw ProfileError.missing }
                if !registry.profiles.contains(where: { $0.id == page.profile.id }) { try commit(registry.importingContinuity([page.profile])) }
                if registry.profiles.first(where: { $0.id == page.profile.id })?.archivedAt != nil { throw BrowserProfileOperationError.unavailable("Restore this profile before opening its tabs.") }
                try select(page.profile.id)
                controller.session.addTab(url: page.url)
                presentRegularWindow()
            }
        }
    }
    /// A page handed off from another device. At a cold launch it waits, at most a minute, until sync has
    /// verified the account; opening it later would be a surprise.
    func receiveHandoff(_ page: ContinuityPage, ready: (@MainActor () -> Bool)? = nil, waits: (@MainActor () -> Bool)? = nil) {
        let ready = ready ?? { [continuity] in continuity.canHandoff }
        let waits = waits ?? { [continuity] in continuity.awaitsHandoffAccount }
        handoff?.cancel()
        presentRegularWindow()
        if ready() { openContinuityPage(page); return }
        handoff = Task { [weak self] in
            let deadline = ContinuousClock.now + .seconds(60)
            while waits(), ContinuousClock.now < deadline {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                if ready() { self?.openContinuityPage(page); return }
            }
        }
    }
    func createPrivateWindow() -> UUID {
        let id = UUID()
        privateWindows[id] = privateController()
        return id
    }
    private func privateController() -> BrowserController {
        let context = BrowserController(profile: nil, testing: testing, privateTabIsolation: privateTabIsolation)
        context.session.previewsLinks = previewsLinks
        context.appearance = controller.appearance
        context.session.inheritPrivatePreferences(from: controller.session)
        return context
    }
    /// Gives a small private window's session a full window, or finds the one it already has.
    func adoptPrivateWindow(_ context: BrowserController) -> UUID? {
        if let id = privateWindows.first(where: { $0.value === context })?.key { return id }
        guard testing || showPrivateWindow != nil else { return nil }
        let id = UUID()
        privateWindows[id] = context
        return id
    }
    func presentRegularWindow() {
        if let showRegularWindow { showRegularWindow() } else { awaitsRegularWindow = true }
        if !testing { BackgroundUIMode.showBrowserWindow(NSApp.windows.first(where: { $0.identifier?.rawValue == "browser" })) }
    }

    func endPrivateWindow(_ id: UUID) {
        guard let context = privateWindows[id] else { return }
        smallWindows.closeAll(using: context)
        privateWindows.removeValue(forKey: id)
        context.shutdown()
    }

    /// Where a link from an app opens, and the rule that says so.
    func linkDestination(for url: URL, from sourceID: String?) -> (destination: LinkDestination, rule: LinkRule?) {
        if let rule = LinkRules.match(url, from: sourceID, in: linkRules, profiles: Set(available.map(\.id))) {
            return (rule.destination, rule)
        }
        return (openExternalLinksPrivately ? .privately : .profile(active.id), nil)
    }
    /// Whether a link is asked about first. A rule is already an answer.
    func asksWhereToOpen(_ url: URL, from sourceID: String?) -> Bool {
        let (destination, rule) = linkDestination(for: url, from: sourceID)
        return rule == nil && destination == .privately && SignInLink.isLikely(url)
    }
    func handleIncomingURL(_ url: URL, sourceName: String? = nil, sourceID: String? = nil) {
        guard let url = ExternalLinkRouting.address(of: url) else {
            guard ExternalLinkRouting.isWebLink(url) else { return }
            controller.confirm(OrivNotice(message: OrivStrings.linkAddressProblem, tone: .danger))
            presentRegularWindow()
            return
        }
        if asksWhereToOpen(url, from: sourceID) {
            linkQuestions.add(LinkQuestion(url: url, sourceName: sourceName))
            presentRegularWindow()
            return
        }
        switch linkDestination(for: url, from: sourceID).destination {
        case .privately: openIncomingPrivately(url, sourceName: sourceName)
        case .profile(let id): openIncoming(url, in: id, sourceName: sourceName)
        }
    }
    private func open(_ question: LinkQuestion, _ answer: LinkQuestions.Answer) {
        switch answer {
        case .cancelled: break
        case .privately: openIncomingPrivately(question.url, sourceName: question.sourceName)
        case .profile(let id):
            // Archived or deleted while the question was open. No other profile takes the link.
            guard available.contains(where: { $0.id == id }) else {
                controller.confirm(OrivNotice(message: OrivStrings.linkProfileGone, tone: .danger))
                return
            }
            openIncoming(question.url, in: id, sourceName: question.sourceName)
        }
    }
    private func openIncoming(_ url: URL, in id: UUID, sourceName: String?) {
        do {
            if opensLinksInSmallWindow {
                // The small window has its profile's sign-ins without the main window changing profile.
                smallWindows.show(url, in: try obtain(id), isPrivateSession: false, sourceName: sourceName)
                return
            }
            let target = try obtain(id)
            do { try select(id) } catch {
                // The switch has to wait, but the link isn't lost.
                target.session.openExternalURL(url)
                self.error = "\(error.localizedDescription) The link is open in \(target.profile?.name ?? "its profile")."
                presentRegularWindow()
                return
            }
            controller.openExternal(url)
            presentRegularWindow()
        } catch { self.error = error.localizedDescription }
    }
    private func openIncomingPrivately(_ url: URL, sourceName: String?) {
        if opensLinksInSmallWindow {
            smallWindows.show(url, in: privateController(), isPrivateSession: true, sourceName: sourceName)
            return
        }
        controller.dismissAddressFocus()
        controller.session.openPrivateLink(url, in: active.id, sourceName: sourceName)
        presentRegularWindow()
    }

    /// Closing can run a modal loop. Check both ends again before switching or opening anything.
    func movePrivateTab(_ tab: BrowserTab, from source: BrowserController, to destination: UUID) throws {
        guard tab.isPrivate, let url = ExternalLinkRouting.movableURL(tab.url),
              let profile = available.first(where: { $0.id == destination }) else { return }
        let current = controller, selection = source.session.selectedTabID, revision = tab.documentRevision
        func valid() -> Bool {
            controller === current && (source === current || privateWindows.values.contains { $0 === source })
                && source.session.selectedTabID == selection && source.session.tabs.contains { $0 === tab }
                && tab.url == url && tab.documentRevision == revision && available.contains(profile)
        }
        guard valid(), source.confirmClosingTab(tab.id), valid() else { return }
        try select(destination)
        controller.dismissAddressFocus()
        controller.session.addTab(url: url)
        source.session.closeTab(tab.id)
        presentRegularWindow()
    }
}

/// Serialize debounced selections with synchronous metadata edits and quit.
private final class ProfileRegistryWriter: @unchecked Sendable {
    private let store: ProfileRegistryStore
    private let queue = DispatchQueue(label: "oriv.profile-registry", qos: .utility)
    private var lastSaved: ProfileRegistry? // Only accessed on queue.

    init(_ store: ProfileRegistryStore) { self.store = store }

    func order(after barrier: @escaping @Sendable () -> Void) {
        queue.async(execute: barrier)
    }

    func enqueue(_ registry: ProfileRegistry, completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
        queue.async { completion(Result { try self.save(registry, preservingPrevious: true) }) }
    }

    func saveAndWait(_ registry: ProfileRegistry, preservingPrevious: Bool = true) throws {
        try queue.sync { try save(registry, preservingPrevious: preservingPrevious) }
    }

    private func save(_ registry: ProfileRegistry, preservingPrevious: Bool) throws {
        if preservingPrevious, lastSaved == registry { return }
        try store.save(registry, preservingPrevious: preservingPrevious)
        lastSaved = registry
    }
}

enum BrowserProfileOperationError: LocalizedError {
    case unavailable(String)
    var errorDescription: String? { if case .unavailable(let message) = self { return message }; return nil }
}
