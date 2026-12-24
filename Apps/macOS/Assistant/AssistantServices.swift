import BrowserEngine
import Foundation
import Observation

struct AssistantServices: Sendable {
    let answering: any AssistantAnswering
    let keeping: any AssistantKeeping
    let availability: @MainActor @Sendable () -> PageSummary.Availability
    let models = AssistantEngine.models

    @MainActor static func make(testing: Bool = false) -> Self {
        guard !testing, !SessionFactory.isTesting else {
            return Self(answering: TestService(), keeping: TestService(), availability: { .unsupported })
        }
        let keys = AssistantKeychain()
        return Self(answering: AssistantEngine(keychain: keys), keeping: keys,
                    availability: { AssistantEngine.onDeviceAvailability })
    }

    // Even a test without an injected fixture must stay away from the model and Keychain.
    struct TestService: AssistantAnswering, AssistantKeeping {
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
        model = services.models.first { $0.id == defaults?.string(forKey: "assistantModel") } ?? AssistantEngine.defaultModel(for: .onDevice)
        for service in AssistantService.allCases where service != .onDevice && services.keeping.hasKey(for: service) {
            saved.insert(service)
        }
    }

    // Reading through the closure keeps the system model’s observable availability live in SwiftUI.
    var availability: PageSummary.Availability { services.availability() }

    var deviceDetail: String {
        switch availability {
        case .ready: "Apple Intelligence answers on this Mac. It needs no key and nothing leaves your Mac."
        case .off: "Apple Intelligence is turned off. Turn it on in System Settings to answer on this Mac without a key."
        case .preparing: "Apple’s on-device model is still downloading. Try again in a while."
        case .unsupported: "This Mac can’t use Apple Intelligence."
        }
    }

    var usable: [AssistantModel] {
        services.models.filter { $0.service == .onDevice ? availability == .ready : saved.contains($0.service) }
    }

    var defaultModel: AssistantModel? {
        let choices = usable
        if choices.contains(model) { return model }
        guard let service = choices.first?.service else { return nil }
        return AssistantEngine.defaultModel(for: service)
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
