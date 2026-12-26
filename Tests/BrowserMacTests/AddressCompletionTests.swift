import AppKit
import BrowserCore
import BrowserEngine
import Observation
import SwiftUI
import XCTest
@testable import PersonalBrowser

@MainActor @Observable private final class CompletionState {
    var text = ""
    var editing = false
    var completion: String?
    var focus = 0
    var inlineActive = false
}
private struct CompletionFixture: View {
    @Bindable var state: CompletionState
    var body: some View {
        AddressField(text: $state.text, isEditing: $state.editing, focusRequest: state.focus,
                     submit: { true }, cancel: {}, completion: state.completion,
                     onInlineCompletionChange: { state.inlineActive = $0 }).frame(width: 500, height: 36)
    }
}
@MainActor final class AddressCompletionTests: BackgroundUITestCase {
    private func sendKey(_ code: UInt16, characters: String, window: NSWindow) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        NSApp.sendEvent(event)
    }
    func testSuggestionsStayOnScreenWhileTheNextKeystrokeIsMatched() async throws {
        let session = BrowserSession(dataStore: .nonPersistent(), settings: BrowserSettings(defaults: nil))
        defer { session.shutdown() }
        _ = session.importBookmarks([Bookmark(title: "Example saved", url: URL(string: "https://example.test/saved")!)])
        let model = AddressSuggestions()
        await model.update("exa", session: session, isPrivate: false)
        XCTAssertEqual(model.rows.map(\.source), [.bookmark, .search])
        XCTAssertEqual(model.completion, "example.test")

        // Run the next keystroke's update up to its off-main lookup. The
        // popover used to collapse to its search row here, then refill.
        let next = Task { await model.update("exam", session: session, isPrivate: false) }
        await Task.yield()
        XCTAssertEqual(model.query, "exam")
        XCTAssertEqual(model.rows.map(\.source), [.bookmark, .search])
        XCTAssertEqual(model.rows.last?.url, session.settings.searchEngine.searchURL("exam"))
        XCTAssertEqual(model.completion, "example.test")
        await next.value
        XCTAssertEqual(model.rows.map(\.source), [.bookmark, .search])
        XCTAssertEqual(model.rows.last?.url, session.settings.searchEngine.searchURL("exam"))

        await model.update("", session: session, isPrivate: false)
        XCTAssertTrue(model.rows.isEmpty)
        XCTAssertNil(model.completion)
    }
    func testCompletionPreservesTheTypedUTF16PrefixAcrossEquivalentSpellings() async throws {
        let state = CompletionState()
        let window = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 600, height: 100),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; defer { window.close() }
        window.contentViewController = NSHostingController(rootView: CompletionFixture(state: state))
        BackgroundUIMode.show(window)
        state.focus += 1
        try await eventually("address editor focused") { window.firstResponder is PrivacyAddressEditor }
        let editor = try XCTUnwrap(window.firstResponder as? PrivacyAddressEditor)
        let typed = "אב👩🏽‍💻e\u{301}"
        editor.insertText(typed, replacementRange: editor.selectedRange())
        state.completion = typed.precomposedStringWithCanonicalMapping + ".test"
        try await eventually("suffix offered") { editor.inlineCompletionRange != nil }
        XCTAssertEqual(Array(editor.string.utf16), Array((typed + ".test").utf16))
        XCTAssertEqual(editor.selectedRange(), NSRange(location: typed.utf16.count, length: 5))
        try sendKey(51, characters: "\u{7f}", window: window)
        XCTAssertEqual(Array(editor.string.utf16), Array(typed.utf16))
    }

    func testKeysTypedRightAfterFocusAreKept() async throws {
        let state = CompletionState()
        let window = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 600, height: 100),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; defer { window.close() }
        window.contentViewController = NSHostingController(rootView: CompletionFixture(state: state))
        BackgroundUIMode.show(window)
        func field(in view: NSView) -> FocusAwareAddressField? {
            (view as? FocusAwareAddressField) ?? view.subviews.lazy.compactMap { field(in: $0) }.first
        }
        var found: FocusAwareAddressField?
        try await eventually("the address field") { found = window.contentView.flatMap(field); return found != nil }
        // A quick typist's first key can be handled in the same moment the field gets its focus.
        XCTAssertTrue(window.makeFirstResponder(found))
        let editor = try XCTUnwrap(window.firstResponder as? PrivacyAddressEditor)
        editor.insertText("e", replacementRange: editor.selectedRange())
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 1, length: 0), "The typed letter must not be selected")
        editor.insertText("x", replacementRange: editor.selectedRange())
        XCTAssertEqual(state.text, "ex")
        state.completion = "example.test"
        try await eventually("suffix offered") { editor.inlineCompletionRange == NSRange(location: 2, length: 10) }

        // Without a key in between, the whole address is still selected.
        window.makeFirstResponder(nil)
        state.completion = nil
        try await eventually("editing ended") { found?.currentEditor() == nil }
        XCTAssertTrue(window.makeFirstResponder(found))
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(found?.currentEditor()?.selectedRange, NSRange(location: 0, length: 2))

        // The same letter again leaves the same text, but it was still typed.
        window.makeFirstResponder(nil)
        state.text = "e"
        try await eventually("the short address is shown") { found?.currentEditor() == nil && found?.editingText == "e" }
        XCTAssertTrue(window.makeFirstResponder(found))
        let again = try XCTUnwrap(window.firstResponder as? PrivacyAddressEditor)
        again.insertText("e", replacementRange: NSRange(location: 0, length: 1))
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(again.string, "e")
        XCTAssertEqual(again.selectedRange(), NSRange(location: 1, length: 0), "The typed letter must not be selected")
    }

    func testInlineSuffixSelectionAcceptanceAndDeletionSuppression() async throws {
        let state = CompletionState()
        let window = BackgroundUIMode.Window(contentRect: NSRect(x: 0,y: 0,width: 600,height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; defer { window.close() }
        window.contentViewController = NSHostingController(rootView: CompletionFixture(state: state))
        BackgroundUIMode.show(window)
        state.focus += 1
        try await Task.sleep(for: .milliseconds(150))
        let editor = try XCTUnwrap(window.firstResponder as? PrivacyAddressEditor)
        editor.insertText("exa", replacementRange: editor.selectedRange())
        state.completion = "example.test"
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(editor.string, "example.test")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 3, length: 9))
        XCTAssertEqual(editor.inlineCompletionRange, NSRange(location: 3, length: 9))
        XCTAssertTrue(state.inlineActive, "Tab chip state should be active while inline completion is offered")
        try sendKey(51, characters: "\u{7f}", window: window)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(editor.string, "exa", "Backspace must not re-complete")
        XCTAssertEqual(state.text, "exa")
        XCTAssertNil(editor.inlineCompletionRange)
        XCTAssertFalse(state.inlineActive)
        editor.insertText("m", replacementRange: editor.selectedRange())
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(editor.string, "example.test")
        XCTAssertEqual(editor.inlineCompletionRange, NSRange(location: 4, length: 8))
        XCTAssertTrue(state.inlineActive)
        try sendKey(124, characters: String(UnicodeScalar(NSRightArrowFunctionKey)!), window: window)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(state.text, "example.test")
        XCTAssertEqual(editor.selectedRange().length, 0)
        XCTAssertNil(editor.inlineCompletionRange)
        XCTAssertFalse(state.inlineActive)
    }

    func testTabAcceptsInlineCompletionAndMarkedTextSuppressesHighlight() async throws {
        let state = CompletionState()
        let window = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 600, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; defer { window.close() }
        window.contentViewController = NSHostingController(rootView: CompletionFixture(state: state))
        BackgroundUIMode.show(window)
        state.focus += 1
        try await Task.sleep(for: .milliseconds(150))
        let editor = try XCTUnwrap(window.firstResponder as? PrivacyAddressEditor)
        editor.insertText("dev", replacementRange: editor.selectedRange())
        state.completion = "developer.apple.com"
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(editor.string, "developer.apple.com")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 3, length: 16))
        XCTAssertTrue(state.inlineActive)
        // Marked text (IME composition) must suppress inline completion highlight.
        editor.setMarkedText("d", selectedRange: NSRange(location: 1, length: 0), replacementRange: editor.selectedRange())
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(editor.inlineCompletionRange)
        XCTAssertFalse(state.inlineActive)
        editor.unmarkText()
        editor.string = ""
        editor.insertText("dev", replacementRange: NSRange(location: 0, length: 0))
        state.completion = "developer.apple.com"
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(editor.string, "developer.apple.com")
        try sendKey(48, characters: "\t", window: window)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(state.text, "developer.apple.com")
        XCTAssertEqual(editor.selectedRange().length, 0)
        XCTAssertFalse(state.inlineActive)
    }

    func testTypingAnAddressDoesNotRunTheWholeWindow() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        _ = controller.session.importBookmarks([Bookmark(title: "Example saved", url: URL(string: "https://example.test/saved")!)])
        let window = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; defer { window.close() }
        window.contentViewController = NSHostingController(rootView: BrowserWindow(controller: controller).browserAppearance(.light))
        window.setContentSize(NSSize(width: 1100, height: 700))
        BackgroundUIMode.show(window, key: true)
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func frame(_ name: String) -> NSRect? {
            window.contentView.flatMap { descendants($0).first { $0.identifier?.rawValue == name } }.map { $0.convert($0.bounds, to: nil) }
        }
        let matches = controller.profileUI.addressMatches
        controller.focusAddress()
        try await eventually("address editor focused") { window.firstResponder is PrivacyAddressEditor && controller.profileUI.editingAddress }
        let editor = try XCTUnwrap(window.firstResponder as? PrivacyAddressEditor)
        func type(_ text: String) async throws {
            editor.insertText(text, replacementRange: editor.selectedRange())
            let typed = controller.profileUI.address
            try await eventually("suggestions for \(typed)") { matches.query == typed && matches.rows.last?.source == .search }
        }
        XCTAssertNil(frame("browserAddressSuggestionsGeometry"))
        try await type("q"); try await type("z")
        try await eventually("suggestions appear") { frame("browserAddressSuggestionsGeometry") != nil && frame("browserAddressScrimGeometry") != nil }
        XCTAssertNotNil(frame("browserAddressClearGeometry"))
        try await Task.sleep(for: .milliseconds(500))

        let runs = BrowserWindow.bodyRuns
        for key in "abcdefghijklmnopqrst" {
            editor.insertText(String(key), replacementRange: editor.selectedRange())
            try await Task.sleep(for: .milliseconds(30))
        }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(controller.profileUI.address, "qzabcdefghijklmnopqrst")
        XCTAssertEqual(BrowserWindow.bodyRuns - runs, 0, "Twenty keys run no window body")
        try await eventually("suggestions for the last key") {
            matches.query == controller.profileUI.address && matches.rows.last?.source == .search
        }

        // The panel stays under the field, and keys still reach it.
        let field = try XCTUnwrap(frame("browserAddressGeometry")), panel = try XCTUnwrap(frame("browserAddressSuggestionsGeometry"))
        XCTAssertEqual(panel.minX, field.minX, accuracy: 1); XCTAssertEqual(panel.width, field.width, accuracy: 1)
        XCTAssertEqual(field.minY - panel.maxY, OrivMacV3.ToolbarLayout.suggestionsTopGap, accuracy: 1)
        XCTAssertTrue(window.firstResponder === editor)
        try sendKey(125, characters: String(UnicodeScalar(NSDownArrowFunctionKey)!), window: window)
        XCTAssertEqual(matches.selected, 0)

        // Completing a saved address still marks its suffix.
        editor.selectAll(nil)
        try await type("exa")
        try await eventually("the suffix is offered") { editor.string == "example.test" && editor.inlineCompletionRange != nil }
        try await eventually("the Tab hint appears") { frame("browserAddressTabHintGeometry") != nil }

        // Emptying the field, then Escape, puts everything away.
        editor.insertText("", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        try await eventually("suggestions close") {
            frame("browserAddressSuggestionsGeometry") == nil && frame("browserAddressClearGeometry") == nil && matches.rows.isEmpty
        }
        XCTAssertTrue(window.firstResponder === editor)
        try sendKey(53, characters: "\u{1b}", window: window)
        try await eventually("editing ends") { !controller.profileUI.editingAddress }
    }
}
