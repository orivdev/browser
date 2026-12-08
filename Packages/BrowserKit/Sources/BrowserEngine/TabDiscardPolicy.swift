import Foundation

/// A conservative allowlist. Private interaction state is never exported to disk.
/// Keep private pages resident until ephemeral restoration has separate acceptance.
struct TabDiscardPolicy {
    static let idleInterval: TimeInterval = 10 * 60
    static let recentUseInterval: TimeInterval = 60

    /// How many live pages a Mac profile keeps before it releases idle ones: one per GB of
    /// memory, from 8 to 32. Within it, pages stay live however long they go unused, so
    /// returning to a tab never reloads it; memory pressure can still release them.
    static func liveTabBudget(physicalMemory: UInt64) -> Int {
        min(32, max(8, Int(physicalMemory >> 30)))
    }

    /// A profile in the background keeps half, and never fewer than the recently used reserve.
    static func inactiveProfileBudget(_ budget: Int, reserve: Int) -> Int {
        max(reserve, budget / 2)
    }
    var isSelected = false
    var isPinned = false
    var isPrivate = false
    var hasEditedFields = false
    var isLoading = false
    var isCapturing = false
    var hasDownloads = false
    var hasTerminated = false
    var hasRequestBody = false
    var committedMethod: String?
    var pendingMethod: String?

    var allowsDiscard: Bool {
        !isSelected && !isPinned && !isPrivate && !hasEditedFields && !isLoading &&
        !isCapturing && !hasDownloads && !hasTerminated && !hasRequestBody && committedMethod == "GET" &&
        (pendingMethod == nil || pendingMethod == "GET")
    }

    static func isOldEnough(lastUsed: TimeInterval, now: TimeInterval, underMemoryPressure: Bool) -> Bool {
        now - lastUsed >= (underMemoryPressure ? recentUseInterval : idleInterval)
    }
}
