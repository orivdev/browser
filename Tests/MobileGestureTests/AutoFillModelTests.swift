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
        github = try vault.add(VaultEdit(title: "Work", sites: ["github.com"], username: "octo", password: "github-pw"))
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

    private func domain(_ host: String) -> ASCredentialServiceIdentifier { .init(identifier: host, type: .domain) }

    func testOffWhenOrivPasswordsIsOff() {
        defaults.set(false, forKey: PasswordsLocation.enabledKey)
        let model = model()
        model.open(for: [domain("example.com")])
        guard case .unavailable(let title, _, _) = model.state else { return XCTFail("\(model.state)") }
        XCTAssertEqual(title, "Oriv Passwords Is Off")
    }

    func testAsksToOpenOrivWhenThisDeviceHasNoKey() throws {
        try keychain.delete()
        let model = model()
        model.open(for: [domain("example.com")])
        guard case .unavailable(let title, _, _) = model.state else { return XCTFail("\(model.state)") }
        XCTAssertEqual(title, "Open Oriv First")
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
}
