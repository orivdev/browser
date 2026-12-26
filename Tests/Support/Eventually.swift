import Foundation
import XCTest

let webFixtureTimeoutScale: Double = {
    #if os(iOS)
    if let value = ProcessInfo.processInfo.environment["ORIV_CI_TIMEOUT_SCALE"],
       let scale = Double(value), (1...4).contains(scale) {
        return scale
    }
    #endif
    return 1
}()

func webFixtureTimeout(_ seconds: TimeInterval) -> TimeInterval {
    // Any callback can be the first one to reach a cold WebContent process.
    webFixtureTimeoutScale > 1 ? max(20, seconds) * webFixtureTimeoutScale : seconds
}

func logSlowWebWait(_ description: String, started: ContinuousClock.Instant,
                            timeout: TimeInterval, file: StaticString, line: UInt) {
    let elapsed = started.duration(to: .now)
    if webFixtureTimeoutScale > 1, elapsed > .seconds(timeout) {
        print("ORIV_SLOW_WEB_WAIT \(URL(fileURLWithPath: String(describing: file)).lastPathComponent):\(line) \(description) took \(elapsed) (local limit \(timeout)s)")
    }
}

/// Looks until the predicate is true or the time is up. A machine that freezes uses up the time without
/// anything having had a chance to happen, so the time only counts once there have been a few looks.
@MainActor func eventually(_ description: String, timeout: TimeInterval = 5,
                           poll: Duration = .milliseconds(40), scaleForWebKit: Bool = false,
                           file: StaticString = #filePath, line: UInt = #line,
                           _ predicate: @MainActor () async throws -> Bool) async throws {
    let started = ContinuousClock.now
    let limit = scaleForWebKit ? webFixtureTimeout(timeout) : timeout
    let deadline = started + .seconds(limit)
    // A shorter limit measures how fast something is, so it stays exact.
    let fewest = timeout < 2 ? 1 : min(10, Int(.seconds(limit) / poll))
    var looks = 0, last = started, frozen = Duration.zero
    while true {
        frozen = max(frozen, last.duration(to: .now))
        let late = ContinuousClock.now >= deadline
        looks += 1
        if try await predicate() {
            if scaleForWebKit { logSlowWebWait(description, started: started, timeout: timeout, file: file, line: line) }
            if late, looks > 2 { print("ORIV_FROZEN_WAIT \(description) came after \(looks) looks, with \(frozen) between two of them") }
            return
        }
        last = .now
        guard last < deadline || looks < fewest else { break }
        try await Task.sleep(for: poll)
    }
    _ = try XCTUnwrap(nil as Bool?, "Timed out waiting for \(description) after \(limit)s, \(looks) looks and at most \(frozen) between two", file: file, line: line)
}

@MainActor func waitForFixtureCondition(_ description: String, timeout: TimeInterval,
                                       file: StaticString = #filePath, line: UInt = #line,
                                       _ predicate: @MainActor () async throws -> Bool) async throws {
    try await eventually(description, timeout: timeout, scaleForWebKit: true, file: file, line: line, predicate)
}
