import BrowserCore
import BrowserEngine
import UIKit
import XCTest
@testable import OrivMobile

/// Links from other apps that ask where to open, and pages that want to open another app. No app is ever opened here.
@MainActor final class MobileLinkQuestionTests: XCTestCase {
    private let signIn = URL(string: "http://127.0.0.1:8768/verify?token=secret-1")!
    private let invite = URL(string: "http://127.0.0.1:8768/invite?code=secret-2")!
    private let plain = URL(string: "http://127.0.0.1:8768/one")!
    private let host = UIViewController()
    private var profiles: MobileProfiles!
    private var unmount: (() -> Void)?

    override func setUp() async throws {
        profiles = MobileProfiles(forceEphemeral: true)
        unmount = try mountFixtureController(host)
    }
    override func tearDown() async throws {
        profiles.linkQuestions.stop()
        MobilePasswordAssistant.shared.isEditing = false
        profiles.openControllers.forEach { $0.shutdown() }; profiles.continuity.shutdown()
        host.presentedViewController?.dismiss(animated: false)
        unmount?(); unmount = nil; profiles = nil
    }

    private var session: BrowserSession { profiles.current.session }
    private func addresses() -> [URL] { session.tabs.compactMap(\.url) }
    private func question(_ title: String? = nil, file: StaticString = #filePath, line: UInt = #line) async throws -> UIAlertController {
        var found: UIAlertController?
        try await eventually("the question", file: file, line: line) {
            found = self.host.presentedViewController as? UIAlertController
            return found != nil && found?.isBeingPresented == false && found?.isBeingDismissed == false && (title == nil || found?.title == title)
        }
        return try XCTUnwrap(found, file: file, line: line)
    }
    private func choose(_ title: String, in alert: UIAlertController) throws {
        typealias Handler = @convention(block) (UIAlertAction) -> Void
        let action = try XCTUnwrap(alert.actions.first { $0.title == title }, title), block = try XCTUnwrap(action.value(forKey: "handler"))
        alert.dismiss(animated: false)
        unsafeBitCast(block as AnyObject, to: Handler.self)(action)
    }
    private func noQuestion(file: StaticString = #filePath, line: UInt = #line) async throws {
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertNil(host.presentedViewController, file: file, line: line)
    }

    func testAOneTimeLinkLoadsNothingUntilTheAnswer() async throws {
        profiles.select(BrowserProfile(name: "Work")); profiles.select(.personal)
        profiles.current.sheet = .settings
        profiles.route(signIn)
        let alert = try await question()
        XCTAssertNil(profiles.current.sheet, "Nothing covers it")
        XCTAssertEqual(alert.title, "Where should the link to http://127.0.0.1:8768 open?")
        XCTAssertFalse("\(alert.title ?? "")\(alert.message ?? "")".contains("secret"))
        XCTAssertEqual(alert.actions.map(\.title), ["Open in Personal", "Private Tab", "Open in Work", "Cancel"])
        XCTAssertEqual(alert.preferredAction?.title, "Open in Personal")
        XCTAssertEqual(addresses(), [])
        try choose("Open in Personal", in: alert)
        try await eventually("it opens") { self.addresses() == [self.signIn] }
        XCTAssertEqual(session.selectedTab?.isPrivate, false)
        XCTAssertEqual(profiles.linkQuestions.waiting, [])
    }

    func testSeveralLinksAskInTurnAndARepeatAsksOnce() async throws {
        profiles.select(BrowserProfile(name: "Work")); profiles.select(.personal)
        for url in [signIn, signIn, plain, invite, signIn] { profiles.route(url) }
        XCTAssertEqual(addresses(), [plain], "A plain link doesn't wait for the others")
        XCTAssertEqual(session.selectedTab?.isPrivate, true)
        XCTAssertEqual(profiles.linkQuestions.waiting.map(\.url), [signIn, invite])
        try choose("Private Tab", in: try await question())
        try await eventually("the first opens") { self.addresses() == [self.plain, self.signIn] }
        XCTAssertEqual(session.selectedTab?.isPrivate, true)
        try choose("Open in Work", in: try await question())
        try await eventually("the second opens in Work") { self.profiles.current.profileID != BrowserProfile.personalID && self.addresses() == [self.invite] }
        try await noQuestion()
        profiles.route(signIn)
        try choose("Cancel", in: try await question())
        try await noQuestion()
        XCTAssertEqual(addresses(), [invite])
    }

