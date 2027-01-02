@testable import BrowserCore
import Foundation
import Testing

@Suite struct BookmarkTransferTests {
    /// What the reader and the one it replaced make of the same file. Every bookmark gets an ID of its own.
    private func outcome(_ html: String, _ parse: (Data) throws -> BookmarkTransfer.Import) -> String {
        do {
            let read = try parse(Data(html.utf8))
            return read.bookmarks.map { "\($0.title.unicodeScalars.map(\.value)) \($0.url.absoluteString)" }.joined(separator: "\n") + "\n\(read.skipped) skipped"
        } catch { return "\(error)" }
    }
    private func expectSame(_ html: String, _ location: SourceLocation = #_sourceLocation) {
        #expect(outcome(html, BookmarkTransfer.parse) == outcome(html, EarlierReader.parse), "\(html.prefix(300))", sourceLocation: location)
    }

    @Test func itReadsFilesExactlyLikeTheEarlierReader() {
        let entry = #"<DT><A HREF="https://example.com/%d" ADD_DATE="1700000000" ICON="data:image/png;base64,iVBORw0KGgo=">Page %d</A>"#
        func entries(_ count: Int) -> String { (0..<count).map { String(format: entry, $0, $0) }.joined(separator: "\n") }
        for html in [
            "", "plain", "<a>", "</a>", "<a></a>", "<A HREF=https://example.com>x</A >", "<a href='https://example.com/a'>x</a\n\t>",
            "<!DOCTYPE NETSCAPE-Bookmark-file-1>\n<DL><p>\n<DT><H3>Folder &amp; more</H3>\n<DL><p>\n\(entries(12))\n</DL><p>\n</DL><p>",
            "\u{FEFF}" + entries(3).replacingOccurrences(of: "\n", with: "\r\n"),
            #"<a href="https://example.com/1">One <b>bold</b> &lt;i&gt; <i>x</i></a><abbr>no</abbr><a\nhref = "https://example.com/2">Two\nlines</a>"#,
            #"<a href="https://example.com/1">open <a href="https://example.com/2">inner</a> tail</a><a href="https://example.com/3">3</a>"#,
            #"<a href="https://example.com/?a>b">Cut</a>"#, #"<a title="</a>" href="https://example.com/">Odd</a>"#, #"<a </a><a href=https://example.com/>x</a>"#,
            #"<a href="https://example.com/1">x</a><a href="https://example.com/2">never closed <b"#, #"<a href="https://example.com/1">x</a><a href="https://example.com/2" "#,
            #"<a href="https://example.com/é/🌐">Ünï 🌐 e\#u{301} &#x1F310; &#127760; &#xD800; &#99999999999; &amp;amp; &nbsp; &AMP; &#X41;</a>"#,
            "<a\u{301} href='https://example.com/1'>mark</a><aé href='https://example.com/2'>letter</a><a_ href='https://example.com/3'>x</a><a-b href='https://example.com/4'>x</a>",
            "<a href='https://example.com/1'>\(String(repeating: "long ", count: 200))</a><a href='https://example.com/2'>  </a><a href='https://example.com/3'><b> </b></a>",
            "<a href='https://example.com/1'>1 < 2 and 3 > 2 <</a><a href='https://example.com/2'>a>\u{338}<b\u{338}>c</a>",
            entries(5_000), entries(5_001), String(repeating: "<a>x</a>", count: 5_001), String(repeating: "<a>x</a>", count: 5_000) + "<a>",
        ] { expectSame(html) }
    }

