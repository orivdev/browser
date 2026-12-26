import AuthenticationServices
import BrowserCore
import BrowserEngine
import OrivVault
import SwiftUI
import UIKit
import WebKit
import XCTest
@testable import OrivMobile

@MainActor private final class ApprovingPresence: PasswordPresence {
    var approves = true
    private(set) var requests: [String] = []
    func verify(reason: String) async -> PresenceProof? {
        requests.append(reason)
        return approves ? PresenceProof(verifiedAt: .now) : nil
    }
}

@MainActor final class MobilePasswordsTests: XCTestCase {
    private let site = URL(string: "https://example.com/login")!

    private func makePasswords(_ presence: ApprovingPresence = ApprovingPresence(), directory: URL? = nil) async throws -> OrivPasswords {
        addTeardownBlock { @MainActor in
            PasswordForms.isEnabled = false
            PasswordForms.handler = nil
        }
        var config = OrivPasswords.Configuration.testing(presence: presence)
        config.directory = directory
        let passwords = OrivPasswords(config)
        passwords.isEnabled = true
        try await eventually("vault opens") { passwords.isReady }
        return passwords
    }

    private func save(_ passwords: OrivPasswords, _ username: String, _ password: String) throws {
        let tab = UUID()
        passwords.submitted(PasswordFormSubmission(kind: .login, username: username, password: password,
                                                   origin: URL(string: "https://example.com")!), tabID: tab)
        passwords.accept(try XCTUnwrap(passwords.prompt(for: tab)))
    }

    /// A tab showing a login form on example.com, with Oriv Passwords' form script.
    private func loginTab(_ html: String, isPrivate: Bool = false) async throws -> (BrowserSession, BrowserTab, () -> Void) {
        let session = BrowserSession(dataStore: .nonPersistent(), adBlocker: AdBlocker(defaults: nil), settings: BrowserSettings(defaults: nil))
        let tab = session.addTab(isPrivate: isPrivate, load: false)
        let detach = try mountWebFixture(tab)
        try await waitForWebFixture(tab, at: site) { tab.webView.loadHTMLString(html, baseURL: site) }
        return (session, tab, { detach(); session.shutdown() })
    }

    private func page(_ tab: BrowserTab, _ script: String) async throws -> Any? {
        try await tab.webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
    }

    private static let login = """
    <title>Sign in</title><form onsubmit="return false">
    <input type="email" autocomplete="username"><input type="password" autocomplete="current-password">
    <button>Sign in</button></form><input id="search" type="search">
    """

    private static let signup = """
    <title>Sign up</title><form onsubmit="return false">
    <input type="email" autocomplete="username" value="new@example.com">
    <input type="password" autocomplete="new-password"><input type="password" autocomplete="new-password">
    <button>Create</button></form>
    """

