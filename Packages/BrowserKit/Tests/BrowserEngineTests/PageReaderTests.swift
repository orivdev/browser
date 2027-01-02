import BrowserCore
import Foundation
import WebKit
import XCTest
@testable import BrowserEngine

/// What Read Page Text makes of a page. Every page here is made up and loaded from a string.
@MainActor final class PageReaderTests: XCTestCase {
    private var windows: [NSWindow] = []
    private var tabs: [BrowserTab] = []
    override func tearDown() async throws {
        tabs.forEach { $0.close() }; tabs = []
        windows.forEach { $0.contentView = nil; $0.close() }; windows = []
    }

    private func open(_ body: String, lang: String = "en", isPrivate: Bool = false) async throws -> BrowserTab {
        let tab = BrowserTab(isPrivate: isPrivate, dataStore: .nonPersistent(), settings: BrowserSettings(defaults: nil))
        tabs.append(tab)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; windows.append(window)
        tab.webView.frame = window.contentLayoutRect; window.contentView = tab.webView
        tab.webView.loadHTMLString("<!doctype html><html lang=\(lang)><meta charset=utf-8><title>Fixture</title><body>" + body, baseURL: URL(string: "https://example.test/page"))
        let end = Date().addingTimeInterval(8)
        while tab.title != "Fixture" || tab.isLoading || tab.url == nil, Date() < end { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(tab.title, "Fixture"); XCTAssertFalse(tab.isLoading)
        return tab
    }
    private func read(_ body: String, lang: String = "en") async throws -> PageCapture {
        try await PageCaptureService.readerText(try await open(body, lang: lang))
    }
    private nonisolated static func many(_ text: String, _ count: Int) -> String { String(repeating: text, count: count) }
    private static let ferry = "The morning ferry returned to the old harbour in 1987 after eleven years away from the island. "
    private static let bakery = "The bakery beside the pier now opens at five so that sailors can buy warm bread before the crossing. "

    func testLinksAndEmphasisStayInTheirSentence() async throws {
        let page = try await read("""
            <article><header><h1>The ferry is back</h1><p>By the <a href=/desk>harbour desk</a></p></header>
            <p>Read the <b>new</b> <a href=/guide>guide</a>, un<i>believ</i>able as it is,
               to<br>day.</p><p>Water is H<sub>2</sub>O.<!-- note --> It costs 5&nbsp;€ (<em>about</em> $6).</p></article>
            """)
        XCTAssertEqual(page.text, """
            The ferry is back

            By the harbour desk

            Read the new guide, unbelievable as it is, to
            day.

            Water is H2O. It costs 5\u{a0}€ (about $6).
            """)
    }

    func testListsQuotesCodeAndTablesKeepTheirShape() async throws {
        let page = try await read("""
            <article><h2>Before you go</h2><ul><li>Bring <a href=/w>water</a></li><li><p>Pack</p><ol start=3><li>bread</li><li>a <b>map</b></li></ol></li></ul>
            <p>The best two:</p><ol reversed><li>the pier</li><li>the bakery</li></ol>
            <blockquote><p>We <em>waited</em> for years.</p></blockquote>
            <pre><code><span>func</span> sail() {\n    <span>go</span>()\n\n}</code></pre>
            <pre><div>one</div><div>  two</div></pre>
            <p>First<hr>Second</p><div>Above<img alt="" style="display:block" width=10 height=10>below</div>
            <table><tr><th>Day</th><th>Boats</th></tr><tr><td>Monday</td><td>7</td></tr></table></article>
            """)
        XCTAssertEqual(page.text, """
            Before you go

            • Bring water
            • Pack
                3. bread
                4. a map

            The best two:

            2. the pier
            1. the bakery

            > We waited for years.

            func sail() {
                go()

            }

            one
              two

            First

            Second

            Above

            below

            Day\tBoats
            Monday\t7
            """)
    }

    func testRightToLeftAndJapaneseGainNoSpaces() async throws {
        let arabic = try await read("<article><p>عادت <a href=/a>العبّارة</a> إلى ال<b>ميناء</b>، اليوم.</p></article>", lang: "ar")
        XCTAssertEqual(arabic.text, "عادت العبّارة إلى الميناء، اليوم.")
        let japanese = try await read("""
            <article><p>朝の<a href=/f>船</a>が<b>港</b>に<ruby>戻<rp>(</rp><rt>もど</rt><rp>)</rp></ruby>った。<span style="display:inline-block">今日は</span><span style="display:inline-block">晴れ</span>です。</p></article>
            """, lang: "ja")
        XCTAssertEqual(japanese.text, "朝の船が港に戻った。今日は晴れです。")
    }

    func testPiecesSetApartOnlyByTheirStyleStayApart() async throws {
        let page = try await read("""
            <article><div><a href=/n style="display:inline-block">News</a><a href=/s style="display:inline-block">Sport</a></div>
            <div style="display:inline-block">Read the <a href=/g>guide</a>, please (<span style="display:inline-block">Fig. 1</span>).</div></article>
            """)
        XCTAssertEqual(page.text, "News Sport\n\nRead the guide, please (Fig. 1).")
        let hidden = "position:absolute;width:1px;height:1px;overflow:hidden;clip:rect(0,0,0,0);white-space:nowrap"
        let placed = try await read("""
            <article><p><span style="float:left;font-size:60px">T</span>he ferry has a <a href=/t>timetable<span style="\(hidden)">(opens a new window)</span></a> and a
            <a id=fare style="position:absolute"></a>fare.</p></article>
            """)
        XCTAssertEqual(placed.text, "The ferry has a timetable and a fare.")
    }

    func testAFrontPageIsNotTakenForItsFirstStory() async throws {
        let teasers = (1...8).map { "<article><h2><a href=/story-\($0)>Story number \($0)</a></h2><p>A short teaser about story \($0), which leads to the rest of it on another page of this site.</p></article>" }
        let front = try await read("<nav>Home Sport</nav><main>\(teasers.joined())</main>")
        XCTAssertTrue(front.text.contains("Story number 1")); XCTAssertTrue(front.text.contains("about story 8"))
        XCTAssertFalse(front.text.contains("Home Sport"))
        XCTAssertFalse(front.hasMainText)
        let plain = try await read(teasers.joined().replacing("article>", with: "div>"))
        XCTAssertTrue(plain.text.contains("about story 8")); XCTAssertFalse(plain.hasMainText)
        let hero = try await read("<article><h2><a href=/story-9>Story number 9</a></h2><p>\(Self.ferry)\(Self.bakery)\(Self.ferry)\(Self.bakery)\(Self.ferry)</p></article>" + teasers.prefix(5).joined().replacing("article>", with: "div>"))
        XCTAssertTrue(hero.text.contains("about story 1")); XCTAssertFalse(hero.hasMainText)
        let blog = try await read("<main>" + (1...4).map { "<article><h2><a href=/post-\($0)>Post \($0)</a></h2><p>\(Self.many(Self.ferry, 15))</p></article>" }.joined() + "</main>")
        XCTAssertTrue(blog.text.contains("Post 4")); XCTAssertFalse(blog.hasMainText)
    }

    func testAnArticleIsReadWithoutWhatSurroundsIt() async throws {
        let around = """
            <header>Site banner</header><nav>Home Sport</nav><div role=dialog>We use cookies</div>
            """, more = """
            <aside>Most read</aside><article><h3><a href=/other>Another story</a></h3><p>A teaser for it.</p></article><footer>Imprint</footer>
            """
        for length in [5, 40] {
            let page = try await read(around + "<article><h1><a href=#top>The ferry is back</a></h1><p>\(Self.many(Self.ferry, length))</p><p hidden>SECRET</p><p style='visibility:hidden'>SECRET</p><p aria-hidden=true>SECRET</p></article>" + more)
            XCTAssertEqual(page.text, "The ferry is back\n\n" + Self.many(Self.ferry, length).trimmingCharacters(in: .whitespaces))
            XCTAssertTrue(page.hasMainText); XCTAssertEqual(page.kind, .readable)
        }
        let unmarked = try await read(around + "<div><h1>The ferry is back</h1><p>\(Self.many(Self.ferry, 8))</p><p>\(Self.many(Self.bakery, 8))</p></div><footer>Imprint</footer>")
        XCTAssertTrue(unmarked.text.hasPrefix("The ferry is back\n\nThe morning")); XCTAssertTrue(unmarked.text.hasSuffix("crossing."))
        XCTAssertTrue(unmarked.hasMainText)
    }

    func testANoteInsideTheArticleStays() async throws {
        let page = try await read("""
            <aside>Most read</aside><article><h1>The ferry is back</h1><p>\(Self.many(Self.ferry, 14))</p>
            <aside role=note><p>Warning: the pier is icy.</p></aside><p>\(Self.bakery)</p></article>
            """)
        XCTAssertTrue(page.text.contains("Warning: the pier is icy.")); XCTAssertFalse(page.text.contains("Most read"))
    }

    func testAPagedArticleIsReadAsFarAsItIsLoaded() async throws {
        let tab = try await open("""
            <link rel=next href=/page?2><article><h1>The long crossing</h1><p>\(Self.many(Self.ferry, 20))</p>
            <nav><a href=/page?2>Next page</a></nav></article>
            """)
        _ = try await tab.webView.evaluateJavaScript("performance.clearResourceTimings(); document.body.dataset.before = document.documentElement.outerHTML; true")
        let page = try await PageCaptureService.readerText(tab)
        XCTAssertTrue(page.text.hasPrefix("The long crossing\n\nThe morning ferry")); XCTAssertFalse(page.text.contains("Next page"))
        XCTAssertTrue(page.explanation.hasPrefix("Text from the loaded page."))
        let untouched = try await tab.webView.evaluateJavaScript("const b = document.body.dataset.before; delete document.body.dataset.before; b === document.documentElement.outerHTML && performance.getEntriesByType('resource').length === 0") as? Bool
        XCTAssertEqual(untouched, true, "Reading asks for nothing and leaves the page as it was")
    }

    func testAPageThatChangesWhileItIsRead() async throws {
        let tab = try await open("""
            <article><h1>Live</h1>\((1...300).map { "<p>Line \($0) at tick <b class=t>0</b>.</p>" }.joined())</article>
            <script>let n = 0; setInterval(() => { n++; document.querySelectorAll('.t').forEach(e => e.textContent = n) }, 1)</script>
            """)
        for _ in 0..<5 {
            let text = try await PageCaptureService.readerText(tab).text
            let ticks = Set(text.matches(of: #/at tick (\d+)\./#).map { String($0.output.1) })
            XCTAssertEqual(ticks.count, 1, "One moment of the page, not a mixture")
        }
        let moved = Task { try await PageCaptureService.readerText(tab) }
        tab.webView.loadHTMLString("<title>Other</title><p>Another page</p>", baseURL: URL(string: "https://example.test/other"))
        do { let page = try await moved.value; XCTAssertFalse(page.text.contains("Another page") && page.url.path == "/page") }
        catch { XCTAssertTrue(error is ReaderError) }
    }

    func testAVeryLongPageIsCutAndSaysSo() async throws {
        let page = try await read("<article><p>\(Self.many(Self.ferry, 300))</p><pre>\(Self.many("🚢 sail\n", 10_000))</pre><p>The end.</p></article>")
        XCTAssertEqual(page.kind, .partial); XCTAssertFalse(page.text.contains("The end."))
        XCTAssertTrue(page.text.contains("🚢 sail")); XCTAssertFalse(page.text.contains("\u{fffd}"))
        XCTAssertLessThanOrEqual(page.text.utf16.count, 60_000); XCTAssertGreaterThan(page.text.utf16.count, 59_000)
    }

    func testMarkupInTheTextStaysText() async throws {
        let tab = try await open("<article><p>&lt;script&gt;window.ran = 1&lt;/script&gt; **bold** [a](https://example.test)</p></article>", isPrivate: true)
        let page = try await PageCaptureService.readerText(tab)
        XCTAssertEqual(page.text, "<script>window.ran = 1</script> **bold** [a](https://example.test)")
        XCTAssertTrue(tab.isPrivate)
    }
}
