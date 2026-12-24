import BrowserCore
import BrowserEngine
import Foundation
import Observation

@MainActor @Observable final class AssistantConversation: Identifiable {
    let id = UUID()
    enum State: Equatable {
        case empty, waiting, thinking, answering, done, stopped, failed(String)
        var busy: Bool { self == .waiting || self == .thinking || self == .answering }
    }

    @MainActor @Observable final class Turn: Identifiable {
        let id = UUID()
        let answerID = UUID()
        let question: String
        let model: AssistantModel
        let attachments: [UUID]
        var pages: [AssistantPage] = []
        var changed = false
        var readExcerpts = false
        var readingNote: String? {
            guard readExcerpts, model.service == .onDevice, !pages.isEmpty else { return nil }
            return pages.count == 1 ? "Apple Intelligence read parts of this page. Check important details."
                : "Apple Intelligence read parts of these pages. Check important details."
        }
        var answer = AssistantMarkdown()
        var state = State.waiting
        init(question: String, model: AssistantModel, attachments: [UUID]) {
            self.question = question
            self.model = model
            self.attachments = attachments
        }
    }

    private struct Document: Equatable {
        let url: URL?
        let revision: Int
        @MainActor init(_ tab: BrowserTab) { url = tab.url; revision = tab.documentRevision }
    }

    private let owner: UUID
    private weak var session: BrowserSession?
    private let preferences: AssistantPreferences
    private let read: @MainActor (BrowserTab) async -> AgentPage?
    @ObservationIgnored private var request: Task<Void, Never>?
    private var cache: [UUID: (Document, AssistantPage)] = [:]
    private(set) var turns: [Turn] = []
    private(set) var attached: [UUID]
    private(set) var editing = false
    var draft = "" {
        didSet {
            // Never move a draft or its history to a different service if availability changes.
            if !draft.isEmpty, selected == nil { selected = preferences.defaultModel }
        }
    }
    var selected: AssistantModel?
    var model: AssistantModel? { selected ?? preferences.defaultModel }
    var modelAvailable: Bool {
        guard let model, preferences.usable.contains(model) else { return false }
        return !model.usesPlan || preferences.services.plan?.paused == false
    }
    var state: State { turns.last?.state ?? .empty }
    static let limit = 5

    init(tab: BrowserTab, session: BrowserSession, preferences: AssistantPreferences,
         read: @escaping @MainActor (BrowserTab) async -> AgentPage? = { await $0.readForAssistant() }) {
        owner = tab.id
        attached = [tab.id]
        self.session = session
        self.preferences = preferences
        self.read = read
    }

    var available: [BrowserTab] {
        guard let session, session.isProfileActive, !session.isExternalPrivate,
              session.tabs.contains(where: { $0.id == owner && !$0.isPrivate }) else { return [] }
        return session.tabs.filter { !$0.isPrivate }
    }

    func attach(_ tab: BrowserTab) {
        guard !state.busy, attached.count < Self.limit, !attached.contains(tab.id),
              available.contains(where: { $0 === tab }) else { return }
        attached.append(tab.id)
    }

    func remove(_ id: UUID) {
        guard !state.busy else { return }
        attached.removeAll { $0 == id }
    }

    func tabClosed(_ id: UUID) {
        attached.removeAll { $0 == id }
        cache.removeValue(forKey: id)
    }

    func changed(_ tab: BrowserTab) -> Bool {
        guard let previous = cache[tab.id] else { return false }
        return previous.0 != Document(tab)
    }

    func clear() {
        stop()
        draft = ""
        editing = false
        selected = nil
        attached = [owner]
        turns.removeAll()
        cache.removeAll()
    }

    func stop() {
        request?.cancel()
        request = nil
        if state.busy { turns.last?.state = .stopped }
    }

    func edit() {
        guard !state.busy, let turn = turns.last else { return }
        draft = turn.question
        let open = Set(available.map(\.id))
        attached = turn.attachments.filter(open.contains)
        editing = true
    }

