import Foundation

/// Submission order is the write order, including synchronous durability barriers.
/// Work always runs on the worker queue (even when a caller waits on the main actor).
public final class OrderedFileWriter: @unchecked Sendable {
    private let queue: DispatchQueue
    private var failure: (any Error)? // Accessed only on queue.

    /// `qos` is how soon a write runs when the device is busy or hot. At `.utility` macOS can hold it
    /// back for seconds.
    public init(qos: DispatchQoS = .utility) { queue = DispatchQueue(label: "oriv.file-writer", qos: qos) }
    public func enqueue(_ operation: @escaping @Sendable () throws -> Void) {
        queue.async { [self] in
            do { try perform(operation) } catch { failure = error }
        }
    }
    public func write(_ operation: @escaping @Sendable () throws -> Void) async throws {
        try await write(replacingPrevious: false, operation)
    }
    /// `replacingPrevious` is only for a complete replacement snapshot. A failed earlier save must not skip it.
    package func write(replacingPrevious: Bool, _ operation: @escaping @Sendable () throws -> Void) async throws {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                do {
                    if replacingPrevious { failure = nil } else { try checkFailure() }
                    try perform(operation); continuation.resume()
                }
                catch { continuation.resume(throwing: error) }
            }
        }
    }
    public func writeAndWait(_ operation: @escaping @Sendable () throws -> Void = {}) throws {
        try writeAndWait(replacingPrevious: false, operation)
    }
    /// Only for a complete replacement snapshot. A failed earlier save must not skip this one.
    package func writeAndWait(replacingPrevious: Bool, _ operation: @escaping @Sendable () throws -> Void) throws {
        try afterQueued { [self] in
            if replacingPrevious { failure = nil } else { try checkFailure() }
            try perform(operation)
        }
    }
    /// Waits for the queued work, then for `operation`, and leaves an earlier failure for the next write to report.
    func afterQueued(_ operation: @escaping @Sendable () throws -> Void) throws {
        let result = WriterResult()
        let work = DispatchWorkItem { result.value = Result { try operation() } }
        queue.async(execute: work)
        // Dispatch donates the waiter's priority to this barrier and its predecessors.
        #if DEBUG
        if let probe = Self.probe { probe.waiting(self) { work.wait() } } else { work.wait() }
        #else
        work.wait()
        #endif
        try result.value!.get()
    }
    public func flush() throws { try writeAndWait() }
    private func perform(_ operation: () throws -> Void) throws {
        #if DEBUG
        if let probe = Self.probe { return try probe.run(self, operation) }
        #endif
        try operation()
    }
    #if DEBUG
    /// Lets a crash test hold writes back and look at the files around each one.
    protocol Probe: Sendable {
        func run(_ writer: OrderedFileWriter, _ operation: () throws -> Void) throws
        func waiting(_ writer: OrderedFileWriter, _ wait: () -> Void)
    }
    nonisolated(unsafe) static var probe: (any Probe)?
    #endif
    private func checkFailure() throws {
        if let error = failure { failure = nil; throw error }
    }
}

// Waiting on the work item transfers exclusive access from the queue to the waiter.
private final class WriterResult: @unchecked Sendable {
    var value: Result<Void, any Error>?
}

/// A store is accessed exclusively through this writer after it has been loaded.
public final class OrderedSessionWriter: @unchecked Sendable {
    private let store: any BrowserSessionStore
    /// A crash loses any open tabs not saved yet, so these small writes don't wait for a quiet device.
    let writer = OrderedFileWriter(qos: .userInitiated)
    private let lock = NSLock()
    private var completed: [SessionWriteCompletion] = []
    private var latestFailure: (any Error)?
    /// Whether a save meant to erase the backup failed. The next one that succeeds must erase it,
    /// whatever it was asked. Accessed only by `save`, on the writer's queue.
    private var owesDiscard = false
    public init(store: any BrowserSessionStore) { self.store = store }
    public func enqueue(_ snapshot: BrowserSnapshot, discardPrevious: Bool = false, didFinish: @escaping @Sendable () -> Void = {}) {
        writer.enqueue { [self] in
            let result = Result { try save(snapshot, discardPrevious: discardPrevious) }
            lock.lock(); completed.append(SessionWriteCompletion(snapshot: snapshot, result: result)); lock.unlock()
            didFinish()
            _ = try result.get()
        }
    }
    public func takeCompletions() -> [SessionWriteCompletion] {
        lock.lock(); defer { lock.unlock() }
        let results = completed; completed = []; return results
    }
    public func saveAndWait(_ snapshot: BrowserSnapshot, discardPrevious: Bool = false) throws {
        // A full snapshot supersedes queued saves. Their errors are still in takeCompletions().
        try writer.writeAndWait(replacingPrevious: true) { [self] in _ = try save(snapshot, discardPrevious: discardPrevious) }
    }
    private func save(_ snapshot: BrowserSnapshot, discardPrevious: Bool) throws -> Bool {
        owesDiscard = owesDiscard || discardPrevious
        do {
            let wrote = try store.save(snapshot, discardPrevious: owesDiscard)
            owesDiscard = false
            lock.withLock { latestFailure = nil }
            return wrote
        } catch { lock.withLock { latestFailure = error }; throw error }
    }
    /// Whether the newest save that ran isn't on disk.
    package var hasFailed: Bool { lock.withLock { latestFailure != nil } }
    public func flush() throws { try writer.flush() }
    /// Waits for the queued saves and throws if the newest one isn't on disk. The session still hears of
    /// the failure itself.
    package func confirmLatest() throws {
        try writer.afterQueued { [self] in if let error = lock.withLock({ latestFailure }) { throw error } }
    }
}

public struct SessionWriteCompletion: Sendable {
    public let snapshot: BrowserSnapshot
    public let result: Result<Bool, any Error>
}
