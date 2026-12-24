import AppKit
import BrowserEngine
import OrivVault
import SwiftUI
import XCTest
@testable import PersonalBrowser

@MainActor private final class CountingPresence: PasswordPresence {
    var approves = true
    private(set) var requests: [String] = []
    let clock: TestClock
    init(clock: TestClock) { self.clock = clock }
    func verify(reason: String) async -> PresenceProof? {
        requests.append(reason)
        return approves ? PresenceProof(verifiedAt: clock.now) : nil
    }
}

private final class TestClock: @unchecked Sendable {
    var now = Date()
}

@MainActor final class PasswordsWindowTests: BackgroundUITestCase {
    private let clock = TestClock()

    private func makePasswords(_ presence: CountingPresence) async throws -> OrivPasswords {
        addTeardownBlock { @MainActor in
            PasswordForms.isEnabled = false
            PasswordForms.handler = nil
        }
        var configuration = OrivPasswords.Configuration.testing(presence: presence)
        let clock = clock
        configuration.now = { clock.now }
        let passwords = OrivPasswords(configuration)
        passwords.isEnabled = true
        try await eventually("vault opens") { passwords.isReady }
        return passwords
    }

    func testTheWindowShowsNothingUntilTouchIDAndLocksAgain() async throws {
        let presence = CountingPresence(clock: clock)
        let passwords = try await makePasswords(presence)
        let entry = try passwords.vault.add(VaultEdit(sites: ["https://github.com"], username: "octo", password: "pw", notes: "codes"))

        XCTAssertNil(passwords.details(entry.id))
        let locked = await passwords.reveal(entry)
        XCTAssertNil(locked)
        XCTAssertNil(passwords.add(VaultEdit(title: "Note"), kind: .note))
        XCTAssertThrowsError(try passwords.importPlan(for: Data("name,url,username,password\n".utf8)))
        XCTAssertTrue(presence.requests.isEmpty, "nothing asks for Touch ID before the window is unlocked")

        presence.approves = false
        let declined = await passwords.unlockWindow()
        XCTAssertFalse(declined)
        XCTAssertFalse(passwords.isWindowUnlocked)

        presence.approves = true
        let unlocked = await passwords.unlockWindow()
        XCTAssertTrue(unlocked)
        XCTAssertEqual(passwords.details(entry.id)?.notes, "codes")
        let password = await passwords.reveal(entry)
        XCTAssertEqual(password, "pw")
        XCTAssertEqual(presence.requests.count, 2, "one declined unlock, one unlock; revealing reuses the fresh check")

        passwords.lockWindow()
        XCTAssertNil(passwords.details(entry.id))
        let afterLock = await passwords.reveal(entry)
        XCTAssertNil(afterLock)
    }

    func testRevealingAsksAgainAfterAMinute() async throws {
        let presence = CountingPresence(clock: clock)
        let passwords = try await makePasswords(presence)
        let entry = try passwords.vault.add(VaultEdit(sites: ["https://github.com"], username: "octo", password: "pw"))
        _ = await passwords.unlockWindow()
        clock.now += 30
        _ = await passwords.reveal(entry)
        XCTAssertEqual(presence.requests.count, 1)
        clock.now += 40
        let again = await passwords.reveal(entry)
        XCTAssertEqual(again, "pw")
        XCTAssertEqual(presence.requests.count, 2)
        XCTAssertTrue(presence.requests.last?.contains("github.com") == true)
        XCTAssertNotNil(passwords.details(entry.id), "notes stay readable while the window is unlocked")
    }

