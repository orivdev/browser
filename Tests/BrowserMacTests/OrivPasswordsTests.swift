import AppKit
import BrowserEngine
import OrivVault
import WebKit
import XCTest
@testable import PersonalBrowser

@MainActor private final class ApprovingPresence: PasswordPresence {
    var approves = true
    private(set) var requests: [String] = []
    func verify(reason: String) async -> PresenceProof? {
        requests.append(reason)
        return approves ? PresenceProof(verifiedAt: .now) : nil
    }
}

/// Approves with the vault's own, shifted clock.
@MainActor private struct ShiftedPresence: PasswordPresence {
    let start: Date, edge: Date
    func verify(reason: String) async -> PresenceProof? {
        PresenceProof(verifiedAt: edge.addingTimeInterval(Date.now.timeIntervalSince(start)))
    }
}

@MainActor private final class RecordingForms: PasswordFormsHandler {
    var focus: PasswordFormFocus?
    var submissions: [PasswordFormSubmission] = []
    var keys: [PasswordFormKey] = []
    func passwordForms(_ forms: PasswordForms, in tab: BrowserTab, didFocus focus: PasswordFormFocus?) { self.focus = focus }
    func passwordForms(_ forms: PasswordForms, in tab: BrowserTab, didSubmit submission: PasswordFormSubmission) { submissions.append(submission) }
    func passwordForms(_ forms: PasswordForms, in tab: BrowserTab, didPress key: PasswordFormKey) { keys.append(key) }
    func passwordFormsDidType(_ forms: PasswordForms, in tab: BrowserTab) {}
}

private final class LeakRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var prefixes: [String] = []
    func append(_ prefix: String) { lock.withLock { prefixes.append(prefix) } }
    var all: [String] { lock.withLock { prefixes } }
}

@MainActor final class OrivPasswordsTests: BackgroundUITestCase {
    private let site = URL(string: "https://github.com")!
    private let fixture = "http://127.0.0.1:8768"

    private func makePasswords(presence: ApprovingPresence = ApprovingPresence()) async throws -> OrivPasswords {
        restoreFormsAfterTest()
        let passwords = OrivPasswords(.testing(presence: presence))
        passwords.isEnabled = true
        try await eventually("vault opens") { passwords.isReady }
        return passwords
    }

    /// Oriv Passwords switches the app-wide form script on; later tests must start with it off.
    private func restoreFormsAfterTest() {
        addTeardownBlock { @MainActor in
            PasswordForms.isEnabled = false
            PasswordForms.handler = nil
        }
    }

    private func login(_ username: String, _ password: String, kind: PasswordFormSubmission.Kind = .login,
                       origin: URL? = nil) -> PasswordFormSubmission {
        PasswordFormSubmission(kind: kind, username: username, password: password, origin: origin ?? site)
    }

    // MARK: Model

    func testOffByDefaultAndTurningOffLocksTheVault() async throws {
        restoreFormsAfterTest()
        let passwords = OrivPasswords(.testing(presence: ApprovingPresence()))
        XCTAssertFalse(passwords.isEnabled)
        XCTAssertEqual(passwords.status, .off)
        XCTAssertFalse(PasswordForms.isEnabled)
        passwords.isEnabled = true
        XCTAssertTrue(PasswordForms.isEnabled)
        try await eventually("vault opens") { passwords.isReady }
        XCTAssertEqual(passwords.syncStatus, .thisDeviceOnly)
        passwords.isEnabled = false
        XCTAssertEqual(passwords.status, .off)
        XCTAssertTrue(passwords.vault.isLocked)
        XCTAssertFalse(PasswordForms.isEnabled)
    }

    func testSavePromptSavesUpdatesAndStaysQuietForKnownLogins() async throws {
        let passwords = try await makePasswords()
        let tab = UUID()
        passwords.submitted(login("octo", "first"), tabID: tab)
        let prompt = try XCTUnwrap(passwords.prompt(for: tab))
        XCTAssertFalse(prompt.isUpdate)
        XCTAssertEqual(prompt.site, "github.com")
        XCTAssertFalse(String(describing: prompt).contains("first"), "prompts never print the password")
        passwords.accept(prompt)
        XCTAssertNil(passwords.prompt(for: tab))
        XCTAssertEqual(passwords.vault.entries.map(\.username), ["octo"])

        passwords.submitted(login("octo", "first"), tabID: tab)
        XCTAssertNil(passwords.prompt(for: tab), "already saved")

        passwords.submitted(login("octo", "second", kind: .change), tabID: tab)
        let update = try XCTUnwrap(passwords.prompt(for: tab))
        XCTAssertTrue(update.isUpdate)
        passwords.dismiss(update)
        XCTAssertNil(passwords.prompt(for: tab))
        passwords.submitted(login("octo", "second", kind: .change), tabID: tab)
        passwords.accept(try XCTUnwrap(passwords.prompt(for: tab)))
        XCTAssertEqual(passwords.vault.entries.count, 1)
        let entry = try XCTUnwrap(passwords.vault.entries.first)
        let credential = await passwords.credential(entry, for: site)
        XCTAssertEqual(credential?.password, "second")
    }

