import XCTest
@testable import BrowserEngine
import WebKit

/// The close confirmation asks only about text the person would have to type again.
@MainActor final class EditedTextTrackerTests: XCTestCase {
    private final class Recorder: NSObject, WKScriptMessageHandler {
        var frames: [String: Bool] = [:]
        var messages = 0
        var edited: Bool { frames.values.contains(true) }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let frame = body["frame"] as? String,
                  let edited = body["edited"] as? Bool else { return }
            frames[frame] = edited; messages += 1
        }
    }

    /// Script-made events stand in for typing here; the real tracker ignores them (see below).
    private func page(_ body: String) async throws -> (WKWebView, Recorder) {
        let guardLine = "if (!event.isTrusted) return;"
        XCTAssertTrue(BrowserTab.editedTextScript.contains(guardLine))
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let world = WKContentWorld.world(name: "EditedTextTrackerTests")
        let recorder = Recorder()
        configuration.userContentController.add(recorder, contentWorld: world, name: "editedField")
        configuration.userContentController.addUserScript(WKUserScript(
            source: BrowserTab.editedTextScript.replacingOccurrences(of: guardLine, with: ""),
            injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world))
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 600, height: 400), configuration: configuration)
        view.loadHTMLString("<!doctype html><title>Fixture</title><body>\(body)<p id=ready>ready</p></body>",
                            baseURL: URL(string: "https://fixture.invalid/form"))
        try await wait("fixture") { (try? await view.evaluateJavaScript("!!document.getElementById('ready')")) as? Bool == true }
        return (view, recorder)
    }

    private func type(_ text: String, into id: String, in view: WKWebView) async throws {
        _ = try await view.callAsyncJavaScript("""
            const element = document.getElementById(id);
            element.dispatchEvent(new FocusEvent('focusin', {bubbles: true}));
            if (element.isContentEditable) element.textContent = text; else element.value = text;
            element.dispatchEvent(new InputEvent('input', {bubbles: true}));
            """, arguments: ["id": id, "text": text], in: nil, contentWorld: .page)
    }
    private func run(_ script: String, in view: WKWebView) async throws {
        _ = try await view.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
    }
    private func wait(_ label: String, timeout: Duration = .seconds(10), _ condition: () async -> Bool) async throws {
        let clock = ContinuousClock(), deadline = clock.now + timeout
        while !(await condition()) {
            guard clock.now < deadline else { return XCTFail("Timed out waiting for \(label)") }
            try await Task.sleep(for: .milliseconds(25))
        }
    }
    /// Lets any pending report arrive before checking that nothing changed.
    private func settle(_ view: WKWebView) async throws {
        try await Task.sleep(for: .milliseconds(400))
        _ = try await view.evaluateJavaScript("1")
    }

    func testSearchBoxesChoicesAndOneShortFieldNeverAsk() async throws {
        let (view, recorder) = try await page("""
            <input id=search type=search><input id=q name=q><input id=filter placeholder="Filter results">
            <textarea id=google role=combobox></textarea><div role=search><input id=site></div>
            <input id=box type=checkbox><select id=menu><option>1<option>2</select>
            <input id=secret type=password><input id=name>
            """)
        for id in ["search", "q", "filter", "google", "site", "secret", "name"] {
            try await type("hello world", into: id, in: view)
        }
        try await run("""
            for (const id of ['box', 'menu']) {
                const element = document.getElementById(id);
                if (id === 'box') element.checked = true; else element.value = '2';
                element.dispatchEvent(new Event('change', {bubbles: true}));
            }
            """, in: view)
        try await settle(view)
        XCTAssertFalse(recorder.edited)
        XCTAssertEqual(recorder.messages, 0)
    }

    func testTwoFilledFieldsAskUntilClearedOrSubmitted() async throws {
        let (view, recorder) = try await page("""
            <form id=form onsubmit="event.preventDefault()"><input id=name><input id=email type=email></form>
            """)
        try await type("Ada", into: "name", in: view)
        try await settle(view)
        XCTAssertFalse(recorder.edited, "One short field is quick to type again")
        try await type("ada@example.test", into: "email", in: view)
        try await wait("two fields") { recorder.edited }
        try await type("", into: "email", in: view)
        try await wait("a cleared field") { !recorder.edited }
        try await type("ada@example.test", into: "email", in: view)
        try await wait("two fields again") { recorder.edited }
        try await run("document.getElementById('form').requestSubmit()", in: view)
        try await wait("a submitted form") { !recorder.edited }
    }

    func testTextAreaAsksUntilTheSiteSendsIt() async throws {
        let (view, recorder) = try await page("""
            <textarea id=message aria-label="Message"></textarea><ul id=sent></ul>
            <textarea id=prefilled>Existing notes</textarea>
            """)
        try await run("document.getElementById('prefilled').dispatchEvent(new FocusEvent('focusin', {bubbles: true}))", in: view)
        try await run("document.getElementById('prefilled').dispatchEvent(new InputEvent('input', {bubbles: true}))", in: view)
        try await settle(view)
        XCTAssertFalse(recorder.edited, "Text the page already had isn't the person's")
        try await type("Draft reply", into: "message", in: view)
        try await wait("typed text") { recorder.edited }
        // A chat box: the site sends the text and empties the box without an input event.
        try await run("""
            const box = document.getElementById('message');
            document.getElementById('sent').append(Object.assign(document.createElement('li'), {textContent: box.value}));
            box.value = '';
            """, in: view)
        try await wait("an emptied chat box") { !recorder.edited }
    }

    func testRichEditorAsksUntilItsTextIsRemoved() async throws {
        let (view, recorder) = try await page("<div id=editor contenteditable><p id=line></p></div>")
        try await type("A paragraph", into: "editor", in: view)
        try await wait("editor text") { recorder.edited }
        try await run("document.getElementById('editor').remove()", in: view)
        try await wait("a removed editor") { !recorder.edited }
    }

    func testEachFrameReportsSeparately() async throws {
        let tab = BrowserTab(dataStore: .nonPersistent())
        defer { tab.close() }
        tab.recordFieldEdit(true, frame: "main")
        tab.recordFieldEdit(true, frame: "comments")
        tab.recordFieldEdit(false, frame: "main")
        XCTAssertTrue(tab.hasEditedFields, "The comment frame still has text")
        tab.recordFieldEdit(false, frame: "comments")
        XCTAssertFalse(tab.hasEditedFields)
        tab.recordFieldEdit()
        XCTAssertTrue(tab.hasEditedFields)
    }

    func testPageScriptsCannotMakeATabAsk() async throws {
        let tab = BrowserTab(dataStore: .nonPersistent())
        defer { tab.close() }
        let view = tab.webView
        view.loadHTMLString("<textarea id=t></textarea><p id=ready>ready</p>", baseURL: URL(string: "https://fixture.invalid/script"))
        try await wait("fixture") { (try? await view.evaluateJavaScript("!!document.getElementById('ready')")) as? Bool == true }
        try await type("Typed by the page", into: "t", in: view)
        try await settle(view)
        XCTAssertFalse(tab.hasEditedFields)
    }
}
