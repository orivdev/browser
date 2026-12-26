import BrowserEngine
import OrivVault
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit

/// Connects login forms in every tab to Oriv Passwords on iPhone: a strip above the keyboard
/// with saved logins or a strong password, filling after Face ID, and save prompts after sending.
/// The strip never shows a saved password.
@MainActor @Observable final class MobilePasswordAssistant: PasswordFormsHandler {
    static let shared = MobilePasswordAssistant(passwords: .shared)

    /// The Passwords list opened from the strip, ready to fill the field the person left.
    struct Picker: Identifiable, Equatable {
        let id = UUID()
        let tabID: UUID
        let origin: URL
        /// The page as it was then, for reading a QR code.
        var page: (() -> WKWebView?)? = nil
        static func == (one: Self, other: Self) -> Bool { one.id == other.id }
        var host: String { origin.host(percentEncoded: false).map(OrivPasswords.SavePrompt.displayHost) ?? "this website" }
    }

    let passwords: OrivPasswords
    /// What the strip offers. Empty while it's hidden.
    private(set) var items: [PasswordSuggestion] = []
    /// The tab the strip belongs to.
    private(set) var tabID: UUID?
    /// Counts fills, so the strip and picker can confirm them with a haptic.
    private(set) var fills = 0
    /// Set when the person taps Passwords… in the strip.
    var picker: Picker?
    /// Something is being added or edited in the Passwords list.
    @ObservationIgnored var isEditing = false {
        didSet {
            guard !isEditing, !waiting.isEmpty else { return }
            let pages = waiting
            waiting = []
            Task { pages.forEach(afterEditing) }
        }
    }
    @ObservationIgnored private var waiting: [() -> Void] = []

    /// A page from outside closes whatever covers the browser, so it waits until the person has saved or
    /// cancelled what they're writing.
    func afterEditing(_ show: @escaping () -> Void) {
        if isEditing { waiting.append(show) } else { show() }
    }

    @ObservationIgnored private weak var tab: BrowserTab?
    @ObservationIgnored private var focus: PasswordFormFocus?
    @ObservationIgnored private var strongPassword: String?
    /// ✕ or typing closes the strip until the person focuses another field.
    @ObservationIgnored private var dismissed = false
    /// A field was focused while the vault was still opening.
    @ObservationIgnored private var waitsForVault = false
    @ObservationIgnored private var lastFill: PasswordFillMemory?

    init(passwords: OrivPasswords) { self.passwords = passwords }

    func install() { PasswordForms.handler = self }

    func isShowing(in tab: BrowserTab?) -> Bool {
        guard let tab, tab.id == tabID else { return false }
        return !items.isEmpty
    }

    // MARK: PasswordFormsHandler

    func passwordForms(_ forms: PasswordForms, in tab: BrowserTab, didFocus focus: PasswordFormFocus?) {
        guard let focus else {
            if self.tab === tab || self.tab == nil { clear() }
            return
        }
        // The page reports the field again as it scrolls; only another field resets the strip.
        let sameField = self.tab === tab && self.focus?.kind == focus.kind && self.focus?.origin == focus.origin
            && self.focus?.isMainFrame == focus.isMainFrame
        self.tab = tab
        self.focus = focus
        guard !sameField else { return }
        dismissed = false
        strongPassword = nil
        present()
        guard passwords.isEnabled, !passwords.isReady, !waitsForVault else { return }
        waitsForVault = true
        passwords.whenReady { [weak self] in
            self?.waitsForVault = false
            self?.present()
        }
    }

    func passwordForms(_ forms: PasswordForms, in tab: BrowserTab, didSubmit submission: PasswordFormSubmission) {
        passwords.submitted(submission, tabID: tab.id)
    }

    /// The page hands keys to Oriv only while it's told suggestions are open, which the iPhone
    /// never does, so arrow keys on a hardware keyboard stay with the page.
    func passwordForms(_ forms: PasswordForms, in tab: BrowserTab, didPress key: PasswordFormKey) {}

    func passwordFormsDidType(_ forms: PasswordForms, in tab: BrowserTab) {
        guard self.tab === tab, waitsForVault || !items.isEmpty else { return }
        dismiss()
    }

    // MARK: Showing

