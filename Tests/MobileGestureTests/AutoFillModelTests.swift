import AuthenticationServices
import OrivVault
import XCTest

/// The AutoFill extension's model against a real vault on disk and the device keychain.
/// It doesn't import the app: the model and `PasswordsLocation` are compiled into this bundle.
@MainActor final class AutoFillModelTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!
    private var keychain: DeviceVaultKeychain!
    private var location: PasswordsLocation!
    private var reasons: [String] = []
    private var approves = true
    private var github: VaultEntry!
    private var example: VaultEntry!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("autofill-\(UUID().uuidString)")
        defaults = UserDefaults(suiteName: "autofill-tests-\(UUID().uuidString)")
        keychain = DeviceVaultKeychain(service: "dev.oriv.vault.autofill-tests.\(UUID().uuidString)")
        location = PasswordsLocation(directory: root, keychain: keychain, isShared: true, sharedDefaults: defaults)
        let key = VaultKey.generate()
        try keychain.save(key)
        let vault = Vault(storage: DirectoryVaultStorage(directory: location.items))
        try vault.unlock(with: key)
        example = try vault.add(VaultEdit(sites: ["https://www.example.com"], username: "ann@example.com", password: "example-pw"))
        github = try vault.add(VaultEdit(title: "Work", sites: ["github.com"], username: "octo", password: "github-pw",
                                         oneTimeCode: Self.codeKey))
        _ = try vault.add(VaultEdit(title: "Wi-Fi", notes: "secret"), kind: .note)
        defaults.set(true, forKey: PasswordsLocation.enabledKey)
    }

    override func tearDown() async throws {
        try? keychain.delete()
        try? FileManager.default.removeItem(at: root)
    }

    private func model() -> AutoFillModel {
        AutoFillModel(location: location) { [unowned self] reason in
            reasons.append(reason)
            return approves
        }
    }

    private static let codeKey = "JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP"

    /// The code now or a moment ago, in case the test crossed into a new 30-second period.
    private func expectedCodes() -> Set<String> {
        let setup = OneTimeCodeSetup(Self.codeKey)!
        return [setup.code(at: .now), setup.code(at: .now - 5)]
    }

    private func domain(_ host: String) -> ASCredentialServiceIdentifier { .init(identifier: host, type: .domain) }

    func testOffWhenOrivPasswordsIsOff() {
        defaults.set(false, forKey: PasswordsLocation.enabledKey)
        let model = model()
        model.open(for: [domain("example.com")])
        guard case .unavailable(let title, _, _) = model.state else { return XCTFail("\(model.state)") }
        XCTAssertEqual(title, "Oriv Passwords is off")
    }

    func testAsksToOpenOrivWhenThisDeviceHasNoKey() throws {
        try keychain.delete()
        let model = model()
        model.open(for: [domain("example.com")])
        guard case .unavailable(let title, _, _) = model.state else { return XCTFail("\(model.state)") }
        XCTAssertEqual(title, "Open Oriv first")
    }

    func testSuggestsTheSitesLoginsAndListsTheRest() {
        let model = model()
        model.open(for: [domain("www.example.com")])
        XCTAssertEqual(model.state, .ready)
        XCTAssertEqual(model.site, "example.com")
        XCTAssertEqual(model.filtered.suggested.map(\.id), [example.id])
        XCTAssertEqual(model.filtered.others.map(\.id), [github.id], "notes are never offered")
        model.search = "octo"
        XCTAssertEqual(model.filtered.suggested, [])
        XCTAssertEqual(model.filtered.others.map(\.id), [github.id])
    }

    func testFillingAsksFirstAndReturnsTheLogin() async {
        let model = model()
        model.open(for: [domain("example.com")])
        let login = await model.choose(example)
        XCTAssertEqual(login?.user, "ann@example.com")
        XCTAssertEqual(login?.password, "example-pw")
        XCTAssertEqual(reasons, ["Fill your password for example.com on example.com."])
    }

    func testDecliningFaceIDFillsNothing() async {
        approves = false
        let model = model()
        model.open(for: [domain("example.com")])
        let login = await model.choose(example)
        XCTAssertNil(login)
    }

    func testAnotherSitesLoginNeedsConfirmation() async throws {
        let model = model()
        model.open(for: [domain("example.com")])
        let first = await model.choose(github)
        XCTAssertNil(first)
        XCTAssertTrue(reasons.isEmpty, "no Face ID before the person confirms")
        let mismatch = try XCTUnwrap(model.mismatch)
        XCTAssertEqual(mismatch.site, "example.com")
        let login = await model.useAnyway(mismatch)
        XCTAssertEqual(login?.password, "github-pw")
        XCTAssertNil(model.mismatch)
    }

    func testAnAppWithoutAWebsiteFillsAfterFaceID() async {
        let model = model()
        model.open(for: [])
        XCTAssertEqual(model.state, .ready)
        XCTAssertNil(model.site)
        XCTAssertEqual(model.filtered.others.count, 2)
        let login = await model.choose(github)
        XCTAssertEqual(login?.password, "github-pw")
    }

    func testASuggestionAboveTheKeyboardFillsOnlyOnItsSite() async {
        let identity = ASPasswordCredentialIdentity(serviceIdentifier: domain("github.com"), user: "octo", recordIdentifier: github.id.uuidString)
        let login = await model().credential(for: identity)
        XCTAssertEqual(login?.password, "github-pw")

        let wrongSite = ASPasswordCredentialIdentity(serviceIdentifier: domain("example.com"), user: "octo", recordIdentifier: github.id.uuidString)
        let refused = await model().credential(for: wrongSite)
        XCTAssertNil(refused, "the vault's site rule still applies")
    }

    func testCodeRequestsListOnlyLoginsWithCodesAndFillTheCode() async throws {
        let model = model()
        model.open(for: [domain("github.com")], mode: .codes)
        XCTAssertEqual(model.suggested.map(\.id), [github.id])
        XCTAssertEqual(model.all.map(\.id), [github.id], "logins without codes stay out of the code list")
        let filled = await model.choose(github)
        XCTAssertTrue(expectedCodes().contains(try XCTUnwrap(filled?.code)))
        XCTAssertNil(filled?.password)
        XCTAssertTrue(reasons.last?.contains("verification code") == true)
    }

    func testACodeSuggestionFillsOnlyOnItsSiteAndAfterFaceID() async throws {
        let identity = ASOneTimeCodeCredentialIdentity(serviceIdentifier: domain("github.com"), label: "Work (octo)", recordIdentifier: github.id.uuidString)
        let code = await model().credential(for: identity)
        XCTAssertTrue(expectedCodes().contains(try XCTUnwrap(code?.code)))

        let wrongSite = ASOneTimeCodeCredentialIdentity(serviceIdentifier: domain("example.com"), label: "Work (octo)", recordIdentifier: github.id.uuidString)
        let refused = await model().credential(for: wrongSite)
        XCTAssertNil(refused, "the vault's site rule still applies")

        approves = false
        let declined = await model().credential(for: identity)
        XCTAssertNil(declined)
    }
}

