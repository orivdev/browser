import Foundation

/// What the assistant panel and the AI services agree on. The panel never knows which service answers.
public enum AssistantService: String, Codable, CaseIterable, Sendable { case onDevice, anthropic, openAI }

public struct AssistantModel: Identifiable, Hashable, Codable, Sendable {
    public let service: AssistantService
    /// The service's own name for the model.
    public let id: String
    public let name: String
    // A plan selection is pinned to a local registration, even for the same OpenAI model.
    public var usesPlan: Bool { service == .openAI && id.hasPrefix("chatgpt:") }
    public init(service: AssistantService, id: String, name: String) { self.service = service; self.id = id; self.name = name }
}

/// A page the person attached: its text as they could read it, taken when they pressed Send.
public struct AssistantPage: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let title: String
    public let url: URL?
    public let text: String
    public let isPartial: Bool
    public init(id: UUID = UUID(), title: String, url: URL?, text: String, isPartial: Bool) {
        self.id = id; self.title = title; self.url = url; self.text = text; self.isPartial = isPartial
    }
}

public struct AssistantMessage: Identifiable, Hashable, Sendable {
    public enum Role: Sendable { case person, assistant }
    public let id: UUID
    public let role: Role
    public var text: String
    public var pages: [AssistantPage]
    public init(id: UUID = UUID(), role: Role, text: String, pages: [AssistantPage] = []) {
        self.id = id; self.role = role; self.text = text; self.pages = pages
    }
}

public enum AssistantEvent: Hashable, Sendable {
    /// It is working and has nothing to show yet.
    case thinking
    /// The on-device answer uses excerpts from one or more attached pages.
    case readExcerpts
    /// More text to add to the end of the answer.
    case text(String)
    /// The answer stopped at the service's length limit.
    case cutShort
}

public enum AssistantProblem: Error, Hashable, Sendable {
    case noKey, keyRefused, noCredit, offline, tooMuchText, declined, modelMissing, notAvailable
    case planIdentity, planDenied, planConsent, planExpired, planRevoked, planLimit, planRestricted, planUnsupported
    case planTimeout, planCancelled, planPending, planStorage, planRegistration, planRetry
    case busy(retryAfter: TimeInterval?)
    /// A short status for the person, never the service's raw reply.
    case failed(status: Int?)
}

/// Answers the last message. Ending the stream's task ends the request.
public protocol AssistantAnswering: Sendable {
    func answer(_ conversation: [AssistantMessage], model: AssistantModel) -> AsyncThrowingStream<AssistantEvent, any Error>
}

/// The person's own API keys. A key can be saved, checked for and removed, but never read back by the panel.
public protocol AssistantKeeping: Sendable {
    func hasKey(for service: AssistantService) -> Bool
    func save(_ key: String, for service: AssistantService) throws
    func removeKey(for service: AssistantService) throws
}
