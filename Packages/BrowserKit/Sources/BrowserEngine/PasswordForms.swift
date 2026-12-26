import WebKit

/// A login field the person focused, as Oriv Passwords sees it. Carries no field contents.
public struct PasswordFormFocus: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case username, password, newPassword
        /// A field for a verification code from an authenticator app.
        case code
    }

    public let kind: Kind
    /// The field in the web view's coordinates, in CSS pixels from the top-left of the viewport.
    /// Nil when the field sits in a frame whose position the main page can't see.
    public let rect: CGRect?
    /// The frame's origin, from WebKit rather than from the page script.
    public let origin: URL
    public let isMainFrame: Bool
}

/// Credentials the person sent from a regular (never private) tab, for the save prompt.
public struct PasswordFormSubmission: Sendable, Equatable {
    public enum Kind: String, Sendable {
        /// A sign-in with an existing password.
        case login
        /// A form that creates a password, such as a sign-up page.
        case signup
        /// A form with the current password and a new one.
        case change
        /// The first page of a two-step sign-in: only a username so far.
        case username
    }

    public let kind: Kind
    public let username: String
    public let password: String
    public let origin: URL

    public init(kind: Kind, username: String, password: String, origin: URL) {
        self.kind = kind
        self.username = username
        self.password = password
        self.origin = origin
    }
}

extension PasswordFormSubmission: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "PasswordFormSubmission(\(kind), \(origin.host() ?? "?"), password: <redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["kind": kind, "origin": origin], displayStyle: .struct) }
}

/// What a login put on the page.
public enum PasswordFormFill: String, Sendable {
    /// Only the user name: the first page of a two-step sign-in, with the password still to come.
    case username
    case password
}

public enum PasswordFormKey: String, Sendable {
    case up, down, enter, escape
}

@MainActor public protocol PasswordFormsHandler: AnyObject {
    /// A login field gained focus or moved (`focus` set), or focus left it (`nil`).
    func passwordForms(_ forms: PasswordForms, in tab: BrowserTab, didFocus focus: PasswordFormFocus?)
    func passwordForms(_ forms: PasswordForms, in tab: BrowserTab, didSubmit submission: PasswordFormSubmission)
    /// Arrow keys, Return and Escape while Oriv's suggestions are showing for the field.
    func passwordForms(_ forms: PasswordForms, in tab: BrowserTab, didPress key: PasswordFormKey)
    /// The person typed into the focused field.
    func passwordFormsDidType(_ forms: PasswordForms, in tab: BrowserTab)
}

/// Oriv Passwords' bridge to login forms. Its script runs in its own isolated world, so page
/// scripts can't call it or read what it sends. It's installed only while Oriv Passwords is on,
/// and private tabs get a copy that never reports what was typed.
@MainActor public final class PasswordForms: NSObject, WKScriptMessageHandler {
    /// Set by the app before tabs are created; tabs made while it's false get no script.
    public static var isEnabled = false
    public static weak var handler: (any PasswordFormsHandler)?
    static let world = WKContentWorld.world(name: "OrivPasswordForms")
    static let messageNames = ["passwordFormFocus", "passwordFormSubmit", "passwordFormKey", "passwordFormTyping"]

    public private(set) var focus: PasswordFormFocus?
    /// The login field focused most recently on this page, kept after it loses focus. On iPhone
    /// the field blurs when a sheet opens, so a login picked there fills this field instead.
    public private(set) var lastFocus: PasswordFormFocus?
    private(set) var isInstalled = false
    private var frame: WKFrameInfo?
    private var lastFrame: WKFrameInfo?
    private weak var tab: BrowserTab?
    private let ownsWebView: (WKWebView) -> Bool
    /// Waits to see whether the sign-in just sent worked before anyone hears about it.
    private var outcome: Task<Void, Never>?

    init(tab: BrowserTab, ownsWebView: @escaping (WKWebView) -> Bool) {
        self.tab = tab
        self.ownsWebView = ownsWebView
    }

