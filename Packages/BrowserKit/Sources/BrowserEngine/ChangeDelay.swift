import Foundation

/// Does something once a run of changes pauses, but never later than `limit` after the first of them.
/// With only the pause, changes that keep coming would put it off for ever.
@MainActor public final class ChangeDelay {
    private let pause: Duration, limit: Duration
    private let action: () -> Void
    private var deadline: ContinuousClock.Instant?
    private var stopTimer: (@MainActor () -> Void)?
    var timer = DelayTimer.system
    public var isWaiting: Bool { deadline != nil }

    public init(pause: Duration, limit: Duration, action: @escaping () -> Void) {
        self.pause = pause; self.limit = limit; self.action = action
    }
    public func schedule() {
        let now = timer.now(), deadline = deadline ?? now.advanced(by: limit)
        self.deadline = deadline
        stopTimer?()
        stopTimer = timer.after(max(.zero, min(pause, now.duration(to: deadline)))) { [weak self] in
            guard let self else { return }
            self.cancel()
            self.action()
        }
    }
    public func cancel() { stopTimer?(); stopTimer = nil; deadline = nil }
}

/// The clock behind a delay, replaced in tests.
@MainActor struct DelayTimer {
    var now: @MainActor () -> ContinuousClock.Instant
    /// Runs the closure after a while; the returned one stops it.
    var after: @MainActor (Duration, @escaping @MainActor () -> Void) -> @MainActor () -> Void

    static let system = DelayTimer(now: { .now }, after: { duration, action in
        let task = Task { @MainActor in
            do { try await Task.sleep(for: duration) } catch { return }
            if !Task.isCancelled { action() }
        }
        return { task.cancel() }
    })
}
