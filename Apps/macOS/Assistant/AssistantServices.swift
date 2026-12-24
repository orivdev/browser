import BrowserEngine
import Foundation
import Observation

struct AssistantServices: Sendable {
    let answering: any AssistantAnswering
    let keeping: any AssistantKeeping
    let models: [AssistantModel]
    let defaultModel: AssistantModel
    let onDeviceAvailable: Bool
    var disconnected = false

    static func make() -> Self {
        let local = AssistantModel(service: .onDevice, id: "local", name: "On this Mac")
        return Self(answering: Disconnected(), keeping: Disconnected(), models: [
            local, AssistantModel(service: .anthropic, id: "anthropic", name: "Claude"),
            AssistantModel(service: .openAI, id: "openAI", name: "OpenAI")
        ], defaultModel: local, onDeviceAvailable: false, disconnected: true)
    }

    private struct Disconnected: AssistantAnswering, AssistantKeeping {
        func answer(_ conversation: [AssistantMessage], model: AssistantModel) -> AsyncThrowingStream<AssistantEvent, any Error> {
            AsyncThrowingStream { $0.finish(throwing: AssistantProblem.notAvailable) }
        }
        func hasKey(for service: AssistantService) -> Bool { false }
        func save(_ key: String, for service: AssistantService) throws { throw AssistantProblem.notAvailable }
        func removeKey(for service: AssistantService) throws { throw AssistantProblem.notAvailable }
    }
}

extension AssistantService {
    var title: String {
        switch self {
        case .onDevice: "On this Mac"
        case .anthropic: "Anthropic"
        case .openAI: "OpenAI"
        }
    }

    var destination: String { self == .onDevice ? "Nothing leaves this Mac" : "Sent to \(title) with your key" }
}

/// Created on the first visit to Settings or the first command, never as part of window setup.
@MainActor @Observable final class AssistantPreferences {
    static let shared = AssistantPreferences(services: .make(), defaults: SessionFactory.isTesting ? nil : .standard)
    let services: AssistantServices
    private let defaults: UserDefaults?
    var enabled: Bool { didSet { defaults?.set(enabled, forKey: "assistantEnabled") } }
    var model: AssistantModel { didSet { defaults?.set(model.id, forKey: "assistantModel") } }
    private(set) var saved: Set<AssistantService> = []
    var width: CGFloat
    func rememberWidth() { defaults?.set(width, forKey: "assistantWidth") }

    init(services: AssistantServices, defaults: UserDefaults? = nil) {
        self.services = services
        self.defaults = defaults
        enabled = defaults?.bool(forKey: "assistantEnabled") == true
        width = defaults?.object(forKey: "assistantWidth") as? Double ?? AssistantLayout.preferred
        model = services.models.first { $0.id == defaults?.string(forKey: "assistantModel") } ?? services.defaultModel
        for service in AssistantService.allCases where service != .onDevice && services.keeping.hasKey(for: service) {
            saved.insert(service)
        }
    }

    var usable: [AssistantModel] {
        services.models.filter { $0.service == .onDevice ? services.onDeviceAvailable : saved.contains($0.service) }
    }

    func save(_ key: String, for service: AssistantService) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, service != .onDevice else { throw AssistantProblem.noKey }
        try services.keeping.save(trimmed, for: service)
        saved.insert(service)
    }

    func remove(_ service: AssistantService) throws {
        try services.keeping.removeKey(for: service)
        saved.remove(service)
    }
}