    /// The backup is as closed as the vault while the iPhone hasn't been unlocked yet.
    func testABackupHasTheProtectionOfItsOriginal() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = DirectoryVaultStorage(directory: root.appendingPathComponent("Items"))
        try storage.save(SealedItem.seal(VaultItem(title: "Item"), with: .generate()))
        let made = try XCTUnwrap(VaultBackup.begin(storage, backups: root.appendingPathComponent("Backups"))).finish()
        let name = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: storage.directory.path).first)
        let original = try FileManager.default.attributesOfItem(atPath: storage.directory.appendingPathComponent(name).path)
        let copy = try FileManager.default.attributesOfItem(atPath: made.appendingPathComponent(name).path)
        XCTAssertEqual(copy[.protectionKey] as? FileProtectionType, original[.protectionKey] as? FileProtectionType)
        XCTAssertEqual(copy[.posixPermissions] as? Int, original[.posixPermissions] as? Int)
        #if !targetEnvironment(simulator)
        XCTAssertEqual(copy[.protectionKey] as? FileProtectionType, .completeUntilFirstUserAuthentication)
        #endif
        print("VAULT_BACKUP protection=\(String(describing: copy[.protectionKey]))")
    }

    // MARK: Strip

    func testStripOffersSavedLoginsFillsAfterApprovalAndStaysAwayAfterwards() async throws {
        let presence = ApprovingPresence()
        let passwords = try await makePasswords(presence)
        try save(passwords, "me@example.com", "s3cret-pw")
        let assistant = MobilePasswordAssistant(passwords: passwords)
        assistant.install()
        let (_, tab, close) = try await loginTab(Self.login)
        defer { close() }

        _ = try await page(tab, "document.querySelector('input[type=password]').focus()")
        try await eventually("strip shows", scaleForWebKit: true) { assistant.isShowing(in: tab) }
        guard case .login(let entry) = try XCTUnwrap(assistant.items.first) else { return XCTFail("expected a saved login") }
        XCTAssertEqual(entry.username, "me@example.com")
        XCTAssertFalse(assistant.isShowing(in: nil))

        assistant.choose(.login(entry))
        XCTAssertFalse(assistant.isShowing(in: tab), "the strip closes as soon as a login is picked")
        try await eventually("filled", scaleForWebKit: true) { assistant.fills == 1 }
        XCTAssertEqual(presence.requests, ["fill your password for example.com"])
        let values = try await page(tab, "return [...document.querySelectorAll('form input')].map(i => i.value).join('|')") as? String
        XCTAssertEqual(values, "me@example.com|s3cret-pw")

        // Moving to the username field right after a fill doesn't bring the strip back.
        _ = try await page(tab, "document.querySelector('input[type=email]').focus()")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(assistant.isShowing(in: tab))
    }

    func testTypingOrDismissingHidesTheStripUntilAnotherFieldIsFocused() async throws {
        let passwords = try await makePasswords()
        try save(passwords, "me@example.com", "pw")
        let assistant = MobilePasswordAssistant(passwords: passwords)
        assistant.install()
        let (_, tab, close) = try await loginTab(Self.login)
        defer { close() }

        _ = try await page(tab, "document.querySelector('input[type=email]').focus()")
        try await eventually("strip shows", scaleForWebKit: true) { assistant.isShowing(in: tab) }
        assistant.dismiss()
        XCTAssertFalse(assistant.isShowing(in: tab))

        _ = try await page(tab, "document.querySelector('input[type=password]').focus()")
        try await eventually("strip returns for another field", scaleForWebKit: true) { assistant.isShowing(in: tab) }

        // Only trusted typing counts, so check the handler directly.
        assistant.passwordFormsDidType(tab.passwordForms, in: tab)
        XCTAssertFalse(assistant.isShowing(in: tab))

        _ = try await page(tab, "document.querySelector('#search').focus()")
        try await eventually("focus leaves the form", scaleForWebKit: true) { tab.passwordForms.focus == nil }
        XCTAssertFalse(assistant.isShowing(in: tab))
    }

    func testAFieldFocusedWhileTheVaultOpensIsOfferedItsLogins() async throws {
        let passwords = try await makePasswords()
        try save(passwords, "me@example.com", "pw")
        let assistant = MobilePasswordAssistant(passwords: passwords)
        assistant.install()
        let (_, tab, close) = try await loginTab(Self.login)
        defer { close() }
        _ = try await page(tab, "document.querySelector('input[type=email]').focus()")
        try await eventually("strip shows", scaleForWebKit: true) { assistant.isShowing(in: tab) }
        let field = try XCTUnwrap(tab.passwordForms.focus)
        for types in [false, true] {
            assistant.passwordForms(tab.passwordForms, in: tab, didFocus: nil)
            passwords.isEnabled = false
            passwords.isEnabled = true
            XCTAssertFalse(passwords.isReady)
            assistant.passwordForms(tab.passwordForms, in: tab, didFocus: field)
            XCTAssertFalse(assistant.isShowing(in: tab))
            if types { assistant.passwordFormsDidType(tab.passwordForms, in: tab) }
            try await eventually("opened") { passwords.isReady }
            if types {
                try await Task.sleep(for: .milliseconds(200))
                XCTAssertFalse(assistant.isShowing(in: tab), "Typing needs no suggestions")
            } else { try await eventually("strip shows") { assistant.isShowing(in: tab) } }
        }
    }

    func testStrongPasswordFillsEveryNewFieldAndIsSavedButNeverInPrivateTabs() async throws {
        let passwords = try await makePasswords()
        let assistant = MobilePasswordAssistant(passwords: passwords)
        assistant.install()
        let (_, tab, close) = try await loginTab(Self.signup)
        defer { close() }

        _ = try await page(tab, "document.querySelector('input[type=password]').focus()")
        try await eventually("strong password offered", scaleForWebKit: true) { assistant.isShowing(in: tab) }
        guard case .strongPassword(let password) = try XCTUnwrap(assistant.items.first) else { return XCTFail("expected a strong password") }
        assistant.choose(.strongPassword(password))
        try await eventually("filled", scaleForWebKit: true) { assistant.fills == 1 }
        let values = try await page(tab, "return [...document.querySelectorAll('input[type=password]')].map(i => i.value)") as? [String]
        XCTAssertEqual(values, [password, password])
        XCTAssertEqual(passwords.vault.entries.map(\.username), ["new@example.com"], "used strong passwords are saved at once")
        XCTAssertNil(passwords.prompt(for: tab.id))

        let (_, privateTab, closePrivate) = try await loginTab(Self.signup, isPrivate: true)
        defer { closePrivate() }
        _ = try await page(privateTab, "document.querySelector('input[type=password]').focus()")
        try await eventually("focus reported", scaleForWebKit: true) { privateTab.passwordForms.focus?.kind == .newPassword }
        XCTAssertFalse(assistant.isShowing(in: privateTab))
    }

    func testStrongPasswordFailureOffersRetryInTheFilledTab() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let passwords = try await makePasswords(directory: root)
        defer { passwords.isEnabled = false }
        let assistant = MobilePasswordAssistant(passwords: passwords)
        assistant.install()
        let (_, tab, close) = try await loginTab(Self.signup)
        defer { close() }
        let items = root.appendingPathComponent("Items")
        try FileManager.default.removeItem(at: items)
        try Data().write(to: items)

        _ = try await page(tab, "document.querySelector('input[type=password]').focus()")
        try await eventually("strong password offered", scaleForWebKit: true) { assistant.isShowing(in: tab) }
        assistant.choose(try XCTUnwrap(assistant.items.first))
        try await eventually("filled", scaleForWebKit: true) { assistant.fills == 1 }
        let prompt = try XCTUnwrap(passwords.prompt(for: tab.id))
        XCTAssertTrue(prompt.saveFailed)
        XCTAssertEqual(prompt.submission.username, "new@example.com")
        try FileManager.default.removeItem(at: items)
        XCTAssertTrue(passwords.accept(prompt))
        XCTAssertNil(passwords.prompt(for: tab.id))
        XCTAssertEqual(passwords.vault.entries.count, 1)
    }

    func testPickerFillsTheFieldThePersonLeft() async throws {
        let passwords = try await makePasswords()
        try save(passwords, "me@example.com", "s3cret-pw")
        let assistant = MobilePasswordAssistant(passwords: passwords)
        assistant.install()
        let (session, tab, close) = try await loginTab(Self.login)
        defer { close() }

        _ = try await page(tab, "document.querySelector('input[type=password]').focus()")
        try await eventually("strip shows", scaleForWebKit: true) { assistant.isShowing(in: tab) }
        assistant.openPicker()
        let picker = try XCTUnwrap(assistant.picker)
        XCTAssertEqual(picker.host, "example.com")
        XCTAssertFalse(assistant.isShowing(in: tab))

        // Opening the sheet takes focus away from the page.
        _ = try await page(tab, "document.activeElement.blur()")
        try await eventually("focus leaves", scaleForWebKit: true) { tab.passwordForms.focus == nil }
        let blurred = await tab.passwordForms.fill(username: "x", password: "y", origin: picker.origin)
        XCTAssertNil(blurred, "an ordinary fill needs a focused field")

        let entry = try XCTUnwrap(assistant.pickerEntries(picker).first)
        let filled = await assistant.fill(entry, from: picker, in: session.tabs)
        XCTAssertTrue(filled)
        let values = try await page(tab, "return [...document.querySelectorAll('form input')].map(i => i.value).join('|')") as? String
        XCTAssertEqual(values, "me@example.com|s3cret-pw")

        // A QR code is read only from the page the list was opened for.
        XCTAssertTrue(picker.page?() === tab.webView)
        _ = try await page(tab, "history.replaceState(null, '', '#another-account')")
        try await eventually("the page has changed", scaleForWebKit: true) { picker.page?() == nil }
    }

    // MARK: Screens

    /// Two apps, or one app twice, can send passwords before the first review is closed.
    func testSecondIncomingExchangeOpensAfterTheFirstCloses() async throws {
        // The app's own window shows what reaches the shared one, so this test uses its own.
        let exchange = PasswordsExchange()
        exchange.importer = { _ in
            VaultImportFile(format: .credentialExchange, records: [VaultImportRecord(title: "Example")],
                            withoutPassword: 0, verificationCodes: 0, unsupported: 0, sourceName: "Example")
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where: \.isKeyWindow), window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: Color.clear.modifier(MobilePasswordsExchangeSheet(exchange: exchange))
            .environment(\.scenePhase, .active))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible()
        }
        for _ in 0..<2 {
            let activity = NSUserActivity(activityType: ASCredentialExchangeActivity)
            activity.userInfo = [ASCredentialImportToken: UUID()]
            exchange.receive(activity)
        }
        try await eventually("the first opens", timeout: 15) { host.presentedViewController?.isBeingPresented == false }
        XCTAssertTrue(exchange.hasPending, "the second waits behind the first")
        let first = try XCTUnwrap(host.presentedViewController)
        // What a swipe down does.
        let presentation = first.presentationController
        first.dismiss(animated: false) { if let presentation { presentation.delegate?.presentationControllerDidDismiss?(presentation) } }
        try await eventually("the second opens", timeout: 15) {
            !exchange.hasPending && host.presentedViewController != nil && host.presentedViewController !== first
        }
    }

    @MainActor @Observable final class Phase { var value = ScenePhase.background }
    private struct ExchangeHost: View {
        let phase: Phase, exchange: PasswordsExchange, passwords: OrivPasswords
        var body: some View {
            Color.clear.modifier(MobilePasswordsExchangeSheet(exchange: exchange, passwords: passwords))
                .environment(\.scenePhase, phase.value)
        }
    }
    /// iCloud that answers the first question only when the test says so.
    @MainActor private final class SlowCloud: VaultCloudTransport {
        var isHeld = true
        private var key: VaultKey?, recovery: WrappedVaultKey?
        func accountIdentifier() async throws -> String {
            while isHeld { try await Task.sleep(for: .milliseconds(20)) }
            return "account"
        }
        func fetchChanges(since token: Data?) async throws -> VaultCloudChanges { VaultCloudChanges(changed: [], deleted: [], token: Data()) }
        func push(_ items: [VaultCloudItem]) async throws -> [UUID: VaultPushOutcome] { [:] }
        func delete(_ ids: [UUID]) async throws {}
        func fetchKey() async throws -> VaultKey? { key }
        func saveKeyIfAbsent(_ key: VaultKey) async throws -> VaultKey { self.key = self.key ?? key; return self.key ?? key }
        func fetchRecovery() async throws -> WrappedVaultKey? { recovery }
        func saveRecoveryIfAbsent(_ wrapped: WrappedVaultKey) async throws -> WrappedVaultKey { recovery = recovery ?? wrapped; return recovery ?? wrapped }
        func replaceRecovery(_ old: WrappedVaultKey, with wrapped: WrappedVaultKey) async throws -> WrappedVaultKey { recovery = wrapped; return wrapped }
    }

    /// An export can launch Oriv, long before Passwords has opened.
    func testAnExportWaitsForPasswordsToStartAndForOrivToBeInFront() async throws {
        addTeardownBlock { @MainActor in PasswordForms.isEnabled = false; PasswordForms.handler = nil }
        let presence = ApprovingPresence(), cloud = SlowCloud(), phase = Phase(), exchange = PasswordsExchange()
        let passwords = OrivPasswords(.testing(cloud: cloud, presence: presence))
        defer { passwords.isEnabled = false }
        var asked = 0
        exchange.importer = { _ in
            asked += 1
            return VaultImportFile(format: .credentialExchange, records: [VaultImportRecord(title: "Example", username: "ann", password: "first")],
                                   withoutPassword: 0, verificationCodes: 0, unsupported: 0, sourceName: "Example")
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where: \.isKeyWindow), window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: ExchangeHost(phase: phase, exchange: exchange, passwords: passwords))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        func send() {
            let activity = NSUserActivity(activityType: ASCredentialExchangeActivity)
            activity.userInfo = [ASCredentialImportToken: UUID()]
            exchange.receive(activity)
        }
        passwords.isEnabled = true
        XCTAssertEqual(passwords.status, .starting)
        send()
        phase.value = .active
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertNil(host.presentedViewController, "Passwords is still starting")
        phase.value = .inactive
        cloud.isHeld = false
        try await eventually("Passwords opens", timeout: 15) { passwords.isReady }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertNil(host.presentedViewController, "Oriv isn't in front")
        XCTAssertEqual(asked, 0)
        phase.value = .active
        try await eventually("the review opens", timeout: 15) { host.presentedViewController != nil && asked == 1 && passwords.isWindowUnlocked }
        XCTAssertEqual(presence.requests.count, 1)
        let sheet = try XCTUnwrap(host.presentedViewController), presentation = sheet.presentationController
        sheet.dismiss(animated: false) { if let presentation { presentation.delegate?.presentationControllerDidDismiss?(presentation) } }
        try await eventually("the review closes", timeout: 15) { host.presentedViewController == nil }

        // With Passwords off, the person still hears why nothing arrived, and nothing is read.
        passwords.isEnabled = false
        send()
        try await eventually("the explanation opens", timeout: 15) { host.presentedViewController != nil && !exchange.hasPending }
        XCTAssertEqual(asked, 1)
    }

    func testRecoveryKeyLinesNeverSplitAGroup() {
        let key = "ABCD-EFGH-JKLM-NPQR-STUV-WXYZ-2345"
        XCTAssertEqual(MobileRecoveryKeyView.lines(key, groupsPerLine: 4), "ABCD-EFGH-JKLM-NPQR\nSTUV-WXYZ-2345")
        XCTAssertEqual(MobileRecoveryKeyView.lines(key, groupsPerLine: 2), "ABCD-EFGH\nJKLM-NPQR\nSTUV-WXYZ\n2345")
    }

    func testListSectionsAreAlphabeticalWithOthersLast() async throws {
        let passwords = try await makePasswords()
        let unlocked = await passwords.unlockWindow()
        XCTAssertTrue(unlocked)
        for title in ["zebra", "Apple", "émigré", "42 Club", "apricot"] {
            XCTAssertNotNil(passwords.add(VaultEdit(title: title, sites: [], username: "", password: "pw", notes: ""), kind: .login))
        }
        let sorted = passwords.vault.entries.sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
        let sections = MobilePasswordsView.sections(sorted)
        XCTAssertEqual(sections.map(\.letter), ["A", "E", "Z", "#"])
        XCTAssertEqual(sections.first?.entries.map(\.title), ["Apple", "apricot"])
    }

    func testSharedMessagesNameThisIPhone() {
        XCTAssertEqual(PasswordDevice.this, "this iPhone")
        XCTAssertTrue(OrivPasswords.message(for: VaultSyncError.noAccount).contains("Settings"))
        XCTAssertFalse(OrivPasswords.message(for: VaultSyncError.noAccount).contains("System Settings"))
        XCTAssertTrue(OrivPasswords.message(for: VaultSyncError.accountChanged).contains("this iPhone"))
        XCTAssertFalse(PasswordDevice.presence.contains("Mac"))
    }
}
