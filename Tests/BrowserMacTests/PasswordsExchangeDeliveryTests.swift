import AppKit
import AuthenticationServices
import OrivVault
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
        while exchange.hasPending { _ = exchange.take() }
        let previous = exchange.present
        presented = 0
        exchange.present = { [weak self] in self?.presented += 1 }
        addTeardownBlock { @MainActor in exchange.present = previous; while exchange.hasPending { _ = exchange.take() } }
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
        XCTAssertEqual(presented, 1, "The Passwords window opens while the other app sends")
        XCTAssertTrue(PasswordsExchange.shared.isReceiving)
        // A made-up token can't be redeemed, so this ends in a message rather than silence.
        try await eventually("the import finishes") { !PasswordsExchange.shared.isReceiving }
        XCTAssertNotNil(PasswordsExchange.shared.take().error)
    }

    func testTheSameExportIsTakenOnce() async throws {
        let token = UUID()
        XCTAssertEqual(try continueActivity([ASCredentialImportToken: token]), true)
        XCTAssertEqual(try continueActivity([ASCredentialImportToken: token]), true)
        XCTAssertEqual(presented, 1)
        // Let teardown consume the invalid token’s error before another test opens Passwords.
        try await eventually("the import finishes") { !PasswordsExchange.shared.isReceiving }
        XCTAssertNotNil(PasswordsExchange.shared.take().error)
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
        private var waiting: [UUID: CheckedContinuation<VaultImportFile, any Error>] = [:]
        init() {
            exchange.importer = { [unowned self] token in
                try await withCheckedThrowingContinuation { waiting[token] = $0 }
            }
        }
        func send() async throws -> UUID {
            let token = UUID(), activity = NSUserActivity(activityType: ASCredentialExchangeActivity)
            activity.userInfo = [ASCredentialImportToken: token]
            exchange.receive(activity)
            try await eventually("the import starts") { self.waiting[token] != nil }
            return token
        }
        func finish(_ token: UUID, _ result: Result<VaultImportFile, any Error>) async throws {
            try XCTUnwrap(waiting.removeValue(forKey: token)).resume(with: result)
            for _ in 0..<20 { await Task.yield() }
        }
        static func file(_ name: String) -> VaultImportFile {
            VaultImportFile(format: .credentialExchange, records: [VaultImportRecord(title: name)], withoutPassword: 0,
                            verificationCodes: 0, unsupported: 0, sourceName: name)
        }
    }

    func testTwoExportsAreBothKeptWhicheverFinishesFirst() async throws {
        for reversed in [false, true] {
            let sender = Sender(), exchange = sender.exchange
            let first = try await sender.send(), second = try await sender.send()
            let order = reversed ? [(second, "Second"), (first, "First")] : [(first, "First"), (second, "Second")]
            try await sender.finish(order[0].0, .success(Sender.file(order[0].1)))
            XCTAssertTrue(exchange.isReceiving, "one import is still on its way")
            try await sender.finish(order[1].0, .success(Sender.file(order[1].1)))
            XCTAssertFalse(exchange.isReceiving)
            XCTAssertEqual(exchange.take().file?.sourceName, order[0].1)
            XCTAssertTrue(exchange.hasPending, "the other import still waits")
            XCTAssertEqual(exchange.take().file?.sourceName, order[1].1)
            XCTAssertFalse(exchange.hasPending)
        }
    }

    func testAFailedOrEmptyExportLeavesTheOtherOneWaiting() async throws {
        struct Refused: Error {}
        for (problem, message) in [(Refused() as any Error, "couldn’t receive"), (VaultImportError.empty, "didn’t send any")] {
            for failsFirst in [false, true] {
                let sender = Sender(), exchange = sender.exchange
                let good = try await sender.send(), bad = try await sender.send()
                if failsFirst { try await sender.finish(bad, .failure(problem)) }
                try await sender.finish(good, .success(Sender.file("Good")))
                if !failsFirst { try await sender.finish(bad, .failure(problem)) }
                var files: [String?] = [], errors: [String] = []
                while exchange.hasPending {
                    let (file, error) = exchange.take()
                    if let file { files.append(file.sourceName) }
                    if let error { errors.append(error) }
                }
                XCTAssertEqual(files, ["Good"], "failsFirst: \(failsFirst)")
                XCTAssertEqual(errors.count, 1, "failsFirst: \(failsFirst)")
                XCTAssertTrue(errors.first?.contains(message) == true, errors.first ?? "nothing")
            }
        }
    }

    func testAnExportWithoutATokenLeavesTheOneBeforeItWaiting() async throws {
        let sender = Sender(), exchange = sender.exchange
        try await sender.finish(try await sender.send(), .success(Sender.file("Good")))
        exchange.receive(NSUserActivity(activityType: ASCredentialExchangeActivity))
        XCTAssertEqual(exchange.take().file?.sourceName, "Good")
        XCTAssertNotNil(exchange.take().error)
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
