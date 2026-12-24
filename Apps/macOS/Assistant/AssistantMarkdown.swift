import BrowserEngine
import SwiftUI

/// A small, inert Markdown dialect. No HTML parser, image attachments, data detectors
/// or automatic link resolution. Only the unfinished line is provisional.
@MainActor @Observable final class AssistantMarkdown {
    enum Block: Equatable {
        case body(String), heading(String), quote(String), item(String, String), code(String), table([[String]])
    }

    private(set) var text = ""
    private(set) var addresses = Set<String>()
    private var complete: [Block] = []
    private var partial = ""
    private var fenced = false
    private var adjacent = false
    private var table = false

    init(sources: [AssistantMessage] = []) {
        for message in sources where message.role == .person {
            collect(message.text)
            for page in message.pages {
                if let url = page.url { addresses.insert(url.absoluteString) }
                collect(page.text)
            }
        }
    }

    private func collect(_ source: String) {
        for match in source.matches(of: /(?:^|[\s(<"“])((?:https?):\/\/[^\s<>"“”⟦⟧]+)/) {
            var token = match.1
            while let last = token.last, ".,;)".contains(last) { token = token.dropLast() }
            addresses.insert(String(token))
        }
    }

    func permitted(_ address: String) -> URL? {
        guard addresses.contains(address), let url = URL(string: address, encodingInvalidCharacters: false),
              url.absoluteString.utf8.elementsEqual(address.utf8), ["http", "https"].contains(url.scheme),
              url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
        return url
    }

    static func clean(_ raw: String) -> String {
        String(raw.unicodeScalars.filter {
            $0 == "\n" || ($0.properties.generalCategory != .control && $0.properties.generalCategory != .format)
        })
    }

    func append(_ delta: String) {
        let safe = Self.clean(delta)
        text.append(safe)
        var rest = safe[...]
        while let end = rest.firstIndex(of: "\n") {
            partial.append(contentsOf: rest[..<end])
            consume(partial, into: &complete, fenced: &fenced, adjacent: &adjacent, table: &table)
            partial = ""
            rest = rest[rest.index(after: end)...]
        }
        partial.append(contentsOf: rest)
    }

    var blocks: [Block] {
        guard !partial.isEmpty else { return complete }
        var result = complete, fence = fenced, next = adjacent, inTable = table
        consume(partial, into: &result, fenced: &fence, adjacent: &next, table: &inTable)
        return result
    }

    private func consume(_ raw: String, into blocks: inout [Block], fenced: inout Bool, adjacent: inout Bool, table: inout Bool) {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("```") { fenced.toggle(); adjacent = false; table = false; return }
        if fenced { blocks.append(.code(raw)); return }
        let row = cells(line)
        if table, row.count > 1, case .table(var rows) = blocks.last {
            rows.append(row)
            blocks[blocks.count - 1] = .table(rows)
            return
        }
        table = false
        if adjacent, row.count > 1, row.allSatisfy({ $0.wholeMatch(of: /:?-+:?/) != nil }),
           case .body(let previous) = blocks.last, cells(previous).count == row.count {
            blocks[blocks.count - 1] = .table([cells(previous)])
            table = true
            return
        }
        adjacent = !line.isEmpty
        guard adjacent else { return }
        if let heading = line.firstMatch(of: /^(?:#{1,6}) (.+)/) {
            blocks.append(.heading(String(heading.1)))
        } else if line.first == ">" {
            blocks.append(.quote(String(line.dropFirst()).trimmingCharacters(in: .whitespaces)))
        } else if let item = line.firstMatch(of: /^([-+*]|[0-9]+[.)]) +(.+)/) {
            blocks.append(.item(item.1.count == 1 ? "•" : String(item.1), String(item.2)))
        } else { blocks.append(.body(line)) }
    }

    private func cells(_ line: String) -> [String] {
        guard line.contains("|") else { return [] }
        return line.trimmingCharacters(in: CharacterSet(charactersIn: "|")).split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// Assign only attributes we create. Unapproved destinations remain visible as text.
    func inline(_ line: String) -> AttributedString {
        var result = AttributedString()
        var start = line.startIndex
        let tokens = /!?\[[^\]\n]*\]\([^\s)]*\)|`[^`]+`|\*\*[^*]+\*\*|__[^_]+__|\*[^*]+\*|_[^_]+_|https?:\/\/[^\s<>"]+/
        for match in line.matches(of: tokens) {
            result.append(AttributedString(line[start..<match.range.lowerBound]))
            let raw = match.output
            var part = AttributedString(raw)
            switch raw.first {
            case "`":
                part = AttributedString(raw.dropFirst().dropLast())
                part.inlinePresentationIntent = .code
            case "*", "_":
                // Delimiters inside identifiers or multiplication are literal.
                if match.range.lowerBound > line.startIndex,
                   line[line.index(before: match.range.lowerBound)].isLetterOrNumber { break }
                if match.range.upperBound < line.endIndex, line[match.range.upperBound].isLetterOrNumber { break }
                let strong = raw.hasPrefix("**") || raw.hasPrefix("__")
                let n = strong ? 2 : 1
                part = AttributedString(raw.dropFirst(n).dropLast(n))
                part.inlinePresentationIntent = strong ? .stronglyEmphasized : .emphasized
            case "[", "!":
                if let middle = raw.range(of: "](") {
                    let label = raw[raw.index(after: raw.startIndex)..<middle.lowerBound]
                    let address = String(raw[middle.upperBound...].dropLast())
                    if raw.first == "!" { part = AttributedString(label.dropFirst()) }
                    else if let url = permitted(address) {
                        part = AttributedString(label.isEmpty ? address : String(label))
                        part.link = url
                    }
                }
            default:
                if let url = permitted(String(raw)) { part.link = url }
            }
            result.append(part)
            start = match.range.upperBound
        }
        result.append(AttributedString(line[start...]))
        return result
    }
}

