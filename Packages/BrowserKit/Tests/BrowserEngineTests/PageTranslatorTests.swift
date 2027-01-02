import BrowserCore
import Foundation
import WebKit
import XCTest
@testable import BrowserEngine

@MainActor final class PageTranslatorTests: XCTestCase {
    private var windows: [NSWindow] = []
    private let english = Locale.Language(identifier: "en")
    override func tearDown() async throws { windows.forEach { $0.contentView = nil; $0.close() }; windows = [] }

    private func open(_ body: String, lang: String = "fr") async throws -> WKWebView {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; windows.append(window)
        let view = WKWebView(frame: window.contentLayoutRect)
        window.contentView = view
        view.loadHTMLString("<!doctype html><html lang=\(lang)><title>x</title><style>*{margin:0}p,li{height:40px}</style><body>" + body, baseURL: URL(string: "https://example.test/"))
        try await wait("page loads") { !view.isLoading && view.title == "x" }
        return view
    }
    private func wait(_ what: String, _ done: () async throws -> Bool) async throws {
        let end = Date().addingTimeInterval(8)
        while Date() < end { if try await done() { return }; try await Task.sleep(for: .milliseconds(20)) }
        XCTFail("Timed out: \(what)")
    }
    private func js<T>(_ script: String, _ view: WKWebView) async throws -> T? {
        try await view.callAsyncJavaScript("return " + script, arguments: [:], in: nil, contentWorld: .page) as? T
    }
    /// Stands in for Apple's translator: capitals, so every change can be told apart.
    private nonisolated static func capitals(_ block: TranslationBlock) -> [TranslatedRun] {
        block.parts.enumerated().map { TranslatedRun(part: $0.offset, text: $0.element.uppercased()) }
    }
    private func translator(_ view: WKWebView, _ one: @escaping @Sendable (TranslationBlock) async throws -> [TranslatedRun]) -> PageTranslator {
        PageTranslator(webView: view, target: english) { _, _ in
            { blocks in
                var answers: [[TranslatedRun]] = []
                for block in blocks { answers.append(try await one(block)) }
                return answers
            }
        }
    }
    private static let sentence = "Après onze ans, le bateau du matin est de retour au vieux port."

    func testWhatIsOnScreenIsTranslatedFirstAndTheRestWhenScrolledTo() async throws {
        let view = try await open((1...60).map { "<p>\(Self.sentence) \($0)</p>" }.joined())
        let asked = Recorder()
        let page = translator(view) { block in
            await asked.add(block.parts.joined()); return Self.capitals(block)
        }
        try await wait("the screen is translated") { page.state == .translated }
        XCTAssertEqual(page.source?.languageCode?.identifier, "fr")
        let first = await asked.all
        XCTAssertTrue(first[0].hasSuffix(" 1")); XCTAssertTrue(first[1].hasSuffix(" 2"))
        XCTAssertLessThanOrEqual(first.count, 22, "Two screens at most, not the whole page")
        XCTAssertGreaterThanOrEqual(first.count, 10)
        _ = try await view.callAsyncJavaScript("scrollTo(0, document.documentElement.scrollHeight)", arguments: [:], in: nil, contentWorld: .page)
        try await wait("the end follows") { try await self.js("document.querySelector('p:last-of-type').textContent", view) == "\(Self.sentence) 60".uppercased() }
        let middle: String? = try await js("document.querySelectorAll('p')[30].textContent", view)
        XCTAssertEqual(middle, "\(Self.sentence) 31", "What was skipped past waits")
    }