    func retry() {
        guard case .failed = state, let last = turns.last else { return }
        draft = last.question
        editing = true
        send()
    }

    func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !state.busy, !text.isEmpty, let model, modelAvailable, preferences.enabled,
              session?.selectedTabID == owner, available.contains(where: { $0.id == owner }) else { return }
        if editing { turns.removeLast(); editing = false }
        draft = ""
        let turn = Turn(question: text, model: model, attachments: attached)
        turns.append(turn)
        // Freeze every attachment before the first suspension. A later tab could navigate
        // while WebKit is still reading the first one.
        let tabs = available
        let sources = attached.compactMap { id in tabs.first { $0.id == id } }.map { ($0, Document($0)) }
        request = Task {
            do {
                try Task.checkCancellation()
                try await answer(turn, sources: sources)
            } catch {
                guard !Task.isCancelled else { return }
                if error as? AssistantProblem == .declined { turn.answer = AssistantMarkdown() }
                turn.state = .failed((error as? ReadingProblem)?.message ?? Self.reason(error, service: turn.model.service))
            }
            if !Task.isCancelled { request = nil }
        }
    }

    private struct ReadingProblem: Error {
        let message: String
        static let moved = Self(message: "A tab changed or closed while Oriv was reading. Nothing was sent.")
    }

    private func answer(_ turn: Turn, sources: [(BrowserTab, Document)]) async throws {
        guard sources.count == turn.attachments.count else {
            throw ReadingProblem(message: "An attached tab closed. Remove it to continue.")
        }
        var pages: [AssistantPage] = []
        for (tab, document) in sources {
            guard let url = document.url, let origin = SiteOrigin(url) else {
                throw ReadingProblem(message: "Oriv can’t read a start page or an internal page. Remove it to ask without it.")
            }
            guard document == Document(tab) else { throw ReadingProblem.moved }
            if let cached = cache[tab.id], cached.0 == document {
                pages.append(cached.1)
                continue
            }
            let page = await read(tab)
            try Task.checkCancellation()
            guard Document(tab) == document, !tab.isLoading else { throw ReadingProblem.moved }
            guard let page else {
                throw ReadingProblem(message: url.pathExtension.lowercased() == "pdf" ?
                    "Oriv can’t read the text in this PDF." : "Oriv can’t read this page. Open the tab and wait for it to load, or remove it.")
            }
            guard page.url == url, page.isOn({ SiteOrigin($0) == origin }) else { throw ReadingProblem.moved }
            let text = page.lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                throw ReadingProblem(message: url.pathExtension.lowercased() == "pdf" ?
                    "Oriv can’t read the text in this PDF." : "This page has no readable text.")
            }
            pages.append(AssistantPage(title: page.title.isEmpty ? tab.displayTitle : page.title,
                                       url: url, text: text, isPartial: page.isPartial))
        }
        try Task.checkCancellation()
        let remaining = available
        guard preferences.usable.contains(turn.model) else { throw AssistantProblem.notAvailable }
        guard preferences.enabled, session?.selectedTabID == owner,
              sources.allSatisfy({ tab, document in
                  remaining.contains { $0 === tab } && Document(tab) == document && !tab.isLoading
              }) else { throw ReadingProblem.moved }

        turn.changed = sources.contains { changed($0.0) }
        for ((tab, document), page) in zip(sources, pages) { cache[tab.id] = (document, page) }
        turn.pages = pages
        let messages = requestMessages()
        turn.answer = AssistantMarkdown(sources: messages)
        let stream: AsyncThrowingStream<AssistantEvent, any Error>
        if turn.model.usesPlan {
            guard let plan = preferences.services.plan else { throw AssistantProblem.planExpired }
            stream = plan.answer(messages, model: turn.model)
        } else {
            stream = preferences.services.answering.answer(messages, model: turn.model)
        }
        for try await event in stream {
            try Task.checkCancellation()
            switch event {
            case .thinking: if turn.answer.text.isEmpty { turn.state = .thinking }
            case .readExcerpts: turn.readExcerpts = true
            case .text(let delta):
                turn.answer.append(delta)
                if turn.state != .answering, !turn.answer.text.isEmpty { turn.state = .answering }
            case .cutShort:
                turn.state = .failed("The answer reached the model’s length limit.")
                return
            }
        }
        try Task.checkCancellation()
        turn.state = turn.answer.text.isEmpty ? .failed("The model returned no answer.") : .done
    }

    /// Keep each current snapshot on its first uninterrupted question. An unanswered
    /// question has no place in the history, so the next included question carries it.
    private func requestMessages() -> [AssistantMessage] {
        guard let last = turns.last else { return [] }
        var continuous = Set(last.pages.map(\.id))
        var first: [UUID: UUID] = [:]
        for turn in turns.reversed() {
            continuous.formIntersection(turn.pages.map(\.id))
            if continuous.isEmpty { break }
            if turn === last || !turn.answer.text.isEmpty {
                for id in continuous { first[id] = turn.id }
            }
        }
        var messages: [AssistantMessage] = []
        for turn in turns where turn === last || !turn.answer.text.isEmpty {
            let pages = turn.pages.filter { first[$0.id] == turn.id }
            messages.append(.init(id: turn.id, role: .person, text: turn.question, pages: pages))
            if turn !== last {
                messages.append(.init(id: turn.answerID, role: .assistant, text: turn.answer.text))
            }
        }
        return messages
    }

    static func reason(_ error: Error, service: AssistantService) -> String {
        switch error as? AssistantProblem {
        case .planCancelled: "ChatGPT sign-in or request canceled."
        case .planTimeout: "Sign-in timed out. Try again."
        case .planPending: "Finish the other ChatGPT request first."
        case .planIdentity: "Oriv couldn’t verify this ChatGPT account. Check the account and try again."
        case .planRegistration: "Oriv couldn’t complete ChatGPT sign-in."
        case .planStorage: "Oriv needs a signed build and an unlocked Keychain to use ChatGPT."
        case .planDenied: "You didn’t give Oriv access. Try again or use an API key."
        case .planConsent: "Allow plan use in Assistant settings or choose another model."
        case .planExpired, .planRevoked: "Sign in again in Assistant settings."
        case .planRetry: "The sign-in code expired. Continue with ChatGPT again."
        case .planLimit: "ChatGPT usage limit reached. Check your plan or Oriv’s limit."
        case .planRestricted: "ChatGPT plan use is unavailable for this account, workspace or region."
        case .planUnsupported: "ChatGPT can’t answer with this model or request. Choose another model."
        case .noKey: "Add a key in Assistant settings."
        case .keyRefused: "The service didn’t accept your key. Check it in Assistant settings."
        case .noCredit: "Your service account has no credit left."
        case .offline: "You’re offline. Check your connection."
        case .tooMuchText: "There’s too much text. Remove a page or start a new conversation."
        case .declined: "The model declined this question."
        case .modelMissing: "This model isn’t available. Choose another model."
        case .notAvailable: service == .onDevice
            ? "Apple Intelligence isn’t available for this question. Check Assistant settings or choose another model."
            : "Oriv can’t access your key. Check that your keychain is unlocked."
        case .busy(let delay): busyMessage(delay)
        default: "The service couldn’t finish the answer."
        }
    }

    private static func busyMessage(_ delay: TimeInterval?) -> String {
        guard let delay, delay.isFinite, delay > 0 else { return "The service is busy. Try again in a moment." }
        let unit: Double = delay < 60 ? 1 : delay < 3600 ? 60 : 3600
        let name = unit == 1 ? "second" : unit == 60 ? "minute" : "hour"
        let count = (delay / unit).rounded(.up)
        return "The service is busy. Try again in about \(count.formatted()) \(name)\(count == 1 ? "" : "s")."
    }
}