private extension Character {
    var isLetterOrNumber: Bool { isLetter || isNumber }
}

struct AssistantAnswer: View {
    let answer: AssistantMarkdown
    let open: (URL) -> Void

    var body: some View {
        LazyVStack(alignment: .leading, spacing: OrivSpacing.small) {
            ForEach(answer.blocks.enumerated(), id: \.offset) { _, block in
                Line(block: block, answer: answer).equatable()
            }
        }
        .textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { url in
            guard answer.permitted(url.absoluteString) != nil else { return .discarded }
            open(url)
            return .handled
        })
    }

    private struct Line: View, Equatable {
        @Environment(\.browserTheme) private var theme
        let block: AssistantMarkdown.Block
        let answer: AssistantMarkdown
        nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.block == rhs.block && lhs.answer === rhs.answer }

        var body: some View {
            switch block {
            case .heading(let value): rich(value).font(OrivType.title).accessibilityAddTraits(.isHeader)
            case .body(let value): rich(value)
            case .item(let marker, let value):
                HStack(alignment: .firstTextBaseline, spacing: OrivSpacing.small) { Text(marker); rich(value) }
            case .quote(let value):
                rich(value).foregroundStyle(theme.textSecondary).padding(.leading, OrivSpacing.medium)
                    .overlay(alignment: .leading) { Rectangle().fill(theme.separator).frame(width: OrivOutline.enhanced) }
            case .code(let value):
                Text(verbatim: value).font(OrivType.detail.monospaced()).padding(OrivSpacing.small)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.canvas, in: RoundedRectangle(cornerRadius: OrivRadius.control))
            case .table(let rows):
                ScrollView(.horizontal) {
                    Grid(alignment: .leading, horizontalSpacing: OrivSpacing.large, verticalSpacing: OrivSpacing.small) {
                        ForEach(rows.indices, id: \.self) { index in
                            GridRow {
                                ForEach(rows[index].indices, id: \.self) { col in
                                    rich(rows[index][col]).font(index == 0 ? OrivType.headline : OrivType.detail)
                                }
                            }
                            if index == 0 { Divider().gridCellUnsizedAxes(.horizontal) }
                        }
                    }
                    .padding(OrivSpacing.medium)
                }
                .background(theme.canvas, in: RoundedRectangle(cornerRadius: OrivRadius.control))
            }
        }

        private func rich(_ value: String) -> some View {
            let content = answer.inline(value)
            let links = content.runs.compactMap { $0.link?.absoluteString }
            return Text(content).lineSpacing(OrivSpacing.xxs).fixedSize(horizontal: false, vertical: true)
                .help(links.joined(separator: "\n"))
        }
    }
}