    func testNeverForThisWebsiteStopsPromptsUntilAllowed() async throws {
        let passwords = try await makePasswords()
        let tab = UUID()
        passwords.submitted(login("octo", "first"), tabID: tab)
        passwords.neverSave(for: try XCTUnwrap(passwords.prompt(for: tab)))
        XCTAssertEqual(passwords.neverSave, ["https://github.com"])
        passwords.submitted(login("octo", "first"), tabID: tab)
        XCTAssertNil(passwords.prompt(for: tab))
        passwords.allowSaving("https://github.com")
        passwords.submitted(login("octo", "first"), tabID: tab)
        XCTAssertNotNil(passwords.prompt(for: tab))
    }

    func testTwoStepSignInRemembersTheUsernameForTheSameSiteAndTab() async throws {
        let passwords = try await makePasswords()
        let tab = UUID()
        passwords.submitted(login("octo", "", kind: .username), tabID: tab)
        XCTAssertNil(passwords.prompt(for: tab))
        passwords.submitted(login("", "first"), tabID: UUID())
        XCTAssertEqual(passwords.prompts.values.first?.submission.username, "", "another tab doesn't get the username")
        passwords.submitted(login("", "first"), tabID: tab)
        XCTAssertEqual(passwords.prompt(for: tab)?.submission.username, "octo")

        let other = UUID()
        passwords.submitted(login("octo", "", kind: .username), tabID: other)
        passwords.submitted(login("", "pw", origin: URL(string: "https://gitlab.com")!), tabID: other)
        XCTAssertEqual(passwords.prompt(for: other)?.submission.username, "", "another site doesn't get the username")
    }

    func testFillingNeedsPresenceAndTheLoginsSite() async throws {
        let presence = ApprovingPresence()
        let passwords = try await makePasswords(presence: presence)
        passwords.submitted(login("octo", "first"), tabID: UUID())
        passwords.accept(try XCTUnwrap(passwords.prompts.values.first))
        let entry = try XCTUnwrap(passwords.entries(for: site).first)
        XCTAssertEqual(passwords.entries(for: URL(string: "https://gitlab.com")!), [])

        presence.approves = false
        let refused = await passwords.credential(entry, for: site)
        XCTAssertNil(refused)
        XCTAssertEqual(presence.requests, ["fill your password for github.com"])
        presence.approves = true
        let other = await passwords.credential(entry, for: URL(string: "https://gitlab.com")!)
        XCTAssertNil(other, "never released to another site")
        let filled = await passwords.credential(entry, for: site)
        XCTAssertEqual(filled?.username, "octo")
        XCTAssertEqual(presence.requests.count, 2, "a check from the last minute is reused")
    }

    func testStrongPasswordsAreSavedWhenUsedAndLearnTheUsernameOnSubmit() async throws {
        let passwords = try await makePasswords()
        passwords.saveGenerated("kodbyp-3exhuc-Fazhoq", username: "", origin: site)
        XCTAssertEqual(passwords.vault.entries.count, 1)
        let tab = UUID()
        passwords.submitted(login("new-user", "kodbyp-3exhuc-Fazhoq", kind: .signup), tabID: tab)
        XCTAssertNil(passwords.prompt(for: tab), "no prompt for a password Oriv already saved")
        XCTAssertEqual(passwords.vault.entries.first?.username, "new-user")
    }

