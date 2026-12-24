import Foundation
import FoundationModels

struct AssistantDevice: Sendable {
    let availability: @Sendable () -> PageSummary.Availability
    let generate: @Sendable (_ instructions: String, _ prompt: String, _ output: AssistantOutput) async throws -> Void

    static let apple = AssistantDevice(availability: SummaryModel.apple.availability) { instructions, prompt, output in
        let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
        do {
            var previous = ""
            for try await snapshot in session.streamResponse(to: prompt) {
                try Task.checkCancellation()
                // Snapshots are cumulative. Count bytes since the last character can gain a combining mark.
                guard snapshot.content.utf8.starts(with: previous.utf8) else { throw AssistantProblem.failed(status: nil) }
                let addition = snapshot.content.utf8.dropFirst(previous.utf8.count)
                await output.emit(.text(String(decoding: addition, as: UTF8.self)))
                previous = snapshot.content
            }
        } catch let error as LanguageModelSession.GenerationError {
            switch error {
            case .guardrailViolation, .refusal: throw AssistantProblem.declined
            case .exceededContextWindowSize: throw AssistantProblem.tooMuchText
            case .rateLimited, .concurrentRequests: throw AssistantProblem.busy(retryAfter: nil)
            case .unsupportedLanguageOrLocale, .assetsUnavailable: throw AssistantProblem.notAvailable
            default: throw AssistantProblem.failed(status: nil)
            }
        } catch {
            if #available(macOS 27, iOS 27, *), let error = error as? LanguageModelError {
                switch error {
                case .contextSizeExceeded: throw AssistantProblem.tooMuchText
                case .guardrailViolation, .refusal: throw AssistantProblem.declined
                case .rateLimited: throw AssistantProblem.busy(retryAfter: nil)
                case .unsupportedLanguageOrLocale: throw AssistantProblem.notAvailable
                default: break
                }
            }
            if #available(macOS 27, iOS 27, *), error is SystemLanguageModel.Error { throw AssistantProblem.notAvailable }
            throw error
        }
    }

    func answer(_ conversation: [AssistantMessage], output: AssistantOutput) async throws {
        guard availability() == .ready else { throw AssistantProblem.notAvailable }
        await output.emit(.thinking)
        let question = conversation.last?.text ?? ""
        let count = conversation.reduce(0) { $0 + $1.pages.count }
        // Reserve the whole dialogue and all page metadata before sharing room among attachments.
        func prompt(_ budget: Int) throws -> String {
            var turns: [String] = []
            for message in conversation {
                var parts = [message.role == .person ? "Person:" : "Assistant:"]
                for page in message.pages {
                    try Task.checkCancellation()
                    let excerpt = budget == 0 ? "" : try Self.excerpt(page.text, question: question, budget: budget)
                    parts.append(AssistantPrompt.page(page, excerpt: excerpt))
                }
                parts.append(AssistantPrompt.escaped(message.text))
                turns.append(parts.joined(separator: "\n"))
            }
            return turns.joined(separator: "\n\n")
        }

        let room = 9_000 - (try prompt(0)).utf8.count
        guard room >= 0, count == 0 || room / count >= 128 else { throw AssistantProblem.tooMuchText }
        let budget = room / max(1, count)
        do {
            try await generate(AssistantPrompt.instructions, prompt(budget), output)
        } catch AssistantProblem.tooMuchText {
            // Some scripts use many more tokens. Try shorter excerpts once, before any visible answer.
            guard count > 0, budget >= 384, await !output.started else { throw AssistantProblem.tooMuchText }
            try Task.checkCancellation()
            try await generate(AssistantPrompt.instructions, prompt(budget / 3), output)
        }
    }

    /// Rank bounded passages, then put the selected ones back in reading order.
    private static func excerpt(_ text: String, question: String, budget: Int) throws -> String? {
        guard text.utf8.count > budget else { return nil }
        let terms = SummaryText.words(in: question).union(SummaryText.numbers(in: question))
        var passages: [(index: Int, text: String, score: Int)] = []
        var rest = text[...]
        while !rest.isEmpty {
            try Task.checkCancellation()
            var end = rest.utf8.index(rest.startIndex, offsetBy: min(800, budget), limitedBy: rest.endIndex) ?? rest.endIndex
            while end != rest.startIndex && end.samePosition(in: text) == nil { end = rest.utf8.index(before: end) }
            if end == rest.startIndex { end = rest.index(after: end) }
            if end != rest.endIndex, let space = rest[..<end].lastIndex(where: \.isWhitespace),
               rest[..<space].utf8.count > min(800, budget) / 2 { end = rest.index(after: space) }
            let part = String(rest[..<end])
            let matches = terms.intersection(SummaryText.words(in: part).union(SummaryText.numbers(in: part)))
            passages.append((passages.count, part, matches.count))
            rest = rest[end...]
        }
        var remaining = budget, chosen: [(index: Int, text: String)] = []
        for passage in passages.sorted(by: { $0.score > $1.score }) {
            let size = passage.text.utf8.count + (chosen.isEmpty ? 0 : 5)
            if remaining >= size { chosen.append((passage.index, passage.text)); remaining -= size }
        }
        guard !chosen.isEmpty else { throw AssistantProblem.tooMuchText }
        return chosen.sorted { $0.index < $1.index }.map(\.text).joined(separator: "\n…\n")
    }
}