extension AutoFillModelTests {
    private func register(_ model: AutoFillModel, excluded: [Data] = [], algorithms: [Int] = [-7, -257])
        async -> Result<ASPasskeyRegistrationCredential, AutoFillModel.RegistrationFailure> {
        await model.register(relyingParty: "example.com", userName: "ann@example.com", userHandle: Data("ann".utf8),
                             clientDataHash: Data(repeating: 1, count: 32), algorithms: algorithms, excluded: excluded)
    }

    private func failure(_ result: Result<ASPasskeyRegistrationCredential, AutoFillModel.RegistrationFailure>) -> AutoFillModel.RegistrationFailure? {
        if case .failure(let failure) = result { failure } else { nil }
    }

    func testCreatingAPasskeyAsksFirstAndLeavesItInTheInbox() async throws {
        let made = try await register(model()).get()
        XCTAssertEqual(made.relyingParty, "example.com")
        XCTAssertEqual(made.clientDataHash, Data(repeating: 1, count: 32))
        XCTAssertEqual(made.credentialID.count, 16)
        XCTAssertFalse(made.attestationObject.isEmpty)
        XCTAssertTrue(reasons.last?.contains("Save a passkey for example.com") == true)
        let files = try FileManager.default.contentsOfDirectory(at: location.inbox, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1, "the passkey waits in the inbox for Oriv")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(at: location.items, includingPropertiesForKeys: nil).count, 3,
                       "the extension never writes to the vault itself")