    func testLeakCheckIsOptInSendsOnlyHashPrefixesAndForgetsResultsWhenOff() async throws {
        restoreFormsAfterTest()
        let requests = LeakRequests()
        let passwords = OrivPasswords(.testing(presence: ApprovingPresence(), leakRange: { prefix in
            requests.append(prefix)
            // SHA-1 of "password" is 5BAA61E4C9B93F3F0682250B6CF8331B7EE68FD8.
            return prefix == "5BAA6" ? "1E4C9B93F3F0682250B6CF8331B7EE68FD8:12\r\nFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF:0\r\n" : ""
        }))
        passwords.isEnabled = true
        try await eventually("vault opens") { passwords.isReady }
        let unlocked = await passwords.unlockWindow()
        XCTAssertTrue(unlocked)
        let leaked = try XCTUnwrap(passwords.add(VaultEdit(sites: ["a.example"], password: "password"), kind: .login))
        passwords.add(VaultEdit(sites: ["b.example"], password: "kodbyp-3exhuc-Fazhoq"), kind: .login)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(requests.all, [], "nothing is sent until the person turns the check on")
        XCTAssertEqual(passwords.securityIssues[leaked.id], VaultSecurityIssue(isWeak: true))

        passwords.leakCheckEnabled = true
        try await eventually("leak check finishes") { if case .checked = passwords.leakCheck { true } else { false } }
        XCTAssertEqual(requests.all.count, 2)
        XCTAssertTrue(requests.all.allSatisfy { $0.count == 5 && $0.allSatisfy(\.isHexDigit) })
        XCTAssertEqual(passwords.securityIssues[leaked.id]?.isLeaked, true)

        XCTAssertTrue(passwords.setHidesSecurityWarnings(true, for: leaked))
        XCTAssertNil(passwords.securityIssues[leaked.id])
        XCTAssertTrue(passwords.setHidesSecurityWarnings(false, for: leaked))

        passwords.leakCheckEnabled = false
        XCTAssertEqual(passwords.securityIssues[leaked.id]?.isLeaked, false)
        XCTAssertEqual(passwords.leakCheck, .idle)
        passwords.lockWindow()
        XCTAssertEqual(passwords.securityIssues, [:], "warnings show only in the unlocked window")
    }

    func testLeakCheckBatchesUniquePrefixesAndStaysOffAfterDisabling() async throws {
        actor StandIn {
            var requests: [String] = []
            var active = 0
            var peak = 0
            func lookup(_ prefix: String) async throws -> String {
                requests.append(prefix)
                active += 1
                peak = max(peak, active)
                defer { active -= 1 }
                try await Task.sleep(for: .milliseconds(30))
                return ""
            }
        }
        restoreFormsAfterTest()
        let service = StandIn()
        let passwords = OrivPasswords(.testing(presence: ApprovingPresence(), leakRange: { try await service.lookup($0) }))
        passwords.isEnabled = true
        try await eventually("vault opens") { passwords.isReady }
        _ = await passwords.unlockWindow()
        for index in 0..<16 {
            passwords.add(VaultEdit(sites: ["site\(index).example"], password: "sample-\(index % 8)"), kind: .login)
        }
        let expected = passwords.vault.leakCheckPrefixes()
        XCTAssertGreaterThan(expected.count, 6)
        let before = await service.requests
        XCTAssertTrue(before.isEmpty)
        passwords.leakCheckEnabled = true
        try await eventually("all batches finish") { if case .checked = passwords.leakCheck { true } else { false } }
        let peak = await service.peak
        XCTAssertLessThanOrEqual(peak, 6)
        let sent = await service.requests
        XCTAssertEqual(sent.sorted(), expected.sorted())
        XCTAssertTrue(sent.allSatisfy { $0.count == 5 && $0.allSatisfy(\.isHexDigit) })
        passwords.checkForLeaks()
        XCTAssertTrue(passwords.vault.leakCheckPrefixes().isEmpty)
        passwords.leakCheckEnabled = false
        passwords.add(VaultEdit(sites: ["another.example"], password: "sample-other"), kind: .login)
        passwords.checkForLeaks()
        try await Task.sleep(for: .milliseconds(100))
        let after = await service.requests
        XCTAssertEqual(after, sent)
        XCTAssertEqual(passwords.leakCheck, .idle)
    }

    func testDeleteNowNeedsTheUnlockedWindowAndOnlyTakesDeletedItems() async throws {
        let passwords = try await makePasswords()
        let unlocked = await passwords.unlockWindow()
        XCTAssertTrue(unlocked)
        let entry = try XCTUnwrap(passwords.add(VaultEdit(sites: ["a.example"], password: "pw"), kind: .login))
        let other = try XCTUnwrap(passwords.add(VaultEdit(sites: ["b.example"], password: "pw"), kind: .login))
        XCTAssertTrue(passwords.deletePermanently(entry))
        XCTAssertNotNil(passwords.vault.entry(entry.id), "an item not in Recently Deleted stays")
        XCTAssertTrue(passwords.moveToRecentlyDeleted(entry))
        XCTAssertTrue(passwords.moveToRecentlyDeleted(other))
        passwords.lockWindow()
        XCTAssertFalse(passwords.deletePermanently(entry))
        XCTAssertFalse(passwords.emptyRecentlyDeleted())
        let again = await passwords.unlockWindow()
        XCTAssertTrue(again)
        XCTAssertTrue(passwords.deletePermanently(entry))
        XCTAssertNil(passwords.vault.entry(entry.id))
        XCTAssertTrue(passwords.emptyRecentlyDeleted())
        XCTAssertEqual(passwords.vault.recentlyDeleted, [])
    }