    func testAddingEditingAndDeletingFromTheWindow() async throws {
        let passwords = try await makePasswords(CountingPresence(clock: clock))
        _ = await passwords.unlockWindow()

        var draft = PasswordDraft(kind: .login)
        XCTAssertFalse(draft.canSave)
        XCTAssertFalse(draft.isDirty)
        draft.username = "octo"
        draft.password = "first"
        draft.sites = ["github.com", "gist.github.com"]
        XCTAssertTrue(draft.canSave)
        XCTAssertTrue(draft.isDirty)
        let login = try XCTUnwrap(passwords.add(draft.edit, kind: draft.kind))
        XCTAssertEqual(login.sites, ["https://github.com", "https://gist.github.com"])
        XCTAssertEqual(login.title, "github.com")
        XCTAssertEqual(passwords.entries(for: URL(string: "https://github.com/login")!).map(\.id), [login.id])

        var edit = PasswordDraft(entry: login, password: "first", notes: "")
        XCTAssertFalse(edit.isDirty)
        XCTAssertEqual(edit.sites, ["github.com", "gist.github.com"])
        edit.password = "second"
        edit.sites.append("not a website")
        XCTAssertEqual(edit.invalidSites, ["not a website"])
        edit.sites.removeLast()
        XCTAssertTrue(passwords.update(login, with: edit.edit))
        let entry = try XCTUnwrap(passwords.vault.entry(login.id))
        let revealed = await passwords.reveal(entry)
        XCTAssertEqual(revealed, "second")
        XCTAssertEqual(passwords.details(login.id)?.passwordChanges.count, 1)
        let old = await passwords.revealHistory(entry, at: 0)
        XCTAssertEqual(old, "first")

        var note = PasswordDraft(kind: .note)
        XCTAssertTrue(note.sites.isEmpty)
        note.notes = "Router: hunter2"
        let saved = try XCTUnwrap(passwords.add(note.edit, kind: .note))
        XCTAssertEqual(saved.kind, .note)
        XCTAssertTrue(passwords.entries(for: URL(string: "https://github.com")!).allSatisfy { $0.kind == .login })

        XCTAssertTrue(passwords.moveToRecentlyDeleted(saved))
        XCTAssertFalse(passwords.vault.entries.contains { $0.id == saved.id })
        XCTAssertTrue(passwords.restore(saved))
        XCTAssertTrue(passwords.vault.entries.contains { $0.id == saved.id })
    }

