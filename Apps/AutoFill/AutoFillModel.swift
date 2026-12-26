import AuthenticationServices
import LocalAuthentication
import Observation
import OrivVault

/// Oriv Passwords as the system's AutoFill extension sees it: the shared vault, read-only. Oriv
/// stays the only writer and the only part that syncs. Each fill asks for Face ID or Touch ID,
/// and the vault releases a login only for a page on its sites, as inside Oriv.
@MainActor @Observable final class AutoFillModel {
    enum State: Equatable {
        case loading
        case ready
        /// Oriv Passwords is off, not set up on this device, or can't be opened.
        case unavailable(title: String, message: String, symbol: String)
    }

    /// What the system asked for: a login's password, or one of its verification codes.
    enum Mode: Equatable {
        case passwords
        case codes
        /// Signing in with a passkey for one website.
        case passkeys
    }

    /// A website's passkey sign-in: which site, what to sign, and which passkeys it accepts.
    struct PasskeyRequest: Equatable {
        let relyingParty: String
        let clientDataHash: Data
        /// Empty means any of the site's passkeys.
        let allowed: [Data]
    }

    /// Why a new passkey wasn't saved.
    enum RegistrationFailure: Error, Equatable {
        case unavailable
        case alreadySaved
        case unsupported
        case canceled
    }

    /// What the extension hands back to the system.
    enum Credential {
        case password(ASPasswordCredential)
        case code(ASOneTimeCodeCredential)
        case passkey(ASPasskeyAssertionCredential)
    }

    /// A login that belongs to another website, waiting for the person to confirm using it here.
    struct Mismatch: Identifiable, Equatable {
        let entry: VaultEntry
        let site: String
        var id: UUID { entry.id }
    }

    private(set) var state: State = .loading
    private(set) var mode: Mode = .passwords
    private(set) var suggested: [VaultEntry] = []
    private(set) var all: [VaultEntry] = []
    /// The website the request is for, such as `example.com`. Nil for an app without a website.
    private(set) var site: String?
    var search = ""
    var mismatch: Mismatch?
    private(set) var isFilling = false

    @ObservationIgnored private var verification: PasswordVerification<Bool>?
    @ObservationIgnored private var vault: Vault?
    /// Passkeys this extension created that Oriv hasn't taken in yet.
    @ObservationIgnored private var inbox: Vault?
    @ObservationIgnored private var passkeyRequest: PasskeyRequest?
    @ObservationIgnored private var page: URL?
    @ObservationIgnored private let location: PasswordsLocation?
    @ObservationIgnored private let authenticate: @MainActor (String) async -> Bool

    init(location: PasswordsLocation? = PasswordsLocation.shared(),
         authenticate: @escaping @MainActor (String) async -> Bool = AutoFillModel.deviceOwner) {
        self.location = location
        self.authenticate = authenticate
    }

    var filtered: (suggested: [VaultEntry], others: [VaultEntry]) {
        let suggestedIDs = Set(suggested.map(\.id))
        let others = all.filter { !suggestedIDs.contains($0.id) }
        return (suggested.filter { $0.autoFillMatches(search) }, others.filter { $0.autoFillMatches(search) })
    }

    /// Whether Oriv Passwords is on inside Oriv, which the extension needs before it can fill.
    var isOnInOriv: Bool { location?.sharedDefaults?.bool(forKey: PasswordsLocation.enabledKey) == true }

    // MARK: Opening

    func cancel() {
        verification?.cancel()
        verification = nil
        isFilling = false
        vault?.lock()
        vault = nil
        inbox?.lock()
        inbox = nil
        all = []
        suggested = []
        mismatch = nil
        passkeyRequest = nil
        page = nil
        site = nil
        search = ""
        state = .loading
    }

    private func verify(_ reason: String) async -> Bool {
        guard verification == nil else { return false }
        let request = PasswordVerification<Bool>()
        verification = request
        let approved = await request.run { [authenticate] in await authenticate(reason) }
        guard verification === request else { return false }
        verification = nil
        return approved == true && !Task.isCancelled && isOnInOriv
    }

    /// Opens the vault for a request naming these websites (the first one that's a web page wins).
    func open(for services: [ASCredentialServiceIdentifier], mode: Mode = .passwords, passkey: PasskeyRequest? = nil) {
        cancel()
        self.mode = mode
        passkeyRequest = passkey
        page = services.lazy.compactMap { VaultAutoFill.page(for: $0.identifier, isURL: $0.type == .URL) }.first
        site = page?.host(percentEncoded: false).map(Self.displayHost)
        guard let vault = openVault() else { return }
        self.vault = vault
        if mode == .passkeys {
            let request = passkeyRequest
            site = request.map { Self.displayHost($0.relyingParty) }
            let held = passkeys(for: request?.relyingParty ?? "")
                .filter { entry in request.map { $0.allowed.isEmpty || $0.allowed.contains(entry.passkey?.credentialID ?? Data()) } ?? false }
            all = held
            suggested = held
            state = .ready
            return
        }
        let fits: (VaultEntry) -> Bool = mode == .codes ? { $0.hasOneTimeCode } : { $0.hasPassword }
        all = vault.entries.filter { $0.kind == .login && fits($0) }
        suggested = page.map { page in vault.entries(for: page).filter(fits) } ?? []
        state = .ready
    }

