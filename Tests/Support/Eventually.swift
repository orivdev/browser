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

/// Looks until the predicate is true or the time is up. Nothing can happen while a busy machine freezes the app,
/// so that time doesn't count, up to twice the limit. With `exact`, only an answer within the limit counts.
@MainActor func eventually(_ description: String, timeout: TimeInterval = 5,
                           poll: Duration = .milliseconds(40), scaleForWebKit: Bool = false, exact: Bool = false,
                           file: StaticString = #filePath, line: UInt = #line,
                           _ predicate: @MainActor () async throws -> Bool) async throws {
    let started = ContinuousClock.now
    let limit = scaleForWebKit ? webFixtureTimeout(timeout) : timeout
    var looks = 0, frozen = Duration.zero
    while true {
        looks += 1
        if try await predicate() {
            if exact, started.duration(to: .now) > .seconds(limit) { break }
            if scaleForWebKit { logSlowWebWait(description, started: started, timeout: timeout, file: file, line: line) }
            if frozen > .zero, started.duration(to: .now) > .seconds(limit) {
                print("ORIV_FROZEN_WAIT \(description) came after \(looks) looks and \(frozen) frozen")
            }
            return
        }
        guard started.duration(to: .now) < .seconds(limit) + min(frozen, .seconds(limit * 2)) else { break }
        let slept = ContinuousClock.now
        try await Task.sleep(for: poll)
        let extra = slept.duration(to: .now) - poll
        // A limit under two seconds measures how fast something is, so it stays exact.
        if !exact, timeout >= 2, extra > .milliseconds(250) { frozen += extra }
    }
    _ = try XCTUnwrap(nil as Bool?, "Timed out waiting for \(description) after \(limit)s, \(looks) looks and \(frozen) frozen", file: file, line: line)
}

@MainActor func waitForFixtureCondition(_ description: String, timeout: TimeInterval,
                                       file: StaticString = #filePath, line: UInt = #line,
                                       _ predicate: @MainActor () async throws -> Bool) async throws {
    try await eventually(description, timeout: timeout, scaleForWebKit: true, file: file, line: line, predicate)
}