        let again = await register(model(), excluded: [made.credentialID])
        XCTAssertEqual(failure(again), (.alreadySaved))
        let rsaOnly = await register(model(), algorithms: [-257])
        XCTAssertEqual(failure(rsaOnly), (.unsupported))
        approves = false
        let declined = await register(model())
        XCTAssertEqual(failure(declined), (.canceled))
        defaults.set(false, forKey: PasswordsLocation.enabledKey)
        let off = await register(model())
        XCTAssertEqual(failure(off), (.unavailable))
    }

    func testSigningInWithAPasskeyListsTheSitesPasskeysAndSigns() async throws {
        let made = try await register(model()).get()
        let model = self.model()
        let challenge = Data(repeating: 7, count: 32)
        model.openPasskeys(.init(relyingParty: "example.com", clientDataHash: challenge, allowed: []))
        XCTAssertEqual(model.mode, .passkeys)
        XCTAssertEqual(model.all.count, 1)
        XCTAssertEqual(model.site, "example.com")
        let entry = try XCTUnwrap(model.all.first)
        let signed = await model.choose(entry)
        let assertion = try XCTUnwrap(signed?.passkey)
        XCTAssertEqual(assertion.credentialID, made.credentialID)
        XCTAssertEqual(assertion.userHandle, Data("ann".utf8))
        XCTAssertEqual(assertion.relyingParty, "example.com")
        XCTAssertEqual(assertion.clientDataHash, challenge)
        XCTAssertFalse(assertion.signature.isEmpty)
        XCTAssertTrue(reasons.last?.contains("passkey") == true)

        let other = self.model()
        other.openPasskeys(.init(relyingParty: "example.org", clientDataHash: challenge, allowed: []))
        XCTAssertTrue(other.all.isEmpty, "a passkey is only offered to its own website")
        let unlisted = self.model()
        unlisted.openPasskeys(.init(relyingParty: "example.com", clientDataHash: challenge, allowed: [Data(count: 16)]))
        XCTAssertTrue(unlisted.all.isEmpty, "the site asked for other passkeys")

        let identity = ASPasskeyCredentialIdentity(relyingPartyIdentifier: "example.com", userName: "ann@example.com",
                                                   credentialID: made.credentialID, userHandle: Data("ann".utf8),
                                                   recordIdentifier: entry.id.uuidString)
        let request = ASPasskeyCredentialRequest(credentialIdentity: identity, clientDataHash: challenge,
                                                 userVerificationPreference: .required,
                                                 supportedAlgorithms: [ASCOSEAlgorithmIdentifier.ES256])
        let suggested = await self.model().credential(for: request)
        XCTAssertEqual(suggested?.passkey?.credentialID, made.credentialID)
    }
}

private extension AutoFillModel.Credential {
    var passkey: ASPasskeyAssertionCredential? { if case .passkey(let passkey) = self { passkey } else { nil } }
    var user: String? { if case .password(let login) = self { login.user } else { nil } }
    var password: String? { if case .password(let login) = self { login.password } else { nil } }
    var code: String? { if case .code(let code) = self { code.code } else { nil } }
}

/// Reuse and cancellation with a disposable directory and no device keychain.
@MainActor final class AutoFillLifetimeTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let suite = "autofill-lifetime-\(UUID())"
    private let keychain = MemoryVaultKeychain()
    private var location: PasswordsLocation {
        PasswordsLocation(directory: root, keychain: keychain, isShared: true, sharedDefaults: UserDefaults(suiteName: suite))
    }

    override func tearDown() async throws {
        location.sharedDefaults?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    private func prepare() throws -> VaultEntry {
        let key = VaultKey.generate()
        try keychain.save(key)
        location.sharedDefaults?.set(true, forKey: PasswordsLocation.enabledKey)
        let vault = Vault(storage: DirectoryVaultStorage(directory: location.items))
        try vault.unlock(with: key)
        return try vault.add(VaultEdit(sites: ["example.com"], username: "user", password: "first"))
    }

    func testFailedReopenDropsOldRowsAndMismatch() async throws {
        let entry = try prepare()
        let model = AutoFillModel(location: location) { _ in true }
        model.open(for: [.init(identifier: "example.test", type: .domain)])
        _ = await model.choose(entry)
        let mismatch = try XCTUnwrap(model.mismatch)
        try keychain.delete()
        model.open(for: [])
        guard case .unavailable = model.state else { return XCTFail("missing key") }
        XCTAssertTrue(model.all.isEmpty && model.suggested.isEmpty)
        XCTAssertNil(model.mismatch)
        let stale = await model.useAnyway(mismatch)
        XCTAssertNil(stale)

        try keychain.save(.generate())
        model.open(for: [])
        guard case .unavailable = model.state else { return XCTFail("wrong key") }
        XCTAssertTrue(model.all.isEmpty)
    }

    func testClosingOrReplacingARequestDuringAuthenticationDiscardsTheAnswer() async throws {
        let entry = try prepare()
        var duringCheck: (() -> Void)?
        let model = AutoFillModel(location: location) { _ in duringCheck?(); return true }
        model.open(for: [])
        duringCheck = { [weak model] in model?.cancel() }
        let cancelled = await model.choose(entry)
        XCTAssertNil(cancelled)
        XCTAssertFalse(model.isFilling)

        model.open(for: [])
        duringCheck = { [weak model] in model?.open(for: []) }
        let replaced = await model.choose(entry)
        XCTAssertNil(replaced)
        XCTAssertFalse(model.isFilling)

        duringCheck = nil
        let retried = await model.choose(entry)
        XCTAssertEqual(retried?.password, "first")
        duringCheck = { [weak self] in self?.location.sharedDefaults?.set(false, forKey: PasswordsLocation.enabledKey) }
        let disabled = await model.choose(entry)
        XCTAssertNil(disabled)
    }
}