    func install(in controller: WKUserContentController, isPrivate: Bool) {
        guard !isInstalled else { return }
        isInstalled = true
        for name in Self.messageNames { controller.add(self, contentWorld: Self.world, name: name) }
        let source = Self.source(capturing: !isPrivate)
        if !controller.userScripts.contains(where: { $0.source == source }) {
            controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart,
                                                  forMainFrameOnly: false, in: Self.world))
        }
    }

    /// Removes the handlers and the script. Pages already open keep a script that can no longer
    /// send anything until they reload.
    func uninstall(from controller: WKUserContentController) {
        outcome?.cancel()
        outcome = nil
        guard isInstalled else { return }
        isInstalled = false
        for name in Self.messageNames { controller.removeScriptMessageHandler(forName: name, contentWorld: Self.world) }
        let sources = [Self.source(capturing: true), Self.source(capturing: false)]
        let kept = controller.userScripts.filter { !sources.contains($0.source) }
        if kept.count != controller.userScripts.count {
            controller.removeAllUserScripts()
            kept.forEach(controller.addUserScript)
        }
        reset()
    }

    /// Forgets the page's fields: the tab navigated, closed, or stopped using Oriv Passwords.
    func reset() {
        lastFocus = nil
        lastFrame = nil
        clearFocus()
    }

    private func clearFocus() {
        let hadFocus = focus != nil
        focus = nil
        frame = nil
        if hadFocus, let tab { Self.handler?.passwordForms(self, in: tab, didFocus: nil) }
    }

    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let webView = message.webView, ownsWebView(webView), let tab,
              let body = message.body as? [String: Any],
              let origin = Self.origin(of: message.frameInfo.securityOrigin) else { return }
        let handler = Self.handler
        switch message.name {
        case "passwordFormFocus":
            guard let raw = body["kind"] as? String, let kind = PasswordFormFocus.Kind(rawValue: raw) else {
                // Only the frame that holds focus may clear it.
                if frame == nil || frame?.isMainFrame == message.frameInfo.isMainFrame && focus?.origin == origin { clearFocus() }
                return
            }
            var rect: CGRect?
            if let values = body["rect"] as? [Double], values.count == 4, values.allSatisfy(\.isFinite) {
                rect = CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
            }
            let next = PasswordFormFocus(kind: kind, rect: rect, origin: origin, isMainFrame: message.frameInfo.isMainFrame)
            frame = message.frameInfo
            lastFrame = message.frameInfo
            lastFocus = next
            guard next != focus else { return }
            focus = next
            handler?.passwordForms(self, in: tab, didFocus: next)
        case "passwordFormSubmit":
            guard !tab.isPrivate, let raw = body["kind"] as? String,
                  let kind = PasswordFormSubmission.Kind(rawValue: raw),
                  let username = body["username"] as? String, let password = body["password"] as? String,
                  username.count <= 512, password.count <= 512 else { return }
            let submission = PasswordFormSubmission(kind: kind, username: username, password: password, origin: origin)
            switch kind {
            case .login, .signup:
                reportOnceAccepted(submission, page: body["page"] as? Double, frame: message.frameInfo)
            case .username, .change:
                // Change-password pages often stay up after they worked, so there's nothing to wait for.
                handler?.passwordForms(self, in: tab, didSubmit: submission)
            }
        case "passwordFormKey":
            guard focus != nil, let raw = body["key"] as? String, let key = PasswordFormKey(rawValue: raw) else { return }
            handler?.passwordForms(self, in: tab, didPress: key)
        case "passwordFormTyping":
            guard focus != nil else { return }
            handler?.passwordFormsDidType(self, in: tab)
        default:
            break
        }
    }

    // MARK: Whether a sign-in worked

    /// How long a sign-in may take, including a captcha or a slow server.
    static let outcomeLimit: Duration = .seconds(120)

    private enum PageState: Equatable {
        /// The password that was sent, or another one, is still being asked for.
        case asking(page: Double)
        case clear
    }

    /// Hands over a sent login once the page stops asking for a password, so a mistyped one isn't
    /// offered for saving. A new page that asks again means the sign-in failed, and the login is
    /// forgotten; so is one still unanswered after two minutes. The next try replaces it.
    private func reportOnceAccepted(_ submission: PasswordFormSubmission, page: Double?, frame: WKFrameInfo) {
        outcome?.cancel()
        outcome = Task { [weak self] in
            let clock = ContinuousClock()
            let sent = clock.now
            // A new account often leads to the sign-in page, which asks for the password just made.
            // Only a sign-up form showing again means that one failed.
            let signup = submission.kind == .signup
            var clear = 0, refused = 0
            while clock.now - sent < Self.outcomeLimit {
                let early = clock.now - sent < .seconds(8)
                try? await Task.sleep(for: early ? .milliseconds(400) : .seconds(1))
                guard !Task.isCancelled, let self, let tab = self.tab, let webView = tab.webViewIfLoaded else { return }
                // Between two pages there's nothing to judge yet. Some pages never finish loading.
                if webView.isLoading, early { clear = 0; refused = 0; continue }
                guard let state = await self.pageState(in: nil, signup: signup) else { clear = 0; continue }
                // A sign-in inside a frame: the frame going away counts as it being done.
                let framed = frame.isMainFrame ? .clear : await self.pageState(in: frame, signup: signup) ?? .clear
                guard !Task.isCancelled else { return }
                if state == .clear, framed == .clear {
                    clear += 1; refused = 0
                    // Twice in a row, so a page that redraws itself isn't mistaken for success.
                    guard clear >= 2 else { continue }
                    self.outcome = nil
                    Self.handler?.passwordForms(self, in: tab, didSubmit: submission)
                    return
                }
                clear = 0
                if frame.isMainFrame, let page, case .asking(let now) = state, now != page {
                    refused += 1
                    if refused >= 3 { return }
                }
            }
        }
    }

    private func pageState(in frame: WKFrameInfo?, signup: Bool) async -> PageState? {
        guard let state = await call("return window.__orivPasswordForms?.signIn(signup) ?? null;", arguments: ["signup": signup], frame: frame, mainFrame: frame == nil)
            as? [String: Any], let asking = state["asking"] as? Bool, let page = state["page"] as? Double else { return nil }
        return asking ? .asking(page: page) : .clear
    }

    // MARK: Filling

    /// Fills the focused form with a login. Returns what went in, or nil if nothing did. The frame must still be on `origin`; the script
    /// checks again just before it writes anything.
    public func fill(username: String, password: String, origin: URL) async -> PasswordFormFill? {
        (await call("return window.__orivPasswordForms?.fill(username, password, origin) ?? null;",
                    arguments: ["username": username, "password": password, "origin": Self.originString(origin)]) as? String)
            .flatMap(PasswordFormFill.init)
    }

    /// Fills the form of the login field focused last, even if it has since lost focus. For a
    /// login the person picked from a list that took focus away from the page.
    public func fillLastField(username: String, password: String, origin: URL) async -> PasswordFormFill? {
        (await call("return window.__orivPasswordForms?.fill(username, password, origin, true) ?? null;",
                    arguments: ["username": username, "password": password, "origin": Self.originString(origin)],
                    frame: frame ?? lastFrame) as? String)
            .flatMap(PasswordFormFill.init)
    }

    /// Puts a new password into the focused form's new-password fields. Returns the form's
    /// username, which can be empty, or nil if nothing was filled.
    public func fillNewPassword(_ password: String, origin: URL) async -> String? {
        await call("return window.__orivPasswordForms?.fillNew(password, origin) ?? null;",
                   arguments: ["password": password, "origin": Self.originString(origin)]) as? String
    }

    /// Puts a verification code into the focused code field, or the one focused last, spreading
    /// it across one-digit boxes when the page uses them. The frame must still be on `origin`.
    public func fillCode(_ code: String, origin: URL, lastField: Bool = false) async -> Bool {
        guard code.count <= 10, code.allSatisfy(\.isNumber) else { return false }
        return await call("return window.__orivPasswordForms?.fillCode(code, origin, last) === true;",
                          arguments: ["code": code, "origin": Self.originString(origin), "last": lastField],
                          frame: lastField ? frame ?? lastFrame : frame) as? Bool == true
    }

    /// While suggestions show, the script hands arrow keys and Escape to Oriv, and Return too
    /// once a row is selected; otherwise Return still sends the form.
    public func setSuggestionsOpen(_ open: Bool, selected: Bool = false) {
        let state = open ? (selected ? 2 : 1) : 0
        Task { _ = await call("window.__orivPasswordForms?.setSuggesting(state); return true;", arguments: ["state": state]) }
    }

    private func call(_ body: String, arguments: [String: Any]) async -> Any? {
        await call(body, arguments: arguments, frame: frame)
    }

    private func call(_ body: String, arguments: [String: Any], frame: WKFrameInfo?, mainFrame: Bool = false) async -> Any? {
        guard let tab, frame != nil || mainFrame, let webView = tab.webViewIfLoaded, ownsWebView(webView) else { return nil }
        return try? await webView.callAsyncJavaScript(body, arguments: arguments, in: frame, contentWorld: Self.world)
    }

    static func origin(of origin: WKSecurityOrigin) -> URL? {
        guard origin.protocol == "https" || origin.protocol == "http", !origin.host.isEmpty else { return nil }
        let host = origin.host.contains(":") ? "[\(origin.host)]" : origin.host
        return URL(string: origin.port == 0 ? "\(origin.protocol)://\(host)" : "\(origin.protocol)://\(host):\(origin.port)")
    }

    /// The form `location.origin` uses, which leaves out default ports.
    static func originString(_ url: URL) -> String {
        guard let scheme = url.scheme, let host = url.host(percentEncoded: false) else { return "" }
        let display = host.contains(":") ? "[\(host)]" : host
        let defaultPort = scheme == "https" ? 443 : 80
        if let port = url.port, port != defaultPort { return "\(scheme)://\(display):\(port)" }
        return "\(scheme)://\(display)"
    }

    static func source(capturing: Bool) -> String {
        script.replacingOccurrences(of: "__ORIV_CAPTURE__", with: capturing ? "true" : "false")
    }

    static let script = #"""
    (() => {
        if (window.__orivPasswordForms) return;
        const handlers = window.webkit.messageHandlers;
        const capture = __ORIV_CAPTURE__;
        const valueOf = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value");
        let focused = null;
        let lastField = null;
        // Whether Oriv still counts on this frame's field; only then is there something to clear.
        let reported = false;
        let suggesting = 0;
        let lastSent = "";
        let lastSentAt = 0;
        let pendingRect = false;
        // The password fields of the login sent last, to see when the page is done with them.
        let sent = [];
        const page = performance.timeOrigin;

        function activeInput() {
            let element = document.activeElement;
            while (element?.shadowRoot?.activeElement)
                element = element.shadowRoot.activeElement;
            return element instanceof HTMLInputElement ? element : null;
        }
        function tokens(input) {
            return input.autocomplete.toLowerCase().split(/\s+/).filter(Boolean);
        }
        function visible(input) {
            if (!input.isConnected || input.type === "hidden") return false;
            // Some first pages of a two-step sign-in hold a hidden password field off to the side.
            if (input.getAttribute("aria-hidden") === "true") return false;
            const box = input.getBoundingClientRect();
            if (box.width < 2 || box.height < 2 || box.right <= 0) return false;
            const style = getComputedStyle(input);
            return style.visibility !== "hidden" && style.display !== "none" && Number(style.opacity) > 0.05;
        }
        function editable(input) {
            return input instanceof HTMLInputElement && !input.matches(":disabled") && !input.readOnly && visible(input);
        }
        function read(input) { return valueOf.get.call(input); }
        function write(input, value) {
            valueOf.set.call(input, value);
            input.dispatchEvent(new InputEvent("input", {bubbles: true, composed: true, inputType: "insertReplacementText", data: value}));
            input.dispatchEvent(new Event("change", {bubbles: true}));
        }

        // The form an input belongs to, or the document or shadow root holding it.
        function scopeOf(input) { return input.form ?? input.getRootNode(); }
        function inputsIn(scope) {
            const list = scope instanceof HTMLFormElement ? Array.from(scope.elements) : Array.from(scope.querySelectorAll("input"));
            return list.filter(element => element instanceof HTMLInputElement);
        }
        // Words in a field's names and labels: "otpCode", "otp_code" and "OTP code" all read "otp code".
        function wordsOf(input) {
            const labels = Array.from(input.labels ?? []).map(label => label.textContent.slice(0, 80));
            const text = [input.name, input.id, input.placeholder, input.getAttribute("aria-label") ?? "", input.title, ...labels].join(" ");
            return " " + (text.match(/\p{Lu}?\p{Ll}+|\p{Lu}+(?!\p{Ll})|\p{N}+/gu) ?? []).join(" ").toLowerCase() + " ";
        }
        const codeWords = / ((otp|totp|otc|mfa|tfa|2 ?fa|two ?(factor|step)|2 ?step|one ?time)( ?(code|pin|token|password|passcode|input|field))?|(verification|verify|auth|authentication|authenticator|security|login|access) ?(code|pin|token)|authenticator|\d digit (code|pin)|code de (vérification|sécurité)|código de (verificación|seguridad|verificação|segurança)|bestätigungscode|sicherheitscode|codice di (verifica|sicurezza)) /;
        // Banks call some lasting passwords a login PIN or an access code.
        const lastingSecretWords = / (security|login|access) ?(code|pin|token) /;
        const looseCodeWords = / (code|passcode|pin|token|código|codice) /;
        const otherCodeWords = / (zip|postal|post|pin ?code|promo|coupon|discount|gift|voucher|referral|invite|invitation|area|country|dial|dialing|phone|currency|sort|swift|ifsc|bank|branch|product|item|tracking|order|qr|source|language|tax|company|student|employee) /;
        const cardWords = / (card|cc|cvc|cvv|csc|expiry|expiration) /;
        function takesDigits(input) {
            return ["numeric", "decimal"].includes(input.inputMode) || ["tel", "number"].includes(input.type) ||
                /\\d|0-9/.test(input.pattern) || (input.maxLength >= 4 && input.maxLength <= 8);
        }
        function inCardForm(input) {
            return inputsIn(scopeOf(input)).some(other => tokens(other).some(token => token.startsWith("cc-")) || cardWords.test(wordsOf(other)));
        }
        // One of a row of boxes that take a digit each.
        function isDigitBox(input) { return input.maxLength === 1 && ["text", "tel", "number", "password"].includes(input.type); }
        function digitBoxes(input) { return inputsIn(scopeOf(input)).filter(other => isDigitBox(other) && editable(other)); }
        // A field for an authenticator app's code: marked one-time-code, or named like one.
        // Card security codes, postcodes and phone numbers are never codes. Sites with no saved
        // code are never offered one, so a wrong guess here shows nothing.
        function isCode(input) {
            if (!["text", "tel", "number", "password"].includes(input.type)) return false;
            const marks = tokens(input);
            if (marks.includes("one-time-code")) return true;
            // Any other purpose the page names wins.
            if (marks.some(token => !["on", "off"].includes(token) && !token.startsWith("section-"))) return false;
            const words = wordsOf(input);
            if (otherCodeWords.test(words)) return false;
            if (input.type === "password" && lastingSecretWords.test(words)) return false;
            if (codeWords.test(words)) return !inCardForm(input);
            if (input.type === "password") return false;
            if (looseCodeWords.test(words) && takesDigits(input)) return !inCardForm(input);
            if (isDigitBox(input) && takesDigits(input)) {
                const count = digitBoxes(input).length;
                return count >= 4 && count <= 8 && !inCardForm(input);
            }
            return false;
        }
        // Some sites mask their code field like a password; its code must never be saved as one.
        function isPassword(input) { return input.type === "password" && !isCode(input); }
        function isUsernameType(input) { return ["text", "email", "tel"].includes(input.type); }

        // Which password fields are current and which are new, using autocomplete hints first
        // and the usual shapes of sign-up and change-password forms otherwise.
        function shape(scope) {
            const passwords = inputsIn(scope).filter(input => isPassword(input) && editable(input));
            const hinted = input => tokens(input).includes("new-password") ? "new" : tokens(input).includes("current-password") ? "current" : null;
            let current = passwords.filter(input => hinted(input) === "current");
            let created = passwords.filter(input => hinted(input) === "new");
            const unhinted = passwords.filter(input => !hinted(input));
            if (unhinted.length === 1 && !created.length) current = current.concat(unhinted);
            else if (unhinted.length === 1) created = created.concat(unhinted);
            else if (unhinted.length === 2) created = created.concat(unhinted);
            else if (unhinted.length >= 3) { current = current.concat(unhinted.slice(0, 1)); created = created.concat(unhinted.slice(1)); }
            const kind = created.length ? (current.length ? "change" : "signup") : current.length ? "login" : null;
            return {passwords, current, created, kind};
        }

        function usernameIn(scope, before) {
            const inputs = inputsIn(scope);
            const named = inputs.find(input => tokens(input).includes("username") && (input.type === "hidden" || editable(input)));
            if (named) return named;
            const limit = before ? inputs.indexOf(before) : inputs.length;
            const candidates = inputs.slice(0, limit < 0 ? inputs.length : limit).filter(input =>
                editable(input) && isUsernameType(input) && !isCode(input) &&
                !["search", "url"].includes(input.type));
            return candidates.at(-1) ?? null;
        }

        function classify(input) {
            if (!editable(input)) return null;
            const scope = scopeOf(input);
            if (isPassword(input)) return shape(scope).created.includes(input) ? "newPassword" : "password";
            if (isCode(input)) return "code";
            if (!isUsernameType(input)) return null;
            const form = shape(scope);
            if (tokens(input).includes("username")) return "username";
            if (!form.passwords.length) return tokens(input).includes("email") && scope instanceof HTMLFormElement ? "username" : null;
            return usernameIn(scope, form.passwords[0]) === input ? "username" : null;
        }

        function rectOf(input) {
            const box = input.getBoundingClientRect();
            let x = box.left, y = box.top;
            let view = window;
            try {
                while (view !== window.top) {
                    const host = view.frameElement;
                    if (!host) return null;
                    const outer = host.getBoundingClientRect();
                    x += outer.left + host.clientLeft;
                    y += outer.top + host.clientTop;
                    view = view.parent;
                }
            } catch { return null; }
            return [x, y, box.width, box.height];
        }

        function report() {
            const kind = focused ? classify(focused) : null;
            if (!kind) {
                focused = null;
                reported = false;
                handlers.passwordFormFocus.postMessage({kind: null});
                return;
            }
            reported = true;
            handlers.passwordFormFocus.postMessage({kind, rect: rectOf(focused)});
        }
        function update() {
            const input = activeInput();
            focused = input && classify(input) ? input : null;
            if (focused) lastField = focused;
            if (!focused) suggesting = 0;
            report();
        }
        function moved() {
            if (!focused || pendingRect) return;
            pendingRect = true;
            requestAnimationFrame(() => { pendingRect = false; if (focused) report(); });
        }

        function send(kind, username, password) {
            if (!capture) return;
            const signature = kind + "\u0000" + username + "\u0000" + password;
            const now = Date.now();
            if (signature === lastSent && now - lastSentAt < 2000) return;
            lastSent = signature;
            lastSentAt = now;
            handlers.passwordFormSubmit.postMessage({kind, username, password, page});
        }

        // Called when a form is sent, or a button or Return looks like it sends one.
        function captureFrom(scope) {
            if (!capture || !scope) return;
            const form = shape(scope);
            if (form.kind) {
                const created = form.created.map(read).filter(Boolean);
                const current = form.current.map(read).filter(Boolean);
                const password = form.kind === "login" ? current[0] : created[0];
                if (!password) return;
                if (created.length > 1 && created.some(value => value !== created[0])) return;
                const user = usernameIn(scope, form.passwords[0]);
                sent = form.passwords;
                send(form.kind, user ? read(user).trim() : "", password);
                return;
            }
            const user = usernameIn(scope, null);
            if (user && (tokens(user).includes("username") || tokens(user).includes("email") || user.type === "email")) {
                const name = read(user).trim();
                if (name) send("username", name, "");
            }
        }
        function scopeForEvent(target) {
            if (!(target instanceof Element)) return null;
            if (target instanceof HTMLInputElement) return scopeOf(target);
            const button = target.closest("button, input[type=submit], input[type=image], [role=button]");
            if (!button) return null;
            return button.form ?? button.closest("form") ?? button.getRootNode();
        }

        document.addEventListener("focusin", update, true);
        document.addEventListener("focusout", () => {
            setTimeout(() => { if (activeInput() !== focused) update(); }, 0);
        }, true);
        document.addEventListener("input", event => {
            if (event.isTrusted && focused && event.composedPath().includes(focused)) handlers.passwordFormTyping.postMessage({});
        }, true);
        document.addEventListener("keydown", event => {
            if (!event.isTrusted) return;
            if (suggesting && focused && event.composedPath().includes(focused)) {
                const key = {ArrowDown: "down", ArrowUp: "up", Escape: "escape", Enter: suggesting === 2 ? "enter" : null}[event.key];
                if (key) {
                    event.preventDefault();
                    event.stopImmediatePropagation();
                    handlers.passwordFormKey.postMessage({key});
                    return;
                }
            }
            if (event.key === "Enter" && !event.isComposing) captureFrom(scopeForEvent(event.composedPath()[0]));
        }, true);
        document.addEventListener("click", event => {
            if (event.isTrusted) captureFrom(scopeForEvent(event.composedPath()[0]));
        }, true);
        document.addEventListener("submit", event => {
            if (event.target instanceof HTMLFormElement) captureFrom(event.target);
        }, true);
        window.addEventListener("scroll", moved, {capture: true, passive: true});
        window.addEventListener("resize", moved, {passive: true});
        // The next page in this frame says nothing unless it has a login field, so this one takes
        // its own back. Coming back to it (pageshow) reports the field again.
        window.addEventListener("pagehide", () => {
            if (!reported) return;
            focused = null;
            suggesting = 0;
            report();
        });
        // Runs in every frame of every page, so a frame with nothing focused stays quiet.
        window.addEventListener("pageshow", () => {
            const input = activeInput();
            if (reported || input && classify(input)) update();
        });

        Object.defineProperty(window, "__orivPasswordForms", {value: Object.freeze({
            // Whether this page still asks for a password: the fields just sent, even if switched
            // to plain text by a Show Password button, or any other.
            // After a sign-up only fields for a new password count.
            signIn(signup) {
                const asking = document.readyState === "loading" || sent.some(visible) ||
                    inputsIn(document).some(input => isPassword(input) && visible(input) &&
                        (!signup || shape(scopeOf(input)).created.includes(input)));
                return {asking, page};
            },
            setSuggesting(state) { suggesting = focused && [1, 2].includes(state) ? state : 0; },
            fill(username, password, origin, last) {
                const field = focused ?? (last && editable(lastField) ? lastField : null);
                if (location.origin !== origin || !field || !field.isConnected) return null;
                const scope = scopeOf(field);
                const form = shape(scope);
                const target = form.current[0] ?? (isPassword(field) && !form.created.includes(field) ? field : null);
                const user = usernameIn(scope, form.passwords[0] ?? null);
                if (!target && !user) return null;
                if (user && username && editable(user)) write(user, username);
                if (target && password) write(target, password);
                suggesting = 0;
                return target && password ? "password" : "username";
            },
            fillCode(code, origin, last) {
                const field = focused ?? (last && editable(lastField) ? lastField : null);
                if (location.origin !== origin || !field || !field.isConnected || !isCode(field)) return false;
                if (field.maxLength === 1) {
                    const boxes = digitBoxes(field);
                    if (boxes.length >= code.length) {
                        Array.from(code).forEach((digit, index) => write(boxes[index], digit));
                        suggesting = 0;
                        return true;
                    }
                }
                write(field, code);
                suggesting = 0;
                return true;
            },
            fillNew(password, origin) {
                if (location.origin !== origin || !focused || !focused.isConnected) return null;
                const scope = scopeOf(focused);
                const form = shape(scope);
                if (!form.created.length) return null;
                for (const input of form.created) write(input, password);
                suggesting = 0;
                const user = usernameIn(scope, form.passwords[0]);
                return user ? read(user).trim() : "";
            },
        })});
    })();
    """#
}