    func testRecoveryKeyIsShownOnceForANewICloudVault() async throws {
        restoreFormsAfterTest()
        let passwords = OrivPasswords(.testing(cloud: MemoryCloud(), presence: ApprovingPresence()))
        passwords.isEnabled = true
        try await eventually("vault opens") { passwords.isReady }
        let key = try XCTUnwrap(passwords.newRecoveryKey)
        XCTAssertNotNil(RecoveryKey(key.displayString))
        try await eventually("first sync") { if case .synced = passwords.syncStatus { true } else { false } }
    }

    // MARK: Pages

    private func mount(_ webView: WKWebView) -> NSWindow {
        let window = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                                             styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = webView
        BackgroundUIMode.show(window, key: true)
        return window
    }

    private func open(_ path: String, title: String, isPrivate: Bool = false) async throws -> (BrowserController, BrowserTab, NSWindow, RecordingForms) {
        try XCTSkipUnless(BackgroundUIMode.isEnabled, "Passwords tests run off-screen only")
        restoreFormsAfterTest()
        PasswordForms.isEnabled = true
        let recorder = RecordingForms()
        PasswordForms.handler = recorder
        let controller = BrowserController(testing: true)
        let tab = controller.session.addTab(isPrivate: isPrivate, load: false)
        let window = mount(tab.webView)
        tab.navigate(to: try XCTUnwrap(URL(string: fixture + path)))
        try await waitForFixtureCondition("\(path) fixture", timeout: 15) { tab.title == title && !tab.isLoading }
        XCTAssertTrue(window.makeFirstResponder(tab.webView))
        return (controller, tab, window, recorder)
    }

    private func page(_ tab: BrowserTab, _ script: String) async throws -> Any? {
        try await tab.webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
    }

    func testLoginFormsReportFocusFillAfterApprovalAndCaptureTheSentLogin() async throws {
        let (controller, tab, window, recorder) = try await open("/login", title: "AutoFill check")
        defer { tab.close(); window.close(); controller.shutdown() }
        _ = try await page(tab, "document.querySelector('input[type=password]').focus()")
        try await eventually("password focus", scaleForWebKit: true) { recorder.focus?.kind == .password }
        let focus = try XCTUnwrap(recorder.focus)
        XCTAssertEqual(focus.origin.absoluteString, fixture)
        XCTAssertTrue(focus.isMainFrame)
        let rect = try XCTUnwrap(focus.rect)
        XCTAssertGreaterThan(rect.width, 20)
        XCTAssertNotNil(OrivPasswordsTests.viewRect(rect, tab.webView))

        let wrongOrigin = await tab.passwordForms.fill(username: "demo", password: "pw", origin: URL(string: "https://example.com")!)
        XCTAssertNil(wrongOrigin, "the script refuses a frame on another origin")
        let filled = await tab.passwordForms.fill(username: "demo", password: "s3cret-pw", origin: focus.origin)
        XCTAssertEqual(filled, .password)
        let values = try await page(tab, "return [...document.querySelectorAll('input')].map(i => i.value).join('|')") as? String
        XCTAssertEqual(values, "demo|s3cret-pw")

        _ = try await page(tab, "document.querySelector('form').requestSubmit(); document.querySelector('input[type=password]').type = 'text'")
        try await Task.sleep(for: .milliseconds(1500))
        XCTAssertEqual(recorder.submissions, [], "still asking for the password, even with it shown as text")
        _ = try await page(tab, "document.querySelector('form').remove()")
        try await eventually("submission", scaleForWebKit: true) { !recorder.submissions.isEmpty }
        XCTAssertEqual(recorder.submissions.map(\.kind), [.login])
        XCTAssertEqual(recorder.submissions.first?.username, "demo")
        XCTAssertEqual(recorder.submissions.first?.password, "s3cret-pw")
        XCTAssertEqual(recorder.submissions.first?.origin.absoluteString, fixture)
    }

    func testPageScriptsCantReachTheFormScript() async throws {
        let (controller, tab, window, _) = try await open("/login", title: "AutoFill check")
        defer { tab.close(); window.close(); controller.shutdown() }
        let visible = try await page(tab, "return typeof window.__orivPasswordForms + ',' + typeof window.webkit?.messageHandlers?.passwordFormSubmit") as? String
        XCTAssertEqual(visible, "undefined,undefined")
    }

    func testPrivateTabsFillButNeverReportWhatWasSent() async throws {
        let (controller, tab, window, recorder) = try await open("/login", title: "AutoFill check", isPrivate: true)
        defer { tab.close(); window.close(); controller.shutdown() }
        _ = try await page(tab, "document.querySelector('input[type=password]').focus()")
        try await eventually("password focus", scaleForWebKit: true) { recorder.focus?.kind == .password }
        let filled = await tab.passwordForms.fill(username: "demo", password: "pw", origin: try XCTUnwrap(recorder.focus?.origin))
        XCTAssertEqual(filled, .password)
        _ = try await page(tab, "document.querySelector('form').requestSubmit()")
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(recorder.submissions, [])
    }

