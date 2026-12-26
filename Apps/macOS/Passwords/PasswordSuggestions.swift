import AppKit
import BrowserEngine
import OrivVault
import SwiftUI
import WebKit

/// One row under a login field.

@MainActor @Observable final class PasswordSuggestionModel {
    var items: [PasswordSuggestion] = []
    var selected: Int?
    var hovered: Int?
    /// The window's own appearance, so Black and Increase Contrast carry over.
    var appearance: BrowserAppearance = .system
    var choose: (PasswordSuggestion) -> Void = { _ in }
    var openSettings: () -> Void = {}

    func move(_ step: Int) {
        guard !items.isEmpty else { return }
        guard let selected else { self.selected = step > 0 ? 0 : items.count - 1; return }
        self.selected = (selected + step + items.count) % items.count
    }
}

/// The list itself: logins for the site, or a strong password for a new-password field.
/// It never shows a saved password.
struct PasswordSuggestionList: View {
    @Environment(\.browserTheme) private var theme
    let model: PasswordSuggestionModel

    var body: some View {
        VStack(alignment: .leading, spacing: OrivSpacing.xs) {
            ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                Button { model.choose(item) } label: { row(item, selected: model.selected == index, hovered: model.hovered == index) }
                    .buttonStyle(.plain)
                    .onHover { model.hovered = $0 ? index : (model.hovered == index ? nil : model.hovered) }
                    .accessibilityIdentifier("passwordSuggestion-\(index)")
            }
            if model.items.contains(where: { if case .strongPassword = $0 { true } else { false } }) {
                Text("Kept in Oriv Passwords as soon as you use it.")
                    .font(OrivType.caption).foregroundStyle(theme.textTertiary)
                    .padding(.horizontal, OrivSpacing.small)
            }
            Divider().padding(.vertical, OrivSpacing.xxs)
            Button { model.openSettings() } label: {
                HStack(spacing: OrivSpacing.medium) {
                    Image(systemName: "key").frame(width: OrivSpacing.xl).accessibilityHidden(true)
                    Text("Open Passwords…")
                    Spacer(minLength: 0)
                }
                .font(OrivType.caption).foregroundStyle(theme.textSecondary)
                .padding(.horizontal, OrivSpacing.small)
                .padding(.vertical, OrivSpacing.xs)
                .background(model.hovered == -1 ? theme.fillHover : .clear, in: RoundedRectangle(cornerRadius: OrivRadius.control))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { model.hovered = $0 ? -1 : (model.hovered == -1 ? nil : model.hovered) }
            .accessibilityIdentifier("passwordSuggestionOpenPasswords")
        }
        .padding(OrivSpacing.small)
        // oriv:raw-metric Matches the width of a typical login field, like Safari's suggestions.
        .frame(width: 300, alignment: .leading)
        .modifier(OrivMaterial.overlay())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Password suggestions")
    }

