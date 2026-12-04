import Foundation
import Observation

/// Developer settings for this device: one switch for every profile, stored locally and never synced.
///
/// When Web Inspector is allowed, Safari's Develop menu can attach to Oriv's regular tabs: on this
/// Mac, or on a Mac the iPhone is connected to. An attached inspector sees everything in the tab,
/// so private tabs are never inspectable, and turning the switch off applies to open tabs at once.
@MainActor @Observable
public final class DeveloperTools {
    /// Posted with the instance as its object when `allowsWebInspector` changes.
    public static let didChange = Notification.Name("OrivDeveloperToolsDidChange")
    /// The device-wide instance. Tests get one that saves nothing.
    public static let shared = DeveloperTools(defaults: SessionFactory.isTesting ? nil : .standard)
    static let key = "developer.allowWebInspector"

    /// Off in release builds. Development builds start with it on, as they did before the setting existed.
    public static var defaultValue: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    @ObservationIgnored private let defaults: UserDefaults?
    public var allowsWebInspector: Bool {
        didSet {
            guard allowsWebInspector != oldValue else { return }
            defaults?.set(allowsWebInspector, forKey: Self.key)
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
    }

    public init(defaults: UserDefaults?, defaultValue: Bool = DeveloperTools.defaultValue) {
        self.defaults = defaults
        allowsWebInspector = defaults?.object(forKey: Self.key) as? Bool ?? defaultValue
    }

    /// Whether a tab's page may be inspected. Private tabs never are.
    public func allowsInspection(isPrivate: Bool) -> Bool { allowsWebInspector && !isPrivate }
}