    func testSignUpFormsTakeAStrongPasswordInEveryNewPasswordField() async throws {
        let (controller, tab, window, recorder) = try await open("/signup", title: "Sign up")
        defer { tab.close(); window.close(); controller.shutdown() }
        _ = try await page(tab, "document.querySelector('[name=username]').value = 'new-user'; document.querySelector('input[type=password]').focus()")
        try await eventually("new password focus", scaleForWebKit: true) { recorder.focus?.kind == .newPassword }
        let username = await tab.passwordForms.fillNewPassword("kodbyp-3exhuc-Fazhoq", origin: try XCTUnwrap(recorder.focus?.origin))
        XCTAssertEqual(username, "new-user")
        let value = try await page(tab, "return document.querySelector('input[type=password]').value") as? String
        XCTAssertEqual(value, "kodbyp-3exhuc-Fazhoq")
        _ = try await page(tab, "document.querySelector('form').requestSubmit(); document.querySelector('form').remove()")
        try await eventually("submission", scaleForWebKit: true) { !recorder.submissions.isEmpty }
        XCTAssertEqual(recorder.submissions.first?.kind, .signup)
        XCTAssertEqual(recorder.submissions.first?.username, "new-user")
    }

    func testASignInThatIsAskedForAgainIsNeverOfferedForSaving() async throws {
        let (controller, tab, window, recorder) = try await open("/login", title: "AutoFill check")
        defer { tab.close(); window.close(); controller.shutdown() }
        _ = try await page(tab, """
            document.querySelector('[name=username]').value = 'demo';
            document.querySelector('input[type=password]').value = 'mistyped';
            document.querySelector('form').requestSubmit();
            setTimeout(() => { location.href = '/login?failed'; }, 50);
            """)
        try await waitForFixtureCondition("the page asks again", timeout: 15) { tab.url?.query() == "failed" && !tab.isLoading }
        try await Task.sleep(for: .milliseconds(3000))
        // Leaving for a page with no password field doesn't bring the mistyped login back.
        _ = try await page(tab, "document.querySelector('form').remove()")
        try await Task.sleep(for: .milliseconds(1500))
        XCTAssertEqual(recorder.submissions, [])
    }

    func testASignUpThatLeadsToTheSignInPageIsStillOffered() async throws {
        let (controller, tab, window, recorder) = try await open("/signup", title: "Sign up")
        defer { tab.close(); window.close(); controller.shutdown() }
        _ = try await page(tab, """
            document.querySelector('[name=username]').value = 'new-user';
            for (const input of document.querySelectorAll('input[type=password]')) input.value = 'my-own-new-pw';
            document.querySelector('form').requestSubmit();
            setTimeout(() => { location.href = '/login'; }, 50);
            """)
        try await eventually("submission", scaleForWebKit: true) { !recorder.submissions.isEmpty }
        XCTAssertEqual(tab.title, "AutoFill check", "waits until the sign-up form is gone")
        XCTAssertEqual(recorder.submissions.map(\.kind), [.signup])
        XCTAssertEqual(recorder.submissions.first?.password, "my-own-new-pw")
    }

    func testTwoStepSignInsOfferTheSameLoginOnThePasswordPage() async throws {
        let (controller, tab, window, _) = try await open("/login-2step", title: "Sign in · username")
        defer { tab.close(); window.close(); controller.shutdown() }
        let passwords = OrivPasswords(.testing(presence: ApprovingPresence()))
        passwords.isEnabled = true
        try await eventually("vault opens") { passwords.isReady }
        let origin = try XCTUnwrap(URL(string: fixture))
        for name in ["octo", "hubot"] {
            _ = try passwords.vault.add(VaultEdit(sites: [fixture], username: name, password: "pw-\(name)"))
        }
        let assistant = PasswordAssistant(passwords: passwords)
        assistant.install()
        defer { assistant.hide() }
        let picked = try XCTUnwrap(passwords.entries(for: origin).last)
        _ = try await page(tab, "document.querySelector('[name=username]').focus()")
        try await eventually("logins offered", scaleForWebKit: true) { assistant.panel.model.items.count == 2 }
        assistant.panel.model.choose(.login(picked))
        try await waitForFixtureCondition("user name filled", timeout: 10) {
            (try? await self.page(tab, "return document.querySelector('[name=username]').value") as? String) == picked.username
        }
        assistant.panel.model.items = []
        _ = try await page(tab, "document.querySelector('form').requestSubmit()")
        try await waitForFixtureCondition("password step", timeout: 15) { tab.title == "Sign in · password" && !tab.isLoading }
        _ = try await page(tab, "document.querySelector('input[type=password]').focus()")
        try await eventually("password offered at once", scaleForWebKit: true) { assistant.panel.model.items.first == .login(picked) }
        XCTAssertEqual(assistant.panel.model.selected, 0, "Return fills the password of the login picked on the first page")
    }

