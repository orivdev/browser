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
    }

    /// What the extension hands back to the system.
    enum Credential {
        case password(ASPasswordCredential)
        case code(ASOneTimeCodeCredential)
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

    @ObservationIgnored private var vault: Vault?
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

    /// Opens the vault for a request naming these websites (the first one that's a web page wins).
    func open(for services: [ASCredentialServiceIdentifier], mode: Mode = .passwords) {
        self.mode = mode
        page = services.lazy.compactMap { VaultAutoFill.page(for: $0.identifier, isURL: $0.type == .URL) }.first
        site = page?.host(percentEncoded: false).map(Self.displayHost)
        guard let vault = openVault() else { return }
        self.vault = vault
        let fits: (VaultEntry) -> Bool = mode == .codes ? { $0.hasOneTimeCode } : { $0.hasPassword }
        all = vault.entries.filter { $0.kind == .login && fits($0) }
        suggested = page.map { page in vault.entries(for: page).filter(fits) } ?? []
        state = .ready
    }

    private func openVault() -> Vault? {
        guard let location, isOnInOriv else {
            state = .unavailable(title: "Oriv Passwords Is Off",
                                 message: "Open Oriv and turn on Passwords in Settings, then try again.",
                                 symbol: "key.slash")
            return nil
        }
        do {
            guard let key = try location.keychain.load() else {
                state = .unavailable(title: "Open Oriv First",
                                     message: "Open Oriv once on this device to finish setting up Oriv Passwords.",
                                     symbol: "key")
                return nil
            }
            let vault = Vault(storage: DirectoryVaultStorage(directory: location.items))
            try vault.unlock(with: key)
            return vault
        } catch {
            state = .unavailable(title: "Passwords Couldn’t Be Opened",
                                 message: "Open Oriv, then try again.",
                                 symbol: "exclamationmark.triangle")
            return nil
        }
    }

    // MARK: Filling

    /// The password or code for a system suggestion the person picked above the keyboard.
    func credential(for identity: any ASCredentialIdentity) async -> Credential? {
        open(for: [identity.serviceIdentifier], mode: identity is ASOneTimeCodeCredentialIdentity ? .codes : .passwords)
        guard let id = identity.recordIdentifier.flatMap(UUID.init(uuidString:)),
              let entry = vault?.entry(id) else { return nil }
        return await credential(for: entry, confirmedElsewhere: false)
    }

    /// The login the person chose in the list. A login for another website asks first.
    func choose(_ entry: VaultEntry) async -> Credential? {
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
        guard let vault, !isFilling else { return nil }
        isFilling = true
        defer { isFilling = false }
        let place = site.map { " on \($0)" } ?? ""
        let what = mode == .codes ? "verification code" : "password"
        guard await authenticate("Fill your \(what) for \(entry.autoFillTitle)\(place).") else { return nil }
        let person = VaultRequester.person(PresenceProof(verifiedAt: .now))
        if mode == .codes {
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
        let context = LAContext()
        context.localizedCancelTitle = "Cancel"
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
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