    func testWithTheSettingOffNothingAsks() async throws {
        profiles.openExternalLinksPrivately = false
        profiles.route(signIn)
        XCTAssertEqual(addresses(), [signIn]); XCTAssertEqual(session.selectedTab?.isPrivate, false)
        try await noQuestion()
    }

    func testTheQuestionWaitsForAnEditorAndComesBackWhenItGoesUnanswered() async throws {
        profiles.current.sheet = .settings
        MobilePasswordAssistant.shared.isEditing = true
        profiles.route(signIn)
        try await noQuestion()
        XCTAssertEqual(profiles.current.sheet, .settings)
        MobilePasswordAssistant.shared.isEditing = false
        let first = try await question()
        first.dismiss(animated: false)
        try await eventually("it comes back") { self.host.presentedViewController is UIAlertController && self.host.presentedViewController !== first }
        XCTAssertEqual(addresses(), [])
        try choose("Private Tab", in: try await question())
        try await eventually("it opens") { self.addresses() == [self.signIn] }
        try await noQuestion()
    }

    func testAProfileThatGoesMeanwhileTakesNoLink() async throws {
        let work = BrowserProfile(name: "Work")
        profiles.select(work); profiles.select(.personal)
        profiles.route(signIn)
        let alert = try await question()
        try profiles.archive(work.id)
        try choose("Open in Work", in: alert)
        try await eventually("a notice says so") { self.profiles.current.notice?.message == OrivStrings.linkProfileGone }
        XCTAssertEqual(addresses(), []); XCTAssertEqual(profiles.current.profileID, BrowserProfile.personalID)
    }

    func testAUserNameInTheAddressIsLeftOut() throws {
        profiles.route(try XCTUnwrap(URL(string: "http://name@127.0.0.1:8768/one")))
        XCTAssertEqual(addresses(), [plain])
        profiles.route(try XCTUnwrap(URL(string: "http://name@/")))
        XCTAssertEqual(addresses(), [plain])
        XCTAssertEqual(profiles.current.notice?.message, OrivStrings.linkAddressProblem)
    }

    func testAPageAsksBeforeItOpensAnApp() async throws {
        var opened: [String] = [], exists = true
        profiles.current.openLinkInApp = { url, done in opened.append(url.absoluteString); done(exists) }
        let page = try XCTUnwrap(URL(string: "https://shop.example/pay")), link = try XCTUnwrap(URL(string: "example-app://pay?code=secret"))
        let tab = session.addTab(url: page, load: false)
        session.handleExternalURL?(link, tab)
        var alert = try await question("Open in another app?")
        XCTAssertEqual(alert.message, "shop.example wants to open a “example-app” link in another app.")
        XCTAssertEqual(opened, [])
        alert.dismiss(animated: false)
        try await eventually("the question goes") { self.host.presentedViewController == nil }
        XCTAssertEqual(opened, [])
        session.handleExternalURL?(link, tab)
        alert = try await question()
        try choose("Open", in: alert)
        XCTAssertEqual(opened, [link.absoluteString]); XCTAssertNil(profiles.current.notice)
        try await eventually("the question goes") { self.host.presentedViewController == nil }

        exists = false
        let hidden = session.addTab(url: page, isPrivate: true, load: false)
        session.handleExternalURL?(link, hidden)
        alert = try await question()
        XCTAssertEqual(alert.message?.hasSuffix("This tab is private, but the other app will know about the link."), true)
        try choose("Open", in: alert)
        XCTAssertEqual(profiles.current.notice?.message, ExternalAppText.nothingOpensIt)
    }
}