    func testAFinishedFillHoldsBackTheListButTheUserNameAloneDoesNot() throws {
        let controller = BrowserController(testing: true)
        defer { controller.shutdown() }
        let tab = controller.session.addTab(load: false), other = controller.session.addTab(load: false)
        let entry = UUID()
        let whole = PasswordFillMemory(tab: tab, origin: site, filled: .password, entry: entry)
        XCTAssertTrue(whole.holdsBack(.username, in: tab, on: site))
        XCTAssertTrue(whole.holdsBack(.password, in: tab, on: site))
        XCTAssertFalse(whole.holdsBack(.code, in: tab, on: site))
        XCTAssertNil(whole.continues(.password, in: tab, on: site))
        let half = PasswordFillMemory(tab: tab, origin: site, filled: .username, entry: entry)
        XCTAssertTrue(half.holdsBack(.username, in: tab, on: site))
        XCTAssertFalse(half.holdsBack(.password, in: tab, on: site))
        XCTAssertEqual(half.continues(.password, in: tab, on: site), entry)
        XCTAssertNil(half.continues(.password, in: other, on: site))
        XCTAssertNil(half.continues(.password, in: tab, on: URL(string: "https://gitlab.com")!))
        XCTAssertNil(half.continues(.password, in: tab, on: site, now: .now.addingTimeInterval(61)))
    }

    func testAStrongPasswordForASavedLoginWaitsUntilConfirmed() async throws {
        let passwords = try await makePasswords()
        let entry = try passwords.vault.add(VaultEdit(sites: ["https://github.com"], username: "octo", password: "old-pw"))
        passwords.saveGenerated("kodbyp-3exhuc-Fazhoq", username: "octo", origin: site)
        XCTAssertNotNil(passwords.vault.entry(entry.id)?.pendingPasswordDate)
        XCTAssertFalse(passwords.resolvePending(entry, worked: true), "only the unlocked Passwords window decides")
        let before = await passwords.credential(entry, for: site)
        XCTAssertEqual(before?.password, "old-pw", "the saved password keeps filling until the change is confirmed")
        let tab = UUID()
        passwords.submitted(login("octo", "kodbyp-3exhuc-Fazhoq", kind: .change), tabID: tab)
        passwords.accept(try XCTUnwrap(passwords.prompt(for: tab)))
        XCTAssertNil(passwords.vault.entry(entry.id)?.pendingPasswordDate, "accepting the prompt confirms it")
        let after = await passwords.credential(entry, for: site)
        XCTAssertEqual(after?.password, "kodbyp-3exhuc-Fazhoq")
    }

    func testCodesAboutToRunOutAreSwappedForTheNextOne() async throws {
        restoreFormsAfterTest()
        let start = Date.now
        // One second before a code runs out, moving with the real clock.
        let edge = Date(timeIntervalSince1970: 1_700_000_010 - 1)
        var configuration = OrivPasswords.Configuration.testing(presence: ShiftedPresence(start: start, edge: edge))
        configuration.now = { edge.addingTimeInterval(Date.now.timeIntervalSince(start)) }
        let passwords = OrivPasswords(configuration)
        passwords.isEnabled = true
        try await eventually("vault opens") { passwords.isReady }
        let entry = try passwords.vault.add(VaultEdit(sites: ["https://github.com"], username: "octo", oneTimeCode: "JBSWY3DPEHPK3PXP"))
        let filled = await passwords.oneTimeCode(entry, for: site)
        let code = try XCTUnwrap(filled)
        XCTAssertGreaterThan(code.expiresAt.timeIntervalSince(edge), 25, "the next code, not the one about to run out")
    }