    private func present() {
        guard let tab, let focus, passwords.isReady, !dismissed,
              lastFill?.holdsBack(focus.kind, in: tab, on: focus.origin) != true else { hide(); return }
        switch focus.kind {
        case .newPassword:
            // A generated password is saved the moment it's used, which private tabs never do.
            guard !tab.isPrivate else { hide(); return }
            let password = strongPassword ?? PasswordGenerator.strongPassword()
            strongPassword = password
            items = [.strongPassword(password)]
        case .username, .password:
            let continuing = lastFill?.continues(focus.kind, in: tab, on: focus.origin)
            items = passwords.entries(for: focus.origin).putting(first: continuing).map(PasswordSuggestion.login)
        case .code:
            items = passwords.codeEntries(for: focus.origin).map(PasswordSuggestion.code)
        }
        tabID = items.isEmpty ? nil : tab.id
    }

    /// ✕ in the strip: the address bar comes back until another field is focused.
    func dismiss() {
        dismissed = true
        hide()
    }

    func hide() {
        if !items.isEmpty { items = [] }
        if tabID != nil { tabID = nil }
    }

    private func clear() {
        hide()
        tab = nil
        focus = nil
        strongPassword = nil
        dismissed = false
    }

    // MARK: Choosing

    func choose(_ item: PasswordSuggestion) {
        guard let tab, let focus else { return }
        dismissed = true
        hide()
        let forms = tab.passwordForms
        switch item {
        case .login(let entry):
            Task { @MainActor in
                guard let credential = await passwords.credential(entry, for: focus.origin) else { return }
                // Face ID can take the keyboard away, so the field may have lost focus by now.
                if let filled = await forms.fillLastField(username: credential.username, password: credential.password, origin: focus.origin) {
                    lastFill = PasswordFillMemory(tab: tab, origin: focus.origin, filled: filled, entry: entry.id)
                    fills += 1
                }
            }
        case .strongPassword(let password):
            Task { @MainActor in
                guard let username = await forms.fillNewPassword(password, origin: focus.origin) else { return }
                lastFill = PasswordFillMemory(tab: tab, origin: focus.origin, filled: .password)
                fills += 1
                passwords.saveGenerated(password, username: username, origin: focus.origin, tabID: tab.id)
            }
        case .code(let entry):
            Task { @MainActor in
                guard let code = await passwords.oneTimeCode(entry, for: focus.origin) else { return }
                // Face ID can take the keyboard away, so the field may have lost focus by now.
                if await forms.fillCode(code.code, origin: focus.origin, lastField: true) { fills += 1 }
            }
        }
    }

    /// Passwords… in the strip: the full list, with this site's logins first.
    func openPicker() {
        guard let tab, let origin = focus?.origin ?? tab.passwordForms.lastFocus?.origin else { return }
        dismissed = true
        hide()
        picker = Picker(tabID: tab.id, origin: origin, page: tab.pageAsItIs)
    }

    /// Logins the picker offers to fill.
    func pickerEntries(_ picker: Picker) -> [VaultEntry] { passwords.entries(for: picker.origin) }

    /// Fills a login picked in the Passwords list into the field the person left. Asks for
    /// Face ID first, while the list is still showing.
    func fill(_ entry: VaultEntry, from picker: Picker, in tabs: [BrowserTab]) async -> Bool {
        guard let tab = tabs.first(where: { $0.id == picker.tabID }),
              let credential = await passwords.credential(entry, for: picker.origin) else { return false }
        guard let filled = await tab.passwordForms.fillLastField(username: credential.username, password: credential.password,
                                                                 origin: picker.origin) else { return false }
        lastFill = PasswordFillMemory(tab: tab, origin: picker.origin, filled: filled, entry: entry.id)
        fills += 1
        return true
    }
}

extension BrowserTab {
    /// This tab's web view, for as long as it shows the page it shows now. A site can change the address and
    /// what is on the page without loading a document, so the address counts too.
    var pageAsItIs: () -> WKWebView? {
        let revision = documentRevision, view = webViewIfLoaded, address = view?.url
        return { [weak self, weak view] in
            // The web view's address is the newest. The tab's lets a screen notice that it changed.
            guard let self, let view, webViewIfLoaded === view, documentRevision == revision, url == address, view.url == address,
                  !isLoading, !view.isLoading, errorMessage == nil else { return nil }
            return view
        }
    }
}

/// Copies passwords so they stay on this iPhone, out of Universal Clipboard, and clear after 90 seconds.
@MainActor enum SecretPasteboard {
    /// Always true: iOS doesn’t say whether the clipboard took it.
    @discardableResult
    static func copy(_ text: String, secret: Bool, expires: Bool = true) -> Bool {
        var options: [UIPasteboard.OptionsKey: Any] = [:]
        if secret {
            options[.localOnly] = true
            if expires { options[.expirationDate] = Date.now.addingTimeInterval(90) }
        }
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]], options: options)
        return true
    }
}