    func testLinksKeepTheirWordsAndTheirListenersAndTheOriginalComesBack() async throws {
        let body = "<p id=a>Ich habe <a id=link href='/book'>gestern</a> das <b>rote Buch</b> gelesen und es war sehr gut.</p><p id=b>Ein zweiter Satz ohne Verweise steht hier unten.</p>"
        let view = try await open(body, lang: "de")
        _ = try await view.callAsyncJavaScript("link.addEventListener('click', e => { e.preventDefault(); document.title = 'clicked'; }); window.nodes = [...a.childNodes]", arguments: [:], in: nil, contentWorld: .page)
        let original: String? = try await js("document.body.innerHTML", view)
        let page = translator(view) { block in
            guard block.parts.count == 5 else { return [TranslatedRun(part: 0, text: "A second sentence.")] }
            return [.init(part: 0, text: "I "), .init(part: 4, text: "read "), .init(part: 2, text: "the "), .init(part: 3, text: "red book "), .init(part: 1, text: "yesterday"), .init(part: 4, text: ".")]
        }
        try await wait("translated") { page.state == .translated }
        let text: String? = try await js("a.textContent", view), link: String? = try await js("link.textContent", view), bold: String? = try await js("a.querySelector('b').textContent", view)
        XCTAssertEqual(text, "I read the red book yesterday."); XCTAssertEqual(link, "yesterday"); XCTAssertEqual(bold, "red book ")
        _ = try await view.callAsyncJavaScript("link.click()", arguments: [:], in: nil, contentWorld: .page)
        let title: String? = try await js("document.title", view), kept: Bool? = try await js("nodes.every(n => n.parentNode === a)", view), lang: String? = try await js("document.documentElement.lang", view)
        XCTAssertEqual(title, "clicked"); XCTAssertEqual(kept, true, "The site's own pieces stay in the page"); XCTAssertEqual(lang, "en")
        page.restore()
        try await wait("original is back") { try await self.js("document.body.innerHTML", view) == original }
        let back: String? = try await js("document.documentElement.lang", view)
        XCTAssertEqual(back, "de")
    }

    func testCodeAndFieldsStayAndNewTextIsTranslated() async throws {
        let view = try await open("<p>\(Self.sentence)</p><pre>let valeur = nombre</pre><p translate=no>Maison Dupont</p><textarea>bonjour</textarea><p>12:45</p>")
        let page = translator(view) { Self.capitals($0) }
        try await wait("translated") { page.state == .translated }
        let text: [String]? = try await js("[...document.querySelectorAll('p,pre')].map(e => e.textContent)", view)
        XCTAssertEqual(text, [Self.sentence.uppercased(), "let valeur = nombre", "Maison Dupont", "12:45"])
        _ = try await view.callAsyncJavaScript("const p = document.createElement('p'); p.id = 'new'; p.textContent = 'Une nouvelle phrase arrive.'; document.body.prepend(p)", arguments: [:], in: nil, contentWorld: .page)
        try await wait("new text follows") { try await self.js("document.getElementById('new').textContent", view) == "UNE NOUVELLE PHRASE ARRIVE." }
        try await wait("settled") { page.state == .translated }
    }

    func testTheArticleComesBeforeMenusAndShortTextsShareARequest() async throws {
        let view = try await open("<nav>\((1...4).map { "<li>Rubrique \($0)</li>" }.joined())</nav><p>\(Self.sentence)</p><p>Un <a href=/a>lien</a> ici.</p><p>Fin.</p>")
        let asked = Recorder()
        let page = PageTranslator(webView: view, target: english) { _, _ in
            { blocks in await asked.add(blocks.map { $0.parts.joined() }.joined(separator: "|")); return blocks.map(Self.capitals) }
        }
        try await wait("translated") { page.state == .translated }
        let all = await asked.all
        XCTAssertEqual(all, ["\(Self.sentence)|Fin.|Rubrique 1|Rubrique 2|Rubrique 3|Rubrique 4", "Un lien ici."])
    }

