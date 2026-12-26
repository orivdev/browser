import AppKit
import AuthenticationServices
import OrivVault
import OSLog
import XCTest
@testable import PersonalBrowser

/// Apple Passwords' "Export Data to Another App" launches or wakes Oriv with an NSUserActivity.
/// AppKit hands it to the app delegate; SwiftUI only passes it to a window that's already open,
/// so Oriv must take it there, with or without a browser window.
@MainActor final class PasswordsExchangeDeliveryTests: BackgroundUITestCase {
    private var presented = 0
    private var listening = false

    /// Counts what Oriv shows instead of opening the Passwords window.
    private func listen() {
        guard !listening else { return }
        listening = true
        let exchange = PasswordsExchange.shared
        Self.empty(exchange)
        let previous = exchange.present
        presented = 0
        exchange.present = { [weak self] in self?.presented += 1 }
        addTeardownBlock { @MainActor in exchange.present = previous; Self.empty(exchange) }
    }

    private static func empty(_ exchange: PasswordsExchange) {
        exchange.passwordsLocked()
        while exchange.next() != nil {}
    }

    /// Asks for the next import as the unlocked window does, until it's there.
    private func review(_ exchange: PasswordsExchange) async throws -> (file: VaultImportFile?, error: String?) {
        var result: (file: VaultImportFile?, error: String?) = (nil, nil)
        try await eventually("the import is read") {
            result = exchange.take()
            return result.file != nil || result.error != nil
        }
        return result
    }

    private func continueActivity(_ userInfo: [AnyHashable: Any]) throws -> Bool? {
        listen()
        let activity = NSUserActivity(activityType: ASCredentialExchangeActivity)
        activity.userInfo = userInfo
        let delegate = try XCTUnwrap(NSApp.delegate)
        XCTAssertEqual(delegate.application?(NSApp, willContinueUserActivityWithType: ASCredentialExchangeActivity), true)
        return delegate.application?(NSApp, continue: activity, restorationHandler: { _ in })
    }

    func testAppDelegateTakesTheExportWithoutABrowserWindow() async throws {
        XCTAssertEqual(try continueActivity([ASCredentialImportToken: UUID()]), true)
        XCTAssertEqual(presented, 1, "The Passwords window opens so it can unlock")
        XCTAssertTrue(PasswordsExchange.shared.hasPending)
        // A made-up token can't be redeemed, so this ends in a message rather than silence.
        let result = try await review(.shared)
        XCTAssertNotNil(result.error)
    }

    func testTheSameExportIsTakenOnce() async throws {
        let token = UUID()
        XCTAssertEqual(try continueActivity([ASCredentialImportToken: token]), true)
        XCTAssertEqual(try continueActivity([ASCredentialImportToken: token]), true)
        XCTAssertEqual(presented, 1)
        XCTAssertNotNil(PasswordsExchange.shared.next())
        XCTAssertNil(PasswordsExchange.shared.next())
    }

    func testAnExportWithoutATokenSaysSo() throws {
        XCTAssertEqual(try continueActivity([:]), true)
        XCTAssertEqual(presented, 1)
        XCTAssertNotNil(PasswordsExchange.shared.take().error)
    }

    func testOtherActivitiesAreLeftToTheBrowserWindow() throws {
        listen()
        let delegate = try XCTUnwrap(NSApp.delegate)
        let page = NSUserActivity(activityType: "com.santhoshbalaji.oriv.dev.browsing")
        XCTAssertEqual(delegate.application?(NSApp, continue: page, restorationHandler: { _ in }), false)
        XCTAssertEqual(presented, 0)
    }

    /// An exchange whose imports finish when the test says so.
    @MainActor private final class Sender {
        let exchange = PasswordsExchange()
        private(set) var asked: [UUID] = []
        private var waiting: [UUID: CheckedContinuation<VaultImportFile, any Error>] = [:]
        init() {
            exchange.importer = { [unowned self] token in
                asked.append(token)
                return try await withCheckedThrowingContinuation { waiting[token] = $0 }
            }
        }
        func send() -> UUID {
            let token = UUID(), activity = NSUserActivity(activityType: ASCredentialExchangeActivity)
            activity.userInfo = [ASCredentialImportToken: token]
            exchange.receive(activity)
            return token
        }
        func isAsked(for token: UUID) async throws {
            try await eventually("the import is asked for") { self.waiting[token] != nil }
        }
        func finish(_ token: UUID, _ result: Result<VaultImportFile, any Error>) async throws {
            try await isAsked(for: token)
            try XCTUnwrap(waiting.removeValue(forKey: token)).resume(with: result)
            for _ in 0..<20 { await Task.yield() }
        }
        static func file(_ name: String) -> VaultImportFile {
            VaultImportFile(format: .credentialExchange, records: [VaultImportRecord(title: name)], withoutPassword: 0,
                            verificationCodes: 0, unsupported: 0, sourceName: name)
        }
    }

