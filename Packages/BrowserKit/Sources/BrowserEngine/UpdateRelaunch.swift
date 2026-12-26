import Foundation

/// Relaunching to install an update reopens every tab, even for people who start Oriv
/// without restoring tabs, because they didn't choose to end their session.
@MainActor public enum UpdateRelaunch {
    nonisolated static let key = "browser.updateRelaunchAt"
    nonisolated static let profilesKey = "browser.updateRelaunchProfiles"
    nonisolated static let versionKey = "browser.updateRelaunchVersion"
    /// How long after quitting a launch of the same version still counts as that relaunch.
    nonisolated static let window: TimeInterval = 120

    /// Whether this launch is such a relaunch, decided once as Oriv starts.
    public private(set) static var isThisLaunch = false
    /// Profiles that were open before the update and haven't loaded since.
    private static var waiting: Set<UUID> = []

    public nonisolated static var currentVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "" }

    /// Call as Oriv quits for an update. `profiles` are the open ones. Any still waiting from an earlier
    /// update stay on the list.
    public static func mark(profiles: [UUID], _ defaults: UserDefaults = .standard, now: Date = .now, version: String = currentVersion) {
        defaults.set(now, forKey: key)
        defaults.set(version, forKey: versionKey)
        defaults.set(waiting.union(profiles).map(\.uuidString), forKey: profilesKey)
    }

    /// Call before any profile loads. A newer version than the one that quit is the update, however long it
    /// took to install. For the same or an older one, as when that failed, the time decides. Versions up to
    /// 1.7.6 didn't note theirs, nor which profiles were open, so then it's the time too, and all of them.
    public static func begin(profiles: [UUID], _ defaults: UserDefaults = .standard, now: Date = .now, version: String = currentVersion) {
        let isNewer = defaults.string(forKey: versionKey).map { $0.compare(version, options: .numeric) == .orderedAscending } == true
        isThisLaunch = isNewer && defaults.object(forKey: key) != nil || isRecent(defaults, now: now)
        let open = defaults.stringArray(forKey: profilesKey)?.compactMap(UUID.init(uuidString:)) ?? profiles
        waiting = isThisLaunch ? Set(open) : []
        clear(defaults)
    }

    /// Whether this profile's first load since the update is happening now.
    static func reopens(_ profile: UUID) -> Bool { waiting.remove(profile) != nil }

    nonisolated static func isRecent(_ defaults: UserDefaults?, now: Date = .now) -> Bool {
        guard let marked = defaults?.object(forKey: key) as? Date else { return false }
        let age = now.timeIntervalSince(marked)
        return age >= 0 && age < window
    }

    nonisolated static func clear(_ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key); defaults.removeObject(forKey: profilesKey); defaults.removeObject(forKey: versionKey)
    }
}