    func testATabKeepsTranslatingASiteUntilTheOriginalIsAskedFor() async throws {
        let tab = BrowserTab(record: TabRecord(url: nil), settings: BrowserSettings(defaults: nil))
        tab.makeTranslate = { _, _ in { $0.map(Self.capitals) } }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; windows.append(window)
        tab.webView.frame = window.contentLayoutRect; window.contentView = tab.webView
        tab.setSelected(true)
        func load(_ address: String, _ text: String = Self.sentence) async throws {
            tab.webView.loadHTMLString("<!doctype html><html lang=fr><title>\(address)</title><p>\(text)</p>", baseURL: URL(string: address))
            try await wait("\(address) loads") { tab.title == address && !tab.isLoading }
        }
        func text() async throws -> String? { try await js("document.querySelector('p').textContent", tab.webView) }
        try await load("https://example.test/a")
        XCTAssertNil(tab.translator, "Never without being asked")
        try await wait("it's offered") { tab.foreignLanguage?.languageCode?.identifier == "fr" }
        tab.translatePage()
        try await wait("translated") { try await text() == Self.sentence.uppercased() }
        tab.translator?.showsBar = false
        try await load("https://example.test/b")
        try await wait("the next page too") { try await text() == Self.sentence.uppercased() }
        XCTAssertEqual(tab.translator?.showsBar, false, "The controls stay away")
        tab.showOriginalPage()
        try await wait("original") { try await text() == Self.sentence }
        try await load("https://example.test/c")
        try await wait("offered again") { tab.foreignLanguage != nil }
        XCTAssertNil(tab.translator)
        tab.translatePage(); try await load("https://other.test/")
        try await wait("another site is only offered") { tab.foreignLanguage != nil }
        XCTAssertNil(tab.translator)
        try await load("https://english.test/", "After eleven years the morning boat is back at the old harbour.")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(tab.foreignLanguage)
        try await load("https://example.test/d"); tab.translatePage()
        try await wait("translated") { try await text() == Self.sentence.uppercased() }
        try await load("https://example.test/english", "After eleven years the morning boat is back at the old harbour.")
        try await wait("a page already in English shows no error") { tab.translator == nil }
        try await load("https://example.test/e")
        try await wait("and the site is still translated") { try await text() == Self.sentence.uppercased() }
        tab.close()
    }

    func testAPageReturnedToGoesOnWhereItStopped() async throws {
        let view = try await open((1...5).map { "<p>\(Self.sentence) <b>\($0)</b></p>" }.joined())
        let asked = Recorder()
        let first = translator(view) { block in
            if await asked.all.count == 2 { try await Task.sleep(for: .seconds(60)) }
            await asked.add(block.parts.joined()); return Self.capitals(block)
        }
        try await wait("two are done") { await asked.all.count == 2 }
        try await Task.sleep(for: .milliseconds(200))
        first.detach()
        let second = translator(view) { Self.capitals($0) }
        try await wait("the rest follow") { second.state == .translated }
        XCTAssertEqual(second.source?.languageCode?.identifier, "fr")
        let done: Bool? = try await js("[...document.querySelectorAll('p')].every(p => p.textContent === p.textContent.toUpperCase())", view)
        XCTAssertEqual(done, true)
        second.restore()
        try await wait("all originals are back") { try await self.js("document.querySelectorAll('p')[4].textContent", view) == "\(Self.sentence) 5" }
    }

    func testStoppingLetsThePageGo() async throws {
        weak var gone: WKWebView?
        try await { @MainActor in
            let view = try await open("<p>\(Self.sentence)</p>")
            gone = view
            let page = translator(view) { Self.capitals($0) }
            try await wait("translated") { page.state == .translated }
            page.detach()
            windows.forEach { $0.contentView = nil }
        }()
        try await wait("the page is freed") { gone == nil }
    }

    func testAnotherLanguageStartsFromTheOriginalAndIsRemembered() async throws {
        let view = try await open("<p>\(Self.sentence)</p>")
        let first = translator(view) { Self.capitals($0) }
        try await wait("translated") { first.state == .translated }
        first.detach()
        let second = PageTranslator(webView: view, target: .init(identifier: "de"), restoresFirst: true) { _, _ in { $0.map { [TranslatedRun(part: 0, text: "DE " + $0.parts[0])] } } }
        try await wait("again") { second.state == .translated }
        let text: String? = try await js("document.querySelector('p').textContent", view)
        XCTAssertEqual(text, "DE " + Self.sentence)
        let suite = "PageTranslatorTests-\(UUID().uuidString)", defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        BrowserSettings(defaults: defaults).translationLanguage = "de"
        XCTAssertEqual(BrowserSettings(defaults: defaults).translationTarget.languageCode?.identifier, "de")
    }

