#if os(macOS)
import Foundation
import Observation

/// Shared by Mac windows, like assistant preferences. Only display information
/// survives in memory between requests. Each request checks the Keychain anew.
@MainActor @Observable public final class ChatGPTPlan {
    public struct Account: Identifiable, Equatable, Sendable {
        public let id: UUID
        public let label: String
        public let connected, enabled: Bool
    }

    public private(set) var accounts: [Account] = []
    public private(set) var active: UUID?
    public private(set) var models: [AssistantModel] = []
    public private(set) var problem: AssistantProblem?
    public private(set) var pending = false
    public private(set) var signingIn = false
    public private(set) var unconfirmed = false
    public var welcome = false
    public var current: Account? { accounts.first { $0.id == active } }
    public var paused: Bool { active.map { limited.contains($0) } ?? false }
    private var limited = Set<UUID>()
    private var declined = Set<UUID?>()
    @ObservationIgnored private var disconnecting = false
    private var catalog: [String: String] = [:]
    private let keychain: ChatGPTKeychain
    private let api: ChatGPTAPI
    private let browser: @MainActor (ChatGPTAttempt) async throws -> ChatGPTCallback
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var requests: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var renewal: Task<ChatGPTSession, any Error>?
    @ObservationIgnored private var restored = false

    public convenience init() {
        self.init(keychain: ChatGPTKeychain(), api: ChatGPTAPI()) { try await ChatGPTLoopback($0).signIn() }
    }

    init(keychain: ChatGPTKeychain, api: ChatGPTAPI,
         browser: @escaping @MainActor (ChatGPTAttempt) async throws -> ChatGPTCallback) {
        self.keychain = keychain
        self.api = api
        self.browser = browser
    }

    private func display(_ store: ChatGPTStore) {
        if active != store.active { models = []; catalog = [:] }
        active = store.active
        accounts = store.records.map {
            Account(id: $0.id, label: $0.label, connected: $0.session != nil, enabled: $0.session?.enabled == true)
        }
        if current?.enabled != true { models = []; catalog = [:] }
    }

    private func save(_ store: ChatGPTStore) throws {
        try keychain.write(store)
        display(store)
    }

    private func run(signIn: Bool = false, _ work: @escaping @MainActor () async throws -> Void) {
        guard !pending else { return }
        pending = true
        signingIn = signIn
        problem = nil
        operation = Task {
            defer { pending = false; signingIn = false; operation = nil }
            do {
                try Task.checkCancellation()
                try await work()
            } catch {
                problem = Task.isCancelled ? .planCancelled : error as? AssistantProblem ?? .planStorage
            }
        }
    }

    public func restore() {
        guard !restored, !pending else { return }
        restored = true
        reload()
    }

    public func reload() {
        run { [self] in
            guard let store = try keychain.read() else {
                active = nil
                accounts = []
                models = []
                catalog = [:]
                return
            }
            display(store)
            if current?.enabled == true { try await listModels() }
        }
    }

    public func cancel() { if signingIn { operation?.cancel() } }

    public func stop() {
        if !disconnecting { operation?.cancel() }
        stopRequests()
        restored = false
        models = []
        catalog = [:]
    }

    private func stopRequests() {
        for task in requests.values { task.cancel() }
        requests.removeAll()
    }

    public func resume() { if let active { limited.remove(active) } }

    public func signIn(account: UUID? = nil) {
        run(signIn: true) { [self] in
            let attempt = try prepare(account)
            let callback: ChatGPTCallback
            do { callback = try await browser(attempt) }
            catch AssistantProblem.planDenied {
                declined.insert(account)
                throw AssistantProblem.planDenied
            }
            try Task.checkCancellation()
            let user: ChatGPTIdentity, session: ChatGPTSession
            do {
                (user, session) = try await api.exchange(callback, attempt: attempt)
            } catch AssistantProblem.planRetry {
                if account == nil {
                    try remember(client: callback.client)
                }
                throw AssistantProblem.planRetry
            }
            try Task.checkCancellation()
            try commit(user, session: session, client: callback.client, account: account)
            declined.remove(account)
            signingIn = false
            guard session.enabled else { throw AssistantProblem.planConsent }
            try await listModels()
        }
    }

    private func prepare(_ account: UUID?) throws -> ChatGPTAttempt {
        let lock = try keychain.lock()
        defer { try? lock?.close() }
        var store: ChatGPTStore
        if let existing = try keychain.read() { store = existing }
        else {
            store = ChatGPTStore(host: "urn:uuid:" + UUID().uuidString.lowercased())
            try save(store)
        }
        let record = store.records.first { $0.id == account }
        guard account == nil || record != nil else { throw AssistantProblem.planRegistration }
        return ChatGPTAttempt(host: store.host, client: record?.client ?? store.pendingClient,
                              consent: declined.contains(account) || record?.session?.enabled == false)
    }

    private func remember(client: String) throws {
        let lock = try keychain.lock()
        defer { try? lock?.close() }
        guard var store = try keychain.read() else { throw AssistantProblem.planStorage }
        guard !store.records.contains(where: { $0.client == client }) else { throw AssistantProblem.planRegistration }
        store.pendingClient = client
        try save(store)
    }