    private func openVault() -> Vault? {
        guard let location, isOnInOriv else {
            state = .unavailable(title: "Oriv Passwords is off",
                                 message: "Open Oriv and turn on Passwords in Settings, then try again.",
                                 symbol: "key.slash")
            return nil
        }
        do {
            guard let key = try location.keychain.load() else {
                state = .unavailable(title: "Open Oriv first",
                                     message: "Open Oriv once on this device to finish setting up Oriv Passwords.",
                                     symbol: "key")
                return nil
            }
            let vault = Vault(storage: DirectoryVaultStorage(directory: location.items))
            try vault.unlock(with: key, readOnly: true)
            let inbox = Vault(storage: DirectoryVaultStorage(directory: location.inbox))
            try inbox.unlock(with: key)
            self.inbox = inbox
            return vault
        } catch {
            state = .unavailable(title: "Couldn’t open your passwords",
                                 message: "Open Oriv, then try again.",
                                 symbol: "exclamationmark.triangle")
            return nil
        }
    }

    // MARK: Filling

    // MARK: Passkeys

    /// A website's passkeys, in the vault and in the inbox, newest first.
    private func passkeys(for relyingParty: String) -> [VaultEntry] {
        let saved = vault?.passkeyEntries(for: relyingParty) ?? []
        let savedIDs = Set(saved.map(\.id))
        return (inbox?.passkeyEntries(for: relyingParty) ?? []).filter { !savedIDs.contains($0.id) } + saved
    }

    /// Lists the website's passkeys for a sign-in the person started from Oriv in the system's list.
    func openPasskeys(_ request: PasskeyRequest) {
        open(for: [], mode: .passkeys, passkey: request)
    }

    /// Creates a passkey for a website after Face ID or Touch ID, and leaves it in the inbox for
    /// Oriv to take in and sync.
    func register(relyingParty: String, userName: String, userHandle: Data, clientDataHash: Data,
                  algorithms: [Int], excluded: [Data]) async -> Result<ASPasskeyRegistrationCredential, RegistrationFailure> {
        cancel()
        guard algorithms.isEmpty || algorithms.contains(-7) else { return .failure(.unsupported) }
        guard let vault = openVault() else { return .failure(.unavailable) }
        self.vault = vault
        guard let inbox else { return .failure(.unavailable) }
        if vault.holdsPasskey(excluded) || inbox.holdsPasskey(excluded) { return .failure(.alreadySaved) }
        guard await verify("Save a passkey for \(Self.displayHost(relyingParty)) in Oriv Passwords.") else { return .failure(.canceled) }
        let person = VaultRequester.person(PresenceProof(verifiedAt: .now))
        guard let made = try? inbox.createPasskey(relyingParty: relyingParty, userName: userName, userHandle: userHandle, requester: person) else {
            return .failure(.unsupported)
        }
        Self.announceInbox()
        return .success(ASPasskeyRegistrationCredential(relyingParty: relyingParty, clientDataHash: clientDataHash,
                                                        credentialID: made.credentialID, attestationObject: made.attestationObject))
    }

