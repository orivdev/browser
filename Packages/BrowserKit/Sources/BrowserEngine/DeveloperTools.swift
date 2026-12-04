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

/// The browser a tab identifies itself as, from Develop → User Agent. It lasts until the tab
/// closes and is never saved. Sites see a different browser, which also changes how Oriv looks to trackers.
public enum DeveloperUserAgent: String, CaseIterable, Identifiable, Sendable {
    case standard, safariMac, safariIPhone, safariIPad, chromeMac, chromeWindows, firefoxMac, edgeWindows

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .standard: "Default (Automatically Chosen)"
        case .safariMac: "Safari — macOS"
        case .safariIPhone: "Safari — iPhone"
        case .safariIPad: "Safari — iPad"
        case .chromeMac: "Chrome — macOS"
        case .chromeWindows: "Chrome — Windows"
        case .firefoxMac: "Firefox — macOS"
        case .edgeWindows: "Edge — Windows"
        }
    }

    /// The string WebKit sends, or nil for WebKit's own.
    public var value: String? {
        switch self {
        case .standard: nil
        case .safariMac: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
        case .safariIPhone: "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1"
        case .safariIPad: "Mozilla/5.0 (iPad; CPU OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1"
        case .chromeMac: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36"
        case .chromeWindows: "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36"
        case .firefoxMac: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:146.0) Gecko/20100101 Firefox/146.0"
        case .edgeWindows: "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 Edg/143.0.0.0"
        }
    }
}
