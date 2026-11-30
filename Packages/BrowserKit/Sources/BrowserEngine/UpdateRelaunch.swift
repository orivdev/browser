import Foundation

/// Relaunching to install an update reopens every tab, even for people who start Oriv
/// without restoring tabs, because they didn't choose to end their session.
public enum UpdateRelaunch {
    static let key = "browser.updateRelaunchAt"
    /// How long after "Relaunch to Update" a launch still counts as that relaunch.
    static let window: TimeInterval = 120

    public static func mark(_ defaults: UserDefaults = .standard, now: Date = .now) {
        defaults.set(now, forKey: key)
    }

    public static func isRecent(_ defaults: UserDefaults?, now: Date = .now) -> Bool {
        guard let marked = defaults?.object(forKey: key) as? Date else { return false }
        let age = now.timeIntervalSince(marked)
        return age >= 0 && age < window
    }

    public static func clear(_ defaults: UserDefaults = .standard) { defaults.removeObject(forKey: key) }
}