    func testImportingThroughTheWindow() async throws {
        let passwords = try await makePasswords(CountingPresence(clock: clock))
        _ = await passwords.unlockWindow()
        try passwords.vault.add(VaultEdit(sites: ["https://github.com"], username: "octo", password: "old"))
        let csv = """
        Title,URL,Username,Password,Notes,OTPAuth
        GitHub,https://github.com,octo,new,,otpauth://totp/x
        Example,https://example.com,ann,pw,,
        ,https://nopass.example,bo,,,
        """
        let plan = try passwords.importPlan(for: Data(csv.utf8))
        XCTAssertEqual(plan.new.count, 1)
        XCTAssertEqual(plan.conflicts.count, 1)
        XCTAssertEqual(PasswordImportText.skippedLines(plan.file).count, 2)
        let result = try XCTUnwrap(passwords.apply(plan, replacingConflicts: true))
        XCTAssertEqual(result, VaultImportResult(added: 1, updated: 1))
        XCTAssertEqual(PasswordImportText.summary(result), "Added 1 item and updated 1 password.")
        XCTAssertEqual(passwords.vault.entries.count, 2)

        XCTAssertThrowsError(try passwords.importPlan(for: Data(#"{"encrypted": true}"#.utf8))) {
            XCTAssertTrue(PasswordImportText.message(for: $0).contains("encrypted"))
        }
        XCTAssertThrowsError(try passwords.importPlan(for: Data("hello".utf8))) {
            XCTAssertTrue(PasswordImportText.message(for: $0).hasPrefix("Oriv couldn’t read this file."))
        }
    }

    func testThePresenterLocksAfterALongTimeInTheBackground() async throws {
        let passwords = try await makePasswords(CountingPresence(clock: clock))
        let presenter = PasswordsWindowPresenter(passwords: passwords)
        _ = await passwords.unlockWindow()
        let now = Date()
        presenter.resignedActiveAt = now.addingTimeInterval(-60)
        presenter.returnedToForeground(now: now)
        XCTAssertTrue(passwords.isWindowUnlocked, "a short trip away keeps the window open")
        presenter.resignedActiveAt = now.addingTimeInterval(-PasswordsWindowPresenter.backgroundLockDelay)
        let generation = presenter.state.maskGeneration
        presenter.returnedToForeground(now: now)
        XCTAssertFalse(passwords.isWindowUnlocked)
        XCTAssertGreaterThan(presenter.state.maskGeneration, generation)
    }

    func testThePresenterLocksInTheBackgroundWithoutAReturn() async throws {
        let passwords = try await makePasswords(CountingPresence(clock: clock))
        let presenter = PasswordsWindowPresenter(passwords: passwords)
        _ = await passwords.unlockWindow()
        presenter.wentToBackground(lockingAfter: 0.05)
        try await eventually("the window locks by itself") { !passwords.isWindowUnlocked }
        _ = await passwords.unlockWindow()
        presenter.wentToBackground(lockingAfter: 0.2)
        presenter.returnedToForeground()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(passwords.isWindowUnlocked, "coming back in time cancels the lock")
    }

    func testTurningOffLocksTheWindow() async throws {
        let passwords = try await makePasswords(CountingPresence(clock: clock))
        _ = await passwords.unlockWindow()
        passwords.isEnabled = false
        XCTAssertFalse(passwords.isWindowUnlocked)
        let reopened = await passwords.unlockWindow()
        XCTAssertFalse(reopened, "a vault that's off can't be unlocked")
    }

    func testSearchMatchesTitlesUserNamesAndSites() throws {
        let vault = Vault(storage: MemoryVaultStorage())
        try vault.unlock(with: .generate())
        let entry = try vault.add(VaultEdit(title: "Work", sites: ["https://github.com"], username: "octo@example.com", password: "pw"))
        for query in ["", "work", "OCTO", "github", "  git  "] { XCTAssertTrue(entry.matches(query), query) }
        XCTAssertFalse(entry.matches("gitlab"))
        XCTAssertEqual(entry.subtitle, "octo@example.com")
        let note = try vault.add(VaultEdit(notes: "x"), kind: .note)
        XCTAssertEqual(note.displayTitle, "Untitled Note")
        XCTAssertEqual(note.subtitle, "Secure note")
    }

    func testCopiedPasswordsAreConcealedFromClipboardManagers() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("oriv-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        SecretPasteboard.copy("pw", secret: true, pasteboard: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), "pw")
        XCTAssertNotNil(pasteboard.data(forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")))
        SecretPasteboard.copy("octo", secret: false, pasteboard: pasteboard)
        XCTAssertNil(pasteboard.data(forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")))
    }
}

extension PasswordsWindowTests {
    private func openEditor(_ kind: VaultItem.Kind) async throws -> PasswordsWindowPresenter {
        let passwords = try await makePasswords(CountingPresence(clock: clock))
        _ = await passwords.unlockWindow()
        XCTAssertFalse(PasswordsExchange.shared.isReceiving)
        XCTAssertFalse(PasswordsExchange.shared.hasPending)
        let presenter = PasswordsWindowPresenter(passwords: passwords)
        presenter.state.newItemRequest = kind
        presenter.show()
        let window = try XCTUnwrap(presenter.window)
        window.setContentSize(NSSize(width: 1000, height: 1250))
        addTeardownBlock { @MainActor in presenter.window?.close() }
        XCTAssertTrue(BackgroundUIMode.isOutsideAllScreens(window.frame))
        try await eventually("editor opens") { window.field(.title) != nil }
        XCTAssertNil(window.attachedSheet)
        return presenter
    }

    func testDismissedFieldCannotReadOrReplaceTheNextPassword() throws {
        let state = PasswordsWindowState()
        state.beginEditing(PasswordDraft(kind: .login))
        let field = state.binding(for: try XCTUnwrap(state.editID)).password
        field.wrappedValue = "first"
        XCTAssertEqual(field.wrappedValue, "first")
        state.endEditing()
        XCTAssertEqual(field.wrappedValue, "")
        state.beginEditing(PasswordDraft(kind: .login))
        let next = state.binding(for: try XCTUnwrap(state.editID)).password
        next.wrappedValue = "second"
        field.wrappedValue = "late"
        XCTAssertEqual(field.wrappedValue, "")
        XCTAssertEqual(next.wrappedValue, "second")
    }

    func testSaveFirstLoginInWindow() async throws {
        let presenter = try await openEditor(.login)
        let window = try XCTUnwrap(presenter.window)
        let passwords = presenter.passwords
        try window.type("Example", in: .title)
        try window.type("reader", in: .username)
        try window.type("sample", in: .password)
        try window.type("JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP", in: .code)
        try window.type("example.com", in: .website(0))
        try await window.press("passwordsAddWebsiteButton")
        try await eventually("second website") { window.field(.website(1)) != nil }
        try window.type("login.example.com", in: .website(1))
        try window.save()
        try await eventually("editor closes") { window.field(.title) == nil }
        XCTAssertEqual(passwords.vault.entries.count, 1)
        let login = try XCTUnwrap(passwords.vault.entries.first)
        XCTAssertEqual(login.title, "Example")
        XCTAssertEqual(login.username, "reader")
        XCTAssertTrue(login.hasOneTimeCode)
        XCTAssertEqual(login.sites, ["https://example.com", "https://login.example.com"])
        let revealed = await passwords.reveal(login)
        XCTAssertEqual(revealed, "sample")
    }

    func testSaveNoteWithTextEditorActiveAndSaveTwice() async throws {
        let presenter = try await openEditor(.note)
        let window = try XCTUnwrap(presenter.window)
        let passwords = presenter.passwords
        try window.type("Home", in: .title)
        let notes = try XCTUnwrap(window.views(try XCTUnwrap(window.contentView)).compactMap { $0 as? NSTextView }
            .first { $0.isEditable && !$0.isFieldEditor })
        XCTAssertTrue(window.makeFirstResponder(notes))
        notes.insertText("First line\nSecond line", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertTrue(window.firstResponder === notes)
        try window.save(twice: true)
        try await eventually("note saved") { window.field(.title) == nil }
        XCTAssertEqual(passwords.vault.entries.count, 1)
        let note = try XCTUnwrap(passwords.vault.entries.first)
        XCTAssertEqual(note.kind, .note)
        XCTAssertEqual(passwords.details(note.id)?.notes, "First line\nSecond line")
    }

    func testSaveWithEachLoginFieldActive() async throws {
        let presenter = try await openEditor(.login)
        let window = try XCTUnwrap(presenter.window)
        let passwords = presenter.passwords
        try window.type("Example", in: .title)
        try await window.press("togglePassword")
        try await eventually("password hidden") { window.field(.password) is NSSecureTextField }
        try window.type("first", in: .password)
        try window.save()
        try await eventually("first entry selected") { window.marker("passwordsEditButton") != nil }
        let id = try XCTUnwrap(passwords.vault.entries.first?.id)

        let edits: [(EditorField, String)] = [
            (.password, "second"), (.username, "reader"),
            (.code, "JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP"), (.title, "Work")
        ]
        for (field, text) in edits {
            try await window.press("passwordsEditButton")
            try await eventually("editing selected entry") { window.field(field) != nil }
            if field == .password {
                try await window.press("togglePassword")
                try await eventually("password shown") {
                    window.field(field) != nil && !(window.field(field) is NSSecureTextField)
                }
            }
            let editor = try window.type(text, in: field)
            if field == .title {
                editor.setMarkedText("日", selectedRange: NSRange(location: 1, length: 0),
                                     replacementRange: NSRange(location: text.utf16.count, length: 0))
                XCTAssertTrue(editor.hasMarkedText())
            }
            try window.save()
            try await eventually("edit finished") { window.field(field) == nil }
        }
        XCTAssertEqual(passwords.vault.entries.count, 1)
        let entry = try XCTUnwrap(passwords.vault.entry(id))
        XCTAssertEqual(entry.title, "Work日")
        XCTAssertEqual(entry.username, "reader")
        XCTAssertTrue(entry.hasOneTimeCode)
        let password = await passwords.reveal(entry)
        XCTAssertEqual(password, "second")
    }

    func testDiscardAndLockWhileEditing() async throws {
        let presenter = try await openEditor(.login)
        let window = try XCTUnwrap(presenter.window)
        let passwords = presenter.passwords
        try window.type("discard", in: .password)
        try window.cancel()
        try await window.confirm("Discard Changes")
        try await eventually("discarded") { window.attachedSheet == nil && window.field(.title) == nil }
        XCTAssertTrue(passwords.vault.entries.isEmpty)
        presenter.state.newItemRequest = .login
        try await eventually("editing before lock") { window.field(.password) != nil }
        try window.type("secret", in: .password)
        let field = presenter.state.binding(for: try XCTUnwrap(presenter.state.editID)).password
        XCTAssertEqual(field.wrappedValue, "secret")
        presenter.lock()
        XCTAssertTrue(field.wrappedValue.isEmpty)
        window.layoutEditor()
        try await eventually("locked") { window.field(.password) == nil }
        _ = await passwords.unlockWindow()
        presenter.state.newItemRequest = .login
        try await eventually("fresh edit") { window.field(.password) != nil }
        XCTAssertEqual(window.field(.password)?.stringValue, "")
        try window.cancel()
        try await eventually("clean edit needs no confirmation") { window.field(.title) == nil }
        XCTAssertTrue(passwords.vault.entries.isEmpty)
    }

    func testDeleteWhileEditing() async throws {
        let presenter = try await openEditor(.login)
        let window = try XCTUnwrap(presenter.window)
        let passwords = presenter.passwords
        try window.type("delete", in: .password)
        try window.save()
        let id = try XCTUnwrap(passwords.vault.entries.first?.id)
        try await window.press("passwordsEditButton")
        try await eventually("editing login") { window.field(.username) != nil }
        try window.type("change", in: .username)
        XCTAssertNil(window.attachedSheet)
        try await window.press("passwordsDeleteButton")
        try await window.confirm("Delete")
        try await eventually("deleted") { passwords.vault.recentlyDeleted.count == 1 && window.field(.title) == nil }
        XCTAssertEqual(passwords.vault.recentlyDeleted.first?.id, id)
        XCTAssertTrue(passwords.vault.entries.isEmpty)
    }

    func testSetupLinkWaitsForSaveAndImportClosesEditor() async throws {
        let presenter = try await openEditor(.login)
        let window = try XCTUnwrap(presenter.window)
        let setup = PasswordsCodeSetup.shared
        let present = setup.present
        setup.present = {}
        defer { setup.present = present; _ = setup.take() }
        try window.type("Example", in: .title)
        let link = try XCTUnwrap(URL(string: "otpauth://totp/Example?secret=JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP"))
        XCTAssertTrue(setup.receive(link))
        window.layoutEditor()
        XCTAssertNotNil(setup.pending)
        XCTAssertNil(window.attachedSheet)
        try window.save()
        try await eventually("setup link taken") { setup.pending == nil && window.attachedSheet != nil }
        try window.cancel()
        try await eventually("review dismissed") { window.attachedSheet == nil }
        presenter.state.newItemRequest = .login
        try await eventually("new edit") { window.field(.password) != nil }
        try window.type("unsaved", in: .password)
        presenter.state.importRequested = true
        window.layoutEditor()
        try await eventually("import replaces edit") { window.field(.title) == nil && window.attachedSheet != nil }
        XCTAssertEqual(presenter.passwords.vault.entries.count, 1)
        try window.cancel()
        try await eventually("import dismissed") { window.attachedSheet == nil }
    }
}

private enum EditorField: Equatable {
    case title, username, password, code, website(Int)
}

@MainActor private extension NSWindow {
    func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }

    func field(_ id: EditorField) -> NSTextField? {
        guard let contentView else { return nil }
        let fields = views(contentView).compactMap { $0 as? NSTextField }.filter(\.isEditable)
        switch id {
        case .title: return fields.first { ["GitHub", "Wi-Fi at home"].contains($0.placeholderString ?? "") }
        case .username: return fields.first { $0.placeholderString == "Email or user name" }
        case .password: return fields.first { $0.placeholderString == "Password" }
        case .code: return fields.first { $0.placeholderString == PasswordsCodeText.fieldPrompt }
        case .website(let index):
            let sites = fields.filter { $0.placeholderString == "example.com" }
                .sorted { $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY }
            return sites.dropFirst(index).first
        }
    }

    @discardableResult
    func type(_ value: String, in id: EditorField) throws -> NSTextView {
        let control = try XCTUnwrap(field(id), String(describing: id))
        XCTAssertTrue(makeFirstResponder(control))
        let editor = try XCTUnwrap(control.currentEditor() as? NSTextView)
        XCTAssertTrue(firstResponder === editor)
        editor.insertText(value, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        return editor
    }

    func marker(_ name: String) -> NSView? {
        let roots = [contentView].compactMap { $0 } + (toolbar?.items.compactMap(\.view) ?? [])
        return roots.flatMap(views).first { $0.identifier?.rawValue == name && !$0.bounds.isEmpty }
    }

    func layoutEditor() {
        contentView?.layoutSubtreeIfNeeded()
        displayIfNeeded()
    }

    func save(twice: Bool = false) throws { try shortcut("\r", code: 36, modifiers: .command, twice: twice) }
    func cancel() throws { try (attachedSheet ?? self).shortcut("\u{1b}", code: 53, modifiers: []) }

    private func shortcut(_ key: String, code: UInt16, modifiers: NSEvent.ModifierFlags, twice: Bool = false) throws {
        layoutEditor()
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber, context: nil,
            characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
        XCTAssertTrue(performKeyEquivalent(with: event))
        if twice { _ = performKeyEquivalent(with: event) }
        layoutEditor()
    }

    func confirm(_ name: String) async throws {
        func button() -> NSButton? {
            attachedSheet?.contentView.flatMap { views($0).compactMap { $0 as? NSButton }.first { $0.title == name } }
        }
        try await eventually(name) { button() != nil }
        try XCTUnwrap(button()).performClick(nil)
        layoutEditor()
    }

    func press(_ name: String) async throws {
        layoutEditor()
        try await eventually(name) { self.marker(name) != nil }
        let marker = try XCTUnwrap(marker(name))
        let point = marker.convert(NSPoint(x: marker.bounds.midX, y: marker.bounds.midY), to: nil)
        let root = try XCTUnwrap(contentView?.superview)
        if let button = views(root).compactMap({ $0 as? NSButton }).first(where: {
            !$0.isHiddenOrHasHiddenAncestor && $0.convert($0.bounds, to: nil).contains(point)
        }) {
            button.performClick(nil)
        } else {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSApp.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)))
            }
        }
        layoutEditor()
    }
}