    private func commit(_ user: ChatGPTIdentity, session: ChatGPTSession, client: String, account: UUID?) throws {
        let lock = try keychain.lock()
        defer { try? lock?.close() }
        guard var store = try keychain.read() else { throw AssistantProblem.planStorage }
        if let index = store.records.firstIndex(where: { $0.client == client }) {
            let old = store.records[index]
            guard old.id == account, old.subject == user.sub else { throw AssistantProblem.planIdentity }
            store.records[index].session = session
            store.active = old.id
        } else {
            guard account == nil else { throw AssistantProblem.planIdentity }
            // Workspaces can share an email. Number the later ones to tell them apart.
            let name = user.email ?? "ChatGPT"
            let same = store.records.filter { $0.label == name || $0.label.hasPrefix(name + " · ") }.count
            let label = same == 0 ? name : name + " · \(same + 1)"
            let record = ChatGPTRecord(id: UUID(), client: client, subject: user.sub, label: label, session: session)
            store.records.append(record)
            store.pendingClient = nil
            store.active = record.id
        }
        let first = session.enabled && !store.welcomed
        if first { store.welcomed = true }
        try save(store)
        stopRequests()
        models = []
        catalog = [:]
        welcome = first
        unconfirmed = false
    }

    public func disconnect(_ id: UUID) {
        run { [self] in
            disconnecting = true
            defer { disconnecting = false }
            stopRequests()
            _ = try? await renewal?.value
            let lock = try keychain.lock()
            defer { try? lock?.close() }
            guard var store = try keychain.read(), let i = store.records.firstIndex(where: { $0.id == id }) else {
                throw AssistantProblem.planStorage
            }
            unconfirmed = await !api.revoke(store.records[i])
            store.records[i].session = nil
            if store.active == id { store.active = nil }
            try save(store)
        }
    }

    private func listModels() async throws {
        guard let active else { throw AssistantProblem.planExpired }
        let session = try await credentials(for: active)
        try Task.checkCancellation()
        let entries: [ChatGPTAPI.Model]
        do {
            entries = try await api.models(access: session.access)
        } catch AssistantProblem.planRevoked {
            try invalidate(active, session: session)
            throw AssistantProblem.planExpired
        }
        try Task.checkCancellation()
        guard self.active == active else { throw AssistantProblem.planExpired }
        catalog = [:]
        models = entries.map { entry in
            let id = "chatgpt:\(active.uuidString):\(entry.slug)"
            catalog[id] = entry.slug
            return AssistantModel(service: .openAI, id: id, name: entry.display_name + " · ChatGPT")
        }
        if entries.isEmpty { throw AssistantProblem.modelMissing }
    }

    private func credentials(for id: UUID) async throws -> ChatGPTSession {
        guard id == active else { throw AssistantProblem.planExpired }
        if let renewal {
            let value = try await renewal.value
            guard id == active else { throw AssistantProblem.planExpired }
            return value
        }
        let task = Task { try await self.renewIfNeeded(id) }
        renewal = task
        defer { renewal = nil }
        return try await task.value
    }

    private func renewIfNeeded(_ id: UUID) async throws -> ChatGPTSession {
        let lock = try keychain.lock()
        defer { try? lock?.close() }
        guard var store = try keychain.read(), store.active == id, let i = store.records.firstIndex(where: { $0.id == id }),
              let old = store.records[i].session else { throw AssistantProblem.planExpired }
        guard old.enabled else { throw AssistantProblem.planConsent }
        if old.expires.timeIntervalSinceNow > 60 { return old }
        do {
            let new = try await api.refresh(store.records[i])
            store.records[i].session = new
            try save(store)
            guard new.enabled else { throw AssistantProblem.planConsent }
            return new
        } catch let error as AssistantProblem where error == .planRevoked || error == .planRetry {
            store.records[i].session = nil
            try save(store)
            throw AssistantProblem.planExpired
        }
    }

    // A late response must never erase a newer grant for the same account.
    private func invalidate(_ id: UUID, session: ChatGPTSession) throws {
        let lock = try keychain.lock()
        defer { try? lock?.close() }
        guard var store = try keychain.read(), let i = store.records.firstIndex(where: { $0.id == id }),
              store.records[i].session?.access == session.access else { return }
        store.records[i].session = nil
        try save(store)
    }

    public func answer(_ messages: [AssistantMessage], model: AssistantModel) -> AsyncThrowingStream<AssistantEvent, any Error> {
        let id = UUID()
        let (stream, continuation) = AsyncThrowingStream<AssistantEvent, any Error>.makeStream()
        let task = Task {
            defer { requests[id] = nil }
            let output = AssistantOutput(continuation)
            do {
                guard !pending, let active, let slug = catalog[model.id], models.contains(model),
                      messages.last?.role == .person else { throw AssistantProblem.modelMissing }
                guard !paused else { throw AssistantProblem.planLimit }
                let session = try await credentials(for: active)
                try Task.checkCancellation()
                guard self.active == active, !paused else { throw AssistantProblem.planLimit }
                let request = try AssistantRequest.make(messages, model: model, credential: .plan(session.access), planSlug: slug)
                do {
                    try await AssistantTransport.send(request, service: .openAI, output: output, protocolClass: api.protocolClass, plan: true)
                } catch AssistantProblem.planRevoked {
                    try invalidate(active, session: session)
                    throw AssistantProblem.planExpired
                }
                await output.finish()
            } catch {
                let failure = error as? AssistantProblem ?? .failed(status: nil)
                if !Task.isCancelled, let active, catalog[model.id] != nil {
                    if failure == .planLimit { limited.insert(active) }
                    if failure == .planExpired { problem = failure; models = []; catalog = [:] }
                }
                await output.finish(Task.isCancelled ? .planCancelled : failure)
            }
        }
        requests[id] = task
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }
}
#endif
