import Foundation

public struct AssistantEngine: AssistantAnswering {
    /// The first model for each service is its default.
    public static let models: [AssistantModel] = [
        .init(service: .onDevice, id: "apple", name: "Apple Intelligence"),
        .init(service: .anthropic, id: "claude-opus-5-6", name: "Claude Opus 5.6"),
        .init(service: .anthropic, id: "claude-sonnet-5-6", name: "Claude Sonnet 5.6"),
        .init(service: .anthropic, id: "claude-haiku-5-5", name: "Claude Haiku 5.5"),
        .init(service: .openAI, id: "gpt-6.2-sol", name: "GPT-6.2 Sol"),
        .init(service: .openAI, id: "gpt-6.3-astra", name: "GPT-6.3 Astra"),
        .init(service: .openAI, id: "gpt-6-luna", name: "GPT-6 Luna")
    ]

    public static func defaultModel(for service: AssistantService) -> AssistantModel {
        models.first { $0.service == service }!
    }

    public static var onDeviceAvailability: PageSummary.Availability { SummaryModel.apple.availability() }

    let credential: @Sendable (AssistantService) throws -> AssistantCredential
    let device: AssistantDevice
    let protocolClass: URLProtocol.Type?

    public init(keychain: AssistantKeychain = AssistantKeychain()) {
        self.init(credential: keychain.credential)
    }

    init(credential: @escaping @Sendable (AssistantService) throws -> AssistantCredential,
         device: AssistantDevice = .apple, protocolClass: URLProtocol.Type? = nil) {
        self.credential = credential
        self.device = device
        self.protocolClass = protocolClass
    }

    public func answer(_ conversation: [AssistantMessage], model: AssistantModel) -> AsyncThrowingStream<AssistantEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let output = AssistantOutput(continuation)
                do {
                    try Task.checkCancellation()
                    guard Self.models.contains(where: { $0.service == model.service && $0.id == model.id }) else {
                        throw AssistantProblem.modelMissing
                    }
                    guard conversation.last?.role == .person else { throw AssistantProblem.failed(status: nil) }
                    switch model.service {
                    case .onDevice: try await device.answer(conversation, output: output)
                    case .anthropic, .openAI:
                        let request = try AssistantRequest.make(conversation, model: model, credential: credential(model.service))
                        try await AssistantTransport.send(request, service: model.service, output: output, protocolClass: protocolClass)
                    }
                    await output.finish()
                } catch {
                    await output.finish(error as? AssistantProblem ?? .failed(status: nil))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Show the first word immediately. A timer also delivers the tail of a burst during a pause.
actor AssistantOutput {
    private let stream: AsyncThrowingStream<AssistantEvent, any Error>.Continuation
    private var pending = ""
    private var timer: Task<Void, Never>?
    private var thinking = false
    private(set) var started = false

    init(_ stream: AsyncThrowingStream<AssistantEvent, any Error>.Continuation) { self.stream = stream }

    func emit(_ event: AssistantEvent) {
        switch event {
        case .thinking:
            if !thinking && !started { stream.yield(.thinking); thinking = true }
        case .readExcerpts: stream.yield(event)
        case .text(let text):
            guard !text.isEmpty else { return }
            if !started { stream.yield(event); started = true }
            else { pending += text }
            if timer == nil {
                timer = Task {
                    try? await Task.sleep(for: .milliseconds(30))
                    if !Task.isCancelled { flush() }
                }
            }
        case .cutShort: flush(); stream.yield(event)
        }
    }

    private func flush() {
        timer?.cancel()
        timer = nil
        if !pending.isEmpty { stream.yield(.text(pending)); pending = "" }
    }

    func finish(_ problem: AssistantProblem? = nil) {
        if problem == .declined { pending = "" }
        flush()
        stream.finish(throwing: problem)
    }
}
