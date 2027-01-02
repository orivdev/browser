import BrowserCore
import Foundation

/// A link from another app that looks like it signs someone in or works only once. Nothing loads until they
/// have chosen where it opens.
struct LinkQuestion: Equatable {
    let url: URL
    var sourceName: String?

    /// Only the site: the rest of the address can hold the sign-in itself.
    private var site: String {
        URLDisplay.linkText(SignInLink.destination(inside: url) ?? url).map { $0.prefix + $0.host } ?? "this site"
    }
    var title: String { "Where should the link to \(site) open?" }
    var detail: String {
        (sourceName.map { "It comes from \($0). " } ?? "")
            + "It may sign you in or work only once. A private tab starts signed out."
    }
}

/// Links waiting for an answer, asked about one at a time in the order they came. Kept only in memory, so
/// quitting drops them.
@MainActor final class LinkQuestions {
    enum Answer: Equatable { case privately, profile(UUID), cancelled }

    private(set) var waiting: [LinkQuestion] = []
    /// Shows one question and returns the answer, or nil when there's nowhere to show it yet or it went away
    /// without one.
    private let ask: @MainActor (LinkQuestion) async -> Answer?
    private let open: @MainActor (LinkQuestion, Answer) -> Void
    private var asking: Task<Void, Never>?

    init(ask: @escaping @MainActor (LinkQuestion) async -> Answer?, open: @escaping @MainActor (LinkQuestion, Answer) -> Void) {
        self.ask = ask
        self.open = open
    }

    func add(_ question: LinkQuestion) {
        guard !waiting.contains(where: { $0.url == question.url }) else { return }
        waiting.append(question)
        guard asking == nil else { return }
        asking = Task { [weak self] in
            // A window that is opening or a sheet that is closing takes a moment. Anything else can take long.
            var tries = 0
            while !Task.isCancelled, let question = self?.waiting.first {
                if let answer = await self?.ask(question) {
                    guard !Task.isCancelled else { return }
                    self?.waiting.removeFirst()
                    if answer != .cancelled { self?.open(question, answer) }
                    tries = 0
                } else {
                    tries += 1
                    try? await Task.sleep(for: tries < 20 ? .milliseconds(100) : .seconds(1))
                }
            }
            if !Task.isCancelled { self?.asking = nil }
        }
    }

    func stop() {
        asking?.cancel(); asking = nil
        waiting = []
    }
    isolated deinit { asking?.cancel() }
}
