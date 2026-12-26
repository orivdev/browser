import Foundation

/// How long a notice stays before it leaves on its own.
enum OrivNoticeLifetime {
    /// “Link copied”: nothing to press.
    static let confirmation: Duration = .seconds(2)
    /// “Downloading example.pdf…” with Open.
    static let withAction: Duration = .seconds(4)
    static let undo: Duration = .seconds(6)
}

/// Counts down one notice at a time. Starting again replaces the notice before it, and nothing
/// fires after `stop()`, even when the time ran out in the same moment.
@MainActor final class OrivNoticeTimer<C: Clock> where C.Duration == Duration {
    private let clock: C
    private var remaining: Duration = .zero
    private var startedAt: C.Instant?
    private var expired: (() -> Void)?
    private var task: Task<Void, Never>?
    private(set) var isPaused = false

    init(clock: C) { self.clock = clock }

    var isRunning: Bool { expired != nil }

    /// While paused, a new notice waits with its full time.
    func start(for lifetime: Duration, then expired: @escaping () -> Void) {
        stop()
        remaining = lifetime
        self.expired = expired
        if !isPaused { run() }
    }

    func setPaused(_ paused: Bool) {
        guard paused != isPaused else { return }
        isPaused = paused
        guard isRunning else { return }
        if paused {
            task?.cancel()
            task = nil
            if let startedAt { remaining = max(.zero, remaining - startedAt.duration(to: clock.now)) }
            startedAt = nil
        } else {
            run()
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        startedAt = nil
        expired = nil
    }

    private func run() {
        let start = clock.now
        startedAt = start
        task = Task { [weak self, clock, remaining] in
            try? await clock.sleep(until: start.advanced(by: remaining), tolerance: nil)
            // Both run on the main actor, so a stop or a newer notice has already cancelled this.
            guard !Task.isCancelled, let self else { return }
            let expired = self.expired
            self.stop()
            expired?()
        }
    }
}
