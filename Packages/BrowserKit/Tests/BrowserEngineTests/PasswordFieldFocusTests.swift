#if os(macOS)
import WebKit
import XCTest
@testable import BrowserEngine

@MainActor final class PasswordFieldFocusTests: XCTestCase {
    private func load(_ html: String, marker: String, in webView: WKWebView) async throws {
        webView.loadHTMLString(html, baseURL: URL(string: "http://localhost"))
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(10)
        while clock.now < deadline {
            if (try? await webView.evaluateJavaScript("document.body?.id")) as? String == marker { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("WebKit did not load the \(marker) fixture")
    }

    private func focusInput(in tab: BrowserTab) async throws -> PasswordFormFocus {
        _ = try await tab.webView.evaluateJavaScript("document.querySelector('input').focus()")
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(3)
        while tab.passwordForms.focus == nil, clock.now < deadline { try await Task.sleep(for: .milliseconds(25)) }
        return try XCTUnwrap(tab.passwordForms.focus)
    }

    func testFormScriptTracksTheSettingAndTabType() {
        let previous = PasswordForms.isEnabled
        defer { PasswordForms.isEnabled = previous }
        for isPrivate in [false, true] {
            PasswordForms.isEnabled = false
            let tab = BrowserTab(isPrivate: isPrivate, dataStore: .nonPersistent())
            defer { tab.close() }
            let controller = tab.webView.configuration.userContentController
            let original = controller.userScripts.map(\.source)
            XCTAssertFalse(tab.passwordForms.isInstalled)
            PasswordForms.isEnabled = true
            tab.updatePasswordForms()
            XCTAssertTrue(tab.passwordForms.isInstalled)
            XCTAssertEqual(controller.userScripts.map(\.source), original + [PasswordForms.source(capturing: !isPrivate)])
            PasswordForms.isEnabled = false
            tab.updatePasswordForms()
            XCTAssertFalse(tab.passwordForms.isInstalled)
            XCTAssertEqual(controller.userScripts.map(\.source), original)
        }
    }

    func testPrivateCodeFieldPreservesLeadingZerosUpToTenDigits() async throws {
        let tab = BrowserTab(isPrivate: true, dataStore: .nonPersistent())
        defer { tab.close() }
        let forms = tab.passwordForms
        forms.install(in: tab.webView.configuration.userContentController, isPrivate: tab.isPrivate)
        try await load(#"<body id="otp"><input autocomplete="one-time-code"></body>"#, marker: "otp", in: tab.webView)
        let focus = try await focusInput(in: tab)
        XCTAssertEqual(focus.kind, .code)
        let filled = await forms.fillCode("0123456789", origin: focus.origin)
        XCTAssertTrue(filled)
        let oversized = await forms.fillCode("12345678901", origin: focus.origin)
        XCTAssertFalse(oversized)
        let value = try await tab.webView.evaluateJavaScript("document.querySelector('input').value")
        XCTAssertEqual(value as? String, "0123456789")
    }

    func testNavigationClearsTheFieldRememberedForThePicker() async throws {
        let tab = BrowserTab(isPrivate: false, dataStore: .nonPersistent())
        defer { tab.close() }
        let webView = tab.webView
        let forms = tab.passwordForms
        forms.install(in: webView.configuration.userContentController, isPrivate: tab.isPrivate)
        try await load(#"<body id="login"><form><input type="password"></form></body>"#, marker: "login", in: webView)
        let focus = try await focusInput(in: tab)
        XCTAssertEqual(focus.kind, .password)
        XCTAssertEqual(forms.lastFocus?.origin, focus.origin)

        try await load(#"<body id="next"><form><input type="password"></form></body>"#, marker: "next", in: webView)
        XCTAssertNil(forms.focus)
        XCTAssertNil(forms.lastFocus)
        let result = await forms.fillLastField(username: "ann", password: "sample", origin: focus.origin)
        XCTAssertNil(result)
        let value = try await webView.evaluateJavaScript("document.querySelector('input').value")
        XCTAssertEqual(value as? String, "")
    }

    /// Every frame of a page runs these scripts. Frames without a focused login field have nothing to say.
    func testFramesWithoutALoginFieldSendNothingUntilTheyHaveSomethingToClear() async throws {
        let scripts = [("passwordFormFocus", PasswordForms.source(capturing: true), PasswordForms.world, PasswordForms.messageNames),
                       ("passwordFieldFocus", PasswordFieldFocus.script, PasswordFieldFocus.world,
                        ["passwordFieldFocus", "passwordFieldGlyphFocus", "passwordFieldGlyphClick"])]
        for (name, source, world, handlers) in scripts {
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            let recorder = MessageRecorder()
            for handler in handlers { configuration.userContentController.add(recorder, contentWorld: world, name: handler) }
            configuration.userContentController.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart,
                                                                           forMainFrameOnly: false, in: world))
            let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)
            let frames = String(repeating: "<iframe srcdoc=\"<input name='q'>\"></iframe>", count: 20)
            try await load(#"<body id="frames"><input id="q"><form><input id="pass" type="password"></form>\#(frames)</body>"#,
                           marker: "frames", in: webView)
            let clock = ContinuousClock(), deadline = clock.now + .seconds(10)
            while webView.isLoading, clock.now < deadline { try await Task.sleep(for: .milliseconds(25)) }
            // Messages arrive in order, so a real one proves that the quiet ones before it never came.
            _ = try await webView.evaluateJavaScript("document.querySelector('#pass').focus()")
            while !recorder.kinds.contains("password"), clock.now < deadline { try await Task.sleep(for: .milliseconds(25)) }
            print("PASSWORDS_EMPTY_MESSAGES \(name) \(recorder.kinds.filter { $0 == nil }.count) from 21 frames")
            XCTAssertEqual(recorder.kinds, ["password"], name)
            _ = try await webView.evaluateJavaScript("document.querySelector('#pass').blur()")
            while recorder.kinds.last != .some(nil), clock.now < deadline { try await Task.sleep(for: .milliseconds(25)) }
            XCTAssertEqual(recorder.kinds.last, .some(nil), "Leaving the field still clears it: \(name)")
        }
    }

    /// A login frame can be replaced by a page with no login field, which has nothing to say about it.
    func testALoginFrameThatGoesAwayTakesItsFieldBack() async throws {
        let tab = BrowserTab(isPrivate: false, dataStore: .nonPersistent())
        defer { tab.close() }
        let forms = tab.passwordForms, fields = tab.passwordFields
        forms.install(in: tab.webView.configuration.userContentController, isPrivate: false)
        let clock = ContinuousClock()
        func wait(_ what: String, _ done: () async throws -> Bool) async throws {
            let deadline = clock.now + .seconds(5)
            while try await !done(), clock.now < deadline { try await Task.sleep(for: .milliseconds(25)) }
            let finished = try await done()
            XCTAssertTrue(finished, what)
        }
        func run(_ script: String) async throws -> Any? { try await tab.webView.evaluateJavaScript(script + "; undefined ?? null") }
        func inFrame(_ marker: String) async throws -> Bool {
            try await tab.webView.evaluateJavaScript("document.querySelector('iframe')?.contentDocument?.body?.id ?? ''") as? String == marker
        }
        try await load("""
            <body id="page"><iframe srcdoc="<body id='login'><form><input type='password'></form></body>"></iframe></body>
            """, marker: "page", in: tab.webView)
        try await wait("the login frame loads") { try await inFrame("login") }
        let window = "document.querySelector('iframe').contentWindow"
        _ = try await run("\(window).document.querySelector('input').focus()")
        try await wait("the field is reported") { forms.focus != nil && fields.kind != nil }
        XCTAssertEqual(forms.focus?.isMainFrame, false)

        // Leaving for the back-forward cache and coming back.
        _ = try await run("\(window).dispatchEvent(new PageTransitionEvent('pagehide', {persisted: true}))")
        try await wait("leaving clears the field") { forms.focus == nil && fields.kind == nil }
        _ = try await run("\(window).dispatchEvent(new PageTransitionEvent('pageshow', {persisted: true}))")
        try await wait("coming back reports it again") { forms.focus != nil && fields.kind != nil }

        // Another frame's farewell isn't about this field.
        _ = try await run("window.dispatchEvent(new PageTransitionEvent('pagehide', {persisted: true}))")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNotNil(forms.focus)
        XCTAssertNotNil(fields.kind)

        _ = try await run("document.querySelector('iframe').srcdoc = `<body id='done'><p>Signed in</p></body>`")
        try await wait("the next page loads") { try await inFrame("done") }
        try await wait("the old field is forgotten") { forms.focus == nil && fields.kind == nil }
    }

    func testClassificationAndNativeGlyphInBothStores() async throws {
        for isPrivate in [false, true] {
            let tab = BrowserTab(isPrivate: isPrivate, dataStore: .nonPersistent())
            defer { tab.close() }
            let webView = tab.webView
            webView.loadHTMLString("""
                <form>
                <input id="login" type="email" autocomplete="email">
                <input id="current" type="password">
                <input id="new" type="password" autocomplete="section-test new-password">
                <input id="otp" inputmode="numeric" autocomplete="one-time-code">
                <input id="name" autocomplete="family-name">
                <input id="readonly" type="password" readonly>
                </form>
                """, baseURL: URL(string: "http://localhost"))
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(10)
            while (try? await webView.evaluateJavaScript("!!document.querySelector('#login')")) as? Bool != true,
                  clock.now < deadline {
                try await Task.sleep(for: .milliseconds(25))
            }

            let pageWorldGlyph = try await webView.evaluateJavaScript("'autofillButtonType' in HTMLInputElement.prototype")
            XCTAssertEqual(pageWorldGlyph as? Bool, false, "Only the isolated world may control the glyph")
            let supported = try await webView.callAsyncJavaScript(
                "return 'autofillButtonType' in HTMLInputElement.prototype;",
                arguments: [:], contentWorld: PasswordFieldFocus.world) as? Bool == true
            for (id, expected) in [
                ("login", PasswordFieldFocus.Kind.username), ("current", .password),
                ("new", .newPassword), ("otp", .otp), ("name", nil), ("readonly", nil)
            ] {
                let glyph = try await webView.callAsyncJavaScript("""
                    document.getElementById(id).focus();
                    return document.activeElement?.autofillButtonType === "credentials";
                    """, arguments: ["id": id], contentWorld: PasswordFieldFocus.world)
                let focusDeadline = clock.now + .seconds(3)
                while tab.passwordFields.kind != expected, clock.now < focusDeadline {
                    try await Task.sleep(for: .milliseconds(25))
                }
                let shouldShowGlyph = supported && expected?.supportsPasswordFill == true
                XCTAssertEqual(tab.passwordFields.kind, expected, id)
                XCTAssertEqual(tab.passwordFields.showsGlyph, shouldShowGlyph, id)
                XCTAssertEqual(glyph as? Bool, shouldShowGlyph, id)
            }
            let oldGlyph = try await webView.callAsyncJavaScript(
                "return document.getElementById('current').autofillButtonType === 'credentials';",
                arguments: [:], contentWorld: PasswordFieldFocus.world)
            XCTAssertEqual(oldGlyph as? Bool, false, "Blur removes the glyph")
            print("PASSWORDS_GLYPH supported=\(supported) privateTab=\(isPrivate)")
        }
    }
}

@MainActor private final class MessageRecorder: NSObject, WKScriptMessageHandler {
    private(set) var kinds: [String?] = []
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        kinds.append((message.body as? [String: Any])?["kind"] as? String)
    }
}
#endif
