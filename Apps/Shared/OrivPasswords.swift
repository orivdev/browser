import AuthenticationServices
import Foundation
import BrowserEngine
import LocalAuthentication
import OrivVault

/// Words for the device Oriv runs on, so shared messages read right on Mac and iPhone.
enum PasswordDevice {
    #if os(macOS)
    static let this = "this Mac"
    static let This = "This Mac"
    static let settingsApp = "System Settings"
    #else
    static let this = "this iPhone"
    static let This = "This iPhone"
    static let settingsApp = "Settings"
    #endif

    /// How the person proves it's them: “Touch ID or your Mac password”, “Face ID or your passcode”…
    @MainActor static var presence: String {
        #if os(macOS)
        let fallback = "your Mac password"
        #else
        let fallback = "your passcode"
        #endif
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        return switch context.biometryType {
        case .faceID: "Face ID or \(fallback)"
        case .touchID: "Touch ID or \(fallback)"
        case .opticID: "Optic ID or \(fallback)"
        default: fallback
        }
    }
}

/// Proves the person is at the device before a password leaves the vault.
@MainActor protocol PasswordPresence {
    func verify(reason: String) async -> PresenceProof?
}

/// Touch ID or Face ID, or the device password when biometrics aren't available.
@MainActor struct DevicePasswordPresence: PasswordPresence {
    func verify(reason: String) async -> PresenceProof? {
        guard await PasswordDeviceCheck().evaluate(reason) else { return nil }
        return PresenceProof(verifiedAt: .now)
    }
}

/// Oriv's own password manager in the app: the vault, its key, iCloud sync, and the save
/// decisions for login forms. One per app, shared by every window and profile.
@MainActor @Observable final class OrivPasswords {
    enum Status: Equatable {
        case off
        case starting
        /// iCloud has passwords from another device, but this device needs the recovery key to read them.
        case needsRecoveryKey
        case ready
        case failed(String)
    }

    enum SyncStatus: Equatable {
        /// This build has no iCloud container, so passwords stay on this device.
        case thisDeviceOnly
        case waiting
        case syncing
        case synced(Date)
        case partial(String)
        case paused(String)
    }

    /// A login the person just sent, waiting for Save, Not Now or Never.
    struct SavePrompt: Identifiable, Equatable {
        let id = UUID()
        let tabID: UUID
        var submission: VaultSubmission
        let plan: VaultSubmissionPlan
        let createdAt: Date
        var saveFailed = false
        var site: String { submission.page.host(percentEncoded: false).map(Self.displayHost) ?? "this website" }
        var isUpdate: Bool { if case .updatePassword = plan { true } else { false } }

        static func displayHost(_ host: String) -> String { host.hasPrefix("www.") ? String(host.dropFirst(4)) : host }
    }

    struct Configuration {
        var directory: URL?
        var keychain: any VaultKeychain
        var cloud: (any VaultCloudTransport)?
        var defaults: UserDefaults?
        var presence: any PasswordPresence
        /// The system AutoFill list, in builds that share storage with Oriv's AutoFill extension.
        var autoFill: PasswordsAutoFillIdentities?
        /// Settings the AutoFill extension reads, such as whether Oriv Passwords is on.
        var shared: UserDefaults?
        /// Asks a leak service which password hashes start with a 5-character prefix.
        var leakRange: @Sendable (String) async throws -> String = PasswordLeakService.range
        var now: @Sendable () -> Date = { .now }

        @MainActor static func live() -> Configuration {
            let container = Bundle.main.object(forInfoDictionaryKey: "OrivContinuityContainer") as? String ?? ""
            let location = PasswordsLocation.resolve()
            return Configuration(
                directory: location.directory, keychain: location.keychain,
                cloud: container.isEmpty ? nil : VaultCloudKitTransport(containerIdentifier: container),
                defaults: .standard, presence: DevicePasswordPresence(),
                autoFill: location.isShared ? PasswordsAutoFillIdentities() : nil,
                shared: location.sharedDefaults)
        }

        @MainActor static func testing(cloud: (any VaultCloudTransport)? = nil, presence: any PasswordPresence,
                                       leakRange: @escaping @Sendable (String) async throws -> String = { _ in "" }) -> Configuration {
            Configuration(directory: nil, keychain: MemoryVaultKeychain(), cloud: cloud, defaults: nil, presence: presence,
                          leakRange: leakRange)
        }
    }

    private static let enabledKey = "OrivPasswordsEnabled"
    private static let neverSaveKey = "OrivPasswordsNeverSave"
    private static let leakCheckKey = "OrivPasswordsLeakCheck"
    private static let sortKey = "OrivPasswordsSort"
    static let promptLifetime: TimeInterval = 10 * 60
    static let usernameLifetime: TimeInterval = 5 * 60

