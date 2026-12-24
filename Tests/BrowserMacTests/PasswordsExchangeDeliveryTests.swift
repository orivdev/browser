import AppKit
import AuthenticationServices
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
        _ = exchange.take()
        let previous = exchange.present
        presented = 0
        exchange.present = { [weak self] in self?.presented += 1 }
        addTeardownBlock { @MainActor in exchange.present = previous; _ = exchange.take() }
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
        XCTAssertNotNil(PasswordsExchange.shared.receiveError)
    }

    func testTheSameExportIsTakenOnce() async throws {
        let token = UUID()
        XCTAssertEqual(try continueActivity([ASCredentialImportToken: token]), true)
        XCTAssertEqual(try continueActivity([ASCredentialImportToken: token]), true)
        XCTAssertEqual(presented, 1)
        // Let teardown consume the invalid token’s error before another test opens Passwords.
        try await eventually("the import finishes") { !PasswordsExchange.shared.isReceiving }
        XCTAssertNotNil(PasswordsExchange.shared.receiveError)
    }

    func testAnExportWithoutATokenSaysSo() throws {
        XCTAssertEqual(try continueActivity([:]), true)
        XCTAssertEqual(presented, 1)
        XCTAssertNotNil(PasswordsExchange.shared.receiveError)
    }

    func testOtherActivitiesAreLeftToTheBrowserWindow() throws {
        listen()
        let delegate = try XCTUnwrap(NSApp.delegate)
        let page = NSUserActivity(activityType: "com.santhoshbalaji.oriv.dev.browsing")
        XCTAssertEqual(delegate.application?(NSApp, continue: page, restorationHandler: { _ in }), false)
        XCTAssertEqual(presented, 0)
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