    func testAPageThatKeepsUpdatingDoesntKeepItsOldTexts() async throws {
        let view = try await open("""
            <p id=still>\(Self.sentence)</p><p id=text>Le premier bateau</p><p id=data>Le deuxième bateau</p><div id=list><p>Le troisième bateau</p></div>
            <div id=mixed>Le <a href=/a>vieux</a> port</div><div id=away><p id=back>Le port revient <b>bientôt</b></p></div>
            """)
        let page = translator(view) { block in
            // The words around the link change places, which adds pieces of our own.
            guard block.parts.count == 3 else { return Self.capitals(block) }
            return [.init(part: 1, text: "OLD"), .init(part: 0, text: " THE "), .init(part: 2, text: "PORT")]
        }
        defer { page.detach() }
        func run(_ script: String) async throws { _ = try await view.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page) }
        func kept() async throws -> Int {
            try await view.callAsyncJavaScript("return orivTranslation.blocks.size", arguments: [:], in: nil, contentWorld: PageTranslator.world) as? Int ?? -1
        }
        try await wait("translated") { page.state == .translated }
        let atFirst = try await kept()
        XCTAssertEqual(atFirst, 6)
        // One part leaves the page for a while, but the site holds on to it.
        try await run("window.held = back; back.remove()")
        for round in 1...12 {
            try await run("""
                text.textContent = 'Le bateau numéro \(round) part'; data.firstChild.data = 'Le bateau numéro \(round) arrive';
                list.innerHTML = '<p>Le bateau numéro \(round) attend</p>'; mixed.innerHTML = 'Le <a href=/a>vieux</a> port';
                """)
            try await wait("round \(round) is translated") {
                try await self.js("[text, data, list, mixed].map(e => e.textContent).join('|')", view)
                    == "LE BATEAU NUMÉRO \(round) PART|LE BATEAU NUMÉRO \(round) ARRIVE|LE BATEAU NUMÉRO \(round) ATTEND|OLD THE PORT"
            }
        }
        try await run("away.append(held)")
        try await wait("the page is looked at again") { try await kept() <= 6 }
        // What the site puts there right before going back is left as the site wrote it.
        try await run("data.firstChild.data = 'Le dernier bateau'")
        page.restore()
        try await wait("everything on the page is the original") {
            try await self.js("[still, text, data, list, mixed, away].map(e => e.textContent).join('|')", view)
                == "\(Self.sentence)|Le bateau numéro 12 part|Le dernier bateau|Le bateau numéro 12 attend|Le vieux port|Le port revient bientôt"
        }
    }

    func testTextThatMovesWhileItIsTranslatedDoesntStopThePage() async throws {
        let view = try await open("<p id=one>Le bateau <b>part</b></p><p id=two>Le vieux port</p><p id=other></p>")
        @MainActor @Sendable func move() async {
            _ = try? await view.callAsyncJavaScript("const b = one.querySelector('b'); if (b) other.append(b)", arguments: [:], in: nil, contentWorld: .page)
        }
        let page = translator(view) { block in
            if block.parts.count == 2 {
                await move()
            }
            return Self.capitals(block)
        }
        defer { page.detach() }
        try await wait("everything is translated where it is now") {
            try await self.js("[one, two, other].map(e => e.textContent.trim()).join('|')", view) == "LE BATEAU|LE VIEUX PORT|PART"
        }
        XCTAssertEqual(page.state, .translated)
    }

    func testTextTheSiteShowsAgainAfterShowOriginalIsTheOriginal() async throws {
        let view = try await open("<p>\(Self.sentence)</p><div id=away><p id=back>Le <a href=/a>vieux</a> port</p></div>")
        let page = translator(view) { block in
            guard block.parts.count == 3 else { return Self.capitals(block) }
            return [.init(part: 1, text: "OLD"), .init(part: 0, text: " THE "), .init(part: 2, text: "PORT")]
        }
        defer { page.detach() }
        try await wait("translated") { try await self.js("away.textContent", view) == "OLD THE PORT" }
        _ = try await view.callAsyncJavaScript("window.held = back; back.remove()", arguments: [:], in: nil, contentWorld: .page)
        page.restore()
        try await wait("the rest is the original") { try await self.js("document.querySelector('p').textContent", view) == Self.sentence }
        _ = try await view.callAsyncJavaScript("away.append(held)", arguments: [:], in: nil, contentWorld: .page)
        try await wait("so is what came back") { try await self.js("away.textContent", view) == "Le vieux port" }
    }

    func testTranslatingAgainAndAgainLeavesNothingBehind() async throws {
        let view = try await open("<p id=still>\(Self.sentence)</p><div id=away><p id=back>Le <a href=/a>vieux</a> port</p></div>")
        func run(_ script: String, in world: WKContentWorld = .page) async throws { _ = try await view.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: world) }
        try await run("""
            globalThis.watching = 0;
            const Original = MutationObserver;
            globalThis.MutationObserver = class extends Original {
                observe(...all) { watching++; super.observe(...all); }
                disconnect() { watching--; super.disconnect(); }
            };
            """, in: PageTranslator.world)
        for round in 1...4 {
            let page = translator(view) { block in
                guard block.parts.count == 3 else { return Self.capitals(block) }
                return [.init(part: 1, text: "OLD"), .init(part: 0, text: " THE "), .init(part: 2, text: "PORT")]
            }
            try await wait("round \(round) is translated") { try await self.js("away.textContent", view) == "OLD THE PORT" }
            try await run("window.held = back; back.remove()")
            // Sometimes the page is looked at again before the person goes back, and sometimes not.
            if round.isMultiple(of: 2) {
                try await wait("the text gets its own words back") { try await self.js("held.textContent", view) == "Le vieux port" }
            }
            page.restore()
            try await wait("the rest is the original") { try await self.js("still.textContent", view) == Self.sentence }
            let left = try await view.callAsyncJavaScript("return [watching, globalThis.orivTranslation ? 1 : 0]", arguments: [:], in: nil, contentWorld: PageTranslator.world) as? [Int]
            XCTAssertEqual(left, [0, 0], "Round \(round) left something watching the page")
            try await run("away.append(held)")
            try await Task.sleep(for: .milliseconds(50))
            let text: String? = try await js("away.textContent", view)
            XCTAssertEqual(text, "Le vieux port")
        }
    }

    func testTextThatComesBackWhileThePageIsTranslatedIsTranslatedAgain() async throws {
        let view = try await open("<p>\(Self.sentence)</p><div id=away><p id=back>Le vieux port</p></div>")
        let page = translator(view) { Self.capitals($0) }
        defer { page.detach() }
        try await wait("translated") { try await self.js("away.textContent", view) == "LE VIEUX PORT" }
        _ = try await view.callAsyncJavaScript("window.held = back; back.remove()", arguments: [:], in: nil, contentWorld: .page)
        try await wait("it's forgotten") { try await self.js("held.textContent", view) == "Le vieux port" }
        _ = try await view.callAsyncJavaScript("away.append(held)", arguments: [:], in: nil, contentWorld: .page)
        try await wait("translated again") { try await self.js("away.textContent", view) == "LE VIEUX PORT" }
    }

    func testPageDisappearsBetweenLanguageCheckAndTranslation() async throws {
        let view = try await open("<p>\(Self.sentence)</p>")
        let page = PageTranslator(webView: view, target: english) { _, _ in
            _ = try? await view.evaluateJavaScript("document.documentElement.remove()")
            return { $0.map(Self.capitals) }
        }
        defer { page.detach() }
        try await wait("translation reports the failed page read") {
            if case .failed = page.state { true } else { false }
        }
    }

    func testLateDownloadCannotRestartDetachedTranslator() async throws {
        let view = try await open("<p>\(Self.sentence)</p>")
        let page = PageTranslator(webView: view, target: english) { _, _ in nil }
        try await wait("needs language") { page.state == .needsDownload }
        page.detach()
        page.downloadStarted()
        XCTAssertEqual(page.state, .needsDownload)
        page.detach()
    }

    func testReturningToATranslatedDocumentWithoutARootStopsChecking() async throws {
        let view = try await open("<p>\(Self.sentence)</p>")
        let page = translator(view) { Self.capitals($0) }
        try await wait("translated") { page.state == .translated }
        page.detach()
        _ = try await view.evaluateJavaScript("document.documentElement.remove()")
        let language = await PageTranslator.foreignLanguage(in: view, target: english)
        XCTAssertNil(language)
    }

    func testEmptyTranslationDoesNotEraseTheOriginal() async throws {
        let view = try await open("<p>\(Self.sentence)</p>")
        let page = translator(view) { _ in [TranslatedRun(part: 0, text: "")] }
        defer { page.detach() }
        try await wait("translation ends") { page.state != .checking && page.state != .translating }
        let text: String? = try await js("document.querySelector('p').textContent", view)
        XCTAssertEqual(text, Self.sentence)
        if case .failed = page.state {} else { XCTFail("An empty reply is a failure") }
    }

    func testItSaysWhenItCannotTranslate() async throws {
        let same = translator(try await open("<p>After eleven years the morning boat is back at the old harbour.</p>", lang: "en")) { _ in [] }
        try await wait("same language") { if case .failed = same.state { true } else { false } }
        let arrived = Recorder()
        let all: PageTranslator.Translate = { $0.map { Self.capitals($0) } }
        let missing = PageTranslator(webView: try await open("<p>\(Self.sentence)</p>"), target: english) { _, _ in await arrived.all.isEmpty ? nil : all }
        try await wait("needs a download") { missing.state == .needsDownload }
        missing.downloadStarted()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(missing.state, .downloading)
        await arrived.add("French")
        try await wait("goes on when it arrives") { missing.state == .translated }
        struct Broken: Error {}
        let broken = translator(try await open((1...5).map { "<p>\(Self.sentence) \($0)</p>" }.joined())) { _ in throw Broken() }
        try await wait("gives up") { if case .failed = broken.state { true } else { false } }
        let single = translator(try await open("<p>\(Self.sentence)</p>")) { _ in throw Broken() }
        try await wait("a page with one paragraph too") { if case .failed = single.state { true } else { false } }
        let view = try await open((1...5).map { "<p>\(Self.sentence) \($0)</p>" }.joined())
        let odd = translator(view) { block in
            if block.parts[0].hasSuffix("3") { throw Broken() }
            return Self.capitals(block)
        }
        try await wait("the others are translated") { odd.state == .translated }
        let ends: [Bool]? = try await js("[...document.querySelectorAll('p')].map(p => p.textContent === p.textContent.toUpperCase())", view)
        XCTAssertEqual(ends, [true, true, false, true, true])
        XCTAssertTrue(odd.isPartial, "The one that stayed in French is mentioned")
        _ = try await view.callAsyncJavaScript("document.querySelectorAll('p')[2].textContent = text", arguments: ["text": Self.sentence + " Encore."], in: nil, contentWorld: .page)
        try await wait("nothing is left in French") { odd.state == .translated && !odd.isPartial }
        let fine = translator(try await open("<p>\(Self.sentence)</p><pre>Le code reste</pre><p>12</p>")) { Self.capitals($0) }
        try await wait("all of it is translated") { fine.state == .translated }
        XCTAssertFalse(fine.isPartial, "Code and figures aren't meant to be translated")
    }

    func testLanguageComesFromTheTextAndThenFromThePage() {
        XCTAssertEqual(PageTranslator.language(of: Self.sentence, declared: "en")?.languageCode?.identifier, "fr", "Sites often declare the wrong language")
        XCTAssertEqual(PageTranslator.language(of: "OK", declared: "ja")?.languageCode?.identifier, "ja")
        XCTAssertNil(PageTranslator.language(of: "", declared: nil)); XCTAssertNil(PageTranslator.language(of: "", declared: "??"))
        XCTAssertEqual(PageTranslator.name(of: .init(identifier: "zh-Hant-TW")), PageTranslator.name(of: .init(identifier: "zh-HK")))
        XCTAssertNotEqual(PageTranslator.name(of: .init(identifier: "zh-Hant")), PageTranslator.name(of: .init(identifier: "zh-Hans")))
        XCTAssertEqual(PageTranslator.preferredTarget(["en-IN", "ta"]).languageCode?.identifier, "en")
    }

    func testMarksComeBackAsPieces() {
        guard #available(macOS 26.4, *) else { return }
        var text = PageTranslator.marked(["Le ", "bateau"])
        text += AttributedString(" est")
        XCTAssertEqual(PageTranslator.runs(in: text, parts: 2), [.init(part: 0, text: "Le "), .init(part: 1, text: "bateau est")])
    }
}
private actor Recorder { private(set) var all: [String] = []; func add(_ text: String) { all.append(text) } }