    func testCodeFieldsAreFoundByTheirNamesAndLabels() async throws {
        let (controller, tab, window, recorder) = try await open("/otp", title: "Verification code")
        defer { tab.close(); window.close(); controller.shutdown() }
        func kind(_ html: String) async throws -> PasswordFormFocus.Kind? {
            _ = try await tab.webView.callAsyncJavaScript(
                "document.activeElement?.blur(); document.querySelector('form').innerHTML = html; await new Promise(r => setTimeout(r, 60)); document.querySelector('#x').focus();",
                arguments: ["html": html], in: nil, contentWorld: .page)
            try await Task.sleep(for: .milliseconds(150))
            return recorder.focus?.kind
        }
        for html in [#"<input id="x" name="otpCode">"#, #"<input id="x" name="mfaCode">"#, #"<input id="x" name="totpPin" type="tel">"#,
                     #"<input id="x" name="twoFactorCode">"#, #"<input id="x" name="otc">"#, #"<input id="x" name="tfa_code">"#,
                     #"<input id="x" placeholder="Enter 6-digit code">"#, #"<input id="x" name="passcode" inputmode="numeric">"#,
                     #"<label>Security code <input id="x"></label>"#, #"<label>Code <input id="x" maxlength="6"></label>"#,
                     #"<label>Código de verificación <input id="x"></label>"#, #"<input id="x" type="password" name="otp">"#,
                     #"<input id="x" maxlength="1" inputmode="numeric">"# + String(repeating: #"<input maxlength="1" inputmode="numeric">"#, count: 5)] {
            let found = try await kind(html)
            XCTAssertEqual(found, .code, html)
        }
        for html in [#"<input id="x" name="zipCode" inputmode="numeric">"#, #"<label>PIN code <input id="x" maxlength="6"></label>"#,
                     #"<input id="x" name="promo_code" maxlength="8">"#, #"<input id="x" name="countryCode" type="tel">"#,
                     #"<input id="x" name="code">"#, #"<input name="cardNumber"><input id="x" name="securityCode" maxlength="4">"#,
                     #"<input id="x" name="postal" autocomplete="postal-code" maxlength="6">"#] {
            let found = try await kind(html)
            XCTAssertNil(found, html)
        }
        for html in [#"<input id="x" type="password" name="password">"#, #"<label>Login PIN <input id="x" type="password"></label>"#,
                     #"<input id="x" type="password" name="accessCode">"#] {
            let found = try await kind(html)
            XCTAssertEqual(found, .password, html)
        }
    }

    func testChangePasswordFormsSendTheNewPassword() async throws {
        let (controller, tab, window, recorder) = try await open("/change-password", title: "Change password")
        defer { tab.close(); window.close(); controller.shutdown() }
        _ = try await page(tab, """
            const [current, created] = document.querySelectorAll('input[type=password]');
            current.value = 'old-pw'; created.value = 'new-pw';
            document.querySelector('form').requestSubmit();
            """)
        try await eventually("submission", scaleForWebKit: true) { !recorder.submissions.isEmpty }
        XCTAssertEqual(recorder.submissions.first?.kind, .change)
        XCTAssertEqual(recorder.submissions.first?.password, "new-pw")
    }

    func testTwoStepSignInSendsTheUsernameFirst() async throws {
        let (controller, tab, window, recorder) = try await open("/login-2step", title: "Sign in · username")
        defer { tab.close(); window.close(); controller.shutdown() }
        _ = try await page(tab, "document.querySelector('[name=username]').value = 'octo'; document.querySelector('form').requestSubmit()")
        try await waitForFixtureCondition("password step", timeout: 15) { tab.title == "Sign in · password" && !tab.isLoading }
        XCTAssertEqual(recorder.submissions.map(\.kind), [.username])
        XCTAssertEqual(recorder.submissions.first?.username, "octo")
        XCTAssertEqual(recorder.submissions.first?.password, "")
    }

    func testCodeFieldsReportAsCodesAndTakeOnlyDigits() async throws {
        let (controller, tab, window, recorder) = try await open("/otp", title: "Verification code")
        defer { tab.close(); window.close(); controller.shutdown() }
        _ = try await page(tab, "document.querySelector('input').focus()")
        try await eventually("code focus", scaleForWebKit: true) { recorder.focus?.kind == .code }
        let origin = try XCTUnwrap(recorder.focus?.origin)
        let wrongOrigin = await tab.passwordForms.fillCode("123456", origin: URL(string: "https://example.com")!)
        XCTAssertFalse(wrongOrigin)
        let letters = await tab.passwordForms.fillCode("12ab56", origin: origin)
        XCTAssertFalse(letters, "only digits go into a code field")
        let filled = await tab.passwordForms.fillCode("123456", origin: origin)
        XCTAssertTrue(filled)
        let value = try await page(tab, "return document.querySelector('input').value") as? String
        XCTAssertEqual(value, "123456")
    }

    func testCodeBoxesTakeADigitEachAndCardSecurityCodesAreLeftAlone() async throws {
        let (controller, tab, window, recorder) = try await open("/otp-boxes", title: "Verification code boxes")
        defer { tab.close(); window.close(); controller.shutdown() }
        _ = try await page(tab, "document.querySelector('input').focus()")
        try await eventually("code focus", scaleForWebKit: true) { recorder.focus?.kind == .code }
        let filled = await tab.passwordForms.fillCode("654321", origin: try XCTUnwrap(recorder.focus?.origin))
        XCTAssertTrue(filled)
        let values = try await page(tab, "return [...document.querySelectorAll('input')].map(i => i.value).join('')") as? String
        XCTAssertEqual(values, "654321")

        let (cardController, card, cardWindow, cardRecorder) = try await open("/card", title: "Card")
        defer { card.close(); cardWindow.close(); cardController.shutdown() }
        _ = try await page(card, "document.querySelector('input[name=cvc]').focus()")
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertNil(cardRecorder.focus, "a card's security code isn't a verification code")
    }

