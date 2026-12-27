import BrowserCore
import BrowserEngine
import OrivVault
import SwiftUI
import WebKit
import XCTest
@testable import OrivMobile

@MainActor private final class CapturePresence: PasswordPresence {
    func verify(reason: String) async -> PresenceProof? { PresenceProof(verifiedAt: .now) }
}

/// Renders Oriv Passwords' iPhone screens for design review. Run with
/// `ORIV_PASSWORDS_CAPTURE_DIR` (passed as `TEST_RUNNER_ORIV_PASSWORDS_CAPTURE_DIR`).
@MainActor final class MobilePasswordsCaptureTests: XCTestCase {
    private var directory: URL!
    private var window: UIWindow!

    private func shot(_ name: String, wait: Int = 900) async throws {
        try await Task.sleep(for: .milliseconds(wait))
        let format = UIGraphicsImageRendererFormat(); format.scale = 2; format.opaque = true
        let bounds = window.bounds
        let image = UIGraphicsImageRenderer(bounds: bounds, format: format).image { _ in
            self.window.drawHierarchy(in: bounds, afterScreenUpdates: true)
        }
        try XCTUnwrap(image.pngData()).write(to: directory.appendingPathComponent(name + ".png"))
    }

    private func present<V: View>(_ name: String, _ controller: MobileController, siteIcons: SiteIconStore?, @ViewBuilder _ content: () -> V) async throws {
        let host = UIHostingController(rootView: content()
            .browserAppearance(controller.appearance).environment(\.siteIcons, siteIcons))
        host.overrideUserInterfaceStyle = window.overrideUserInterfaceStyle
        // A screen that focused a field can still be leaving; presenting over it would be dropped.
        try await eventually("previous screen dismissed") { self.window.rootViewController?.presentedViewController == nil }
        window.rootViewController?.present(host, animated: false)
        try await eventually("\(name) presented") { self.window.rootViewController?.presentedViewController === host }
        try await shot(name, wait: 1200)
        host.dismiss(animated: false)
        try await Task.sleep(for: .milliseconds(500))
    }

    private static let login = """
    <meta name="viewport" content="width=device-width"><title>Sign in</title>
    <body style="font: -apple-system-body; padding: 24px"><h2>Sign in to Example</h2>
    <form onsubmit="return false"><p><input type="email" autocomplete="username" placeholder="Email" style="width:100%;font-size:17px;padding:10px"></p>
    <p><input type="password" autocomplete="current-password" placeholder="Password" style="width:100%;font-size:17px;padding:10px"></p>
    <button style="font-size:17px">Sign in</button></form></body>
    """

    private static let signup = """
    <meta name="viewport" content="width=device-width"><title>Sign up</title>
    <body style="font: -apple-system-body; padding: 24px"><h2>Create your account</h2>
    <form onsubmit="return false"><p><input type="email" autocomplete="username" value="me@example.com" style="width:100%;font-size:17px;padding:10px"></p>
    <p><input type="password" autocomplete="new-password" placeholder="New password" style="width:100%;font-size:17px;padding:10px"></p>
    <button style="font-size:17px">Create account</button></form></body>
    """

    private static let titles = ["Atlas", "Bank of Example", "Calendar", "Docs", "Evening Radio", "Forum", "Garden Club",
                                 "Home Wi-Fi", "Library", "Mail", "News", "Paper Shop", "Radio Archive", "Zoo Tickets"]

    /// The window, vaults and sample logins every picture uses.
    private struct Stage {
        let shared: OrivPasswords, passwords: OrivPasswords, locked: OrivPasswords, controller: MobileController
        let example: VaultEntry, atlas: VaultEntry, garden: VaultEntry
        let passkeyLogin: UUID
    }