    /// Tells a running Oriv to take in the new passkey now.
    nonisolated static func announceInbox() {
        guard let name = PasswordsLocation.inboxNotification() else { return }
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(name as CFString), nil, nil, true)
    }

    private func assertion(for entry: VaultEntry, person: VaultRequester) -> Credential? {
        guard let request = passkeyRequest else { return nil }
        let holder = (inbox?.entry(entry.id) != nil && vault?.entry(entry.id) == nil) ? inbox : vault
        guard let signed = try? holder?.passkeyAssertion(entry.id, relyingParty: request.relyingParty,
                                                          clientDataHash: request.clientDataHash, requester: person) else { return nil }
        return .passkey(ASPasskeyAssertionCredential(userHandle: signed.userHandle, relyingParty: request.relyingParty,
                                                     signature: signed.signature, clientDataHash: request.clientDataHash,
                                                     authenticatorData: signed.authenticatorData, credentialID: signed.credentialID))
    }

    // MARK: Suggestions

    /// The password, code or passkey for a system suggestion the person picked.
    func credential(for request: any ASCredentialRequest) async -> Credential? {
        if let passkey = request as? ASPasskeyCredentialRequest, let identity = passkey.credentialIdentity as? ASPasskeyCredentialIdentity {
            openPasskeys(PasskeyRequest(relyingParty: identity.relyingPartyIdentifier, clientDataHash: passkey.clientDataHash,
                                        allowed: [identity.credentialID]))
            guard let id = identity.recordIdentifier.flatMap(UUID.init(uuidString:)),
                  let entry = all.first(where: { $0.id == id }) else { return nil }
            return await credential(for: entry, confirmedElsewhere: false)
        }
        return await credential(for: request.credentialIdentity)
    }

    /// The password or code for a system suggestion the person picked above the keyboard.
    func credential(for identity: any ASCredentialIdentity) async -> Credential? {
        open(for: [identity.serviceIdentifier], mode: identity is ASOneTimeCodeCredentialIdentity ? .codes : .passwords)
        guard let id = identity.recordIdentifier.flatMap(UUID.init(uuidString:)),
              let entry = vault?.entry(id) else { return nil }
        return await credential(for: entry, confirmedElsewhere: false)
    }

    /// The login the person chose in the list. A login for another website asks first.
    func choose(_ entry: VaultEntry) async -> Credential? {
        guard state == .ready else { return nil }
        if let page, let site, !(vault?.entries(for: page).contains { $0.id == entry.id } ?? false) {
            mismatch = Mismatch(entry: entry, site: site)
            return nil
        }
        return await credential(for: entry, confirmedElsewhere: false)
    }

    /// After the person confirmed using another website's login here.
    func useAnyway(_ mismatch: Mismatch) async -> Credential? {
        self.mismatch = nil
        return await credential(for: mismatch.entry, confirmedElsewhere: true)
    }

    private func credential(for entry: VaultEntry, confirmedElsewhere: Bool) async -> Credential? {
        guard let vault, !isFilling, all.contains(where: { $0.id == entry.id }) else { return nil }
        isFilling = true
        defer { if self.vault === vault { isFilling = false } }
        let place = site.map { " on \($0)" } ?? ""
        let reason = switch mode {
        case .passwords: "Fill your password for \(entry.autoFillTitle)\(place)."
        case .codes: "Fill your verification code for \(entry.autoFillTitle)\(place)."
        case .passkeys: "Sign in\(place) with your passkey."
        }
        guard await verify(reason), self.vault === vault else { return nil }
        let person = VaultRequester.person(PresenceProof(verifiedAt: .now))
        if mode == .passkeys { return assertion(for: entry, person: person) }
        if mode == .codes {
            if let delay = vault.codeFillDelay(entry.id) { try? await Task.sleep(for: .seconds(delay)) }
            guard self.vault === vault, isOnInOriv, !Task.isCancelled else { return nil }
            let code = if let page, !confirmedElsewhere { try? vault.oneTimeCode(entry.id, for: page, requester: person) }
                       else { try? vault.oneTimeCode(entry.id, for: person) }
            return code.map { .code(ASOneTimeCodeCredential(code: $0.code)) }
        }
        do {
            if let page, !confirmedElsewhere {
                let login = try vault.credential(entry.id, for: page, requester: person)
                return .password(ASPasswordCredential(user: login.username, password: login.password))
            }
            // No website to check against (an app), or the person chose another site's login.
            return .password(ASPasswordCredential(user: entry.username, password: try vault.reveal(entry.id, for: person)))
        } catch {
            return nil
        }
    }

    // MARK: Helpers

    nonisolated static func displayHost(_ host: String) -> String { host.hasPrefix("www.") ? String(host.dropFirst(4)) : host }

    /// How this device confirms a fill, for copy: "Face ID or your passcode", and so on.
    nonisolated static func presence() -> String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        #if os(macOS)
        return context.biometryType == .touchID ? "Touch ID or your Mac password" : "your Mac password"
        #else
        return switch context.biometryType {
        case .faceID: "Face ID or your passcode"
        case .touchID: "Touch ID or your passcode"
        case .opticID: "Optic ID or your passcode"
        default: "your passcode"
        }
        #endif
    }

    static func deviceOwner(_ reason: String) async -> Bool {
        await PasswordDeviceCheck().evaluate(reason)
    }
}

extension VaultEntry {
    var autoFillTitle: String {
        if !title.isEmpty { return title }
        return autoFillHost ?? "Untitled"
    }

    var autoFillHost: String? {
        sites.first.flatMap(URL.init(string:))?.host(percentEncoded: false).map(AutoFillModel.displayHost)
    }

    var autoFillSubtitle: String { username.isEmpty ? (autoFillHost ?? "No user name") : username }

    func autoFillMatches(_ search: String) -> Bool {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return true }
        return [title, username].contains { $0.localizedCaseInsensitiveContains(query) }
            || sites.contains { $0.localizedCaseInsensitiveContains(query) }
    }
}