    func testExportsAreAskedForOneAtATimeAndOnlyForAReview() async throws {
        let sender = Sender(), exchange = sender.exchange
        let first = sender.send(), second = sender.send()
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(sender.asked, [], "nothing is read until it can be reviewed")
        XCTAssertTrue(exchange.hasPending)
        // The window can ask as often as it likes.
        for _ in 0..<3 { XCTAssertNil(exchange.take().file) }
        try await sender.finish(first, .success(Sender.file("First")))
        XCTAssertEqual(sender.asked, [first])
        XCTAssertEqual(exchange.take().file?.sourceName, "First")
        XCTAssertTrue(exchange.hasPending, "the other one still waits")
        XCTAssertNil(exchange.take().file)
        try await sender.finish(second, .success(Sender.file("Second")))
        XCTAssertEqual(exchange.take().file?.sourceName, "Second")
        XCTAssertFalse(exchange.hasPending)
        XCTAssertFalse(exchange.isReceiving)
    }

    func testAFailedOrEmptyExportLeavesTheOtherOneWaiting() async throws {
        struct Refused: Error {}
        for (problem, message) in [(Refused() as any Error, "couldn’t receive"), (VaultImportError.empty, "didn’t send any")] {
            for failsFirst in [false, true] {
                let sender = Sender(), exchange = sender.exchange
                for (token, fails) in [(sender.send(), failsFirst), (sender.send(), !failsFirst)] {
                    _ = exchange.take()
                    try await sender.finish(token, fails ? .failure(problem) : .success(Sender.file("Good")))
                    let (file, error) = exchange.take()
                    XCTAssertEqual(file?.sourceName, fails ? nil : "Good", "failsFirst: \(failsFirst)")
                    XCTAssertEqual(error?.contains(message), fails ? true : nil, error ?? "nothing")
                }
                XCTAssertFalse(exchange.hasPending)
            }
        }
    }

    func testAnExportWithoutATokenLeavesTheOneBeforeItWaiting() async throws {
        let sender = Sender(), exchange = sender.exchange
        let token = sender.send()
        exchange.receive(NSUserActivity(activityType: ASCredentialExchangeActivity))
        _ = exchange.take()
        try await sender.finish(token, .success(Sender.file("Good")))
        XCTAssertEqual(exchange.take().file?.sourceName, "Good")
        XCTAssertNotNil(exchange.take().error)
    }

    /// The window asks and locks in the same moment, before the read has begun.
    func testLockingBeforeTheReadStartsLeavesTheExportWaiting() async throws {
        for asksAgainAtOnce in [true, false] {
            let sender = Sender(), exchange = sender.exchange, start = Date.now
            exchange.now = { start }
            let first = sender.send(), second = sender.send()
            _ = exchange.take()
            exchange.passwordsLocked()
            if !asksAgainAtOnce {
                for _ in 0..<50 { await Task.yield() }
                XCTAssertEqual(sender.asked, [], "a locked window reads nothing")
            }
            XCTAssertTrue(exchange.hasPending)
            exchange.now = { start.addingTimeInterval(9 * 60) }
            let (file, error) = exchange.take()
            XCTAssertNil(file)
            XCTAssertNil(error, "nothing was lost, so there's nothing to say")
            try await sender.finish(first, .success(Sender.file("First")))
            XCTAssertEqual(sender.asked, [first], "its token is used once")
            XCTAssertEqual(exchange.take().file?.sourceName, "First")

            // Waiting again doesn't start the ten minutes over.
            _ = exchange.take()
            exchange.passwordsLocked()
            exchange.now = { start.addingTimeInterval(10 * 60) }
            let late = try await review(exchange)
            XCTAssertEqual(late.error, PasswordsExchange.expiredMessage)
            XCTAssertFalse(sender.asked.contains(second))
            XCTAssertFalse(exchange.hasPending)
        }
    }

