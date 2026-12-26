import BrowserCore
import SwiftUI
import XCTest
#if os(macOS)
@testable import PersonalBrowser
#else
@testable import OrivMobile
#endif

/// Time that moves only when a test says so. Move it by whole milliseconds: 1.9 s and 0.1 s as
/// floating-point seconds add up to just under 2 s.
private final class ManualClock: Clock, @unchecked Sendable {
    struct Instant: InstantProtocol {
        var offset: Duration = .zero
        func advanced(by duration: Duration) -> Self { Self(offset: offset + duration) }
        func duration(to other: Self) -> Duration { other.offset - offset }
        static func < (left: Self, right: Self) -> Bool { left.offset < right.offset }
    }

    private let lock = NSLock()
    private var time = Instant()
    private var sleepers: [UUID: (deadline: Instant, wake: CheckedContinuation<Void, any Error>)] = [:]

    var now: Instant { lock.withLock { time } }
    var minimumResolution: Duration { .zero }
    var sleeping: Int { lock.withLock { sleepers.count } }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (wake: CheckedContinuation<Void, any Error>) in
                let result: Result<Void, any Error>? = lock.withLock {
                    if Task.isCancelled { return .failure(CancellationError()) }
                    if deadline <= time { return .success(()) }
                    sleepers[id] = (deadline, wake)
                    return nil
                }
                if let result { wake.resume(with: result) }
            }
        } onCancel: {
            lock.withLock { sleepers.removeValue(forKey: id) }?.wake.resume(throwing: CancellationError())
        }
    }

    func advance(_ duration: Duration) {
        let due = lock.withLock {
            time = time.advanced(by: duration)
            let due = sleepers.filter { $0.value.deadline <= time }
            due.keys.forEach { sleepers[$0] = nil }
            return due.values.map(\.wake)
        }
        due.forEach { $0.resume() }
    }
}

@MainActor final class SharedDesignPartsTests: XCTestCase {
    /// Lets tasks that are ready run. Enough to catch something firing that shouldn't; anything
    /// that should happen is waited for.
    private func settle() async { for _ in 0..<20 { await Task.yield() } }

    /// Waits until the countdown really sleeps, so moving the time can't overtake it.
    private func counting(_ clock: ManualClock) async throws {
        try await eventually("the countdown is asleep") { clock.sleeping == 1 }
    }

    // MARK: Timing

    func testNoticesStayForTheTimesTheDesignSets() {
        XCTAssertEqual(OrivNoticeLifetime.undo, .seconds(6))
        XCTAssertEqual(OrivNotice(message: "Link copied").lifetime, .seconds(2))
        XCTAssertEqual(OrivNotice(message: "Downloading example.pdf…", action: .init(title: "Open") {}).lifetime, .seconds(4))
        XCTAssertEqual(OrivBannerTiming.undo("a") {}.lifetime, .seconds(6))
    }

    func testAPrivatePagesNoticeNamesNothingAwayFromThatPage() {
        let open = OrivNotice.Action(title: "Open") {}, tab = UUID()
        let secret = OrivNotice.downloading("example.pdf", from: .init(id: tab, isPrivate: true), action: open)
        XCTAssertEqual(secret.message(over: tab), "Downloading example.pdf…")
        XCTAssertEqual(secret.message(over: UUID()), "Downloading a file…")
        XCTAssertEqual(secret.message(over: nil), "Downloading a file…", "A list or the tab grid")
        XCTAssertEqual(OrivNotice.downloaded("example.pdf", from: .init(id: tab, isPrivate: true), action: open).message(over: nil), "Downloaded a file")
        for page in [nil, OrivNotice.Page(id: tab, isPrivate: false)] {
            XCTAssertEqual(OrivNotice.downloading("example.pdf", from: page, action: open).message(over: nil), "Downloading example.pdf…")
        }
    }

    func testANoticeLeavesOnceItsTimeIsUp() async throws {
        let clock = ManualClock(), timer = OrivNoticeTimer(clock: clock)
        var expired = 0
        timer.start(for: .seconds(6)) { expired += 1 }
        try await counting(clock)
        clock.advance(.milliseconds(5900)); await settle()
        XCTAssertEqual(expired, 0)
        clock.advance(.milliseconds(100))
        try await eventually("the notice leaves") { expired == 1 }
        XCTAssertFalse(timer.isRunning)
        XCTAssertEqual(clock.sleeping, 0)
    }

    func testANewNoticeReplacesTheOldOneAndStartsTheTimeAgain() async throws {
        let clock = ManualClock(), timer = OrivNoticeTimer(clock: clock)
        var expired: [String] = []
        timer.start(for: .seconds(6)) { expired.append("first") }
        try await counting(clock)
        clock.advance(.seconds(5))
        timer.start(for: .seconds(6)) { expired.append("second") }
        await settle()
        try await counting(clock)
        clock.advance(.milliseconds(5900)); await settle()
        XCTAssertEqual(expired, [])
        clock.advance(.milliseconds(100))
        try await eventually("the second notice leaves") { !expired.isEmpty }
        XCTAssertEqual(expired, ["second"])
    }

    func testReadingANoticeKeepsItAndItsRemainingTime() async throws {
        let clock = ManualClock(), timer = OrivNoticeTimer(clock: clock)
        var expired = 0
        timer.start(for: .seconds(6)) { expired += 1 }
        try await counting(clock)
        clock.advance(.seconds(4))
        timer.setPaused(true)
        clock.advance(.seconds(60)); await settle()
        XCTAssertEqual(expired, 0)
        timer.setPaused(false)
        try await counting(clock)
        clock.advance(.milliseconds(1900)); await settle()
        XCTAssertEqual(expired, 0)
        clock.advance(.milliseconds(100))
        try await eventually("the notice leaves after the two seconds it had left") { expired == 1 }
    }