    @ViewBuilder private func row(_ item: PasswordSuggestion, selected: Bool, hovered: Bool) -> some View {
        HStack(spacing: OrivSpacing.medium) {
            Image(systemName: icon(item))
                .font(OrivType.body)
                .foregroundStyle(selected ? theme.accent : theme.textSecondary)
                .frame(width: OrivSpacing.xl)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: OrivSpacing.xxs) {
                Text(title(item)).font(OrivType.bodyEmphasized).foregroundStyle(theme.text).lineLimit(1)
                Text(detail(item)).font(isStrong(item) ? OrivType.caption.monospaced() : OrivType.caption)
                    .foregroundStyle(theme.textSecondary).lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
            if selected, !isStrong(item) {
                Image(systemName: "touchid").font(OrivType.body).foregroundStyle(theme.textTertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, OrivSpacing.small)
        .padding(.vertical, OrivSpacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(hovered && !selected ? theme.fillHover : .clear, in: RoundedRectangle(cornerRadius: OrivRadius.control))
        .modifier(ListSelection(selected: selected))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private func isStrong(_ item: PasswordSuggestion) -> Bool {
        if case .strongPassword = item { true } else { false }
    }

    private func icon(_ item: PasswordSuggestion) -> String {
        switch item {
        case .strongPassword: "key.horizontal.fill"
        case .code: "lock.rotation"
        case .login: "key.fill"
        }
    }

    private func title(_ item: PasswordSuggestion) -> String {
        switch item {
        case .login(let entry): entry.username.isEmpty ? "No user name" : entry.username
        case .strongPassword: "Use Strong Password"
        case .code: OrivStrings.verificationCode
        }
    }

    private func detail(_ item: PasswordSuggestion) -> String {
        switch item {
        case .login(let entry): entry.otherHost ?? entry.displayTitle
        case .strongPassword(let password): password
        case .code(let entry): entry.username.isEmpty ? entry.displayTitle : "\(entry.displayTitle) · \(entry.username)"
        }
    }
}

private struct ThemedList: View {
    let model: PasswordSuggestionModel
    var body: some View { PasswordSuggestionList(model: model).browserAppearance(model.appearance) }
}

/// A borderless panel under the field. It never becomes key, so typing stays in the page.
@MainActor final class PasswordSuggestionPanel {
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private final class Host: NSHostingView<AnyView> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    let model = PasswordSuggestionModel()
    private var panel: Panel?
    private weak var parent: NSWindow?

    var isVisible: Bool { panel?.isVisible == true }

    func show(below field: NSRect, in parent: NSWindow) {
        let panel = self.panel ?? makePanel()
        panel.appearance = parent.effectiveAppearance
        if self.parent !== parent {
            self.parent?.removeChildWindow(panel)
            parent.addChildWindow(panel, ordered: .above)
            self.parent = parent
        }
        let size = panel.contentView?.fittingSize ?? .zero
        let screen = parent.screen?.visibleFrame ?? parent.frame
        var origin = NSPoint(x: field.minX, y: field.minY - OrivSpacing.xs - size.height)
        // Flip above the field when there isn't room below it.
        if origin.y < screen.minY { origin.y = field.maxY + OrivSpacing.xs }
        origin.x = min(max(origin.x, screen.minX), screen.maxX - size.width)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        if !panel.isVisible { panel.orderFront(nil) }
    }

    func hide() {
        // AppKit can hide a child before its parent closes or the watcher runs.
        model.items = []
        model.selected = nil
        model.hovered = nil
        guard let panel else { return }
        panel.parent?.removeChildWindow(panel)
        parent = nil
        panel.orderOut(nil)
    }

    /// Recomputes the size after the items change.
    func refit() {
        guard let panel, panel.isVisible, let size = panel.contentView?.fittingSize else { return }
        var frame = panel.frame
        frame.origin.y += frame.height - size.height
        frame.size = size
        panel.setFrame(frame, display: true)
    }

    private func makePanel() -> Panel {
        let panel = Panel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .utilityWindow
        panel.setAccessibilityIdentifier("passwordSuggestionPanel")
        let host = Host(rootView: AnyView(ThemedList(model: model)))
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
        self.panel = panel
        return panel
    }
}

/// Connects login forms in every tab to Oriv Passwords: suggestions on focus, filling after
/// Touch ID, strong passwords on sign-up forms, and save prompts after sending.
@MainActor final class PasswordAssistant: PasswordFormsHandler {
    static let shared = PasswordAssistant(passwords: .shared)

    let passwords: OrivPasswords
    let panel = PasswordSuggestionPanel()
    var openSettings: () -> Void = { PasswordsWindowPresenter.shared.show() }
    /// The appearance of the window showing a tab; set by the app.
    var appearance: (BrowserTab) -> BrowserAppearance = { _ in .system }
    private weak var tab: BrowserTab?
    private var focus: PasswordFormFocus?
    private var strongPassword: String?
    /// Escape or typing closes suggestions until the person focuses another field.
    private var dismissed = false
    /// A field was focused while the vault was still opening.
    private var waitsForVault = false
    private var lastFill: PasswordFillMemory?
    private var watcher: Timer?
    /// Whether typing goes to this page. Tests answer for windows that are never in front.
    var hasKeyboard: (WKWebView) -> Bool = { webView in
        guard let window = webView.window, window.isKeyWindow, NSApp.isActive, !webView.isHiddenOrHasHiddenAncestor,
              let responder = window.firstResponder as? NSView else { return false }
        return responder === webView || responder.isDescendant(of: webView)
    }

    init(passwords: OrivPasswords) {
        self.passwords = passwords
        panel.model.choose = { [weak self] in self?.choose($0) }
        panel.model.openSettings = { [weak self] in self?.hide(); self?.openSettings() }
    }

    func install() { PasswordForms.handler = self }

    // MARK: PasswordFormsHandler

    func passwordForms(_ forms: PasswordForms, in tab: BrowserTab, didFocus focus: PasswordFormFocus?) {
        guard let focus else {
            if self.tab === tab || self.tab == nil { clear() }
            return
        }
        let sameField = self.tab === tab && self.focus?.kind == focus.kind && self.focus?.origin == focus.origin
        if !sameField {
            if self.tab !== tab { hide() }
            dismissed = false
            strongPassword = nil
        }
        self.tab = tab
        self.focus = focus
        if dismissed { return }
        if sameField && panel.isVisible {
            if !position() { hide() }
        } else { present(automatic: true) }
        guard passwords.isEnabled, !passwords.isReady, !waitsForVault else { return }
        waitsForVault = true
        passwords.whenReady { [weak self] in
            guard let self else { return }
            waitsForVault = false
            // The person can be typing somewhere else by now.
            if !dismissed, !panel.isVisible, let webView = self.tab?.webViewIfLoaded, hasKeyboard(webView) { present(automatic: true) }
        }
    }

    func passwordForms(_ forms: PasswordForms, in tab: BrowserTab, didSubmit submission: PasswordFormSubmission) {
        passwords.submitted(submission, tabID: tab.id)
    }

    func passwordForms(_ forms: PasswordForms, in tab: BrowserTab, didPress key: PasswordFormKey) {
        guard self.tab === tab, panel.isVisible else { return }
        switch key {
        case .down: panel.model.move(1); tab.passwordForms.setSuggestionsOpen(true, selected: true)
        case .up: panel.model.move(-1); tab.passwordForms.setSuggestionsOpen(true, selected: true)
        case .escape: dismissed = true; hide()
        case .enter:
            if let index = panel.model.selected, panel.model.items.indices.contains(index) { choose(panel.model.items[index]) }
            else { dismissed = true; hide() }
        }
    }

    func passwordFormsDidType(_ forms: PasswordForms, in tab: BrowserTab) {
        guard self.tab === tab, waitsForVault || panel.isVisible else { return }
        dismissed = true
        hide()
    }

    // MARK: Showing

    /// From the toolbar key, the key inside the field or ⌥⇧⌘P. Returns false when Oriv Passwords
    /// has nothing for this field, so Apple Passwords can take over.
    func requestSuggestions(in tab: BrowserTab) -> Bool {
        guard passwords.isReady, let focus = tab.passwordForms.focus else { return false }
        if self.tab !== tab { clear() }
        self.tab = tab
        self.focus = focus
        dismissed = false
        return present(automatic: false)
    }

    @discardableResult private func present(automatic: Bool) -> Bool {
        guard let tab, let focus, passwords.isReady else { hide(); return false }
        var items: [PasswordSuggestion]
        let continuing = lastFill?.continues(focus.kind, in: tab, on: focus.origin)
        switch focus.kind {
        case .newPassword:
            // A generated password is saved the moment it's used, which private tabs never do.
            guard !tab.isPrivate else { hide(); return false }
            let password = strongPassword ?? PasswordGenerator.strongPassword()
            strongPassword = password
            items = [.strongPassword(password)]
        case .username, .password:
            items = passwords.entries(for: focus.origin).putting(first: continuing).map(PasswordSuggestion.login)
        case .code:
            items = passwords.codeEntries(for: focus.origin).map(PasswordSuggestion.code)
        }
        if automatic, focus.rect == nil || lastFill?.holdsBack(focus.kind, in: tab, on: focus.origin) == true { items = [] }
        guard !items.isEmpty else { hide(); return false }
        panel.model.items = items
        panel.model.hovered = nil
        panel.model.appearance = appearance(tab)
        // A lone strong password is preselected, so Return takes it. So is the login whose user
        // name just went into the page before this one.
        panel.model.selected = !automatic || focus.kind == .newPassword || continuing != nil ? 0 : nil
        guard position() else { hide(); return false }
        tab.passwordForms.setSuggestionsOpen(true, selected: panel.model.selected != nil)
        startWatching()
        return true
    }

    @discardableResult private func position() -> Bool {
        guard let tab, let focus, let webView = tab.webViewIfLoaded, let window = webView.window,
              window.isVisible, !webView.isHiddenOrHasHiddenAncestor else { return false }
        let field: NSRect
        if let rect = focus.rect {
            guard let local = Self.viewRect(for: rect, in: webView) else { return false }
            field = window.convertToScreen(webView.convert(local, to: nil))
        } else {
            // A field in a frame Oriv can't measure: show the list at the top of the page.
            let top = webView.obscuredContentInsets.top
            let anchor = NSRect(x: webView.bounds.midX - 150, y: webView.isFlipped ? top : webView.bounds.height - top,
                                width: 300, height: 0)
            field = window.convertToScreen(webView.convert(anchor, to: nil))
        }
        panel.show(below: field, in: window)
        return true
    }

    /// A field's CSS-pixel rect in the web view's own coordinates, or nil when it's scrolled out of view.
    static func viewRect(for rect: CGRect, in webView: WKWebView) -> NSRect? {
        let scale = webView.pageZoom * webView.magnification
        let top = webView.obscuredContentInsets.top
        var local = NSRect(x: rect.minX * scale, y: top + rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
        let visible = NSRect(x: 0, y: top, width: webView.bounds.width, height: webView.bounds.height - top)
        guard visible.intersects(local) else { return nil }
        if !webView.isFlipped { local.origin.y = webView.bounds.height - local.maxY }
        return local
    }

    private func startWatching() {
        guard watcher == nil else { return }
        // The page doesn't say when its tab is switched away or its window loses focus.
        watcher = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            MainActor.assumeIsolated {
                guard self.panel.isVisible, let webView = self.tab?.webViewIfLoaded, self.hasKeyboard(webView) else { self.hide(); return }
            }
        }
    }

    func hide() {
        if watcher != nil { tab?.passwordForms.setSuggestionsOpen(false) }
        watcher?.invalidate()
        watcher = nil
        panel.hide()
    }

    private func clear() {
        hide()
        tab = nil
        focus = nil
        strongPassword = nil
        dismissed = false
    }

    // MARK: Choosing

    private func choose(_ item: PasswordSuggestion) {
        guard let tab, let focus else { return }
        dismissed = true
        hide()
        let forms = tab.passwordForms
        switch item {
        case .login(let entry):
            Task { @MainActor in
                guard let credential = await passwords.credential(entry, for: focus.origin),
                      forms.focus?.origin == focus.origin else { return }
                if let filled = await forms.fill(username: credential.username, password: credential.password, origin: focus.origin) {
                    lastFill = PasswordFillMemory(tab: tab, origin: focus.origin, filled: filled, entry: entry.id)
                }
            }
        case .strongPassword(let password):
            Task { @MainActor in
                guard let username = await forms.fillNewPassword(password, origin: focus.origin) else { return }
                lastFill = PasswordFillMemory(tab: tab, origin: focus.origin, filled: .password)
                passwords.saveGenerated(password, username: username, origin: focus.origin, tabID: tab.id)
            }
        case .code(let entry):
            Task { @MainActor in
                guard let code = await passwords.oneTimeCode(entry, for: focus.origin),
                      forms.focus?.origin == focus.origin || forms.lastFocus?.origin == focus.origin else { return }
                _ = await forms.fillCode(code.code, origin: focus.origin, lastField: true)
            }
        }
    }
}