    func testSuggestionsLineUpWithTheFieldUnderTheToolbarAndAtAnyZoom() async throws {
        let (controller, tab, window, recorder) = try await open("/login", title: "AutoFill check")
        defer { tab.close(); window.close(); controller.shutdown() }
        let webView = tab.webView
        webView.obscuredContentInsets = NSEdgeInsets(top: 52, left: 0, bottom: 0, right: 0)
        webView.pageZoom = 1.25
        _ = try await page(tab, """
            const input = document.querySelector('input[type=password]');
            input.style.cssText = 'position: fixed; top: 100px; left: 60px; box-sizing: border-box; padding: 0; margin: 0; background: rgb(255, 0, 0); border: 0; width: 240px; height: 40px; outline: none';
            input.focus();
            """)
        try await eventually("password focus", scaleForWebKit: true) { recorder.focus?.kind == .password && recorder.focus?.rect?.height ?? 0 > 30 }
        let rect = try XCTUnwrap(Self.viewRect(try XCTUnwrap(recorder.focus?.rect), webView))
        XCTAssertEqual(rect.height, 50, accuracy: 1, "40 CSS pixels at 125%")
        XCTAssertEqual(webView.isFlipped ? rect.minY : webView.bounds.height - rect.maxY, 52 + 125, accuracy: 1, "below the toolbar inset")
        let snapshot = WKSnapshotConfiguration()
        // Snapshot coordinates start below the inset; this rect covers the whole view.
        snapshot.rect = NSRect(x: 0, y: -webView.obscuredContentInsets.top, width: webView.bounds.width, height: webView.bounds.height)
        let image = try await webView.takeSnapshot(configuration: snapshot)
        let bitmap = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil).map(NSBitmapImageRep.init(cgImage:)))
        let scale = CGFloat(bitmap.pixelsWide) / webView.bounds.width
        func color(_ x: CGFloat, _ y: CGFloat) -> NSColor? {
            let flippedY = webView.isFlipped ? y : webView.bounds.height - y
            return bitmap.colorAt(x: Int(x * scale), y: Int(flippedY * scale))?.usingColorSpace(.sRGB)
        }
        let inside = try XCTUnwrap(color(rect.midX, rect.midY))
        XCTAssertGreaterThan(inside.redComponent, 0.9)
        XCTAssertLessThan(inside.greenComponent, 0.2)
        let below = try XCTUnwrap(color(rect.midX, webView.isFlipped ? rect.maxY + 8 : rect.minY - 8))
        XCTAssertLessThan(below.redComponent - below.greenComponent, 0.3, "the field ends where Oriv thinks it does")
    }

    private static func viewRect(_ rect: CGRect, _ webView: WKWebView) -> NSRect? {
        PasswordAssistant.viewRect(for: rect, in: webView)
    }
}

/// An in-memory iCloud for the recovery-key check.
@MainActor private final class MemoryCloud: VaultCloudTransport {
    private var items: [UUID: VaultCloudItem] = [:]
    private var key: VaultKey?
    private var recovery: WrappedVaultKey?
    private var revision = 0

    func accountIdentifier() async throws -> String { "account" }
    func fetchChanges(since token: Data?) async throws -> VaultCloudChanges {
        VaultCloudChanges(changed: Array(items.values), deleted: [], token: Data("\(revision)".utf8))
    }
    func push(_ pushed: [VaultCloudItem]) async throws -> [UUID: VaultPushOutcome] {
        revision += 1
        var outcomes: [UUID: VaultPushOutcome] = [:]
        for item in pushed {
            let tag = Data("\(revision)".utf8)
            items[item.sealed.id] = VaultCloudItem(sealed: item.sealed, tag: tag)
            outcomes[item.sealed.id] = .saved(tag: tag)
        }
        return outcomes
    }
    func delete(_ ids: [UUID]) async throws { ids.forEach { items[$0] = nil } }
    func fetchKey() async throws -> VaultKey? { key }
    func saveKeyIfAbsent(_ key: VaultKey) async throws -> VaultKey {
        if let existing = self.key { return existing }
        self.key = key
        return key
    }
    func fetchRecovery() async throws -> WrappedVaultKey? { recovery }
    func saveRecoveryIfAbsent(_ wrapped: WrappedVaultKey) async throws -> WrappedVaultKey {
        if let recovery { return recovery }
        recovery = wrapped
        return wrapped
    }
}