    func testANoticeThatReplacesOneBeingReadWaitsWithItsFullTime() async throws {
        let clock = ManualClock(), timer = OrivNoticeTimer(clock: clock)
        var expired: [String] = []
        timer.start(for: .seconds(6)) { expired.append("first") }
        try await counting(clock)
        clock.advance(.seconds(5))
        timer.setPaused(true)
        timer.start(for: .seconds(6)) { expired.append("second") }
        clock.advance(.seconds(60)); await settle()
        XCTAssertEqual(expired, [])
        timer.setPaused(false)
        try await counting(clock)
        clock.advance(.milliseconds(5900)); await settle()
        XCTAssertEqual(expired, [])
        clock.advance(.milliseconds(100))
        try await eventually("the second notice leaves") { !expired.isEmpty }
        XCTAssertEqual(expired, ["second"])
    }

    func testAClosedNoticeNeverFiresLate() async throws {
        let clock = ManualClock(), timer = OrivNoticeTimer(clock: clock)
        var expired = 0
        timer.start(for: .seconds(6)) { expired += 1 }
        try await counting(clock)
        // The time runs out in the same moment the notice is closed.
        clock.advance(.seconds(6))
        timer.stop()
        timer.setPaused(true); timer.setPaused(false)
        // Long enough for the woken task to have run.
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(expired, 0)
        XCTAssertFalse(timer.isRunning)
        XCTAssertEqual(clock.sleeping, 0)
    }

    // MARK: Copying

    func testCopiedGoesBackAfterTwoSeconds() async throws {
        let clock = ManualClock(), state = OrivCopyState(clock: clock)
        let worked = await state.run { true }
        XCTAssertTrue(worked)
        XCTAssertTrue(state.isCopied)
        try await counting(clock)
        clock.advance(.milliseconds(1900)); await settle()
        XCTAssertTrue(state.isCopied)
        clock.advance(.milliseconds(100))
        try await eventually("Copied goes back to Copy") { !state.isCopied }
        XCTAssertEqual(state.copies, 1)
    }

    func testAFailedCopyNeverSaysCopied() async {
        let clock = ManualClock(), state = OrivCopyState(clock: clock)
        let failed = await state.run { false }
        XCTAssertFalse(failed)
        XCTAssertFalse(state.isCopied)
        await state.run { true }
        XCTAssertTrue(state.isCopied)
        // The clipboard may have been emptied, so the earlier “Copied” is no longer true.
        await state.run { false }
        XCTAssertFalse(state.isCopied)
        XCTAssertEqual(state.copies, 1)
    }

    func testCopyWaitsForTouchIDAndIgnoresASecondPress() async throws {
        let state = OrivCopyState(clock: ManualClock())
        var allow: CheckedContinuation<Void, Never>?
        let first = Task { await state.run { await withCheckedContinuation { allow = $0 }; return true } }
        try await eventually("the copy waits for Touch ID") { allow != nil }
        XCTAssertFalse(state.isCopied)
        let second = await state.run { XCTFail("A second press must not copy again"); return true }
        XCTAssertFalse(second)
        allow?.resume()
        let worked = await first.value
        XCTAssertTrue(worked)
        XCTAssertTrue(state.isCopied)
    }

    func testAButtonThatMovedOnDoesNotShowTheOldCopy() async throws {
        let state = OrivCopyState(clock: ManualClock())
        var allow: CheckedContinuation<Void, Never>?
        let copy = Task { await state.run { await withCheckedContinuation { allow = $0 }; return true } }
        try await eventually("the copy waits for Touch ID") { allow != nil }
        state.reset()
        allow?.resume()
        _ = await copy.value
        XCTAssertFalse(state.isCopied)
    }

    // MARK: Words

    func testSharedWords() {
        XCTAssertEqual(OrivStrings.noResults(for: " atlas "), "No results for “atlas”.")
        XCTAssertEqual(OrivStrings.search("bookmarks"), "Search bookmarks")
        XCTAssertEqual(OrivStrings.couldNot("save the report"), "Couldn’t save the report")
        XCTAssertEqual(OrivStrings.path("Settings", "General", "Tabs"), "Settings → General → Tabs")
        XCTAssertEqual(OrivStrings.turnOffProtections, "Turn Off Protections for This Site")
        XCTAssertEqual(OrivStrings.clearPasswordHistory, "Clear Password History…")
        XCTAssertTrue(OrivStrings.previewLinksDetail.contains("⌘O"))
        XCTAssertTrue(OrivStrings.smallWindowLinksDetail.contains("⌘O"))
    }

    func testCountsUseOneAndMany() {
        XCTAssertEqual(OrivStrings.count(0, "item", "items"), "0 items")
        XCTAssertEqual(OrivStrings.count(1, "item", "items"), "1 item")
        XCTAssertEqual(OrivStrings.count(2, "password", "passwords"), "2 passwords")
        XCTAssertEqual(PasswordImportText.count(1, "login", "logins"), "1 login")
    }

    func testEveryBannerToneHasItsOwnSymbolAndInk() {
        XCTAssertEqual(Set(OrivBannerTone.allCases.map(\.symbol)).count, OrivBannerTone.allCases.count)
        XCTAssertEqual(OrivBannerTone.danger.symbol, "exclamationmark.octagon")
        XCTAssertEqual(OrivBannerTone.danger.ink(in: .graphite), Theme.graphite.danger)
        XCTAssertNotEqual(OrivBannerTone.danger.ink(in: .graphite), OrivBannerTone.warning.ink(in: .graphite))
    }

    func testReducedMotionUsesOneFade() {
        XCTAssertEqual(OrivMotion.fadeDuration, 0.12)
    }
}
