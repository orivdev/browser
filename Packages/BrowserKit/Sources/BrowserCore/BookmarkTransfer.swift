import Foundation

public enum BookmarkTransferError: LocalizedError {
    case tooLarge, invalidEncoding, tooMany
    public var errorDescription: String? {
        switch self {
        case .tooLarge: "Choose a bookmark HTML file smaller than 50 MB."
        case .invalidEncoding: "This file is not readable UTF-8 bookmark HTML."
        case .tooMany: "Import at most 5,000 bookmarks in one file."
        }
    }
}

/// Reads exported bookmark links as inert text. Never renders the HTML or loads linked resources.
public enum BookmarkTransfer {
    public struct Import: Sendable {
        public let bookmarks: [Bookmark]
        public let skipped: Int
    }
    /// Most of a large export is site icons. Reading 50 MB takes about a second and under 200 MB of memory.
    private static let maximumSize = 50_000_000, maximumCount = 5_000

    /// Reads a file away from the main actor. A file that grows meanwhile is still held to the limit.
    @concurrent public nonisolated static func read(from url: URL) async throws -> Import {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var data = Data()
        while let chunk = try file.read(upToCount: maximumSize + 1 - data.count), !chunk.isEmpty { data.append(chunk) }
        return try parse(data)
    }
    /// Goes through the file once, so a damaged one takes no longer than any other of its size.
    public static func parse(_ data: Data) throws -> Import {
        guard data.count <= maximumSize else { throw BookmarkTransferError.tooLarge }
        guard let text = String(data: data, encoding: .utf8) else { throw BookmarkTransferError.invalidEncoding }
        let anchors = try NSRegularExpression(pattern: #"(<a\b)|</a\s*>"#, options: [.caseInsensitive])
        let href = try NSRegularExpression(pattern: #"(?:^|\s)href\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#, options: [.caseInsensitive])
        var result: [Bookmark] = [], seen = Set<URL>(), skipped = 0, count = 0
        let source = text as NSString
        func add(_ attributes: String, _ body: String) {
            guard let link = href.firstMatch(in: attributes, range: NSRange(attributes.startIndex..., in: attributes)),
                  let group = (1...3).first(where: { link.range(at: $0).location != NSNotFound }) else { skipped += 1; return }
            let raw = decodeEntities((attributes as NSString).substring(with: link.range(at: group))).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: raw), AddressResolver.isBookmarkURL(url), seen.insert(url).inserted else { skipped += 1; return }
            let title = decodeEntities(withoutTags(body)).trimmingCharacters(in: .whitespacesAndNewlines)
            result.append(Bookmark(title: title.isEmpty ? (url.host ?? "Saved page") : String(title.prefix(500)), url: url))
        }
        // The link being read: where its attributes begin and where its title does.
        var open: (attributes: Int, body: Int)?
        anchors.enumerateMatches(in: text, range: NSRange(location: 0, length: source.length)) { match, _, stop in
            guard let match else { return }
            let isOpening = match.range(at: 1).location != NSNotFound
            guard let link = open else {
                guard isOpening else { return }
                let start = match.range.upperBound, end = source.range(of: ">", options: .literal, range: NSRange(start..<source.length))
                // Without another ">" no later link can be whole either.
                if end.location == NSNotFound { stop.pointee = true } else { open = (start, end.upperBound) }
                return
            }
            guard !isOpening, match.range.location >= link.body else { return }
            count += 1
            guard count <= maximumCount else { stop.pointee = true; return }
            add(source.substring(with: NSRange(link.attributes..<link.body - 1)), source.substring(with: NSRange(link.body..<match.range.location)))
            open = nil
        }
        guard count <= maximumCount else { throw BookmarkTransferError.tooMany }
        return Import(bookmarks: result, skipped: skipped)
    }
    private static func withoutTags(_ value: String) -> String {
        var result = "", rest = value.unicodeScalars[...]
        while let start = rest.firstIndex(of: "<"), let end = rest[start...].firstIndex(of: ">") {
            result.unicodeScalars.append(contentsOf: rest[..<start])
            rest = rest[rest.index(after: end)...]
        }
        result.unicodeScalars.append(contentsOf: rest)
        return result
    }
    public static func export(_ bookmarks: [Bookmark]) -> Data {
        let links = bookmarks.filter { AddressResolver.isBookmarkURL($0.url) }.map {
            "    <DT><A HREF=\"\(escape($0.url.absoluteString))\">\(escape($0.title))</A>"
        }.joined(separator: "\n")
        return Data("""
        <!DOCTYPE NETSCAPE-Bookmark-file-1>
        <META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
        <TITLE>Oriv Bookmarks</TITLE>
        <H1>Oriv Bookmarks</H1>
        <DL><p>
        \(links)
        </DL><p>
        """.utf8)
    }
    private static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
    private static func decodeEntities(_ value: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"&(#x[0-9a-fA-F]+|#[0-9]+|amp|quot|apos|lt|gt);"#) else { return value }
        let source = value as NSString, replacements = ["amp": "&", "quot": "\"", "apos": "'", "lt": "<", "gt": ">"]
        var result = "", end = 0
        for match in regex.matches(in: value, range: NSRange(value.startIndex..., in: value)) {
            let entity = source.substring(with: match.range(at: 1))
            let decoded: String?
            if entity.hasPrefix("#") {
                let number = entity.hasPrefix("#x") ? UInt32(entity.dropFirst(2), radix: 16) : UInt32(entity.dropFirst())
                decoded = number.flatMap(UnicodeScalar.init).map(String.init)
            } else { decoded = replacements[entity] }
            guard let decoded else { continue }
            result += source.substring(with: NSRange(end..<match.range.location)) + decoded
            end = match.range.upperBound
        }
        result += source.substring(from: end)
        return result
    }
}