    private func prepareStage() async throws -> Stage {
        guard let path = ProcessInfo.processInfo.environment["ORIV_PASSWORDS_CAPTURE_DIR"] else {
            throw XCTSkip("Set ORIV_PASSWORDS_CAPTURE_DIR to render Oriv Passwords' iPhone screens.")
        }
        directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { @MainActor in
            OrivPasswords.shared.isEnabled = false
            PasswordForms.isEnabled = false
        }

        // The browser's own instance, for the strip and save prompt.
        let shared = OrivPasswords.shared
        shared.isEnabled = true
        try await eventually("shared vault opens") { shared.isReady }
        for (user, pw) in [("me@example.com", "first-pw"), ("work@example.com", "second-pw")] {
            let tab = UUID()
            shared.submitted(PasswordFormSubmission(kind: .login, username: user, password: pw, origin: URL(string: "https://example.com")!), tabID: tab)
            if let prompt = shared.prompt(for: tab) { shared.accept(prompt) }
        }
        MobilePasswordAssistant.shared.install()

        // A separate unlocked vault for the Passwords screens.
        let passwords = OrivPasswords(.testing(presence: CapturePresence()))
        passwords.isEnabled = true
        try await eventually("vault opens") { passwords.isReady }
        _ = await passwords.unlockWindow()
        for (index, title) in Self.titles.enumerated() {
            let note = title == "Home Wi-Fi"
            passwords.add(note ? VaultEdit(title: title, notes: "Network: Garden\nPassword on the router.")
                          : VaultEdit(title: title, sites: ["https://\(title.lowercased().replacingOccurrences(of: " ", with: "-")).example.com"],
                                      username: index % 3 == 0 ? "me@example.com" : "alex\(index)@example.com",
                                      password: "pw-\(index)", notes: index == 1 ? "Card PIN is not stored here." : ""),
                          kind: note ? .note : .login)
        }
        passwords.add(VaultEdit(title: "Example", sites: ["https://example.com"], username: "me@example.com", password: "s3cret", notes: ""), kind: .login)
        let example = try XCTUnwrap(passwords.vault.entries.first { $0.title == "Example" })
        _ = passwords.update(example, with: VaultEdit(title: "Example", sites: ["https://example.com"], username: "me@example.com", password: "newer-s3cret", notes: "",
                                                              oneTimeCode: "otpauth://totp/Example:me@example.com?secret=JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP&issuer=Example"))
        if let old = passwords.add(VaultEdit(title: "Old Forum", sites: ["https://forum.example.net"], username: "ann", password: "kodbyp-3exhuc-Fazhoq"), kind: .login) {
            passwords.moveToRecentlyDeleted(old)
        }
        let atlas = try XCTUnwrap(passwords.vault.entries.first { $0.title == "Atlas" })
        // More codes, one of them eight digits, and a strong password not yet confirmed.
        for (title, secret, extra) in [("Bank of Example", "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ", "&digits=8"), ("Mail", "KRSXG5CTMVRXEZLUKRSXG5CTMVRXEZLU", "")] {
            let entry = try XCTUnwrap(passwords.vault.entries.first { $0.title == title })
            _ = passwords.update(entry, with: VaultEdit(title: title, sites: entry.sites, username: entry.username, password: "pw", notes: "",
                                                        oneTimeCode: "otpauth://totp/\(title.replacingOccurrences(of: " ", with: "%20"))?secret=\(secret)\(extra)"))
        }
        let garden = try XCTUnwrap(passwords.vault.entries.first { $0.title == "Garden Club" })
        try passwords.vault.keepGenerated(VaultSubmission(page: try XCTUnwrap(URL(string: "https://garden-club.example.com")),
                                                          username: garden.username, password: "kodbyp-3exhuc-Fazhoq"))
        let passkey = try passwords.vault.createPasskey(relyingParty: "github.com", userName: "octocat@example.com",
                                                            userHandle: Data("octocat".utf8), requester: .person(PresenceProof(verifiedAt: .now)))

        let profiles = MobileProfiles(forceEphemeral: true)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousWindow = scene.windows.first(where: \.isKeyWindow)
        window = UIWindow(windowScene: scene)
        addTeardownBlock { @MainActor in
            self.window.isHidden = true
            self.window.rootViewController = nil
            previousWindow?.makeKeyAndVisible()
        }
        let controller = profiles.current
        window.rootViewController = UIHostingController(rootView: MobileBrowserView(controller: controller, profiles: profiles)
            .id(controller.profileID).browserAppearance(controller.appearance, followsPage: true).environment(\.scenePhase, .active))
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(1200))
        let locked = OrivPasswords(.testing(presence: CapturePresence()))
        locked.isEnabled = true
        try await eventually("locked vault opens") { locked.isReady }
        return Stage(shared: shared, passwords: passwords, locked: locked, controller: controller,
                     example: example, atlas: atlas, garden: garden, passkeyLogin: passkey.itemID)
    }

    private func setAppearance(dark: Bool, _ stage: Stage) async throws -> String {
        // Other vaults made for these captures switch the app-wide form script; the app has one.
        PasswordForms.isEnabled = stage.shared.isEnabled
        stage.controller.appearance = dark ? .dark : .light
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        try await Task.sleep(for: .milliseconds(600))
        return dark ? "dark" : "light"
    }

    /// The strip and prompts on a page, then the lists. The other screens have tests of their own, so each has its own time.
    func testCapturePasswords() async throws {
        #if targetEnvironment(simulator)
        let stage = try await prepareStage()
        let (shared, passwords, controller, example) = (stage.shared, stage.passwords, stage.controller, stage.example)
        let session = controller.session
        let icons = session.siteIcons
        // The first page waits for the blocking rules, which a fresh simulator compiles slowly.
        try await session.adBlocker.prepare()

        for dark in [false, true] {
            let p = try await setAppearance(dark: dark, stage)

            // Strip with saved logins.
            let tab = session.addTab(select: true, load: false)
            try await Task.sleep(for: .milliseconds(600))
            let site = URL(string: "https://example.com/login")!
            try await waitForWebFixture(tab, at: site) { tab.webView.loadHTMLString(Self.login, baseURL: site) }
            _ = try await tab.webView.callAsyncJavaScript("document.querySelector('input[type=password]').focus()", arguments: [:], in: nil, contentWorld: .page)
            try await eventually("strip", scaleForWebKit: true) { MobilePasswordAssistant.shared.isShowing(in: tab) }
            try await shot("\(p)-01-strip-logins", wait: 1200)
            MobilePasswordAssistant.shared.dismiss()

            // Strip with a strong password.
            let signup = URL(string: "https://example.com/signup")!
            try await waitForWebFixture(tab, at: signup) { tab.webView.loadHTMLString(Self.signup, baseURL: signup) }
            _ = try await tab.webView.callAsyncJavaScript("document.querySelector('input[type=password]').focus()", arguments: [:], in: nil, contentWorld: .page)
            try await eventually("strong strip", scaleForWebKit: true) { MobilePasswordAssistant.shared.isShowing(in: tab) }
            try await shot("\(p)-02-strip-strong", wait: 1200)
            MobilePasswordAssistant.shared.dismiss()
            _ = try await tab.webView.callAsyncJavaScript("document.activeElement.blur()", arguments: [:], in: nil, contentWorld: .page)
            tab.webView.endEditing(true)

            // Save and update prompts.
            shared.submitted(PasswordFormSubmission(kind: .login, username: "new@example.com", password: "pw", origin: URL(string: "https://example.com")!), tabID: tab.id)
            try await shot("\(p)-03-save-prompt", wait: 1400)
            if let prompt = shared.prompt(for: tab.id) { shared.dismiss(prompt) }
            shared.submitted(PasswordFormSubmission(kind: .change, username: "me@example.com", password: "changed", origin: URL(string: "https://example.com")!), tabID: tab.id)
            try await shot("\(p)-04-update-prompt", wait: 1400)
            if let prompt = shared.prompt(for: tab.id) { shared.dismiss(prompt) }

            // Passwords screens.
            try await present("\(p)-05-list", controller, siteIcons: icons) {
                NavigationStack { MobilePasswordsView(passwords: passwords, open: { _ in }) }
            }
            let picker = MobilePasswordAssistant.Picker(tabID: tab.id, origin: URL(string: "https://example.com")!)
            try await present("\(p)-06-picker", controller, siteIcons: icons) {
                NavigationStack { MobilePasswordsView(passwords: passwords, picker: picker, fill: { _ in false }, open: { _ in }) }
            }
            try await present("\(p)-07-detail", controller, siteIcons: icons) {
                NavigationStack {
                    MobilePasswordDetail(id: example.id, passwords: passwords, maskGeneration: 0, open: { _ in }, edit: { _ in }, delete: { _ in })
                }
            }
            session.closeTab(tab.id)
        }
        #else
        throw XCTSkip("Simulator only")
        #endif
    }

    /// Editing, importing and setting up.
    func testCaptureEditingAndImport() async throws {
        #if targetEnvironment(simulator)
        let stage = try await prepareStage()
        let (passwords, locked, controller, example) = (stage.passwords, stage.locked, stage.controller, stage.example)
        let icons = controller.session.siteIcons
        for dark in [false, true] {
            let p = try await setAppearance(dark: dark, stage)
            let draft = PasswordDraft(entry: example, password: "newer-s3cret", notes: "",
                                      oneTimeCode: "otpauth://totp/Example:me@example.com?secret=JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP&issuer=Example")
            try await present("\(p)-08-editor", controller, siteIcons: icons) {
                MobilePasswordEditor(draft: draft, passwords: passwords) { _ in }
            }
            try await present("\(p)-09-new", controller, siteIcons: icons) {
                MobilePasswordEditor(draft: PasswordDraft(kind: .login), passwords: passwords) { _ in }
            }
            try await present("\(p)-10-import-choose", controller, siteIcons: icons) {
                NavigationStack { MobilePasswordsImport(passwords: passwords, open: { _ in }) }
            }
            let csv = """
            name,url,username,password
            Example,https://example.com,me@example.com,different
            Atlas,https://atlas.example.com,me@example.com,pw-0
            Garden,https://garden.example.com,me@example.com,garden-pw
            Library,https://library.example.com,me@example.com,
            """
            let plan = try passwords.importPlan(for: Data(csv.utf8))
            let file = URL(fileURLWithPath: "/tmp/Passwords.csv")
            try await present("\(p)-11-import-review", controller, siteIcons: icons) {
                NavigationStack { MobilePasswordsImport(passwords: passwords, step: .review(plan, source: .file(file))) }
            }
            try await present("\(p)-12-import-done", controller, siteIcons: icons) {
                NavigationStack { MobilePasswordsImport(passwords: passwords, step: .done(VaultImportResult(added: 1, updated: 1), source: .file(file), needsExport: false)) }
            }
            try await present("\(p)-13-settings", controller, siteIcons: icons) {
                NavigationStack {
                    Form { MobilePasswordsSettings(passwords: passwords, open: { _ in }) }
                        .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
                }
            }
            try await present("\(p)-14-recovery-key", controller, siteIcons: icons) {
                MobileRecoveryKeyView(recoveryKey: "ABCD-EFGH-JKLM-NPQR-STUV-WXYZ-2345") { nil }
            }
            try await present("\(p)-15-empty", controller, siteIcons: icons) {
                NavigationStack { MobilePasswordsEmptyCapture(passwords: locked) }
            }
            try await present("\(p)-16-off", controller, siteIcons: icons) {
                NavigationStack { MobilePasswordsView(passwords: OrivPasswords(.testing(presence: CapturePresence())), open: { _ in }) }
            }
        }
        #else
        throw XCTSkip("Simulator only")
        #endif
    }

    func testCaptureSecurityAndCodes() async throws {
        #if targetEnvironment(simulator)
        let stage = try await prepareStage()
        let (passwords, locked, controller) = (stage.passwords, stage.locked, stage.controller)
        let (atlas, garden) = (stage.atlas, stage.garden)
        let icons = controller.session.siteIcons
        for dark in [false, true] {
            let p = try await setAppearance(dark: dark, stage)
            try await present("\(p)-17-security", controller, siteIcons: icons) {
                NavigationStack { MobilePasswordsSecurityView(passwords: passwords, maskGeneration: 0, open: { _ in }, edit: { _ in }, delete: { _ in }) }
            }
            try await present("\(p)-18-security-detail", controller, siteIcons: icons) {
                NavigationStack {
                    MobilePasswordDetail(id: atlas.id, passwords: passwords, maskGeneration: 0, open: { _ in }, edit: { _ in }, delete: { _ in })
                }
            }
            try await present("\(p)-19-deleted", controller, siteIcons: icons) {
                NavigationStack { MobilePasswordsDeletedView(passwords: passwords) }
            }
            try await present("\(p)-20-passkey", controller, siteIcons: icons) {
                NavigationStack {
                    MobilePasswordDetail(id: stage.passkeyLogin, passwords: passwords, maskGeneration: 0, open: { _ in }, edit: { _ in }, delete: { _ in })
                }
            }
            if let passkeyEntry = passwords.vault.entry(stage.passkeyLogin) {
                try await present("\(p)-21-passkey-edit", controller, siteIcons: icons) {
                    MobilePasswordEditor(draft: PasswordDraft(entry: passkeyEntry, password: "", notes: ""), passwords: passwords) { _ in }
                }
            }
            try await present("\(p)-22-codes", controller, siteIcons: icons) {
                NavigationStack { MobilePasswordsCodesView(passwords: passwords, maskGeneration: 0, open: { _ in }, edit: { _ in }, delete: { _ in }) }
            }
            try await present("\(p)-23-codes-empty", controller, siteIcons: icons) {
                NavigationStack { MobilePasswordsCodesView(passwords: locked, maskGeneration: 0, open: { _ in }, edit: { _ in }, delete: { _ in }) }
            }
            try await present("\(p)-24-pending", controller, siteIcons: icons) {
                NavigationStack {
                    MobilePasswordDetail(id: garden.id, passwords: passwords, maskGeneration: 0, open: { _ in }, edit: { _ in }, delete: { _ in })
                }
            }
        }
        #else
        throw XCTSkip("Simulator only")
        #endif
    }

    func testCaptureSharing() async throws {
        #if targetEnvironment(simulator)
        let stage = try await prepareStage()
        let (passwords, controller, example) = (stage.passwords, stage.controller, stage.example)
        let icons = controller.session.siteIcons
        passwords.sort = .recentlyChanged
        let receiver = OrivPasswords(.testing(presence: CapturePresence()))
        receiver.isEnabled = true
        try await eventually("receiver opens") { receiver.isReady }
        _ = await receiver.unlockWindow()
        for dark in [false, true] {
            let p = try await setAppearance(dark: dark, stage)
            let entry = try XCTUnwrap(passwords.vault.entry(example.id))
            try await present("\(p)-31-share", controller, siteIcons: icons) {
                NavigationStack { MobileShareLoginView(entry: entry, passwords: passwords) }
            }
            try await present("\(p)-32-receive", controller, siteIcons: icons) {
                NavigationStack { MobileSharedLoginView(passwords: passwords, close: {}) }
            }
            let known = await passwords.sharedLogin(entry, includesCode: true)
            let shared = try XCTUnwrap(known)
            try await present("\(p)-33-shared-new", controller, siteIcons: icons) {
                NavigationStack { MobileSharedLoginView(passwords: receiver, login: shared, close: {}) }
            }
            let json = #"{"t":"Example","s":["https://example.com"],"u":"me@example.com","p":"another"}"#
            let changed = try XCTUnwrap(VaultSharedLogin("ORIV-LOGIN:1:" + Data(json.utf8).base64EncodedString()))
            try await present("\(p)-34-shared-update", controller, siteIcons: icons) {
                NavigationStack { MobileSharedLoginView(passwords: passwords, login: changed, close: {}) }
            }
            try await present("\(p)-35-list-recent", controller, siteIcons: icons) {
                NavigationStack { MobilePasswordsView(passwords: passwords, open: { _ in }) }
            }
        }
        #else
        throw XCTSkip("Simulator only")
        #endif
    }

    func testCaptureAddingCodes() async throws {
        #if targetEnvironment(simulator)
        let stage = try await prepareStage()
        let (passwords, controller, example) = (stage.passwords, stage.controller, stage.example)
        let icons = controller.session.siteIcons
        for dark in [false, true] {
            let p = try await setAppearance(dark: dark, stage)
            // Adding codes: the scanner (no camera here), Google's export part-way, the review, and the guides.
            let part = PasswordsCodeCollector()
            part.read(MobilePasswordsCodeSetupTests.parts[0])
            try await present("\(p)-25-codes-add", controller, siteIcons: icons) {
                NavigationStack { MobilePasswordsAddCodes(passwords: passwords, collector: part, open: { _ in }, close: {}) }
            }
            let ready = PasswordsCodeCollector()
            MobilePasswordsCodeSetupTests.parts.forEach { ready.read($0) }
            ready.review(with: passwords)
            try await present("\(p)-26-codes-review", controller, siteIcons: icons) {
                NavigationStack { MobilePasswordsAddCodes(passwords: passwords, collector: ready, step: .review, open: { _ in }, close: {}) }
            }
            let arrival = try XCTUnwrap(ready.arrivals?.first { $0.title == "Example" })
            try await present("\(p)-27-codes-destination", controller, siteIcons: icons) {
                NavigationStack { MobileCodeDestination(arrival: .constant(arrival), passwords: passwords) }
            }
            try await present("\(p)-28-codes-done", controller, siteIcons: icons) {
                NavigationStack {
                    MobilePasswordsAddCodes(passwords: passwords, collector: ready, step: .done(VaultCodeSaveResult(logins: [example.id])),
                                            open: { _ in }, close: {})
                }
            }
            try await present("\(p)-29-google", controller, siteIcons: icons) {
                NavigationStack { MobileGoogleAuthenticatorGuide(passwords: passwords, open: { _ in }, close: {}) }
            }
            try await present("\(p)-30-microsoft", controller, siteIcons: icons) {
                NavigationStack { MobileMicrosoftAuthenticatorGuide(passwords: passwords, open: { _ in }) }
            }
        }
        #else
        throw XCTSkip("Simulator only")
        #endif
    }
}

/// An unlocked, empty vault.
private struct MobilePasswordsEmptyCapture: View {
    let passwords: OrivPasswords
    @State private var ready = false
    var body: some View {
        Group {
            if ready { MobilePasswordsView(passwords: passwords, open: { _ in }) } else { ProgressView() }
        }
        .task { ready = await passwords.unlockWindow() }
    }
}