    func testTurningOffBeforeTheReadStartsEndsTheWait() async throws {
        let sender = Sender(), exchange = sender.exchange
        _ = sender.send()
        _ = exchange.take()
        exchange.passwordsTurnedOff()
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(sender.asked, [])
        let (file, error) = exchange.take()
        XCTAssertNil(file)
        XCTAssertEqual(error, PasswordsExchange.lockedMessage)
        XCTAssertFalse(exchange.hasPending)
    }

    /// An error can carry what the other app sent, and anyone at this Mac can read the log.
    func testAFailedImportLogsOnlyTheKindOfError() async throws {
        struct Quoting: Error, CustomStringConvertible { let description = "synthetic-secret-in-an-error" }
        let sender = Sender(), exchange = sender.exchange, start = Date.now
        let token = sender.send()
        _ = exchange.take()
        try await sender.finish(token, .failure(Quoting()))
        XCTAssertEqual(exchange.take().error, PasswordsExchange.failedMessage)
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        var messages: [String] = []
        try await eventually("the failure is in the log") {
            messages = try store.getEntries(at: store.position(date: start), matching: NSPredicate(format: "category == 'PasswordsExchange'"))
                .map(\.composedMessage).filter { $0.contains("import failed") }
            return !messages.isEmpty
        }
        XCTAssertEqual(messages.count, 1)
        XCTAssertFalse(messages.contains { $0.contains("synthetic-secret") })
        let known = Quoting() as NSError
        XCTAssertTrue(messages.allSatisfy { $0.hasSuffix("\(known.domain) \(known.code)") })
    }

    func testLockingDuringAReadDropsWhatWasReadAndKeepsWhatWasNot() async throws {
        for finishesFirst in [true, false] {
            let sender = Sender(), exchange = sender.exchange
            let first = sender.send(), second = sender.send()
            _ = exchange.take()
            try await sender.isAsked(for: first)
            if finishesFirst { try await sender.finish(first, .success(Sender.file("First"))) }
            exchange.passwordsLocked()
            if !finishesFirst { try await sender.finish(first, .success(Sender.file("First"))) }
            XCTAssertFalse(exchange.isReceiving)
            let (file, error) = exchange.take()
            XCTAssertNil(file)
            XCTAssertEqual(error, PasswordsExchange.lockedMessage)
            // Locking again, before the person is back, changes nothing for the one not read yet.
            exchange.passwordsLocked()
            _ = exchange.take()
            try await sender.finish(second, .success(Sender.file("Second")))
            XCTAssertEqual(exchange.take().file?.sourceName, "Second")
            XCTAssertFalse(exchange.hasPending)
        }
    }

    func testAnExportWaitsTenMinutesForAReview() async throws {
        let sender = Sender(), exchange = sender.exchange, start = Date.now
        exchange.now = { start }
        let token = sender.send()
        exchange.now = { start.addingTimeInterval(9 * 60) }
        _ = exchange.take()
        try await sender.finish(token, .success(Sender.file("Example")))
        XCTAssertEqual(exchange.take().file?.sourceName, "Example")

        exchange.now = { start }
        _ = sender.send()
        exchange.now = { start.addingTimeInterval(10 * 60) }
        let late = try await review(exchange)
        XCTAssertEqual(late.error, PasswordsExchange.expiredMessage)
        XCTAssertEqual(sender.asked, [token], "too late to ask for the passwords")
    }

    func testTurningPasswordsOffEndsTheWait() async throws {
        let sender = Sender(), exchange = sender.exchange
        _ = sender.send(); _ = sender.send()
        exchange.passwordsTurnedOff()
        let (file, error) = exchange.take()
        XCTAssertNil(file)
        XCTAssertNotNil(error)
        XCTAssertFalse(exchange.hasPending, "one message for all of them")
        XCTAssertEqual(sender.asked, [])
        exchange.passwordsTurnedOff()
        XCTAssertFalse(exchange.hasPending, "nothing waited, so there's nothing to say")
    }

    func testTokenIsReadHoweverItIsPacked() {
        let token = UUID()
        XCTAssertEqual(PasswordsExchange.token(in: [ASCredentialImportToken: token]), token)
        XCTAssertEqual(PasswordsExchange.token(in: [ASCredentialImportToken: token as NSUUID]), token)
        XCTAssertEqual(PasswordsExchange.token(in: [ASCredentialImportToken: token.uuidString]), token)
        XCTAssertNil(PasswordsExchange.token(in: [ASCredentialImportToken: "nope"]))
        XCTAssertNil(PasswordsExchange.token(in: nil))
    }
}