    static var isTesting: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || ProcessInfo.processInfo.environment["BROWSER_TESTING"] == "1"
    }

    /// The app's instance. Tests and visual checks never touch the real keychain or iCloud.
    static let shared: OrivPasswords = {
        #if os(macOS)
        let isolated = isTesting || BackgroundUIMode.isEnabled
        #else
        let isolated = isTesting
        #endif
        #if DEBUG && os(iOS) && targetEnvironment(simulator)
        if StoreScenes.requested { return OrivPasswords(.testing(presence: StoreScenes.Presence())) }
        #endif
        return OrivPasswords(isolated ? .testing(presence: DevicePasswordPresence()) : .live())
    }()

    let vault: Vault
    private(set) var status: Status = .off
    private(set) var syncStatus: SyncStatus
    /// Shown while iCloud has no recovery copy, until the person confirms they saved it. Quitting or turning
    /// Oriv Passwords off is no answer: the next start shows a new key.
    var newRecoveryKey: RecoveryKey?
    enum RecoveryKeyAnswer: Equatable {
        /// It works from now on.
        case saved
        /// Another device's key works, and this one never will.
        case otherKeyInUse
        /// It doesn't work yet, with what to say.
        case failed(String)
    }
    /// The person has saved this recovery key, so iCloud gets the copy it opens. It stays on screen until that worked.
    func confirm(_ shown: RecoveryKey) async -> RecoveryKeyAnswer {
        // A newer one is about to take its place on screen.
        guard let sync, shown == newRecoveryKey else { return .saved }
        do {
            guard try await keyManager(for: session, sync).saveRecovery(shown) else { return .otherKeyInUse }
            closeRecoveryKey(shown)
            return .saved
        } catch {
            let reason = error is VaultSyncError ? Self.message(for: error) : "iCloud couldn’t be reached, so this key doesn’t work yet.\(Self.code(error))"
            return .failed("\(reason) \(OrivStrings.recoveryKeyNotNow)")
        }
    }
    /// Not Now, or the end of a key that isn't in use. The next start asks again if iCloud still has no copy.
    func closeRecoveryKey(_ shown: RecoveryKey) {
        if shown == newRecoveryKey { newRecoveryKey = nil }
    }
    private(set) var neverSave: [String]
    private(set) var prompts: [UUID: SavePrompt] = [:]
    var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            defaults?.set(isEnabled, forKey: Self.enabledKey)
            configuration.shared?.set(isEnabled, forKey: PasswordsLocation.enabledKey)
            apply()
        }
    }

    /// Checks passwords against known data leaks, sending only 5 characters of each hash.
    /// Off until the person turns it on.
    var leakCheckEnabled: Bool {
        didSet {
            guard leakCheckEnabled != oldValue else { return }
            defaults?.set(leakCheckEnabled, forKey: Self.leakCheckKey)
            stopLeakCheck()
            if leakCheckEnabled { checkForLeaks() } else { vault.clearLeakCheck(); leakCheck = .idle }
        }
    }

    /// The order of the Passwords list on this device.
    var sort: VaultSort {
        didSet { if sort != oldValue { defaults?.set(sort.rawValue, forKey: Self.sortKey) } }
    }

    /// Every login and note, in the order the person chose.
    var sortedEntries: [VaultEntry] { sort.sorted(vault.entries) }

    enum LeakCheckStatus: Equatable {
        case idle
        case checking
        case checked(Date)
        case failed
    }

    private(set) var leakCheck: LeakCheckStatus = .idle

    @ObservationIgnored private let configuration: Configuration
    @ObservationIgnored private var leakTask: Task<Void, Never>?
    /// Passwords changed during a check, so it's followed by another for the ones it missed.
    @ObservationIgnored private var leakCheckAgain = false
    /// Passwords locked during a check. It then sends nothing more, and unlocking checks the rest.
    @ObservationIgnored private var leakCheckStopped = false
    @ObservationIgnored private var changesAwaitLeakCheck = false
    /// Prefixes the service last gave no answer for. Only the person's own actions ask again.
    @ObservationIgnored private var failedLeakPrefixes: Set<String> = []
    @ObservationIgnored private var defaults: UserDefaults? { configuration.defaults }
    private let sync: VaultSync?
    @ObservationIgnored private var cloudPrepared = false
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var syncAgain = false
    @ObservationIgnored private var session = UUID()
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var maintenanceDay: String?
    /// The item files, when they're on disk. The vault changes them only through this.
    @ObservationIgnored private let itemFiles: DirectoryVaultStorage?
    @ObservationIgnored private var backup: Task<Void, Never>?
    @ObservationIgnored private var hasClearedBackups = false
    var isBackingUp: Bool { backup != nil }
    @ObservationIgnored private var proof: PresenceProof?
    @ObservationIgnored private var expiryTask: Task<Void, Never>?
    @ObservationIgnored private var usernames: [UUID: (origin: URL, username: String, at: Date)] = [:]

    init(_ configuration: Configuration) {
        self.configuration = configuration
        itemFiles = configuration.directory.map {
            DirectoryVaultStorage(directory: $0.appendingPathComponent("Items", isDirectory: true))
        }
        let vault = Vault(storage: itemFiles ?? MemoryVaultStorage(), now: configuration.now)
        self.vault = vault
        sync = configuration.cloud.map {
            VaultSync(vault: vault, transport: $0, stateURL: configuration.directory?.appendingPathComponent("sync-state.json"))
        }
        syncStatus = configuration.cloud == nil ? .thisDeviceOnly : .waiting
        neverSave = configuration.defaults?.stringArray(forKey: Self.neverSaveKey) ?? []
        isEnabled = configuration.defaults?.bool(forKey: Self.enabledKey) ?? false
        leakCheckEnabled = configuration.defaults?.bool(forKey: Self.leakCheckKey) ?? false
        sort = configuration.defaults?.string(forKey: Self.sortKey).flatMap(VaultSort.init) ?? .title
        configuration.shared?.set(isEnabled, forKey: PasswordsLocation.enabledKey)
        PasswordForms.isEnabled = isEnabled
        sync?.backupUnderWay = { [weak self] in self?.backup }
        vault.onChange = { [weak self] in self?.checkChangedPasswords() }
    }

    /// Called once at launch.
    func launch() {
        observeInbox()
        guard isEnabled, status == .off else { return }
        start()
    }

    // MARK: The AutoFill extension's inbox

    /// Takes in passkeys the AutoFill extension created in Safari or another app since the last
    /// look, then syncs them. The extension seals them with the vault key into its own inbox.
    /// Waits for a backup under way: what replaces a passkey must not come in before the old one is safe.
    func absorbInbox() {
        guard status == .ready, backup == nil, let directory = configuration.directory, let key = try? configuration.keychain.load() else { return }
        let inbox = Vault(storage: DirectoryVaultStorage(directory: PasswordsLocation.inbox(in: directory)), now: configuration.now)
        guard (try? inbox.unlock(with: key)) != nil, !(inbox.entries.isEmpty && inbox.recentlyDeleted.isEmpty) else { return }
        if let count = try? vault.absorb(inbox), count > 0 { syncSoon(delay: 0) }
    }

    /// The extension posts a Darwin notification after it saves a passkey, so a running Oriv
    /// takes it in right away.
    private func observeInbox() {
        guard configuration.directory != nil, !Self.isTesting, let name = PasswordsLocation.inboxNotification() else { return }
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            Task { @MainActor in OrivPasswords.shared.absorbInbox() }
        }, name as CFString, nil, .deliverImmediately)
    }

    var hasCloud: Bool { configuration.cloud != nil }
    /// True in builds with Oriv's AutoFill extension, which fills in Safari and other apps.
    var offersAutoFill: Bool { configuration.autoFill != nil }
    /// True while passwords sync, or will once Oriv Passwords is on.
    var syncsWithICloud: Bool {
        guard hasCloud else { return false }
        if case .paused = syncStatus { return false }
        return true
    }
    var isReady: Bool { isEnabled && status == .ready }
    /// Calls back once the vault that is opening now has opened, or Oriv Passwords was turned off.
    func whenReady(_ then: @escaping @MainActor () -> Void) {
        withObservationTracking { _ = status } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.isEnabled, !self.isReady else { then(); return }
                self.whenReady(then)
            }
        }
    }

    // MARK: Turning on and off

    private func apply() {
        PasswordForms.isEnabled = isEnabled
        NotificationCenter.default.post(name: Self.enabledDidChange, object: self)
        if isEnabled { start() } else { stop() }
    }

    static let enabledDidChange = Notification.Name("OrivPasswordsEnabledDidChange")

    private func stop() {
        session = UUID()
        startTask?.cancel(); startTask = nil
        syncTask?.cancel(); syncTask = nil; syncAgain = false
        timer?.invalidate(); timer = nil
        maintenanceDay = nil
        vault.lock()
        cloudPrepared = false
        expiryTask?.cancel(); expiryTask = nil
        prompts = [:]
        usernames = [:]
        lockWindow()
        PasswordsExchange.shared.passwordsTurnedOff()
        stopLeakCheck()
        leakCheck = .idle
        newRecoveryKey = nil
        status = .off
        configuration.autoFill?.clear()
        syncStatus = hasCloud ? .waiting : .thisDeviceOnly
    }

    func start() {
        guard isEnabled, status != .starting, status != .ready else { return }
        status = .starting
        startTask = Task { [weak self, session] in await self?.open(session) }
    }

    private func keyManager(for session: UUID, _ sync: VaultSync) async throws -> VaultKeyManager {
        try await sync.checkedKeyManager(keychain: configuration.keychain) { [weak self] in self?.session == session }
    }

    private func open(_ session: UUID) async {
        do {
            let setup: VaultKeySetup
            if let sync {
                do {
                    setup = try await keyManager(for: session, sync).prepare()
                    guard self.session == session else { return }
                    cloudPrepared = true
                } catch {
                    guard self.session == session, !Task.isCancelled else { return }
                    // iCloud can't be reached or isn't signed in. A key already on this Mac still
                    // opens the vault. Without one, a new vault starts here only when iCloud
                    // can't hold one (no account, or iCloud refuses Oriv Passwords' records);
                    // a network failure might be hiding a vault made on another device.
                    if let local = try configuration.keychain.load() {
                        setup = .ready(local, newRecoveryKey: nil)
                    } else if Self.iCloudCantHoldVault(error) {
                        setup = try await VaultKeyManager(keychain: configuration.keychain, cloud: nil).prepare()
                    } else { throw error }
                    syncStatus = .paused(Self.message(for: error))
                }
            } else {
                setup = try await VaultKeyManager(keychain: configuration.keychain, cloud: nil).prepare()
            }
            guard self.session == session, !Task.isCancelled else { return }
            switch setup {
            case .needsRecoveryKey:
                status = .needsRecoveryKey
            case .ready(let key, let recovery?):
                // The very first setup, or one nobody finished. The key is shown right away.
                try vault.unlock(with: key)
                vaultDidOpen()
                newRecoveryKey = recovery
            case .ready(let key, nil):
                _ = try await unlock(with: key)
            }
        } catch {
            guard self.session == session, !Task.isCancelled else { return }
            status = .failed(Self.message(for: error))
        }
    }

    /// False if Oriv Passwords was turned off, or opened by something else, during the read.
    private func unlock(with key: VaultKey) async throws -> Bool {
        guard try await vault.unlockInBackground(with: key) else { return false }
        vaultDidOpen()
        return true
    }

    private func vaultDidOpen() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            MainActor.assumeIsolated {
                self.maintainVault()
                self.syncSoon(delay: 0)
            }
        }
        timer?.tolerance = 60
        maintainVault()
        status = .ready
        restoreAgentLog()
        absorbInbox()
        trackEntriesForAutoFill()
        syncSoon(delay: 0)
    }

    /// The backup day is UTC. With iCloud, pull first so a recent restore can beat expiry.
    @discardableResult
    private func maintainVault() -> Bool {
        let now = configuration.now()
        let day = VaultBackup.folderName(for: now)
        guard maintenanceDay != day else { return false }
        if !cloudPrepared { _ = try? vault.purgeExpired() }
        guard backup == nil else { return false }
        if let backups = configuration.directory?.appendingPathComponent("Backups", isDirectory: true), let itemFiles {
            if !hasClearedBackups {
                hasClearedBackups = true
                let leftovers = VaultBackup.leftovers(in: backups)
                Task.detached(priority: .utility) { for folder in leftovers { try? FileManager.default.removeItem(at: folder) } }
            }
            do {
                if let copy = try VaultBackup.begin(itemFiles, backups: backups, now: now) {
                    finishBackup(copy, day: day)
                    return true
                }
            } catch {
                // Retry on the next maintenance pass instead of waiting until tomorrow. An empty vault
                // may have something by then.
                return false
            }
        }
        maintenanceDay = day
        return true
    }

    /// Only sealed files are copied, so locking or turning off Oriv Passwords doesn't stop it. The day
    /// is done once the backup is in place. If it fails, the next maintenance pass tries again.
    private func finishBackup(_ copy: VaultBackup.Copy, day: String) {
        let session = self.session
        backup = Task { [weak self] in
            let isDone = await Task.detached(priority: .utility) { (try? copy.finish()) != nil }.value
            guard let self else { return }
            backup = nil
            if isDone, self.session == session { maintenanceDay = day }
            // Both waited for this, whether or not it worked.
            absorbInbox()
            if syncAgain, syncTask == nil { syncAgain = false; syncSoon(delay: 0) }
        }
    }

    /// Sends the system AutoFill list now and after every change to the vault's logins.
    private func trackEntriesForAutoFill() {
        guard let autoFill = configuration.autoFill, status == .ready else { return }
        let entries = withObservationTracking { vault.entries } onChange: { [weak self] in
            Task { @MainActor in self?.trackEntriesForAutoFill() }
        }
        autoFill.update(entries)
    }

    /// Returns an error message to show, or nil when the vault opened.
    func recover(with text: String) async -> String? {
        guard let recoveryKey = RecoveryKey(text) else {
            return "That isn’t a recovery key. Check for a missing or mistyped character."
        }
        guard let sync else { return "\(PasswordDevice.This) isn’t connected to iCloud." }
        let session = self.session
        do {
            let key = try await keyManager(for: session, sync).recover(with: recoveryKey)
            guard isEnabled, self.session == session, !Task.isCancelled else { return nil }
            cloudPrepared = true
            _ = try await unlock(with: key)
            return nil
        } catch VaultCryptoError.wrongKey {
            return "That recovery key doesn’t match the passwords in iCloud."
        } catch is CancellationError {
            return nil
        } catch {
            return Self.message(for: error)
        }
    }

    func retry() {
        if case .failed = status { status = .off }
        start()
    }

    // MARK: Sync

    func syncSoon(delay: TimeInterval = 2) {
        guard status == .ready, sync != nil else { return }
        guard syncTask == nil, backup == nil else { syncAgain = true; return }
        let session = self.session
        syncTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            await self?.runSync(session)
        }
    }

    /// Turning Oriv Passwords off ends the session. A sync that ends after that no longer changes what is shown or
    /// planned here; a newer one may already be under way.
    private func runSync(_ session: UUID) async {
        guard self.session == session else { return }
        defer {
            if self.session == session {
                syncTask = nil
                if syncAgain { syncAgain = false; syncSoon() }
            }
        }
        guard let sync, status == .ready, !Task.isCancelled else { return }
        // A sync cancelled by turning Oriv Passwords off may still be ending. This one follows it.
        guard backup == nil, !sync.isRunning else { syncAgain = true; return }
        syncStatus = .syncing
        do {
            if !cloudPrepared {
                // A Mac that opened its vault offline finishes iCloud setup now: it puts its key
                // where other devices find it, and gets a recovery key if none exists yet.
                let setup = try await keyManager(for: session, sync).prepare()
                guard self.session == session else { return }
                switch setup {
                case .ready(_, let recovery): if let recovery { newRecoveryKey = recovery }
                case .needsRecoveryKey: throw VaultSyncError.keyMismatch
                }
                cloudPrepared = true
            }
            let report = try await sync.sync()
            guard self.session == session else { return }
            syncStatus = report.tooLarge > 0 ? .partial(Self.sizeWarning(report.tooLarge)) : .synced(configuration.now())
            maintainVault()  // the first sync may have filled an empty vault
        } catch is CancellationError {
            if self.session == session { syncStatus = .waiting }
        } catch {
            guard self.session == session else { return }
            // An offline pull mustn't keep expired items indefinitely.
            _ = try? vault.purgeExpired()
            syncStatus = .paused(Self.message(for: error))
        }
    }

    /// When Oriv comes back to the front after a while, catch up with other devices.
    func appDidBecomeActive() {
        // Oriv may just have been turned on in Settings → General → AutoFill & Passwords.
        absorbInbox()
        guard isReady else { return }
        configuration.autoFill?.refresh(vault.entries)
        if !maintainVault(), case .synced(let date) = syncStatus, configuration.now().timeIntervalSince(date) < 5 * 60 { return }
        syncSoon(delay: 0)
    }

    /// No account, or iCloud rejecting the vault's record types: for example before the schema
    /// reaches CloudKit's Production environment, or in a build without iCloud.
    static func iCloudCantHoldVault(_ error: any Error) -> Bool {
        if case VaultSyncError.noAccount = error { return true }
        let error = error as NSError
        // CKError: badContainer, missingEntitlement, invalidArguments, serverRejectedRequest.
        return error.domain == "CKErrorDomain" && [5, 8, 12, 15].contains(error.code)
    }

    static func sizeWarning(_ count: Int) -> String {
        count == 1 ? "1 item is too large for iCloud and stays on \(PasswordDevice.this)."
            : "\(count) items are too large for iCloud and stay on \(PasswordDevice.this)."
    }

    static func message(for error: any Error) -> String {
        let device = PasswordDevice.this
        if !(error is VaultSyncError), iCloudCantHoldVault(error) {
            return "iCloud sync isn’t available for Oriv Passwords yet. Passwords are kept on \(device).\(code(error))"
        }
        return switch error {
        case VaultSyncError.noAccount:
            "Sign in to iCloud in \(PasswordDevice.settingsApp) to sync passwords. They’re kept on \(device) until then."
        case VaultSyncError.accountChanged:
            "A different Apple Account is signed in to iCloud, so passwords stopped syncing. They’re still on \(device)."
        case VaultSyncError.keyMismatch:
            "Passwords on \(device) were set up separately from the ones in iCloud, so they aren’t syncing. Both copies are kept."
        case VaultSyncError.needsRecoveryKey:
            "Enter your recovery key to read the passwords in iCloud."
        case VaultSyncError.keyUnavailable:
            "iCloud has passwords that \(device) can’t open. Open Oriv on a device that has them, then try again here."
        case VaultError.wrongKey:
            "The passwords on \(device) can’t be opened with its key."
        case is VaultKeychainError:
            "Oriv couldn’t use the keychain on \(device)."
        default:
            "iCloud couldn’t be reached. Oriv will try again.\(code(error))"
        }
    }

    /// iCloud's error number, so a report or screenshot says what went wrong.
    private static func code(_ error: any Error) -> String {
        let error = error as NSError
        return error.domain == "CKErrorDomain" ? " (iCloud error \(error.code))" : ""
    }

    // MARK: Pages

    /// Logins to offer in a frame's login fields: those with a password. Logins that hold only a
    /// verification code or a passkey are offered where those are used. Empty unless Oriv
    /// Passwords is on and open.
    func entries(for origin: URL) -> [VaultEntry] {
        isReady ? vault.entries(for: origin).filter(\.hasPassword) : []
    }

    /// Asks for Touch ID (reusing a check from the last minute) and returns the login for the frame.
    func credential(_ entry: VaultEntry, for origin: URL) async -> VaultCredential? {
        guard isReady else { return nil }
        let host = origin.host(percentEncoded: false).map(SavePrompt.displayHost) ?? "this website"
        guard let proof = await freshProof(reason: "fill your password for \(host)") else { return nil }
        return try? vault.credential(entry.id, for: origin, requester: .person(proof))
    }

    /// Logins with verification codes to offer in a code field.
    func codeEntries(for origin: URL) -> [VaultEntry] {
        isReady ? vault.codeEntries(for: origin) : []
    }

    /// Asks for Touch ID or Face ID (reusing a check from the last minute, such as the one that
    /// just filled the password) and returns the code for the frame.
    func oneTimeCode(_ entry: VaultEntry, for origin: URL) async -> VaultOneTimeCode? {
        guard isReady else { return nil }
        let host = origin.host(percentEncoded: false).map(SavePrompt.displayHost) ?? "this website"
        guard let proof = await freshProof(reason: "fill your verification code for \(host)") else { return nil }
        return await lastingCode { try? vault.oneTimeCode(entry.id, for: origin, requester: .person(proof)) }
    }

    /// A code with enough time left to be sent. One about to run out is swapped for the next,
    /// which takes at most three seconds.
    private func lastingCode(_ read: () -> VaultOneTimeCode?) async -> VaultOneTimeCode? {
        guard let code = read() else { return nil }
        guard let delay = code.fillDelay(at: configuration.now()) else { return code }
        try? await Task.sleep(for: .seconds(delay))
        return isReady && !Task.isCancelled ? read() : nil
    }

    // MARK: Agents

    /// Asks the person, with a new Touch ID check, to let an agent sign in on a page's site for
    /// a while. The agent never sees a password or code; Oriv fills them for it.
    func grantAgent(_ agent: String, page: URL, for duration: TimeInterval = Vault.defaultAgentGrant) async -> VaultAgentGrant? {
        guard isReady, let host = page.host(percentEncoded: false).map(SavePrompt.displayHost) else { return nil }
        let span = Duration.seconds(duration).formatted(.units(allowed: [.hours, .minutes], width: .wide))
        guard let proof = await verify(reason: "let “\(agent)” sign in on \(host) for \(span)") else { return nil }
        defer { saveAgentLog() }
        return try? vault.grantAgent(agent, site: page, for: duration, requester: .person(proof))
    }

    func agentGrant(_ agent: String, for page: URL) -> VaultAgentGrant? {
        isReady ? vault.agentGrant(for: agent, page: page) : nil
    }

    func agentEntries(_ agent: String, for page: URL) -> [VaultEntry] {
        isReady ? vault.agentEntries(for: agent, page: page) : []
    }

    /// The login for Oriv to fill on the agent's behalf, if a grant covers the page.
    func agentCredential(_ agent: String, entry: UUID, for page: URL) -> VaultCredential? {
        guard isReady else { return nil }
        defer { saveAgentLog() }
        return try? vault.credential(entry, for: page, requester: .agent(id: agent))
    }

    func agentOneTimeCode(_ agent: String, entry: UUID, for page: URL) async -> VaultOneTimeCode? {
        guard isReady else { return nil }
        defer { saveAgentLog() }
        // Wait first, so the log holds one fill and the grant is checked at the end.
        if let delay = vault.codeFillDelay(entry) { try? await Task.sleep(for: .seconds(delay)) }
        guard isReady else { return nil }
        return try? vault.oneTimeCode(entry, for: page, requester: .agent(id: agent))
    }

    var agentGrants: [VaultAgentGrant] { isReady ? vault.agentGrants : [] }
    var agentLog: [VaultAgentEvent] { isReady ? vault.agentLog : [] }

    func revokeAgentGrant(_ id: UUID) {
        vault.revokeAgentGrant(id)
        saveAgentLog()
    }

    func revokeAllAgentGrants() {
        guard isReady else { return }
        vault.revokeAllAgentGrants()
        saveAgentLog()
    }

    func clearAgentLog() {
        vault.clearAgentLog()
        saveAgentLog()
    }

    private var agentLogURL: URL? { configuration.directory?.appendingPathComponent("agent-log.sealed") }

    private func saveAgentLog() {
        guard let url = agentLogURL, let data = try? vault.sealedAgentLog() else { return }
        try? data.write(to: url, options: .atomic)
    }

    private func restoreAgentLog() {
        guard let url = agentLogURL, let data = try? Data(contentsOf: url) else { return }
        vault.restoreAgentLog(data)
    }

    private var verification: PasswordVerification<PresenceProof>?

    private func verify(reason: String) async -> PresenceProof? {
        guard isReady, verification == nil else { return nil }
        let request = PasswordVerification<PresenceProof>()
        verification = request
        let result = await request.run { [presence = configuration.presence] in
            await presence.verify(reason: reason)
        }
        guard verification === request else { return nil }
        verification = nil
        return Task.isCancelled ? nil : result
    }

    /// A cancelled repeat check must leave the unlocked window able to ask again.
    private func freshProof(reason: String) async -> PresenceProof? {
        if let proof, (-5...(Vault.presenceLifetime - 5)).contains(configuration.now().timeIntervalSince(proof.verifiedAt)) {
            return proof
        }
        guard let verified = await verify(reason: reason) else { return nil }
        proof = verified
        return verified
    }

    // MARK: Passwords window

    /// The Passwords window shows logins only after Touch ID, and locks again when it closes,
    /// the screen locks, or Oriv has been in the background for a while.
    private(set) var isWindowUnlocked = false
    /// The Touch ID or Face ID question is on screen.
    var isVerifying: Bool { verification != nil }

    func unlockWindow() async -> Bool {
        guard isReady else { return false }
        if isWindowUnlocked { return true }
        proof = nil
        guard await freshProof(reason: "show your saved passwords") != nil, isReady else { return false }
        isWindowUnlocked = true
        checkForLeaks()
        return true
    }

    func lockWindow() {
        verification?.cancel()
        verification = nil
        isWindowUnlocked = false
        proof = nil
        vault.stopImports()
        if leakTask != nil { leakCheckStopped = true }
        PasswordsExchange.shared.passwordsLocked()
    }

    /// Whether turning on is still under way, so nobody can say yet if passwords can be shown.
    var isStarting: Bool { isEnabled && (status == .off || status == .starting) }

    private var windowRequester: VaultRequester? {
        guard isReady, isWindowUnlocked, let proof else { return nil }
        return .person(proof)
    }

    func details(_ id: UUID) -> VaultItemDetails? {
        windowRequester.flatMap { try? vault.details(id, for: $0) }
    }

    /// Shows a password in the window, asking for Touch ID again after a minute.
    func reveal(_ entry: VaultEntry) async -> String? {
        guard windowRequester != nil, let proof = await freshProof(reason: "show the password for \(entry.title)") else { return nil }
        return try? vault.reveal(entry.id, for: .person(proof))
    }

    /// The current verification code, while the window is open.
    func oneTimeCode(_ entry: VaultEntry) -> VaultOneTimeCode? {
        guard let requester = windowRequester else { return nil }
        return (try? vault.oneTimeCode(entry.id, for: requester)) ?? nil
    }

    /// The code's setup link, for editing. Same check as showing a password.
    func oneTimeCodeLink(_ entry: VaultEntry) async -> String? {
        guard windowRequester != nil, let proof = await freshProof(reason: "edit the verification code for \(entry.title)") else { return nil }
        return try? vault.oneTimeCodeLink(entry.id, for: .person(proof))
    }

    func revealHistory(_ entry: VaultEntry, at index: Int) async -> String? {
        guard windowRequester != nil, let proof = await freshProof(reason: "show an old password for \(entry.title)") else { return nil }
        return try? vault.revealHistory(entry.id, at: index, for: .person(proof))
    }

    /// Forgets a login's old passwords on every device.
    @discardableResult
    func clearHistory(_ entry: VaultEntry) -> Bool {
        guard windowRequester != nil, (try? vault.clearHistory(entry.id)) != nil else { return false }
        syncSoon()
        return true
    }

    // MARK: Someone nearby

    /// A login to show as a QR code. Same check as showing its password.
    func sharedLogin(_ entry: VaultEntry, includesCode: Bool) async -> VaultSharedLogin? {
        guard windowRequester != nil, let proof = await freshProof(reason: "share the login for \(entry.title)") else { return nil }
        return try? vault.sharedLogin(entry.id, includesCode: includesCode, for: .person(proof))
    }

    /// What saving a login someone shared would do. Nil while locked.
    func plan(for login: VaultSharedLogin) -> VaultSharedLoginPlan? {
        guard windowRequester != nil else { return nil }
        return try? vault.plan(for: login)
    }

    func save(_ login: VaultSharedLogin) -> VaultEntry? {
        guard windowRequester != nil, let entry = try? vault.save(login) else { return nil }
        syncSoon()
        checkForLeaks()
        return entry
    }

    @discardableResult
    func add(_ edit: VaultEdit, kind: VaultItem.Kind) -> VaultEntry? {
        guard windowRequester != nil, let entry = try? vault.add(edit, kind: kind) else { return nil }
        syncSoon()
        checkForLeaks()
        return entry
    }

    @discardableResult
    func update(_ entry: VaultEntry, with edit: VaultEdit) -> Bool {
        guard windowRequester != nil, let current = vault.entry(entry.id), current.deletedAt == nil,
              (try? vault.update(entry.id, with: edit)) != nil else { return false }
        syncSoon()
        checkForLeaks()
        return true
    }

    /// Reads another app's export. Throws `VaultImportError` for files it can't use.
    func importPlan(for data: Data) throws -> VaultImportPlan {
        guard windowRequester != nil else { throw VaultError.locked }
        return try vault.importPlan(for: VaultImporter.read(data))
    }

    /// Read and decode outside the UI actor. Dismissing the sheet cancels its review.
    func importPlan(from url: URL) async throws -> VaultImportPlan {
        try Task.checkCancellation()
        guard windowRequester != nil else { throw VaultError.locked }
        let file = try await Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return try VaultImporter.read(from: url)
        }.value
        try Task.checkCancellation()
        return try importPlan(for: file)
    }

    /// Reads what another app sent with Credential Exchange.
    func importPlan(for file: VaultImportFile) throws -> VaultImportPlan {
        guard windowRequester != nil else { throw VaultError.locked }
        return try vault.importPlan(for: file)
    }

    /// Where codes from a QR code, link or authenticator app would go. Nil while locked.
    func codeArrivals(for setups: [OneTimeCodeSetup], page: URL?) -> [VaultCodeArrival]? {
        guard windowRequester != nil else { return nil }
        return try? vault.codeArrivals(for: setups, page: page)
    }

    func save(_ arrivals: [VaultCodeArrival], page: URL?) -> VaultCodeSaveResult? {
        guard windowRequester != nil, let result = try? vault.save(arrivals, page: page) else { return nil }
        syncSoon()
        return result
    }

    /// Every login and note, with passwords, for the app the person chose in the system's export
    /// sheet. Always asks for Touch ID or Face ID again, even with the Passwords screen open.
    func exchangeExport(version: ASExportedCredentialData.FormatVersion) async -> ASExportedCredentialData? {
        guard windowRequester != nil,
              let proof = await verify(reason: "export all your passwords to another app") else { return nil }
        return try? vault.exchangeExport(for: .person(proof), version: version)
    }

    /// Throws `VaultImportStopped` when only part of it could be saved. That part syncs like any other change.
    func apply(_ plan: VaultImportPlan, replacingConflicts: Bool) async throws -> VaultImportResult {
        guard windowRequester != nil else { throw VaultError.locked }
        defer {
            syncSoon()
            if isWindowUnlocked { checkForLeaks() }
        }
        return try await vault.apply(plan, replacingConflicts: replacingConflicts)
    }

    /// Keeps a strong password the moment it goes into a form, so it's never lost if the page
    /// fails after sending it: as a new login, or next to the saved password it may replace.
    @discardableResult
    func saveGenerated(_ password: String, username: String, origin: URL, tabID: UUID? = nil) -> Bool {
        guard isEnabled, !password.isEmpty, VaultSite.origin(of: origin) != nil else { return false }
        let submission = VaultSubmission(page: origin, username: username, password: password)
        if isReady, !vault.isLocked, (try? vault.keepGenerated(submission)) != nil {
            if let tabID, let card = prompt(for: tabID), card.saveFailed, card.submission == submission {
                dismiss(card)
            }
            syncSoon()
            return true
        }
        if let tabID {
            // While the vault opens we don't know the target yet. Save checks it again.
            prompts[tabID] = SavePrompt(tabID: tabID, submission: submission, plan: vault.plan(for: submission) ?? .new,
                                        createdAt: configuration.now(), saveFailed: true)
            scheduleExpiry()
        }
        return false
    }

    func revealPending(_ entry: VaultEntry) async -> String? {
        guard windowRequester != nil, let proof = await freshProof(reason: "show the new password for \(entry.title)") else { return nil }
        return try? vault.revealPending(entry.id, for: .person(proof))
    }

    /// The website took the new password, or it didn't.
    @discardableResult
    func resolvePending(_ entry: VaultEntry, worked: Bool) -> Bool {
        guard windowRequester != nil,
              (try? worked ? vault.confirmPending(entry.id) : vault.discardPending(entry.id)) != nil else { return false }
        syncSoon()
        checkForLeaks()
        return true
    }

    func submitted(_ form: PasswordFormSubmission, tabID: UUID) {
        guard isReady else { return }
        let now = configuration.now()
        defer { scheduleExpiry() }
        if form.kind == .username {
            usernames[tabID] = (form.origin, form.username, now)
            return
        }
        var username = form.username
        if username.isEmpty, let remembered = usernames[tabID], remembered.origin == form.origin,
           now.timeIntervalSince(remembered.at) < Self.usernameLifetime {
            username = remembered.username
        }
        usernames[tabID] = nil
        let submission = VaultSubmission(page: form.origin, username: username, password: form.password)
        guard let plan = vault.plan(for: submission) else { return }
        switch plan {
        case .unchanged:
            return
        case .addUsername:
            if (try? vault.save(submission, as: plan)) != nil { syncSoon() }
            return
        case .new, .updatePassword:
            // A generated password may already have a retry card before the form is sent.
            if let card = prompt(for: tabID), card.saveFailed, card.plan == plan,
               card.submission.page == submission.page, card.submission.password == submission.password,
               card.submission.username.isEmpty || card.submission.username == submission.username {
                prompts[tabID]?.submission = submission
                return
            }
            guard !isNeverSaved(form.origin) else { return }
            prompts[tabID] = SavePrompt(tabID: tabID, submission: submission, plan: plan, createdAt: now)
        }
    }

    var nextSubmissionExpiry: Date? {
        let prompt = prompts.values.map(\.createdAt).min()?.addingTimeInterval(Self.promptLifetime)
        let username = usernames.values.map(\.at).min()?.addingTimeInterval(Self.usernameLifetime)
        return [prompt, username].compactMap { $0 }.min()
    }

    /// One wake-up for all tabs. The task holds only the deadline and clock while it sleeps.
    private func scheduleExpiry() {
        expiryTask?.cancel()
        guard let deadline = nextSubmissionExpiry else { expiryTask = nil; return }
        expiryTask = Task { [weak self, now = configuration.now] in
            let delay = deadline.timeIntervalSince(now())
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            self?.expireSubmissions()
        }
    }

    func expireSubmissions() {
        let now = configuration.now()
        prompts = prompts.filter { now.timeIntervalSince($0.value.createdAt) < Self.promptLifetime }
        usernames = usernames.filter { now.timeIntervalSince($0.value.at) < Self.usernameLifetime }
        scheduleExpiry()
    }

    func tabClosed(_ tabID: UUID) {
        guard prompts[tabID] != nil || usernames[tabID] != nil else { return }
        prompts[tabID] = nil
        usernames[tabID] = nil
        scheduleExpiry()
    }

    func prompt(for tabID: UUID) -> SavePrompt? {
        guard let prompt = prompts[tabID], isEnabled, isReady || prompt.saveFailed else { return nil }
        return configuration.now().timeIntervalSince(prompt.createdAt) < Self.promptLifetime ? prompt : nil
    }

    /// A button on an old card must not act on a newer sign-in in the same tab.
    @discardableResult
    func dismiss(_ prompt: SavePrompt) -> Bool {
        guard prompts[prompt.tabID]?.id == prompt.id else { return false }
        prompts[prompt.tabID] = nil
        scheduleExpiry()
        return isReady && configuration.now().timeIntervalSince(prompt.createdAt) < Self.promptLifetime
    }

    @discardableResult
    func accept(_ card: SavePrompt) -> Bool {
        guard let prompt = self.prompt(for: card.tabID), prompt.id == card.id else {
            dismiss(card)
            return false
        }
        // Another window or sync may have removed the login since the card appeared.
        guard isReady, let plan = vault.plan(for: prompt.submission) else { return false }
        if plan != prompt.plan {
            if case .unchanged = plan { return dismiss(prompt) }
            prompts[prompt.tabID] = SavePrompt(tabID: prompt.tabID, submission: prompt.submission, plan: plan, createdAt: prompt.createdAt)
            return false
        }
        do {
            try vault.save(prompt.submission, as: plan)
        } catch {
            prompts[prompt.tabID]?.saveFailed = true
            return false
        }
        dismiss(prompt)
        syncSoon()
        return true
    }

    func neverSave(for prompt: SavePrompt) {
        guard dismiss(prompt), let origin = VaultSite.origin(of: prompt.submission.page), !neverSave.contains(origin) else { return }
        neverSave.append(origin)
        neverSave.sort()
        defaults?.set(neverSave, forKey: Self.neverSaveKey)
    }

    func allowSaving(_ origin: String) {
        neverSave.removeAll { $0 == origin }
        defaults?.set(neverSave, forKey: Self.neverSaveKey)
    }

    func isNeverSaved(_ url: URL) -> Bool {
        VaultSite.origin(of: url).map(neverSave.contains) ?? false
    }

    @discardableResult
    func moveToRecentlyDeleted(_ entry: VaultEntry) -> Bool {
        guard isReady, (try? vault.moveToRecentlyDeleted(entry.id)) != nil else { return false }
        syncSoon()
        return true
    }

    /// An item just moved to Recently Deleted, for offering Undo. Each removal is a new offer, even
    /// of the same item, so an old offer can't act on a later removal.
    struct Removal: Identifiable, Equatable {
        let id = UUID()
        let itemID: UUID
        let kind: VaultItem.Kind
        let deletedAt: Date
    }

    /// The Undo to offer once `entry` is in Recently Deleted. Nil if it isn't.
    func removal(of entry: VaultEntry) -> Removal? {
        guard isReady, isWindowUnlocked, let current = vault.entry(entry.id), let deletedAt = current.deletedAt else { return nil }
        return Removal(itemID: current.id, kind: current.kind, deletedAt: deletedAt)
    }

    /// Whether Undo still means this removal. Another device can recover the item, delete it again or
    /// remove it for good meanwhile. A view that reads this takes its offer away when that happens.
    func canUndo(_ removal: Removal) -> Bool {
        isReady && isWindowUnlocked && vault.entry(removal.itemID)?.deletedAt == removal.deletedAt
    }

    /// Takes back exactly this removal, or does nothing.
    @discardableResult
    func undo(_ removal: Removal) -> Bool {
        guard canUndo(removal), (try? vault.restore(removal.itemID)) != nil else { return false }
        syncSoon()
        return true
    }

    /// Brings an item back from Recently Deleted.
    @discardableResult
    func restore(_ entry: VaultEntry) -> Bool {
        guard isReady, (try? vault.restore(entry.id)) != nil else { return false }
        syncSoon()
        return true
    }

    /// Removes an item in Recently Deleted for good, here and on every device. It stays if it was
    /// recovered or deleted again since `entry` was shown, and then this returns false.
    @discardableResult
    func deletePermanently(_ entry: VaultEntry) -> Bool {
        guard windowRequester != nil, (try? vault.deletePermanently(entry.id, deletedAt: entry.deletedAt)) == true else { return false }
        syncSoon()
        return true
    }

    /// `entries` are the ones the person was asked about. One that synced in meanwhile stays, and so
    /// does one deleted again since. False when that leaves nothing to remove.
    @discardableResult
    func emptyRecentlyDeleted(_ entries: [VaultEntry]? = nil) -> Bool {
        let asked = entries.map { Dictionary($0.compactMap { entry in entry.deletedAt.map { (entry.id, $0) } }) { first, _ in first } }
        guard windowRequester != nil, (try? vault.emptyRecentlyDeleted(asked)) ?? 0 > 0 else { return false }
        syncSoon()
        return true
    }

    // MARK: Security

    /// Weak, reused and (with the leak check on) leaked passwords, while the window is open.
    var securityIssues: [UUID: VaultSecurityIssue] {
        guard isReady, isWindowUnlocked else { return [:] }
        return vault.securityIssues
    }

    @discardableResult
    func setHidesSecurityWarnings(_ hidden: Bool, for entry: VaultEntry) -> Bool {
        update(entry, with: VaultEdit(hidesSecurityWarnings: hidden))
    }

    /// Checks passwords not yet checked this session. Each request names only a 5-character
    /// hash prefix shared by many passwords; matching happens inside the vault.
    func checkForLeaks(retryingFailed: Bool = true) {
        guard leakCheckEnabled, isReady else { return }
        guard leakTask == nil else { leakCheckAgain = true; return }
        var prefixes = vault.leakCheckPrefixes()
        failedLeakPrefixes = retryingFailed ? [] : failedLeakPrefixes.intersection(prefixes)
        prefixes.subtract(failedLeakPrefixes)
        guard !prefixes.isEmpty else {
            if leakCheck == .idle { leakCheck = .checked(configuration.now()) }
            return
        }
        leakCheck = .checking
        leakCheckStopped = false
        let fetch = configuration.leakRange
        leakTask = Task { [weak self] in
            var ranges: [String: Set<String>] = [:]
            var failed: Set<String> = []
            // Nil when Passwords locked before the request began. The next check asks for those.
            let lookup: @Sendable (String) async -> (String, Set<String>?)? = { [weak self] prefix in
                guard await self?.leakCheckStopped == false else { return nil }
                return (prefix, try? LeakRangeResponse.suffixes(from: await fetch(prefix)))
            }
            await withTaskGroup(of: (String, Set<String>?)?.self) { group in
                var pending = prefixes.sorted().makeIterator()
                // A few requests at a time.
                for _ in 0..<6 { if self?.leakCheckStopped == false, let prefix = pending.next() { group.addTask { await lookup(prefix) } } }
                for await answer in group {
                    if let (prefix, suffixes) = answer {
                        if let suffixes { ranges[prefix] = suffixes } else { failed.insert(prefix) }
                    }
                    if self?.leakCheckStopped == false, let prefix = pending.next() { group.addTask { await lookup(prefix) } }
                }
            }
            guard let self, !Task.isCancelled else { return }
            leakTask = nil
            guard leakCheckEnabled, isReady else { return }
            vault.recordLeakCheck(ranges)
            failedLeakPrefixes.formUnion(failed)
            leakCheck = leakCheckStopped ? .idle : failedLeakPrefixes.isEmpty ? .checked(configuration.now()) : .failed
            guard leakCheckAgain else { return }
            leakCheckAgain = false
            // Unlocking checks whatever is still open.
            if isWindowUnlocked { checkForLeaks(retryingFailed: false) }
        }
    }

    /// However a password got into the vault, it's checked while Passwords is open. Many changes
    /// at once, as from an import or sync, make one check.
    private func checkChangedPasswords() {
        guard leakCheckEnabled, isWindowUnlocked, !changesAwaitLeakCheck else { return }
        changesAwaitLeakCheck = true
        Task { [weak self] in
            guard let self else { return }
            changesAwaitLeakCheck = false
            if isWindowUnlocked { checkForLeaks(retryingFailed: false) }
        }
    }

    private func stopLeakCheck() {
        leakTask?.cancel(); leakTask = nil
        leakCheckAgain = false
        failedLeakPrefixes = []
    }
}