    /// The same pieces in every order find what nobody thought of. The order is the same each time.
    @Test func itReadsShuffledPiecesExactlyLikeTheEarlierReader() {
        let pieces = ["<a", "<A ", "</a", "</A>", "</a >", ">", "<", " ", "\n", "\u{A0}", "href", "=", "\"", "'", "https://example.com/", "1", "b", "é", "\u{301}", "🌐", "&amp;", "&#65;", "&", ";", "#",
                      "<b>", "</b>", "<a href=\"https://example.com/2\">", "<a href='https://example.com/3' ", " href=https://example.com/4"]
        var state: UInt64 = 42
        func next(_ limit: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(limit))
        }
        for _ in 0..<20_000 { expectSame((0..<next(24) + 1).map { _ in pieces[next(pieces.count)] }.joined()) }
    }

    /// Each of these made the earlier reader look at the rest of the file again for every tag: hours for a file this big.
    @Test(.timeLimit(.minutes(1)), arguments: ["<a>", "<a ", "<a href='x'>", "</a  ", "<a><", "<a>\n<"])
    func aDamagedFileIsReadOnce(_ piece: String) throws {
        let html = String(repeating: piece, count: 4_900_000 / piece.utf8.count)
        #expect(try BookmarkTransfer.parse(Data(html.utf8)).bookmarks.isEmpty)
    }
    @Test(.timeLimit(.minutes(1)), arguments: ["<", "&amp;", "<b>"])
    func aLongTitleIsReadOnce(_ piece: String) throws {
        let html = "<a href='https://example.com/'>" + String(repeating: piece, count: 4_900_000 / piece.utf8.count) + "x</a>"
        let title = try #require(try BookmarkTransfer.parse(Data(html.utf8)).bookmarks.first?.title)
        #expect(title == (piece == "&amp;" ? String(repeating: "&", count: 500) : piece == "<b>" ? "x" : String(repeating: "<", count: 500)))
    }

    /// Firefox and Chrome put each site's icon in the file.
    @Test(.timeLimit(.minutes(1))) func anExportWithIconsIsRead() throws {
        let icon = String(repeating: "QUJDREVG", count: 1_000)
        let html = (0..<1_500).map { "<DT><A HREF=\"https://example.com/\($0)\" ICON=\"data:image/png;base64,\(icon)\">Page \($0)</A>" }.joined(separator: "\n")
        #expect(html.utf8.count > 10_000_000)
        #expect(try BookmarkTransfer.parse(Data(html.utf8)).bookmarks.count == 1_500)
    }

    @Test func aFileOverTheLimitIsRefused() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("<a href='https://example.com/'>One</a>".utf8).write(to: url)
        #expect(try await BookmarkTransfer.read(from: url).bookmarks.map(\.title) == ["One"])
        try Data(repeating: 65, count: 50_000_001).write(to: url)
        await #expect(throws: BookmarkTransferError.tooLarge) { try await BookmarkTransfer.read(from: url) }
    }
}

/// The reader used until 1.7.6, to compare with.
private enum EarlierReader {
    static func parse(_ data: Data) throws -> BookmarkTransfer.Import {
        guard data.count <= 5_000_000 else { throw BookmarkTransferError.tooLarge }
        guard let text = String(data: data, encoding: .utf8) else { throw BookmarkTransferError.invalidEncoding }
        let anchors = try NSRegularExpression(pattern: #"<a\b([^>]*)>(.*?)</a\s*>"#, options: [.caseInsensitive, .dotMatchesLineSeparators])
        let href = try NSRegularExpression(pattern: #"(?:^|\s)href\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#, options: [.caseInsensitive])
        let tags = try NSRegularExpression(pattern: "<[^>]*>")
        var result: [Bookmark] = [], seen = Set<URL>(), skipped = 0
        let matches = anchors.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard matches.count <= 5_000 else { throw BookmarkTransferError.tooMany }
        let source = text as NSString
        for match in matches {
            let attributes = source.substring(with: match.range(at: 1))
            guard let link = href.firstMatch(in: attributes, range: NSRange(attributes.startIndex..., in: attributes)),
                  let group = (1...3).first(where: { link.range(at: $0).location != NSNotFound }) else { skipped += 1; continue }
            let raw = decodeEntities((attributes as NSString).substring(with: link.range(at: group))).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: raw), AddressResolver.isBookmarkURL(url), seen.insert(url).inserted else { skipped += 1; continue }
            let body = source.substring(with: match.range(at: 2))
            let stripped = tags.stringByReplacingMatches(in: body, range: NSRange(body.startIndex..., in: body), withTemplate: "")
            let title = decodeEntities(stripped).trimmingCharacters(in: .whitespacesAndNewlines)
            result.append(Bookmark(title: title.isEmpty ? (url.host ?? "Saved page") : String(title.prefix(500)), url: url))
        }
        return BookmarkTransfer.Import(bookmarks: result, skipped: skipped)
    }
    private static func decodeEntities(_ value: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"&(#x[0-9a-fA-F]+|#[0-9]+|amp|quot|apos|lt|gt);"#) else { return value }
        var result = value
        for match in regex.matches(in: value, range: NSRange(value.startIndex..., in: value)).reversed() {
            let entity = (value as NSString).substring(with: match.range(at: 1))
            let replacements = ["amp": "&", "quot": "\"", "apos": "'", "lt": "<", "gt": ">"]
            let decoded: String?
            if entity.hasPrefix("#") {
                let number = entity.hasPrefix("#x") ? UInt32(entity.dropFirst(2), radix: 16) : UInt32(entity.dropFirst())
                decoded = number.flatMap(UnicodeScalar.init).map(String.init)
            } else { decoded = replacements[entity] }
            if let decoded, let range = Range(match.range, in: result) { result.replaceSubrange(range, with: decoded) }
        }
        return result
    }
}
