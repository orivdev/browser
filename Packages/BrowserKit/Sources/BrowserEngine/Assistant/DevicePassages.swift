import Foundation
import NaturalLanguage

enum DevicePassages {
    static func source(_ page: AssistantPage, question: String, budget: Int) throws -> (text: String, partial: Bool) {
        try Task.checkCancellation()
        var address = page.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        address?.user = nil
        address?.password = nil
        let partial = page.isPartial || page.text.utf8.count > budget
        let text = page.text.utf8.count > budget ? try select(page.text, question: question, budget: budget) : page.text
        let body = "\(page.title)\n\(address?.string ?? "")\n\(text)"
            .replacingOccurrences(of: "⟦", with: "[", options: .literal)
            .replacingOccurrences(of: "⟧", with: "]", options: .literal)
        return ("\(partial ? "Excerpt only" : "Reading"):\n⟦\(body)⟧", partial)
    }

    static func overview(_ question: String) -> Bool {
        let lower = question.lowercased()
        return ["main points", "explain this", "explain the page", "summar", "what is this about", "what’s this about",
                "what is this page about", "overview"].contains { lower.contains($0) }
    }

    /// Choose whole sentences where possible. Keep an introduction and sample each section for broad questions.
    static func select(_ text: String, question: String, budget: Int) throws -> String {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var lines: [String] = []
        let width = min(450, budget)
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            var line = text[range]
            while !line.isEmpty && !Task.isCancelled {
                var end = line.utf8.index(line.startIndex, offsetBy: width, limitedBy: line.endIndex) ?? line.endIndex
                while end > line.startIndex, end.samePosition(in: text) == nil { end = line.utf8.index(before: end) }
                if end == line.startIndex { end = line.index(after: end) }
                if end != line.endIndex, let space = line[..<end].lastIndex(where: \.isWhitespace),
                   line[..<space].utf8.count > width / 2 { end = line.index(after: space) }
                let part = line[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
                if !part.isEmpty { lines.append(part) }
                line = line[end...]
            }
            return !Task.isCancelled
        }
        try Task.checkCancellation()
        let terms = SummaryText.words(in: question).union(SummaryText.numbers(in: question))
            .subtracting(["what", "when", "where", "which", "does", "about", "this", "page", "from", "have", "with", "these", "that"])
        var order: [Int] = []
        if !overview(question), !terms.isEmpty {
            var scores: [(Int, Int)] = []
            for (i, line) in lines.enumerated() {
                try Task.checkCancellation()
                let score = terms.intersection(SummaryText.words(in: line).union(SummaryText.numbers(in: line))).count
                if score > 0 { scores.append((i, score)) }
            }
            if !scores.isEmpty {
                // The lead often identifies the subject. Keep room for a match even on a single-paragraph page.
                let lead = text.split(maxSplits: 1, whereSeparator: \.isNewline).first?.utf8.count ?? 0
                var used = 0
                for i in lines.indices {
                    if used >= lead || used + lines[i].utf8.count > budget / 2 { break }
                    order.append(i)
                    used += lines[i].utf8.count + 1
                }
                // A correction or an exception may be in the sentence immediately before or after a match.
                for (index, _) in scores.sorted(by: { $0.1 > $1.1 }) {
                    order.append(index)
                    if index > 0 { order.append(index - 1) }
                    if index + 1 < lines.count { order.append(index + 1) }
                }
            }
        }
        if order.isEmpty {
            // Preserve the lead and conclusion even when the per-page share is small.
            let substantial = lines.indices.filter { lines[$0].count > 40 }
            let prose = substantial.count >= 3 ? substantial : Array(lines.indices)
            if let first = prose.first, let last = prose.last {
                order = [first, prose[prose.count / 2], last]
            }
            for part in SummaryPart.parts(of: lines) {
                if let index = part.passages.first(where: { lines[$0].count > 40 }) { order.append(index) }
            }
        }
        var chosen = Set<Int>(), room = budget
        for index in order + Array(lines.indices) where !chosen.contains(index) {
            let size = lines[index].utf8.count + (chosen.isEmpty ? 0 : 1)
            if size <= room { chosen.insert(index); room -= size }
        }
        guard !chosen.isEmpty else { throw AssistantProblem.tooMuchText }
        return chosen.sorted().map { lines[$0] }.joined(separator: "\n")
    }
}