/// One choice offered for a focused login field: a saved login, or a strong password for a
/// new-password field. Never carries a saved password.
enum PasswordSuggestion: Identifiable, Equatable {
    case login(VaultEntry)
    case strongPassword(String)
    /// A login's verification code, for a code field. The code itself is made only after Touch ID or Face ID.
    case code(VaultEntry)

    var id: String {
        switch self {
        case .login(let entry): entry.id.uuidString
        case .strongPassword: "strong-password"
        case .code(let entry): "code-" + entry.id.uuidString
        }
    }
}

/// The last fill in a tab. Right after it, moving to the next field of the same form doesn't
/// offer the logins again. A sign-in split over two pages isn't done once its user name is in,
/// so its password page does offer them, with the login just picked first.
@MainActor struct PasswordFillMemory {
    private let tab: ObjectIdentifier
    private let origin: URL
    private let filled: PasswordFormFill
    private let entry: UUID?
    private let date: Date

    init(tab: BrowserTab, origin: URL, filled: PasswordFormFill, entry: UUID? = nil, at date: Date = .now) {
        self.tab = ObjectIdentifier(tab)
        self.origin = origin
        self.filled = filled
        self.entry = entry
        self.date = date
    }

    private func isRecent(_ tab: BrowserTab, _ origin: URL, _ now: Date) -> Bool {
        self.tab == ObjectIdentifier(tab) && self.origin == origin && now.timeIntervalSince(date) < 60
    }

    func holdsBack(_ kind: PasswordFormFocus.Kind, in tab: BrowserTab, on origin: URL, now: Date = .now) -> Bool {
        // The code page often follows a fill on the same site, so it isn't held back.
        guard kind != .code, isRecent(tab, origin, now) else { return false }
        return filled == .password || kind == .username
    }

    /// The login whose password this page is waiting for.
    func continues(_ kind: PasswordFormFocus.Kind, in tab: BrowserTab, on origin: URL, now: Date = .now) -> UUID? {
        kind == .password && filled == .username && isRecent(tab, origin, now) ? entry : nil
    }
}

extension [VaultEntry] {
    func putting(first id: UUID?) -> [VaultEntry] {
        guard let id, let index = firstIndex(where: { $0.id == id }) else { return self }
        var entries = self
        entries.insert(entries.remove(at: index), at: 0)
        return entries
    }
}
