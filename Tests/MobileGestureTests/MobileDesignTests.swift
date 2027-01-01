import AuthenticationServices
import BrowserCore
import CoreImage
@testable import BrowserEngine
import OrivVault
import SwiftUI
import WebKit
import XCTest
@testable import OrivMobile

/// The shared rows, questions, Undo and notices on iPhone. Buttons are found and pressed the way
/// VoiceOver does it, so a button that can't be reached fails here too.
@MainActor final class MobileDesignTests: XCTestCase {
    private var unmount: (() -> Void)?

    override func setUp() async throws { try AccessibilityTree.setReading(true) }
    override func tearDown() async throws { unmount?(); unmount = nil; try AccessibilityTree.setReading(false) }

    /// Shows a view on its own and returns what holds it.
    private func show<V: View>(_ view: V) throws -> UIViewController {
        let host = UIHostingController(rootView: view)
        unmount = try mountFixtureController(host)
        return host
    }
    private func element(_ identifier: String, in host: UIViewController,
                         file: StaticString = #filePath, line: UInt = #line) async throws -> NSObject {
        var found: NSObject?
        do {
            try await eventually("the element \(identifier)", file: file, line: line) {
                found = AccessibilityTree.first(identifier, in: host.view.window)
                return found != nil
            }
        } catch {
            print("Elements on screen: \(AccessibilityTree.identifiers(in: host.view.window))")
            throw error
        }
        return try XCTUnwrap(found, file: file, line: line)
    }
    private func press(_ identifier: String, in host: UIViewController,
                       file: StaticString = #filePath, line: UInt = #line) async throws {
        _ = try await element(identifier, in: host, file: file, line: line)
        do {
            // A screen that is still arriving takes no presses, and can still replace its buttons. A press
            // nothing answers does nothing, so it can be tried again.
            try await eventually("\(identifier) answers a press", file: file, line: line) {
                guard AccessibilityTree.isStill(host), let button = AccessibilityTree.first(identifier, in: host.view.window) else { return false }
                return AccessibilityTree.press(button, in: host.view.window)
            }
        } catch {
            if let button = AccessibilityTree.first(identifier, in: host.view.window) {
                print("\(identifier): \(AccessibilityTree.describe(button, in: host.view.window))")
            }
            throw error
        }
    }
    /// The question on screen, from `confirmationDialog`.
    private func question(over host: UIViewController,
                          file: StaticString = #filePath, line: UInt = #line) async throws -> UIAlertController {
        var found: UIAlertController?
        try await eventually("a question", file: file, line: line) {
            found = AccessibilityTree.presented(over: host).compactMap { $0 as? UIAlertController }.last
            // One that is still arriving can't be answered or dismissed.
            return found != nil && AccessibilityTree.isStill(host)
        }
        return try XCTUnwrap(found, file: file, line: line)
    }

    // MARK: Library

    func testLibraryIsInTheMenuAndSaysWhenFilesAreComingIn() async throws {
        XCTAssertNil(MobileLibraryView.downloading(0))
        XCTAssertEqual(MobileLibraryView.downloading(1), "1 download in progress")
        XCTAssertEqual(MobileLibraryView.downloading(2), "2 downloads in progress")
        let controller = MobileController(forceEphemeral: true)
        defer { controller.shutdown() }
        let host = try show(List { MobileLibraryMenuItem(controller: controller) })
        try await press("openLibrary", in: host)
        XCTAssertEqual(controller.sheet, .library)
    }

    func testDoneOnAPushedScreenClosesTheWholeSheet() async throws {
        let closes = Counter()
        let host = try show(NavigationStack(path: .constant([1])) {
            Color.clear.navigationDestination(for: Int.self) { _ in Color.clear.modifier(MobileSheetDone()) }
        }.environment(\.closeSheet) { closes.value += 1 })
        try await press("sheetDone", in: host)
        XCTAssertEqual(closes.value, 1)
    }

    // MARK: Profiles

    func testAProfileRowSwitchesAndItsButtonOnlyOpensIt() async throws {
        let profiles = MobileProfiles(forceEphemeral: true)
        defer { profiles.current.shutdown(); profiles.continuity.shutdown() }
        try profiles.saveName("Work", for: nil)
        profiles.select(.personal)
        let work = try XCTUnwrap(profiles.profiles.first { $0.name == "Work" })
        let host = try show(NavigationStack { MobileProfileChooser(controller: profiles.current, profiles: profiles) })
        try await press("editProfile-Work", in: host)
        // Everything a long press used to hide.
        _ = try await element("renameProfile", in: host)
        _ = try await element("archiveProfile", in: host)
        _ = try await element("deleteProfile", in: host)
        XCTAssertEqual(profiles.current.profileID, BrowserProfile.personalID, "Its button must not switch to the profile")

        try await press("deleteProfile", in: host)
        let ask = try await question(over: host)
        XCTAssertEqual(ask.title, "Delete Work?")
        XCTAssertTrue(ask.message?.contains("website data") == true && ask.message?.contains("can’t be undone") == true, ask.message ?? "no message")
        XCTAssertTrue(profiles.profiles.contains { $0.id == work.id }, "Nothing goes before the answer")
        ask.dismiss(animated: false)
        try await eventually("the first question is gone") { AccessibilityTree.presented(over: host).isEmpty }
        try await press("archiveProfile", in: host)
        let archive = try await question(over: host)
        XCTAssertEqual(archive.title, "Archive Work?")
    }

    /// The list below is off screen then, so it can't show the question.
    func testDeletingAPasswordFromItsOwnScreenAsksThere() async throws {
        let passwords = OrivPasswords(.testing(presence: NoPresence()))
        passwords.isEnabled = true
        try await eventually("the vault opens") { passwords.isReady }
        let tab = UUID()
        passwords.submitted(PasswordFormSubmission(kind: .login, username: "me@example.com", password: "sample",
                                                   origin: try XCTUnwrap(URL(string: "https://example.com"))), tabID: tab)
        passwords.accept(try XCTUnwrap(passwords.prompt(for: tab)))
        let entry = try XCTUnwrap(passwords.vault.entries.first)
        let deleted = Counter()
        let host = try show(NavigationStack(path: .constant([1])) {
            Color.clear.navigationDestination(for: Int.self) { _ in
                MobilePasswordDetail(id: entry.id, passwords: passwords, maskGeneration: 0, open: { _ in }, edit: { _ in },
                                     delete: { _ in deleted.value += 1 })
            }
        })
        try await press("passwordsDeleteButton", in: host)
        let ask = try await question(over: host)
        XCTAssertTrue(ask.title?.hasPrefix("Delete the password for") == true, ask.title ?? "no title")
        XCTAssertEqual(deleted.value, 0, "Nothing goes before the answer")
    }

    /// Opens Codes over the list, deletes its one login there and answers the question.
    private func deleteFromCodes(_ passwords: OrivPasswords) async throws -> (entry: VaultEntry, host: UIViewController) {
        passwords.isEnabled = true
        try await eventually("the vault opens") { passwords.isReady }
        _ = await passwords.unlockWindow()
        let entry = try XCTUnwrap(passwords.add(VaultEdit(title: "Example", sites: ["https://example.com"], username: "me@example.com",
                                                          password: "kodbyp-3exhuc-Fazhoq", notes: "",
                                                          oneTimeCode: "otpauth://totp/Example?secret=JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP"), kind: .login))
        let host = try show(NavigationStack { MobilePasswordsView(passwords: passwords, open: { _ in }) })
        try await press("passwordsScope-codes", in: host)
        _ = try await element("passwordsCode-\(entry.id.uuidString)", in: host)
        try await press("Details for Example", in: host)
        _ = try await element("passwordsRevealButton", in: host)
        AccessibilityTree.scrollToEnd(in: host.view.window)
        try await press("passwordsDeleteButton", in: host)
        let ask = try await question(over: host)
        try AccessibilityTree.choose("Delete", in: ask)
        try await eventually("it's gone from the list") { !passwords.vault.entries.contains { $0.id == entry.id } }
        return (entry, host)
    }

    /// Codes and Security are pushed over the list, so its own Undo is out of sight there.
    func testDeletingFromCodesOffersUndoOnThatScreen() async throws {
        let passwords = OrivPasswords(.testing(presence: AlwaysPresent()))
        let (entry, host) = try await deleteFromCodes(passwords)
        _ = try await element("passwordsCodesAdd", in: host)
        try await press("undoRemoval", in: host)
        try await eventually("it's back") { passwords.vault.entries.contains { $0.id == entry.id } }
        _ = try await element("passwordsCode-\(entry.id.uuidString)", in: host)
    }

    func testAPasswordUndoLeavesWhenAnotherDeviceDeletesItAgain() async throws {
        let passwords = OrivPasswords(.testing(presence: AlwaysPresent()))
        let (entry, host) = try await deleteFromCodes(passwords)
        // On the list itself, where every version offers it. It starts its six seconds there.
        let shown = ContinuousClock.now
        AccessibilityTree.popToRoot(of: host)
        _ = try await element("undoRemoval", in: host)
        try passwords.vault.restore(entry.id)
        try await Task.sleep(for: .milliseconds(1_100))
        try passwords.vault.moveToRecentlyDeleted(entry.id)
        // Before its own time could have taken it away.
        let left = (shown + OrivNoticeLifetime.undo - .milliseconds(300)) - .now
        try await eventually("the offer leaves", timeout: left / .seconds(1)) { AccessibilityTree.first("undoRemoval", in: host.view.window) == nil }
        XCTAssertEqual(passwords.vault.recentlyDeleted.map(\.id), [entry.id])
    }

    /// Swiping the row is quicker than aiming at its button. The button is what VoiceOver reaches on every
    /// version: iOS 26.5 doesn't list the swipe among the row's actions here, and iOS 27 does.
    func testANeverSavedSiteCanBeAllowedFromItsRow() async throws {
        let passwords = OrivPasswords(.testing(presence: NoPresence()))
        passwords.isEnabled = true
        try await eventually("the vault opens") { passwords.isReady }
        for site in ["one.example", "two.example"] {
            let tab = UUID()
            passwords.submitted(PasswordFormSubmission(kind: .login, username: "me@example.com", password: "sample",
                                                       origin: try XCTUnwrap(URL(string: "https://\(site)"))), tabID: tab)
            passwords.neverSave(for: try XCTUnwrap(passwords.prompt(for: tab)))
        }
        XCTAssertEqual(passwords.neverSave.count, 2)
        let host = try show(NavigationStack { MobileNeverSavedView(passwords: passwords) })
        try await press("Allow saving passwords on one.example", in: host)
        try await eventually("the first site is allowed again") { passwords.neverSave.count == 1 }
        XCTAssertTrue(passwords.neverSave.first?.contains("two.example") == true)

        try await eventually("only the second row is left") { AccessibilityTree.list(in: host.view.window)?.indexPathsForVisibleItems.count == 1 }
        let swipes = try AccessibilityTree.swipes(in: host.view.window)
        XCTAssertEqual(swipes.map(\.title), ["Allow"])
        let allow = try XCTUnwrap(swipes.first, "The row has no swipe action")
        allow.handler(allow, UIView()) { _ in }
        try await eventually("the second site is allowed again") { passwords.neverSave.isEmpty }
        unmount?(); unmount = nil

        // A list that doesn't ask for the swipe has none, so the search above can tell.
        let plain = try show(NavigationStack {
            MobileSiteList(title: "Sites", sites: ["one.example"], footer: "", action: "Reset", spoken: { "Reset \($0)" }) { _ in }
        })
        _ = try await element("Reset one.example", in: plain)
        XCTAssertTrue(try AccessibilityTree.swipes(in: plain.view.window).isEmpty)
    }

    func testTheProfileInUseCanNotBeRemoved() throws {
        let profiles = MobileProfiles(forceEphemeral: true)
        defer { profiles.current.shutdown(); profiles.continuity.shutdown() }
        try profiles.saveName("Work", for: nil)
        let work = try XCTUnwrap(profiles.profiles.first { $0.name == "Work" })
        profiles.select(work)
        XCTAssertFalse(profiles.canRemove(work))
        XCTAssertFalse(profiles.canRemove(.personal))
        profiles.select(.personal)
        XCTAssertTrue(profiles.canRemove(work))
    }

    /// A field that iOS squeezes at these sizes fades its symbol and hint away and leaves an empty capsule.
    func testSearchFieldsShowTheirHintAtAccessibilitySizes() async throws {
        let controller = MobileController(forceEphemeral: true)
        defer { controller.shutdown() }
        let passwords = OrivPasswords(.testing(presence: AlwaysPresent()))
        passwords.isEnabled = true
        try await eventually("the vault opens") { passwords.isReady }
        _ = await passwords.unlockWindow()
        _ = passwords.add(VaultEdit(title: "Example", sites: ["https://example.com"], username: "me@example.com", password: "sample"), kind: .login)
        let screens: [(String, AnyView)] = [
            ("Search history", AnyView(MobileSavedPages(controller: controller, history: true))),
            ("Search passwords", AnyView(MobilePasswordsView(passwords: passwords, open: { _ in })))
        ]
        func find<T: UIView>(_ type: T.Type, in view: UIView, where matches: (T) -> Bool = { _ in true }) -> T? {
            if let view = view as? T, matches(view) { return view }
            for child in view.subviews { if let found = find(type, in: child, where: matches) { return found } }
            return nil
        }
        for (hint, screen) in screens {
            let host = try show(NavigationStack { screen }), window = try XCTUnwrap(host.view.window)
            if !UIApplication.shared.preferredContentSizeCategory.isAccessibilityCategory {
                window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
            }
            // The bar takes its size and fades in one of the next layouts, so it has to have the large text and
            // then stay the same for a while.
            var last: [CGFloat] = [], unchanged = 0
            try await eventually("\(hint) is there and at rest") {
                guard let field = find(UISearchTextField.self, in: window),
                      field.traitCollection.preferredContentSizeCategory.isAccessibilityCategory, AccessibilityTree.isStill(host) else { return false }
                let label = find(UILabel.self, in: field) { $0.text == hint }, symbol = find(UIImageView.self, in: field)
                let look = [field.bounds.width, field.bounds.height, label?.bounds.height ?? -1, label?.alpha ?? -1, symbol?.alpha ?? -1]
                unchanged = look == last ? unchanged + 1 : 0
                last = look
                return unchanged >= 20
            }
            let field = try XCTUnwrap(find(UISearchTextField.self, in: window))
            let label = try XCTUnwrap(find(UILabel.self, in: field) { $0.text == hint }, "The field doesn't say \(hint)")
            let symbol = try XCTUnwrap(find(UIImageView.self, in: field))
            XCTAssertEqual(label.alpha, 1, accuracy: 0.01, hint)
            XCTAssertEqual(symbol.alpha, 1, accuracy: 0.01, hint)
            XCTAssertGreaterThanOrEqual(field.bounds.height, label.bounds.height, "\(hint) is cut off")
            unmount?(); unmount = nil
        }
    }

    // MARK: Undo and questions

    func testRemovingABookmarkOffersUndoWhichPutsItBackInPlace() throws {
        let controller = MobileController(forceEphemeral: true)
        defer { controller.shutdown() }
        let session = controller.session
        session.importBookmarks(["one", "two", "three"].map { Bookmark(title: $0, url: URL(string: "https://\($0).example/")!) })
        let order = session.bookmarks.map(\.id)
        XCTAssertNil(controller.bookmarkUndo)
        session.removeBookmark(order[1])
        let first = try XCTUnwrap(controller.bookmarkUndo)
        XCTAssertTrue(controller.hasFloatingNotice)
        first.undo()
        XCTAssertEqual(session.bookmarks.map(\.id), order)
        XCTAssertNil(controller.bookmarkUndo)

        session.removeBookmark(order[1])
        let second = try XCTUnwrap(controller.bookmarkUndo)
        XCTAssertNotEqual(first.id, second.id, "A second removal starts its own six seconds")
        second.end()
        XCTAssertNil(controller.bookmarkUndo)
        session.undoBookmarkRemoval()
        XCTAssertFalse(session.bookmarks.contains { $0.id == order[1] }, "There is no hidden way back once the offer has gone")
    }

    /// A press, or the end of its six seconds, can arrive after the next removal.
    func testAnOldBookmarkOfferCanNotTouchANewerRemoval() throws {
        let controller = MobileController(forceEphemeral: true)
        defer { controller.shutdown() }
        let session = controller.session
        session.importBookmarks(["one", "two"].map { Bookmark(title: $0, url: URL(string: "https://\($0).example/")!) })
        let ids = session.bookmarks.map(\.id)
        session.removeBookmark(ids[0])
        let old = try XCTUnwrap(controller.bookmarkUndo)
        session.removeBookmark(ids[1])
        let current = try XCTUnwrap(controller.bookmarkUndo)
        old.end()
        XCTAssertEqual(controller.bookmarkUndo?.id, current.id, "The newer offer keeps its time")
        old.undo()
        XCTAssertTrue(session.bookmarks.isEmpty, "The old offer must not bring back the newer bookmark")
        current.undo()
        XCTAssertEqual(session.bookmarks.map(\.id), [ids[1]])
    }

    /// The banner on screen, not only what the controller offers.
    func testTheUndoBannerIsReplacedAndLeavesByItself() async throws {
        let profiles = MobileProfiles(forceEphemeral: true)
        defer { profiles.current.shutdown(); profiles.continuity.shutdown() }
        let controller = profiles.current, session = controller.session
        session.importBookmarks(["one", "two", "three"].map { Bookmark(title: $0, url: URL(string: "https://\($0).example/")!) })
        let order = session.bookmarks.map(\.id)
        let host = try show(NavigationStack { MobileSavedPages(controller: controller, history: false) })
        session.removeBookmark(order[0])
        try await press("undoRemoval", in: host)
        try await eventually("it's back") { session.bookmarks.map(\.id) == order }
        try await eventually("the banner goes with it") { AccessibilityTree.first("undoRemoval", in: host.view.window) == nil }

        // The second banner takes the first one's place and undoes its own removal. Until it's drawn a press
        // reaches the first, which does nothing any more.
        session.removeBookmark(order[0])
        _ = try await element("undoRemoval", in: host)
        session.removeBookmark(order[1])
        try await eventually("the second banner's Undo brings back the second bookmark") {
            try await self.press("undoRemoval", in: host)
            return session.bookmarks.map(\.id) == [order[1], order[2]]
        }
        try await eventually("the second banner goes too") { AccessibilityTree.first("undoRemoval", in: host.view.window) == nil }
        session.importBookmarks([Bookmark(title: "four", url: URL(string: "https://four.example/")!)])
        let rest = session.bookmarks.map(\.id)

        session.removeBookmark(rest[0])
        _ = try await element("undoRemoval", in: host)
        try await Task.sleep(for: .seconds(4))
        session.removeBookmark(rest[1])
        // Only a lower limit can be read off a clock on any machine: with the first one's time it would leave after two seconds.
        let second = ContinuousClock.now
        try await eventually("the banner leaves by itself", timeout: 12) { session.bookmarkUndoOffer == nil }
        XCTAssertGreaterThanOrEqual(ContinuousClock.now - second, OrivNoticeLifetime.undo - .milliseconds(100), "A second removal starts the time again")
        try await eventually("nothing of it is left") { AccessibilityTree.first("undoRemoval", in: host.view.window) == nil }
        XCTAssertEqual(session.bookmarks.map(\.id), [rest[2]])
    }

    func testClearingHistoryAsksFirstAndSaysWhatGoes() async throws {
        let controller = MobileController(forceEphemeral: true)
        defer { controller.shutdown() }
        // Bookmarks and history arrive the way Sync brings them: no page has to load.
        try controller.session.applyContinuity(bookmarks: [], history: [
            HistoryEntry(title: "Example", url: URL(string: "https://history.example/")!)
        ])
        XCTAssertEqual(controller.session.historyCount, 1)
        let host = try show(NavigationStack { MobileSavedPages(controller: controller, history: true) })
        try await press("clearHistory", in: host)
        let ask = try await question(over: host)
        XCTAssertEqual(ask.title, "Clear all browsing history?")
        for word in ["Recently Closed", "Earlier tabs", "Sync"] { XCTAssertTrue(ask.message?.contains(word) == true, "It must name \(word)") }
        XCTAssertEqual(controller.session.historyCount, 1, "Nothing goes before the answer")
    }

    func testForgettingASiteAsksAtTheBottomLikeTheOthers() async throws {
        let controller = MobileController(forceEphemeral: true)
        defer { controller.shutdown() }
        let site = try XCTUnwrap(BrowserSite(url: URL(string: "https://history.example/")!))
        let host = try show(ForgetFixture(site: site, session: controller.session))
        let ask = try await question(over: host)
        XCTAssertEqual(ask.preferredStyle, .actionSheet)
        XCTAssertEqual(ask.title, "Forget \(site.domain)?")
        XCTAssertTrue(ask.message?.contains("Sync") == true, ask.message ?? "no message")
        XCTAssertEqual(ask.actions.filter { $0.style == .destructive }.map(\.title), ["Forget This Site"])
        XCTAssertEqual(ask.actions.filter { $0.style == .cancel }.count, 1)
    }

    // MARK: Site Privacy

    func testSitePrivacyOffersAReloadOnlyWhileSomethingIsChanged() async throws {
        let controller = MobileController(forceEphemeral: true)
        defer { controller.shutdown() }
        let session = controller.session, url = try XCTUnwrap(URL(string: "https://example.com/"))
        let tab = session.addTab(select: true, load: false)
        try await waitForWebFixture(tab, at: url, timeout: 40) { tab.webView.loadHTMLString("<title>Example</title>Example", baseURL: url) }
        let host = try show(NavigationStack { MobileSiteSettings(session: session, tab: tab) })
        func offers(_ expected: Bool, _ when: String) async throws {
            try await eventually(when) { (AccessibilityTree.first("reloadToApply", in: host.view.window) != nil) == expected }
        }
        _ = try await element("siteSettingsDone", in: host)
        try await offers(false, "no reload before a change")
        session.settings.privacy.setException(true, .linkCleaning, for: url, isPrivate: false)
        try await offers(true, "a reload after a protection changed")
        session.settings.privacy.setException(false, .linkCleaning, for: url, isPrivate: false)
        try await offers(false, "no reload once the change is undone")
        var rule = SiteRule(); rule.allowsAutomaticPopups = true
        session.settings.setRule(rule, for: url, isPrivate: false)
        try await offers(true, "a reload after pop-ups changed")
    }

    func testTheReloadOfferIsThereAgainWhenSitePrivacyReopens() async throws {
        let controller = MobileController(forceEphemeral: true)
        defer { controller.shutdown() }
        let session = controller.session, url = try XCTUnwrap(URL(string: "https://example.com/"))
        let tab = session.addTab(select: true, load: false)
        try await waitForWebFixture(tab, at: url, timeout: 40) { tab.webView.loadHTMLString("<title>Example</title>Example", baseURL: url) }
        let first = try show(NavigationStack { MobileSiteSettings(session: session, tab: tab) })
        _ = try await element("siteSettingsDone", in: first)
        session.settings.privacy.setException(true, .linkCleaning, for: url, isPrivate: false)
        _ = try await element("reloadToApply", in: first)
        unmount?(); unmount = nil
        let second = try show(NavigationStack { MobileSiteSettings(session: session, tab: tab) })
        _ = try await element("reloadToApply", in: second)
    }

    func testClearingSiteSettingsSaysItTakesHiddenPartsOfEverySite() async throws {
        let controller = MobileController(forceEphemeral: true)
        defer { controller.shutdown() }
        let host = try show(NavigationStack { MobileClearBrowsingData(session: controller.session) })
        try await press("Site permissions, page zoom and hidden parts", in: host)
        try await press("clearSelectedData", in: host)
        let ask = try await question(over: host), message = ask.message ?? "no message"
        for words in ["hidden parts", "every site", "whatever the time range", "private tabs"] {
            XCTAssertTrue(message.contains(words), "It must say \(words): \(message)")
        }
    }

    func testResettingASitesPrivacyExceptionsLeavesTheOthers() async throws {
        let controller = MobileController(forceEphemeral: true)
        defer { controller.shutdown() }
        let session = controller.session
        for host in ["one.example", "two.example"] {
            for layer in [PrivacyLayer.linkCleaning, .cookieBanners] {
                session.settings.privacy.setException(true, layer, for: URL(string: "https://\(host)/"), isPrivate: false)
            }
        }
        XCTAssertEqual(session.settings.privacy.regularExceptions.keys.sorted(), ["one.example", "two.example"])
        PrivacySettingsControls.resetExceptions(for: "one.example", in: session)
        XCTAssertEqual(session.settings.privacy.regularExceptions.keys.sorted(), ["two.example"])
    }

    // MARK: Notices

    func testADownloadSaysSoOnceAndLeavesTheCountRight() async throws {
        let letSleep = try keepWebKitAwake(); defer { letSleep() }
        let controller = MobileController(forceEphemeral: true)
        defer { controller.shutdown() }
        let view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration()), held = HeldDownload()
        view.startDownload(using: held.request) { controller.begin($0) }
        try await waitForFixtureCondition("the download says it started", timeout: 20) { controller.notice != nil }
        let notice = try XCTUnwrap(controller.notice)
        XCTAssertEqual(notice.message, "Downloading \(HeldDownload.name)…")
        XCTAssertEqual(controller.activeDownloads, 1)
        controller.notice = nil
        try await held.finish()
        try await waitForFixtureCondition("the download is finished", timeout: 30) { controller.finishedDownloads == 1 }
        XCTAssertEqual(controller.activeDownloads, 0)
        XCTAssertNil(controller.notice, "Its progress must not bring the notice back")
        let open = try XCTUnwrap(notice.action)
        XCTAssertEqual(open.title, "Open")
        open.perform()
        XCTAssertEqual(controller.sheet, .downloads)

        // Clear Finished takes Oriv's own copy with it.
        let entry = try XCTUnwrap(controller.downloads.entries.first), file = try XCTUnwrap(entry.url)
        XCTAssertTrue(entry.isFinished && FileManager.default.fileExists(atPath: file.path))
        controller.downloads.remove([entry.id])
        XCTAssertTrue(controller.downloads.entries.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testClearFinishedLeavesADownloadThatFinishedBehindTheQuestion() async throws {
        let letSleep = try keepWebKitAwake(); defer { letSleep() }
        let controller = MobileController(forceEphemeral: true)
        defer { controller.shutdown() }
        let view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration()), downloads = controller.downloads
        let first = HeldDownload(), second = HeldDownload()
        view.startDownload(using: first.request) { controller.begin($0) }
        try await first.finish()
        try await waitForFixtureCondition("the first download is finished", timeout: 30) { controller.finishedDownloads == 1 }
        let seen = try XCTUnwrap(downloads.entries.first?.id)
        view.startDownload(using: second.request) { controller.begin($0) }
        try await waitForFixtureCondition("the second download runs", timeout: 20) {
            downloads.entries.contains { $0.id != seen && $0.name == HeldDownload.name && $0.isActive }
        }
        let host = try show(NavigationStack { MobileDownloadsView(downloads: downloads) })
        try await press("clearFinishedDownloads", in: host)
        let ask = try await question(over: host)
        XCTAssertEqual(controller.activeDownloads, 1, "The second one must still be running when the question opens")
        try await second.finish()
        try await waitForFixtureCondition("the second download is finished", timeout: 30) { controller.finishedDownloads == 2 }
        let late = try XCTUnwrap(downloads.entries.first { $0.id != seen }), file = try XCTUnwrap(late.url)
        try AccessibilityTree.choose("Clear Finished", in: ask)
        try await eventually("the first one goes") { !downloads.entries.contains { $0.id == seen } }
        XCTAssertEqual(downloads.entries.map(\.id), [late.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "Its file was never asked about")
    }

    /// With no page on screen, a file that is still arriving slows to a crawl on a busy iPhone.
    func testADownloadGoesOnWhenOnlyTheStartPageIsLeft() async throws {
        let profiles = MobileProfiles(forceEphemeral: true)
        defer { profiles.current.shutdown(); profiles.continuity.shutdown() }
        let controller = profiles.current, session = controller.session, held = HeldDownload()
        let host = try show(MobileBrowserView(controller: controller, profiles: profiles)
            .browserAppearance(controller.appearance, followsPage: true).environment(\.scenePhase, .active))
        func pages(in view: UIView) -> [WKWebView] { ((view as? WKWebView).map { [$0] } ?? []) + view.subviews.flatMap(pages) }
        func onScreen() -> [WKWebView] { host.view.window.map(pages) ?? [] }
        let start = session.addTab(select: true, load: false)
        let tab = session.addTab(select: true, load: false), address = try XCTUnwrap(URL(string: "http://127.0.0.1:8768/two"))
        try await waitForWebFixture(tab, at: address) { tab.navigate(to: address) }
        tab.webView.startDownload(using: held.request) { controller.begin($0, from: tab) }
        try await waitForFixtureCondition("the download is under way", timeout: 20) { controller.activeDownloads == 1 && controller.downloads.entries.first?.name == HeldDownload.name }
        XCTAssertEqual(onScreen(), [tab.webView], "Its own page is enough")
        let own = tab.webView
        session.selectTab(start.id); session.closeTab(tab.id)
        XCTAssertNil(session.selectedTab?.url)
        try await waitForFixtureCondition("a blank page is on screen", timeout: 5) { own.window == nil && onScreen().count == 1 }
        let blank = try XCTUnwrap(onScreen().first)
        XCTAssertEqual(blank.url?.absoluteString ?? "about:blank", "about:blank")
        XCTAssertFalse(blank.configuration.websiteDataStore.isPersistent)
        try await held.finish()
        try await waitForFixtureCondition("the file has arrived", timeout: 20) { controller.finishedDownloads == 1 }
        try await eventually("the blank page goes") { onScreen().isEmpty }
    }

    /// The name of a file says what a private page was about.
    func testAPrivateDownloadIsNamedOnlyOverItsOwnPage() async throws {
        let letSleep = try keepWebKitAwake(); defer { letSleep() }
        let profiles = MobileProfiles(forceEphemeral: true)
        defer { profiles.current.shutdown(); profiles.continuity.shutdown() }
        let controller = profiles.current, session = controller.session
        let regular = session.addTab(select: true, load: false)
        let tab = session.addTab(isPrivate: true, select: true, load: false)
        let held = HeldDownload()
        tab.webView.startDownload(using: held.request) { controller.begin($0) }
        try await waitForFixtureCondition("the download says it started", timeout: 20) { controller.notice != nil }
        let notice = try XCTUnwrap(controller.notice), named = "Downloading \(HeldDownload.name)…", unnamed = "Downloading a file…"
        /// The notice leaves after four seconds, so on a slow machine it's shown again until it has been read.
        func says(_ words: String, in host: UIViewController, line: UInt = #line) async throws {
            controller.notice = notice
            try await eventually("the notice says \(words)", line: line) {
                if controller.notice == nil { controller.notice = notice }
                return AccessibilityTree.first(words, in: host.view.window) != nil
            }
        }

        let library = try show(NavigationStack { MobileSavedPages(controller: controller, history: true) })
        try await says(unnamed, in: library)
        XCTAssertNil(AccessibilityTree.first(named, in: library.view.window), "The Library must not name it")
        unmount?(); unmount = nil

        let browser = try show(MobileBrowserView(controller: controller, profiles: profiles)
            .browserAppearance(controller.appearance, followsPage: true).environment(\.scenePhase, .active))
        try await says(named, in: browser)
        session.selectTab(regular.id)
        try await says(unnamed, in: browser)
        XCTAssertNil(AccessibilityTree.first(named, in: browser.view.window), "A regular page must not name it")
        session.selectTab(tab.id)
        controller.sheet = .tabs
        try await says(unnamed, in: browser)

        controller.notice = notice
        session.closeTab(tab.id)
        XCTAssertNil(controller.notice, "It goes with its tab")
    }

    /// WebKit can hand over a download without the web view it came from, as when that has gone already.
    func testADownloadWithoutItsWebViewIsNeverNamedWhereItCouldBePrivate() async throws {
        let letSleep = try keepWebKitAwake(); defer { letSleep() }
        let profiles = MobileProfiles(forceEphemeral: true)
        defer { profiles.current.shutdown(); profiles.continuity.shutdown() }
        let controller = profiles.current, session = controller.session
        // As in the app, another page is on screen. Without one, the download stalls.
        let screen = UIViewController(), page = WKWebView()
        screen.view = page
        unmount = try mountFixtureController(screen)
        page.load(URLRequest(url: try XCTUnwrap(URL(string: "http://127.0.0.1:8768/one"))))
        try await waitForFixtureCondition("a page is on screen", timeout: 40) { !page.isLoading && page.title == "Browser foundation" }
        func orphan(_ held: HeldDownload) async throws -> WKDownload {
            var download: WKDownload?, view: WKWebView?
            weak var gone: WKWebView?
            autoreleasepool {
                let configuration = WKWebViewConfiguration()
                configuration.websiteDataStore = .nonPersistent()
                view = WKWebView(frame: .zero, configuration: configuration)
                gone = view
                view?.startDownload(using: held.request) { download = $0 }
            }
            try await waitForFixtureCondition("the download is under way", timeout: 20) {
                guard download != nil else { return false }
                return try await held.isRequested()
            }
            view = nil
            try await waitForFixtureCondition("the web view goes and leaves its download", timeout: 20) { gone == nil }
            let orphan = try XCTUnwrap(download)
            XCTAssertNil(orphan.webView)
            return orphan
        }
        func notice(_ which: String) async throws -> OrivNotice {
            do { try await waitForFixtureCondition("the \(which) notice", timeout: 20) { controller.notice != nil } }
            catch { XCTFail("Downloads: \(controller.downloads.entries.map { "\($0.name), \($0.status)" })"); throw error }
            return try XCTUnwrap(controller.notice)
        }
        let unknown = HeldDownload(holdsStart: true)
        controller.begin(try await orphan(unknown))
        try await unknown.finish()
        let first = try await notice("first")
        for page in [nil, session.selectedTabID] {
            let words = first.message(over: page)
            XCTAssertTrue(["Downloading a file…", "Downloaded a file"].contains(words), "Nobody can say whose it is: \(words)")
        }

        // The tab that hands it over is known, so its own page may name it.
        controller.notice = nil
        let tab = session.addTab(isPrivate: true, select: true, load: false), known = HeldDownload(holdsStart: true)
        _ = tab.webView
        try XCTUnwrap(tab.onDownload)(try await orphan(known))
        try await known.finish()
        let second = try await notice("second")
        XCTAssertEqual(second.page, .init(id: tab.id, isPrivate: true))
        XCTAssertTrue(second.message(over: tab.id).contains(HeldDownload.name))
        XCTAssertFalse(second.message(over: nil).contains(HeldDownload.name))
        session.closeTab(tab.id)
        XCTAssertNil(controller.notice, "It goes with its tab")
    }

    func testAFailureNamesWhatDidNotWork() {
        let controller = MobileController(forceEphemeral: true)
        defer { controller.shutdown() }
        controller.perform("open this address") { throw URLError(.badURL) }
        XCTAssertEqual(controller.failure?.title, "Couldn’t open this address")
        XCTAssertFalse(controller.failure?.message.isEmpty ?? true)
    }

    // MARK: Page

    /// With accessibility on, each new web process first loads Apple's accessibility code. The simulator reads that
    /// from disk, which takes about ten seconds. The cover must wait for the page, and no longer.
    func testTheLoadingCoverLeavesWithThePageWhileAccessibilityIsOn() async throws {
        let profiles = MobileProfiles(forceEphemeral: true)
        defer { profiles.current.shutdown(); profiles.continuity.shutdown() }
        let controller = profiles.current
        let host = try show(MobileBrowserView(controller: controller, profiles: profiles)
            .browserAppearance(controller.appearance, followsPage: true).environment(\.scenePhase, .active))
        let tab = controller.session.addTab(select: true, load: false), url = try XCTUnwrap(URL(string: "https://example.com/"))
        try await waitForWebFixture(tab, at: url, timeout: 40) {
            tab.webView.loadHTMLString("<title>Example</title><body style='background:white'><h1>Example</h1></body>", baseURL: url)
        }
        func cover(in view: UIView?) -> TabSwitchCover? {
            (view as? TabSwitchCover) ?? view?.subviews.lazy.compactMap { cover(in: $0) }.first
        }
        let shown = try XCTUnwrap(cover(in: host.view.window), "The page has no cover to test")
        try await waitForFixtureCondition("the cover leaves", timeout: 3) { shown.isHidden }
        XCTAssertNil(tab.switchPresentation)
    }

    /// Image addresses and the source of a private page must not outlive their sheet.
    func testPageImagesAndSourceGoWithTheirSheetAndTheirTab() async throws {
        let controller = MobileController(forceEphemeral: true)
        defer { controller.shutdown() }
        let session = controller.session, url = try XCTUnwrap(URL(string: "https://example.com/"))
        let other = session.addTab(select: false, load: false)
        weak var weakTab: BrowserTab?
        func open() async throws -> UUID {
            let tab = session.addTab(isPrivate: true, select: true, load: false)
            weakTab = tab
            try await waitForWebFixture(tab, at: url, timeout: 40) {
                tab.webView.loadHTMLString("<title>Example</title><img alt='Harbour' src='data:image/gif;base64,R0lGODlhAQABAAAAACH5BAEKAAEALAAAAAABAAEAAAICTAEAOw=='>", baseURL: url)
            }
            controller.showPageImages()
            try await waitForFixtureCondition("the images are listed", timeout: 5) { controller.sheet == .images }
            XCTAssertEqual(controller.pageImages?.items.map(\.title), ["Harbour"])
            return tab.id
        }
        let first = try await open()
        controller.sheet = nil
        XCTAssertNil(controller.pageImages, "The list goes with its sheet")
        await controller.showPageSource()?.value
        XCTAssertNotNil(controller.pageSource)
        controller.sheet = nil
        XCTAssertNil(controller.pageSource, "The source goes with its sheet")
        session.closeTab(first)

        let second = try await open(), choose = try XCTUnwrap(controller.pageImages)
        session.closeTab(second)
        XCTAssertNil(controller.pageImages, "The list goes with its tab")
        session.selectTab(other.id)
        try await eventually("nothing holds the closed tab", timeout: 5) { weakTab == nil }
        choose.choose(try XCTUnwrap(choose.items.first))
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertNil(controller.failure)
    }

    /// A page can close itself while the sheet about it is open.
    func testPageImagesAndSourceLeaveTheScreenWithTheirTab() async throws {
        let profiles = MobileProfiles(forceEphemeral: true)
        defer { profiles.current.shutdown(); profiles.continuity.shutdown() }
        let controller = profiles.current, session = controller.session, url = try XCTUnwrap(URL(string: "https://example.com/"))
        let host = try show(MobileBrowserView(controller: controller, profiles: profiles)
            .browserAppearance(controller.appearance, followsPage: true).environment(\.scenePhase, .active))
        func texts(in view: UIView) -> [String] { ((view as? UITextView).map { [$0.text ?? ""] } ?? []) + view.subviews.flatMap(texts) }
        func seesImages() -> Bool { AccessibilityTree.first("Harbour, Part of the page", in: host.view.window) != nil }
        func seesSource() -> Bool { host.view.window.map(texts)?.contains { $0.contains("Harbour") } == true }
        for (kind, sees) in [(MobileSheet.images, seesImages), (.source, seesSource)] {
            let tab = session.addTab(isPrivate: true, select: true, load: false)
            try await waitForWebFixture(tab, at: url, timeout: 40) {
                tab.webView.loadHTMLString("<title>Example</title><img alt='Harbour' src='data:image/gif;base64,R0lGODlhAQABAAAAACH5BAEKAAEALAAAAAABAAEAAAICTAEAOw=='>", baseURL: url)
            }
            let other = session.addTab(isPrivate: true, select: false, load: false)
            if kind == .images { controller.showPageImages() } else { await controller.showPageSource()?.value }
            try await waitForFixtureCondition("the \(kind) sheet shows the page", timeout: 5) { sees() && AccessibilityTree.isStill(host) }

            session.closeTab(other.id)
            try await eventually("the other tab is gone") { !session.tabs.contains { $0.id == other.id } }
            for _ in 0..<10 {
                try await Task.sleep(for: .milliseconds(30))
                XCTAssertTrue(controller.sheet == kind && sees(), "Another tab has nothing to do with this sheet")
            }

            // What window.close() leads to.
            let delegate = try XCTUnwrap(tab.webView.uiDelegate as? MobileWebDelegate)
            delegate.webViewDidClose(tab.webView)
            try await eventually("the page has closed itself") { !session.tabs.contains { $0.id == tab.id } }
            XCTAssertNil(controller.sheet)
            XCTAssertNil(controller.pageImages); XCTAssertNil(controller.pageSource)
            try await eventually("nothing of it is on screen") { !sees() }
            try await eventually("the sheet has gone") { AccessibilityTree.presented(over: host).isEmpty && AccessibilityTree.isStill(host) }
        }
    }

    /// The content must not even stay while the sheet slides away, and nothing may put it back.
    func testAPageSheetEmptiesItselfWhenItsTabCloses() async throws {
        let open = OpenTabs(), tab = UUID()
        open.ids = [tab]
        let list = MobilePageImageList(tab: tab, items: [.init(id: 0, title: "Harbour", image: URL(string: "https://example.com/harbour.png")!, link: nil)]) { _ in }
        let host = try show(NavigationStack { MobilePageImages(list: list, isOpen: { open.ids.contains($0) }) })
        _ = try await element("Harbour, example.com", in: host)
        open.ids = [UUID()]
        try await eventually("the pictures are gone") { AccessibilityTree.first("Harbour, example.com", in: host.view.window) == nil }
        XCTAssertNil(AccessibilityTree.first("No images on this page.", in: host.view.window), "That would be wrong about the page")
        open.ids = [tab]
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(AccessibilityTree.first("Harbour, example.com", in: host.view.window), "It has let go of them")
    }

    // MARK: Passwords

    /// A page can close itself while something about it is open. What's open must not stay, and must not turn to
    /// the page that takes its place.
    func testSitePrivacyShareAndThePasswordPickerCloseWithTheirPage() async throws {
        let profiles = MobileProfiles(forceEphemeral: true), assistant = MobilePasswordAssistant.shared
        defer { assistant.picker = nil; profiles.current.shutdown(); profiles.continuity.shutdown() }
        let controller = profiles.current, session = controller.session
        let host = try show(MobileBrowserView(controller: controller, profiles: profiles)
            .browserAppearance(controller.appearance, followsPage: true).environment(\.scenePhase, .active))
        func isSharing() -> Bool {
            func shares(_ controller: UIViewController) -> Bool { controller is UIActivityViewController || controller.children.contains(where: shares) }
            return AccessibilityTree.presented(over: host).contains(where: shares)
        }
        for isPrivate in [true, false] {
            for sheet in [MobileSheet.site, .share, .passwords] {
                _ = try await page("next.example", in: session, isPrivate: isPrivate)
                let other = session.addTab(isPrivate: isPrivate, select: false, load: false)
                let tab = try await page("closing.example", in: session, isPrivate: isPrivate)
                if sheet == .passwords { assistant.picker = .init(tabID: tab.id, origin: try XCTUnwrap(tab.url)) } else { controller.sheet = sheet }
                func shows() -> Bool {
                    switch sheet {
                    case .site: AccessibilityTree.first("siteSettingsDone", in: host.view.window) != nil
                    case .share: isSharing()
                    default: controller.sheet == .passwords && !AccessibilityTree.presented(over: host).isEmpty
                    }
                }
                try await waitForFixtureCondition("\(sheet) is open", timeout: 5) { shows() && AccessibilityTree.isStill(host) }
                session.closeTab(other.id)
                for _ in 0..<10 {
                    try await Task.sleep(for: .milliseconds(30))
                    XCTAssertTrue(controller.sheet == sheet && shows(), "Another tab has nothing to do with \(sheet)")
                }
                closeItself(tab)
                XCTAssertNil(controller.sheet, "\(sheet) must close with its page")
                if sheet == .site { try await eventually("nothing of it is left") { !shows() } }
                try await eventually("\(sheet) has gone") { AccessibilityTree.presented(over: host).isEmpty && AccessibilityTree.isStill(host) }
                XCTAssertNil(assistant.picker)
                controller.sheet = nil; assistant.picker = nil
            }
        }
    }

    /// The menus of a page open these over the browser, outside its own sheets.
    func testWhatAPagesMenusOpenedClosesWithIt() async throws {
        let profiles = MobileProfiles(forceEphemeral: true)
        defer { profiles.current.shutdown(); profiles.continuity.shutdown() }
        let controller = profiles.current, session = controller.session
        let host = try show(MobileBrowserView(controller: controller, profiles: profiles)
            .browserAppearance(controller.appearance, followsPage: true).environment(\.scenePhase, .active))
        for title in ["Share", "Load Preview"] {
            _ = try await page("next.example", in: session, isPrivate: true)
            let other = session.addTab(isPrivate: true, select: false, load: false)
            let tab = try await page("closing.example", in: session, isPrivate: true)
            let menu = try XCTUnwrap(tab.webView.uiDelegate as? MobileWebDelegate)
                .linkActions(try XCTUnwrap(URL(string: "http://127.0.0.1:8768/two")), revision: tab.documentRevision)
            UIControl().sendAction(try XCTUnwrap(menu.first { $0.title == title } as? UIAction))
            try await eventually("\(title) is open") { !AccessibilityTree.presented(over: host).isEmpty && AccessibilityTree.isStill(host) }
            session.closeTab(other.id)
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertFalse(AccessibilityTree.presented(over: host).isEmpty, "Another tab has nothing to do with \(title)")
            closeItself(tab)
            do { try await eventually("\(title) has gone") { AccessibilityTree.presented(over: host).isEmpty } }
            catch { host.dismiss(animated: false); try await eventually("the next one can open") { AccessibilityTree.presented(over: host).isEmpty } }
        }
    }

    /// The shared file goes with the sheet, but a message being written from it is the person's own.
    func testClosingAPageLeavesAMessageBeingWrittenFromShare() async throws {
        let profiles = MobileProfiles(forceEphemeral: true)
        defer { profiles.current.shutdown(); profiles.continuity.shutdown() }
        let controller = profiles.current, session = controller.session
        let host = UIViewController()
        unmount = try mountFixtureController(host)
        for writes in [false, true] {
            _ = session.addTab(isPrivate: true, select: true, load: false)
            let tab = session.addTab(isPrivate: true, select: true, load: false), message = UIViewController()
            var cleanups = 0
            controller.share([try XCTUnwrap(URL(string: "https://closing.example/"))], of: tab.id) { cleanups += 1 }
            try await eventually("Share is open") { host.presentedViewController is UIActivityViewController && AccessibilityTree.isStill(host) }
            if writes {
                host.presentedViewController?.present(message, animated: false)
                try await eventually("the message is open") { AccessibilityTree.presented(over: host).last === message && AccessibilityTree.isStill(host) }
            }
            session.closeTab(tab.id)
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(AccessibilityTree.presented(over: host).contains(message), writes)
            XCTAssertEqual(AccessibilityTree.presented(over: host).isEmpty, !writes)
            XCTAssertEqual(cleanups, writes ? 0 : 1)
        }
        host.dismiss(animated: false)
    }

    func testAMessageBeingWrittenKeepsNoController() async throws {
        let host = UIViewController(), message = UIViewController()
        unmount = try mountFixtureController(host)
        var owner: MobileController? = MobileController(forceEphemeral: true), other: MobileController? = MobileController(forceEphemeral: true)
        let tab = try XCTUnwrap(owner?.session.addTab(isPrivate: true, select: true, load: false)).id
        var cleanups = 0
        owner?.share([try XCTUnwrap(URL(string: "https://closing.example/"))], of: tab) { cleanups += 1 }
        try await eventually("Share is open") { host.presentedViewController is UIActivityViewController && AccessibilityTree.isStill(host) }
        host.presentedViewController?.present(message, animated: false)
        try await eventually("the message is open") { AccessibilityTree.presented(over: host).last === message && AccessibilityTree.isStill(host) }
        other?.sheet = .site
        other?.shutdown()
        XCTAssertNil(other?.sheet, "The message is another controller's")
        owner?.session.closeTab(tab); owner?.shutdown()
        weak var closedOwner = owner; weak var closedOther = other
        owner = nil; other = nil
        try await eventually("nothing holds the controllers") { closedOwner == nil && closedOther == nil }
        XCTAssertTrue(AccessibilityTree.presented(over: host).last === message)
        XCTAssertEqual(cleanups, 0, "The shared file is still in use")
        message.dismiss(animated: false)
        try await eventually("Share has gone too") { AccessibilityTree.presented(over: host).isEmpty }
        XCTAssertEqual(cleanups, 1)
    }

    /// These belong to the page itself.
    func testFindTranslationAndSummaryGoWithTheirPage() async throws {
        let profiles = MobileProfiles(forceEphemeral: true)
        defer { profiles.current.shutdown(); profiles.continuity.shutdown() }
        let controller = profiles.current, session = controller.session
        let host = try show(MobileBrowserView(controller: controller, profiles: profiles)
            .browserAppearance(controller.appearance, followsPage: true).environment(\.scenePhase, .active))
        func isFinding() -> Bool { session.tabs.contains { $0.isInstantiated && $0.webView.findInteraction?.isFindNavigatorVisible == true } }
        for part in ["find", "translation", "summary"] {
            let next = try await page("next.example", in: session, isPrivate: true)
            let tab = try await page("closing.example", in: session, isPrivate: true)
            let find = try XCTUnwrap(tab.webView.findInteraction)
            switch part {
            case "find":
                tab.showFind()
                try await eventually("the find bar is open") { find.isFindNavigatorVisible }
                find.searchText = "Harbour"
            case "translation":
                tab.makeTranslate = { _, _ in { blocks in blocks.map { _ in [TranslatedRun(part: 0, text: "Hafen")] } } }
                tab.translatePage()
                XCTAssertNotNil(tab.translator)
            default:
                tab.summaryModel = SummaryModel(availability: { .ready }, supports: { _ in true }) { _, _ in "A point about the harbour" }
                tab.summarizePage()
                XCTAssertNotNil(tab.summary)
            }
            closeItself(tab)
            XCTAssertNil(tab.translator); XCTAssertNil(tab.summary)
            try await eventually("\(part) has gone") { !find.isFindNavigatorVisible && !isFinding() }
            XCTAssertTrue(session.selectedTab === next)
            XCTAssertNil(next.translator); XCTAssertNil(next.summary)
            try await eventually("the next page has its bar back") { AccessibilityTree.first("browserAddressDisplay", in: host.view.window) != nil }
        }
    }

    // What the person is writing outlives the page it was opened from.

    private func unlockedAssistant() async throws -> MobilePasswordAssistant {
        let passwords = OrivPasswords(.testing(presence: AlwaysPresent()))
        passwords.isEnabled = true
        try await eventually("the vault opens") { passwords.isReady }
        let unlocked = await passwords.unlockWindow()
        XCTAssertTrue(unlocked)
        passwords.add(VaultEdit(title: "Harbour", sites: ["https://closing.example"], username: "me@example.com", password: "sample", notes: ""), kind: .login)
        return MobilePasswordAssistant(passwords: passwords)
    }
    /// Opens the list for a login field, then one login in its editor, and types there.
    private func editPassword(from tab: BrowserTab, with assistant: MobilePasswordAssistant, over host: UIViewController) async throws -> UITextField {
        assistant.picker = .init(tabID: tab.id, origin: try XCTUnwrap(URL(string: "https://closing.example")), page: tab.pageAsItIs)
        try await eventually("the list offers to fill the page") {
            guard let list = AccessibilityTree.presented(over: host).first?.view else { return false }
            return AccessibilityTree.listShows(Self.fillsClosedPage, in: list) && AccessibilityTree.listShows("For closing.example", in: list)
        }
        try await press("Details for Harbour", in: host)
        try await press("passwordsEditButton", in: host)
        func fields(in view: UIView) -> [UITextField] { ((view as? UITextField).map { [$0] } ?? []) + view.subviews.flatMap(fields) }
        var title: UITextField?
        try await eventually("the editor is open") {
            title = AccessibilityTree.presented(over: host).last.flatMap { fields(in: $0.view).first { $0.text == "Harbour" } }
            return title != nil && AccessibilityTree.isStill(host)
        }
        let field = try XCTUnwrap(title)
        field.becomeFirstResponder(); field.insertText(" draft")
        try await eventually("the draft counts as changed") { AccessibilityTree.presented(over: host).last?.isModalInPresentation == true }
        return field
    }
    private static let fillsClosedPage = "Fill Harbour, me@example.com, on closing.example"
    /// Cancel still asks, and nothing goes before the answer.
    private func discardDraft(in host: UIViewController) async throws {
        try await press("passwordsCancelButton", in: host)
        try AccessibilityTree.choose("Discard Changes", in: try await question(over: host))
    }
    private func openLinkPreview(from tab: BrowserTab, over host: UIViewController) async throws -> MobileLinkPreview {
        let menu = try XCTUnwrap(tab.webView.uiDelegate as? MobileWebDelegate)
            .linkActions(try XCTUnwrap(URL(string: "http://127.0.0.1:8768/two")), revision: tab.documentRevision)
        UIControl().sendAction(try XCTUnwrap(menu.first { $0.title == "Load Preview" } as? UIAction))
        try await eventually("the preview is open") { !AccessibilityTree.presented(over: host).isEmpty && AccessibilityTree.isStill(host) }
        return try XCTUnwrap((AccessibilityTree.presented(over: host).last as? UINavigationController)?.viewControllers.first as? MobileLinkPreview)
    }
    private func write(in preview: MobileLinkPreview) async throws {
        let page = try XCTUnwrap(preview.preview)
        try await waitForFixtureCondition("the preview has loaded", timeout: 20) { !page.isLoading && page.hasRenderedContent }
        _ = try await page.webView.evaluateJavaScript("""
            document.body.innerHTML = '<textarea></textarea>'; document.querySelector('textarea').focus();
            document.execCommand('insertText', false, 'A half-written reply')
            """)
        try await waitForFixtureCondition("typed text is noticed", timeout: 5) { page.hasEditedFields }
    }
    private func stays(_ what: String, for time: Duration = .milliseconds(900), file: StaticString = #filePath, line: UInt = #line,
                       _ condition: () -> Bool) async throws {
        let end = ContinuousClock.now + time
        while ContinuousClock.now < end {
            guard condition() else { XCTFail("\(what) must stay", file: file, line: line); return }
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    func testAnOpenPasswordEditorOutlivesItsPage() async throws {
        let profiles = MobileProfiles(forceEphemeral: true)
        defer { profiles.current.shutdown(); profiles.continuity.shutdown() }
        let controller = profiles.current, session = controller.session, assistant = try await unlockedAssistant()
        controller.passwordAssistant = assistant
        let host = try show(MobileBrowserView(controller: controller, profiles: profiles)
            .browserAppearance(controller.appearance, followsPage: true).environment(\.scenePhase, .active))
        for isPrivate in [true, false] {
            _ = try await page("next.example", in: session, isPrivate: isPrivate)
            let tab = try await page("closing.example", in: session, isPrivate: isPrivate)
            let field = try await editPassword(from: tab, with: assistant, over: host)
            closeItself(tab)
            try await stays("The draft") { field.window != nil && field.text == "Harbour draft" }
            XCTAssertNil(assistant.picker, "There is no page left to fill")
            guard field.window != nil else { return }
            try await discardDraft(in: host)
            try await eventually("the editor has gone") { field.window == nil && AccessibilityTree.isStill(host) }
            XCTAssertEqual(controller.sheet, .passwords)
            AccessibilityTree.popToRoot(of: try XCTUnwrap(AccessibilityTree.presented(over: host).first))
            try await eventually("the list is back") { AccessibilityTree.first("passwordsAddMenu", in: host.view.window) != nil && AccessibilityTree.isStill(host) }
            do {
                try await eventually("nothing offers to fill the page that closed") {
                    let list = try XCTUnwrap(AccessibilityTree.presented(over: host).first?.view)
                    return AccessibilityTree.listShows("Harbour, me@example.com", in: list) && !AccessibilityTree.listShows(Self.fillsClosedPage, in: list)
                        && !AccessibilityTree.listShows("For closing.example", in: list)
                }
            } catch { print("Elements on screen: \(AccessibilityTree.identifiers(in: host.view.window))"); throw error }
            try await press("sheetDone", in: host)
            try await eventually("Passwords has gone") { AccessibilityTree.presented(over: host).isEmpty && AccessibilityTree.isStill(host) }
        }
    }

    /// The list slides away behind a login's details. Saying then that nobody is editing could come after a quick
    /// tap on Edit, and the draft went with its page.
    func testTheListSaysNothingAboutEditingWhenADetailCoversIt() async throws {
        let assistant = try await unlockedAssistant()
        var reports: [Bool] = []
        let field = MobilePasswordAssistant.Picker(tabID: UUID(), origin: try XCTUnwrap(URL(string: "https://closing.example")), page: { nil })
        let host = try show(NavigationStack { MobilePasswordsView(passwords: assistant.passwords, picker: field, editing: { reports.append($0) }, open: { _ in }) })
        try await press("Details for Harbour", in: host)
        _ = try await element("passwordsEditButton", in: host)
        try await stays("Silence about editing", for: .milliseconds(1500)) { reports.isEmpty }
        try await press("passwordsEditButton", in: host)
        try await eventually("the editor is reported") { reports == [true] }
        try await press("passwordsCancelButton", in: host)
        try await eventually("its end is reported") { reports == [true, false] }
    }

    func testAnEditedLinkPreviewOutlivesItsPage() async throws {
        let profiles = MobileProfiles(forceEphemeral: true)
        defer { profiles.current.shutdown(); profiles.continuity.shutdown() }
        let controller = profiles.current, session = controller.session
        let host = try show(MobileBrowserView(controller: controller, profiles: profiles)
            .browserAppearance(controller.appearance, followsPage: true).environment(\.scenePhase, .active))
        for isPrivate in [true, false] {
            _ = try await page("next.example", in: session, isPrivate: isPrivate)
            let tab = try await page("closing.example", in: session, isPrivate: isPrivate)
            let preview = try await openLinkPreview(from: tab, over: host)
            try await write(in: preview)
            closeItself(tab)
            try await stays("The preview") { !AccessibilityTree.presented(over: host).isEmpty }
            guard !AccessibilityTree.presented(over: host).isEmpty else { return }
            let kept = try await XCTUnwrap(preview.preview).webView.evaluateJavaScript("document.querySelector('textarea').value") as? String
            XCTAssertEqual(kept, "A half-written reply")
            try await press("linkPreviewDone", in: host)
            try await eventually("the preview has gone") { AccessibilityTree.presented(over: host).isEmpty && AccessibilityTree.isStill(host) }
        }
    }

    /// A page can arrive while something is being written, such as one opened on the Mac for this iPhone. It waits.
    func testAPageFromOutsideWaitsForThePasswordEditor() async throws {
        let profiles = MobileProfiles(forceEphemeral: true), personal = profiles.current, assistant = try await unlockedAssistant()
        defer { personal.shutdown(); profiles.continuity.shutdown(); unmount?(); unmount = nil }
        personal.passwordAssistant = assistant
        profiles.continuity.setForeground(true)
        profiles.openExternalLinksPrivately = false
        let session = personal.session, link = try XCTUnwrap(URL(string: "http://127.0.0.1:8768/one"))
        let sent = ContinuityOpenRequest(targetDeviceID: profiles.continuity.state.deviceID, sourceDeviceID: UUID(), sourceDeviceName: "Test Mac",
                                         url: try XCTUnwrap(URL(string: "http://127.0.0.1:8768/two")), title: "Two", profileID: BrowserProfile.personalID)
        let handoff = try XCTUnwrap(ContinuityPage(url: link, title: "One", profile: .personal, isPrivate: false))
        let host = try show(ProfileRoot(profiles: profiles))
        for way in ["Open on iPhone", "Handoff", "a link", "a private link"] {
            let tab = try await page("closing.example", in: session, isPrivate: false)
            let field = try await editPassword(from: tab, with: assistant, over: host)
            switch way {
            case "Open on iPhone":
                try profiles.continuity.open(sent, in: session)
                XCTAssertEqual(session.tabs.last?.url, sent.url)
                XCTAssertEqual(session.tabs.last?.isInstantiated, false, "Nothing loads behind the editor")
            case "Handoff": profiles.openContinuityPage(handoff)
            case "a link": profiles.route(link)
            default: profiles.openExternalLinksPrivately = true; profiles.route(link)
            }
            try await stays("The draft") { field.window != nil && field.text == "Harbour draft" }
            guard field.window != nil else { return XCTFail("\(way) closed the editor") }
            XCTAssertTrue(profiles.current === personal && session.selectedTab === tab, "\(way) waits")
            try await discardDraft(in: host)
            try await eventually("\(way) is shown") {
                let front = profiles.current.session.selectedTab
                return front !== tab && front?.url == (way == "Open on iPhone" ? sent.url : link)
            }
            XCTAssertTrue(profiles.current === personal)
            XCTAssertEqual(session.selectedTab?.isPrivate, way == "a private link")
            try await eventually("nothing covers it") { AccessibilityTree.presented(over: host).isEmpty && AccessibilityTree.isStill(host) }
            XCTAssertNil(personal.sheet)
        }
    }

    /// The list in Settings and Library has no login field, and its editor is as safe.
    func testAPageFromOutsideWaitsForAnEditorOpenedElsewhere() async throws {
        let profiles = MobileProfiles(forceEphemeral: true), session = profiles.current.session, passwords = try await unlockedAssistant().passwords
        profiles.openExternalLinksPrivately = false
        defer { MobilePasswordAssistant.shared.isEditing = false; profiles.current.shutdown(); profiles.continuity.shutdown() }
        let host = try show(NavigationStack { MobilePasswordsView(passwords: passwords, open: { _ in }) })
        for sheet in [MobileSheet.settings, .library] {
            let tab = session.selectedTab
            profiles.current.sheet = sheet
            try await press("Harbour, me@example.com", in: host)
            try await press("passwordsEditButton", in: host)
            try await eventually("the editor is open") { !AccessibilityTree.presented(over: host).isEmpty && AccessibilityTree.isStill(host) }
            profiles.route(try XCTUnwrap(URL(string: "http://127.0.0.1:8768/one")))
            XCTAssertTrue(profiles.current.sheet == sheet && session.selectedTab === tab, "The page waits for the editor in \(sheet)")
            try await press("passwordsCancelButton", in: host)
            try await eventually("the page is shown") { profiles.current.sheet == nil && session.selectedTab !== tab }
            AccessibilityTree.popToRoot(of: host)
            try await eventually("the list is back") { AccessibilityTree.presented(over: host).isEmpty && AccessibilityTree.isStill(host) }
        }
    }

    /// The setting, the profile in use or the profiles themselves can change before a waiting link opens.
    func testAWaitingLinkKeepsItsProfileAndPrivacy() async throws {
        let profiles = MobileProfiles(forceEphemeral: true), assistant = MobilePasswordAssistant.shared, link = try XCTUnwrap(URL(string: "http://127.0.0.1:8768/one"))
        defer { assistant.isEditing = false; profiles.openControllers.forEach { $0.shutdown() }; profiles.continuity.shutdown() }
        func arrive(privately: Bool) {
            profiles.openExternalLinksPrivately = privately
            profiles.current.sheet = .settings
            assistant.isEditing = true
            profiles.route(link)
            profiles.openExternalLinksPrivately = !privately
        }
        let work = BrowserProfile(name: "Work"), gone = BrowserProfile(name: "Gone")
        profiles.select(work)
        arrive(privately: false)
        profiles.select(.personal)
        assistant.isEditing = false
        try await eventually("the link opens") { profiles.current.session.selectedTab?.url == link }
        XCTAssertEqual(profiles.current.profileID, work.id)

        profiles.select(gone)
        arrive(privately: false)
        try profiles.continuity.deleteProfile(gone.id)
        profiles.finishDeletedProfiles()
        assistant.isEditing = false
        try await eventually("a notice says so") { profiles.current.notice?.message == OrivStrings.linkProfileGone }
        XCTAssertEqual(profiles.current.profileID, BrowserProfile.personalID)
        XCTAssertNil(profiles.current.sheet, "Nothing covers it")
        XCTAssertFalse(profiles.openControllers.contains { $0.profileID != work.id && $0.session.tabs.contains { $0.url == link } }, "No other profile takes the link")
        XCTAssertNil(profiles.current.session.selectedTab?.privateLink)

        arrive(privately: true)
        assistant.isEditing = false
        try await eventually("the link opens privately") { profiles.current.session.selectedTab?.url == link && profiles.current.session.selectedTab?.isPrivate == true }
        XCTAssertEqual(profiles.current.profileID, BrowserProfile.personalID)
    }

    func testASetupLinkBelongsToThePageItIsOn() async throws {
        let profiles = MobileProfiles(forceEphemeral: true), session = profiles.current.session, passwords = OrivPasswords.shared, isEnabled = passwords.isEnabled
        defer { passwords.isEnabled = isEnabled; _ = PasswordsCodeSetup.shared.take(); profiles.current.shutdown(); profiles.continuity.shutdown() }
        let tab = session.addTab(url: try XCTUnwrap(URL(string: "https://setup.example/")), select: false, load: false)
        passwords.isEnabled = true
        session.handleExternalURL?(try XCTUnwrap(URL(string: "otpauth://totp/Example?secret=JBSWY3DPEHPK3PXP")), tab)
        XCTAssertEqual(PasswordsCodeSetup.shared.take()?.page, tab.url)
    }

    /// Until iCloud has its copy, the key opens nothing.
    func testTheRecoveryKeyStaysUntilICloudHasItsCopy() async throws {
        var answers: [OrivPasswords.RecoveryKeyAnswer] = [.failed("Fixture problem"), .otherKeyInUse], closed = 0
        let host = try show(MobileRecoveryKeyView(recoveryKey: "ABCD-EFGH-JKLM-NPQR-STUV-WXYZ-2345", confirm: { answers.removeFirst() }, close: { closed += 1 })
            .browserAppearance(.light))
        try await press("recoveryKeySaved", in: host)
        XCTAssertNil(AccessibilityTree.first("recoveryKeyNotNow", in: host.view.window))
        try await press("recoveryKeyDone", in: host)
        _ = try await element("Fixture problem", in: host)
        XCTAssertNotNil(AccessibilityTree.first("recoveryKeyText", in: host.view.window))
        try await press("recoveryKeyNotNow", in: host)
        XCTAssertEqual(closed, 1)
        try await press("recoveryKeyDone", in: host)
        _ = try await element(OrivStrings.recoveryKeyNotInUseDetail, in: host)
        XCTAssertNil(AccessibilityTree.first("recoveryKeyText", in: host.view.window), "It opens nothing")
        try await press("recoveryKeyClose", in: host)
        XCTAssertEqual(closed, 2)
        XCTAssertTrue(answers.isEmpty)
    }

    func testAppSwitcherCoversPrivateLinksAndGridUntilReturning() throws {
        let profiles = MobileProfiles(forceEphemeral: true)
        defer { profiles.current.shutdown(); profiles.continuity.shutdown() }
        let delegate = MobileAppDelegate()
        delegate.profiles = profiles
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 500))
        let page = UIView()
        window.addSubview(page)
        let session = profiles.current.session, start = try XCTUnwrap(session.selectedTabID)
        delegate.coverPrivateTabs(in: window)
        XCTAssertTrue(window.subviews.last === page)
        profiles.route(try XCTUnwrap(URL(string: "http://127.0.0.1:8768/one")))
        for grid in [false, true] {
            if grid { session.selectTab(start); profiles.current.sheet = .tabs }
            delegate.coverPrivateTabs(in: window)
            let cover = try XCTUnwrap(window.subviews.last)
            XCTAssertFalse(cover === page)
            XCTAssertEqual(cover.frame, window.bounds)
            XCTAssertEqual(cover.backgroundColor?.cgColor.alpha, 1)
            delegate.uncoverPrivateTabs()
            XCTAssertTrue(window.subviews.last === page)
        }
    }

    /// The app switcher keeps the last picture of the screen. The key can't be shown twice, so it's there again after.
    func testTheRecoveryKeyIsCoveredWhileOrivIsntInFront() async throws {
        func settled(_ window: UIWindow) async throws -> Data {
            var last: Data?, now: Data?
            try await eventually("the screen stands still") {
                last = now
                now = UIGraphicsImageRenderer(bounds: window.bounds).pngData { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
                return now == last
            }
            return try XCTUnwrap(now)
        }
        var open: [Data] = [], covered: [Data] = []
        for key in ["ABCD-EFGH-JKLM-NPQR-STUV-WXYZ-2345", "2345-WXYZ-STUV-NPQR-JKLM-EFGH-ABCD"] {
            let host = try show(MobileRecoveryKeyView(recoveryKey: key).browserAppearance(.light)), window = try XCTUnwrap(host.view.window)
            try await press("recoveryKeySaved", in: host)
            let before = try await settled(window)
            NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: UIApplication.shared)
            covered.append(try await settled(window))
            NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: UIApplication.shared)
            let after = try await settled(window)
            XCTAssertEqual(before, after, "The key and the answer are still there")
            open.append(before)
            unmount?(); unmount = nil
        }
        XCTAssertNotEqual(open[0], open[1])
        XCTAssertEqual(covered[0], covered[1], "Nothing of the key shows through")
    }

    /// Answering it later would leave Oriv for a page that is no longer there.
    func testAQuestionAboutAnotherAppClosesWithItsPage() async throws {
        let profiles = MobileProfiles(forceEphemeral: true)
        defer { profiles.current.shutdown(); profiles.continuity.shutdown() }
        let session = profiles.current.session, host = UIViewController()
        unmount = try mountFixtureController(host)
        _ = session.addTab(isPrivate: true, select: true, load: false)
        let other = session.addTab(isPrivate: true, select: false, load: false), tab = session.addTab(isPrivate: true, select: true, load: false)
        session.handleExternalURL?(try XCTUnwrap(URL(string: "oriv-fixture://open")), tab)
        let alert = try await question(over: host)
        XCTAssertEqual(alert.title, "Open another app?")
        session.closeTab(other.id)
        try await stays("The question", for: .milliseconds(300)) { AccessibilityTree.presented(over: host).last === alert }
        session.closeTab(tab.id)
        try await eventually("the question has gone") { AccessibilityTree.presented(over: host).isEmpty }
    }

    /// A new recovery key can come up over anything. Nothing can show it again later.
    func testARecoveryKeyOutlivesThePreviewUnderIt() async throws {
        let profiles = MobileProfiles(forceEphemeral: true)
        defer { profiles.current.shutdown(); profiles.continuity.shutdown() }
        let controller = profiles.current, session = controller.session, passwords = try await unlockedAssistant().passwords
        let host = try show(MobileBrowserView(controller: controller, profiles: profiles)
            .browserAppearance(controller.appearance, followsPage: true).environment(\.scenePhase, .active))
        let presenter = MobileRecoveryKeyPresenter(passwords: passwords)
        presenter.start()
        defer { passwords.newRecoveryKey = nil }
        func isShown() -> Bool { AccessibilityTree.presented(over: host).last?.modalPresentationStyle == .fullScreen && AccessibilityTree.isStill(host) }
        _ = try await page("next.example", in: session, isPrivate: false)
        let tab = try await page("closing.example", in: session, isPrivate: false)
        let preview = try await openLinkPreview(from: tab, over: host)
        passwords.newRecoveryKey = RecoveryKey.generate()
        try await eventually("the key is shown") { isShown() }
        closeItself(tab)
        try await eventually("the preview has gone") { preview.viewIfLoaded?.window == nil }
        try await eventually("the key is shown again") { isShown() }
        XCTAssertEqual(AccessibilityTree.presented(over: host).count, 1)
        // Only the newest key opens the copy in iCloud.
        let next = RecoveryKey.generate()
        passwords.newRecoveryKey = next
        try await eventually("the newer key takes its place") {
            // The page under it is in no window while it's covered.
            let screen = AccessibilityTree.presented(over: host).last?.viewIfLoaded?.window
            return isShown() && (AccessibilityTree.first("recoveryKeyText", in: screen)?.accessibilityValue ?? "") == next.displayString.map(String.init).joined(separator: " ")
        }
        passwords.newRecoveryKey = nil
        try await eventually("the key has gone") { AccessibilityTree.presented(over: host).isEmpty }
        try await stays("The page without it") { AccessibilityTree.presented(over: host).isEmpty }
    }

    /// Share stays under a message opened from it, so cancelling the message would show the closed page's address again.
    func testCancellingAMessageDoesNotReturnToTheShareOfAClosedPage() async throws {
        let profiles = MobileProfiles(forceEphemeral: true)
        defer { profiles.current.shutdown(); profiles.continuity.shutdown() }
        let controller = profiles.current, session = controller.session
        let host = try show(MobileBrowserView(controller: controller, profiles: profiles)
            .browserAppearance(controller.appearance, followsPage: true).environment(\.scenePhase, .active))
        for isSheet in [false, true] {
            _ = try await page("next.example", in: session, isPrivate: true)
            let tab = try await page("closing.example", in: session, isPrivate: true), message = UIViewController()
            var cleanups = 0
            if isSheet { controller.sheet = .share } else { controller.share([try XCTUnwrap(tab.url)], of: tab.id) { cleanups += 1 } }
            try await eventually("Share is open") { !AccessibilityTree.presented(over: host).isEmpty && AccessibilityTree.isStill(host) }
            AccessibilityTree.presented(over: host).last?.present(message, animated: false)
            try await eventually("the message is open") { AccessibilityTree.presented(over: host).last === message && AccessibilityTree.isStill(host) }
            closeItself(tab)
            try await stays("The message") { AccessibilityTree.presented(over: host).last === message }
            XCTAssertEqual(cleanups, 0, "The shared file is still in use")
            message.dismiss(animated: false)
            do { try await eventually("Share has gone too") { AccessibilityTree.presented(over: host).isEmpty } }
            catch { controller.sheet = nil; host.dismiss(animated: false); try await eventually("the next one can open") { AccessibilityTree.presented(over: host).isEmpty } }
            XCTAssertNil(controller.sheet)
            XCTAssertEqual(cleanups, isSheet ? 0 : 1)
        }
    }

    func testThePasswordPickerDoesNotOpenForAPageThatHasClosed() async throws {
        let profiles = MobileProfiles(forceEphemeral: true)
        defer { profiles.current.shutdown(); profiles.continuity.shutdown() }
        let controller = profiles.current, session = controller.session, assistant = try await unlockedAssistant()
        controller.passwordAssistant = assistant
        let host = try show(MobileBrowserView(controller: controller, profiles: profiles)
            .browserAppearance(controller.appearance, followsPage: true).environment(\.scenePhase, .active))
        _ = try await page("next.example", in: session, isPrivate: true)
        let tab = try await page("closing.example", in: session, isPrivate: true)
        // Both before the screen's next update.
        assistant.picker = .init(tabID: tab.id, origin: try XCTUnwrap(tab.url))
        closeItself(tab)
        try await stays("The next page") { AccessibilityTree.presented(over: host).isEmpty && controller.sheet == nil }
        XCTAssertNil(assistant.picker)
        // Another profile's page. Its own screen opens the list.
        let other = MobilePasswordAssistant.Picker(tabID: UUID(), origin: try XCTUnwrap(URL(string: "https://other.example")))
        assistant.picker = other
        try await stays("Another profile's list") { assistant.picker == other && controller.sheet == nil }
    }

    func testShareDoesNotOpenForAPageThatHasClosed() async throws {
        let controller = MobileController(forceEphemeral: true), session = controller.session
        defer { controller.shutdown() }
        let host = UIViewController()
        unmount = try mountFixtureController(host)
        for closesFirst in [true, false] {
            _ = session.addTab(isPrivate: true, select: true, load: false)
            let tab = session.addTab(isPrivate: true, select: true, load: false)
            var cleanups = 0
            if closesFirst { session.closeTab(tab.id) }
            controller.share([try XCTUnwrap(URL(string: "https://closing.example/"))], of: tab.id) { cleanups += 1 }
            // UIKit opens Share a moment after it was asked to.
            if !closesFirst { session.closeTab(tab.id) }
            if closesFirst { try await stays("The screen without Share") { AccessibilityTree.presented(over: host).isEmpty } }
            else {
                // On a slow machine Share can still come up, and then it goes at once.
                try await Task.sleep(for: .milliseconds(600))
                try await eventually("Share has gone with its page") { AccessibilityTree.presented(over: host).isEmpty && AccessibilityTree.isStill(host) }
                try await stays("The screen without Share") { AccessibilityTree.presented(over: host).isEmpty }
            }
            XCTAssertEqual(cleanups, 1)
        }
    }

    /// Another device can delete the profile in use. Its pages go, and the screen moves to Personal at once.
    func testADeletedProfileTakesWhatIsAboutItsPages() async throws {
        for part in ["share", "preview", "edited preview", "message", "password"] {
            let profiles = MobileProfiles(forceEphemeral: true), personal = profiles.current, work = BrowserProfile(name: "Work")
            profiles.select(work)
            let controller = profiles.current, session = controller.session, assistant = try await unlockedAssistant()
            personal.passwordAssistant = assistant; controller.passwordAssistant = assistant
            defer { profiles.current.shutdown(); profiles.continuity.shutdown(); unmount?(); unmount = nil }
            let host = try show(ProfileRoot(profiles: profiles))
            let tab = try await page("closing.example", in: session, isPrivate: false), message = UIViewController()
            var cleanups = 0
            switch part {
            case "share", "message":
                controller.share([try XCTUnwrap(tab.url)], of: tab.id) { cleanups += 1 }
                try await eventually("Share is open") { !AccessibilityTree.presented(over: host).isEmpty && AccessibilityTree.isStill(host) }
                guard part == "message" else { break }
                AccessibilityTree.presented(over: host).last?.present(message, animated: false)
                try await eventually("the message is open") { AccessibilityTree.presented(over: host).last === message && AccessibilityTree.isStill(host) }
            case "preview": _ = try await openLinkPreview(from: tab, over: host)
            case "edited preview": try await write(in: try await openLinkPreview(from: tab, over: host))
            default: _ = try await editPassword(from: tab, with: assistant, over: host)
            }
            try profiles.continuity.deleteProfile(work.id)
            profiles.finishDeletedProfiles()
            XCTAssertTrue(profiles.current === personal, "Nothing holds back the change of profile")
            if part == "message" {
                try await stays("The message") { AccessibilityTree.presented(over: host).last === message }
                XCTAssertEqual(cleanups, 0, "The shared file is still in use")
                message.dismiss(animated: false)
            }
            try await eventually("\(part) has gone") { AccessibilityTree.presented(over: host).isEmpty && AccessibilityTree.isStill(host) }
            XCTAssertEqual(cleanups, ["share", "message"].contains(part) ? 1 : 0)
        }
    }

    func testClosingPrivateLinkKeepsTheProfileAndUnsentText() async throws {
        for part in ["password", "edited preview"] { try await leaveTheLastPrivateLink(with: part) }
    }
    private func leaveTheLastPrivateLink(with part: String) async throws {
        let profiles = MobileProfiles(forceEphemeral: true), personal = profiles.current, assistant = try await unlockedAssistant()
        profiles.select(BrowserProfile(name: "Work"))
        let work = profiles.current
        defer { personal.shutdown(); work.shutdown(); profiles.continuity.shutdown(); unmount?(); unmount = nil }
        profiles.openExternalLinksPrivately = true
        profiles.route(try XCTUnwrap(URL(string: "http://127.0.0.1:8768/one")))
        XCTAssertTrue(profiles.current === work)
        work.passwordAssistant = assistant
        let host = try show(ProfileRoot(profiles: profiles)), tab = try XCTUnwrap(work.session.selectedTab)
        try await waitForFixtureCondition("the link has opened", timeout: 40) { !tab.isLoading && tab.hasRenderedContent && AccessibilityTree.isStill(host) }
        if part == "password" {
            let field = try await editPassword(from: tab, with: assistant, over: host)
            closeItself(tab)
            try await stays("The draft") { field.window != nil && field.text == "Harbour draft" }
            XCTAssertNil(assistant.picker)
            try await discardDraft(in: host)
            try await eventually("the editor has gone") { field.window == nil && AccessibilityTree.isStill(host) }
            AccessibilityTree.popToRoot(of: try XCTUnwrap(AccessibilityTree.presented(over: host).first))
            try await press("sheetDone", in: host)
        } else {
            let preview = try await openLinkPreview(from: tab, over: host)
            try await write(in: preview)
            closeItself(tab)
            try await stays("The preview") { !AccessibilityTree.presented(over: host).isEmpty }
            let text = try await XCTUnwrap(preview.preview).webView.evaluateJavaScript("document.querySelector('textarea').value") as? String
            XCTAssertEqual(text, "A half-written reply")
            try await press("linkPreviewDone", in: host)
        }
        XCTAssertTrue(profiles.current === work && !work.session.tabs.contains { $0 === tab })
        try await eventually("nothing is left open") { AccessibilityTree.presented(over: host).isEmpty && AccessibilityTree.isStill(host) }
        XCTAssertFalse(work.session.tabs.isEmpty)
        XCTAssertNil(work.sheet); XCTAssertNil(assistant.picker)
        guard part == "password" else { return }
        // The previous editor doesn't keep the next list open.
        let next = try await page("closing.example", in: work.session, isPrivate: false)
        assistant.picker = .init(tabID: next.id, origin: try XCTUnwrap(next.url))
        try await eventually("the list is open") { work.sheet == .passwords && !AccessibilityTree.presented(over: host).isEmpty && AccessibilityTree.isStill(host) }
        closeItself(next)
        XCTAssertNil(work.sheet, "The list goes with its page")
        try await eventually("nothing is left open") { AccessibilityTree.presented(over: host).isEmpty && AccessibilityTree.isStill(host) }
    }

    private static func setupLink(_ name: String, _ secret: String) -> String { "otpauth://totp/\(name)?secret=\(secret)" }
    private func picture(of link: String) throws -> String {
        let filter = try XCTUnwrap(CIFilter(name: "CIQRCodeGenerator"))
        filter.setValue(Data(link.utf8), forKey: "inputMessage")
        let code = try XCTUnwrap(filter.outputImage).transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        return try XCTUnwrap(UIImage(cgImage: try XCTUnwrap(CIContext().createCGImage(code, from: code.extent))).pngData()).base64EncodedString()
    }
    private func showCode(_ link: String, on webView: WKWebView) async throws {
        let png = try picture(of: link)
        _ = try await webView.callAsyncJavaScript("""
            document.body.innerHTML = '<body style="background:white"><p style="height:60px">Scan this</p><img width=280 height=280>';
            const image = document.querySelector('img'); image.src = 'data:image/png;base64,' + png; await image.decode();
            await new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)));
            """, arguments: ["png": png], in: nil, contentWorld: .page)
    }
    private func scanAction(in host: UIViewController) async throws -> UIAction {
        try await eventually("the editor is still") { AccessibilityTree.isStill(host) }
        let editor = try XCTUnwrap(AccessibilityTree.presented(over: host).last?.view ?? host.view), list = try XCTUnwrap(AccessibilityTree.list(in: editor))
        // The list builds only the rows in sight.
        for section in 0..<list.numberOfSections {
            for item in 0..<list.numberOfItems(inSection: section) {
                for button in AccessibilityTree.menuButtons(in: list) {
                    if let scan = try await AccessibilityTree.choices(in: button).first(where: { $0.title == "On the Current Page" }) { return scan }
                }
                list.scrollToItem(at: IndexPath(item: item, section: section), at: .top, animated: false)
                try await Task.sleep(for: .milliseconds(150))
            }
        }
        return try XCTUnwrap(nil, "No choice to scan the page")
    }

    /// The next page can show another account's code.
    func testACodeScanStaysWithThePageItsEditorWasOpenedFrom() async throws {
        let profiles = MobileProfiles(forceEphemeral: true), previous = PasswordsCodeScan.currentPage
        defer { PasswordsCodeScan.currentPage = previous; profiles.current.shutdown(); profiles.continuity.shutdown() }
        let controller = profiles.current, session = controller.session, assistant = try await unlockedAssistant()
        controller.passwordAssistant = assistant
        PasswordsCodeScan.currentPage = { [weak session] in session?.selectedTab?.webViewIfLoaded }
        let host = try show(MobileBrowserView(controller: controller, profiles: profiles)
            .browserAppearance(controller.appearance, followsPage: true).environment(\.scenePhase, .active))
        for way in ["closes", "moves on", "changes in place"] {
            let next = try await page("next.example", in: session, isPrivate: false)
            try await showCode(Self.setupLink("Next", "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"), on: next.webView)
            let tab = try await page("closing.example", in: session, isPrivate: false)
            try await showCode(Self.setupLink("Closing", "JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP"), on: tab.webView)
            _ = try await editPassword(from: tab, with: assistant, over: host)
            let scan = try await scanAction(in: host)
            XCTAssertFalse(scan.attributes.contains(.disabled))
            UIControl().sendAction(scan)
            _ = try await element(PasswordsCodeText.scanned("closing.example", action: "Done"), in: host)
            switch way {
            case "closes": closeItself(tab)
            case "changes in place":
                _ = try await tab.webView.evaluateJavaScript("history.pushState(null, '', '/another-account')")
                try await showCode(Self.setupLink("Next", "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"), on: tab.webView)
            default:
                tab.webView.loadHTMLString("<title>Moved on</title>", baseURL: URL(string: "https://elsewhere.example/"))
                try await waitForFixtureCondition("the page has moved on", timeout: 20) { tab.url?.host() == "elsewhere.example" && !tab.isLoading }
                try await showCode(Self.setupLink("Next", "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"), on: tab.webView)
            }
            do {
                try await eventually("the choice is unavailable") { try await self.scanAction(in: host).attributes.contains(.disabled) }
            } catch { XCTFail("The choice must be unavailable when the page \(way)") }
            // One pressed just before the page went.
            UIControl().sendAction(scan)
            try await stays("The code of the page this was opened from") {
                AccessibilityTree.first(PasswordsCodeText.scanned("closing.example", action: "Done"), in: host.view.window) != nil
            }
            guard !AccessibilityTree.presented(over: host).isEmpty else { return }
            try await discardDraft(in: host)
            controller.sheet = nil
            try await eventually("Passwords has gone") { AccessibilityTree.presented(over: host).isEmpty && AccessibilityTree.isStill(host) }
        }
    }

    func testACodeScanIsDroppedWhenItsPageChangesInPlaceMeanwhile() async throws {
        let controller = MobileController(forceEphemeral: true), session = controller.session, passwords = try await unlockedAssistant().passwords
        defer { controller.shutdown() }
        let tab = try await page("setup.example", in: session, isPrivate: false), page = tab.pageAsItIs
        let host = try show(MobilePasswordEditor(draft: PasswordDraft(kind: .login), passwords: passwords, page: page) { _ in })
        tab.webView.frame = CGRect(x: 0, y: 0, width: 360, height: 420)
        try XCTUnwrap(host.view.window).insertSubview(tab.webView, belowSubview: host.view)
        try await showCode(Self.setupLink("First", "JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP"), on: tab.webView)
        let other = try picture(of: Self.setupLink("Second", "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ")), scan = try await scanAction(in: host)
        XCTAssertNotNil(page())
        UIControl().sendAction(scan)
        // On its way before the page's picture is asked for, so it always arrives first.
        tab.webView.evaluateJavaScript("history.replaceState(null, '', '/another-account'); document.querySelector('img').src = 'data:image/png;base64,\(other)'; 0") { _, _ in }
        try await stays("The empty code field", for: .seconds(4)) {
            AccessibilityTree.first(PasswordsCodeText.scanned("setup.example", action: "Save"), in: host.view.window) == nil
                && AccessibilityTree.first(PasswordsCodeText.help, in: host.view.window) != nil
        }
        XCTAssertNil(page())
        let settled = tab.pageAsItIs
        XCTAssertNotNil(settled())
        // Only the tab in front loads its page again.
        session.addTab(isPrivate: true, select: true, load: false)
        tab.webViewWebContentProcessDidTerminate(tab.webView)
        XCTAssertNil(settled(), "Its process has ended")
    }

    func testALateCodeScanIsDroppedAndAnEditorWithoutAPageReadsTheCurrentOne() async throws {
        let previous = PasswordsCodeScan.currentPage, passwords = try await unlockedAssistant().passwords
        defer { PasswordsCodeScan.currentPage = previous }
        let link = Self.setupLink("Example", "JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP")
        for isLate in [true, false] {
            let page = PageThatGoesWhileItIsRead(goes: isLate)
            PasswordsCodeScan.currentPage = { page }
            let host = try show(MobilePasswordEditor(draft: PasswordDraft(kind: .login), passwords: passwords,
                                                     page: isLate ? { page.hasGone ? nil : page } : nil) { _ in })
            page.frame = CGRect(x: 0, y: 0, width: 360, height: 420)
            let window = try XCTUnwrap(host.view.window)
            window.insertSubview(page, belowSubview: host.view)
            page.loadHTMLString("<title>Setup</title>", baseURL: URL(string: "https://setup.example/"))
            try await waitForFixtureCondition("the page has loaded", timeout: 20) { page.title == "Setup" && !page.isLoading }
            try await showCode(link, on: page)
            UIControl().sendAction(try await scanAction(in: host))
            try await eventually("the page has been read") { page.wasRead }
            let note = PasswordsCodeText.scanned("setup.example", action: "Save")
            if isLate {
                try await stays("The empty code field") {
                    AccessibilityTree.first(note, in: host.view.window) == nil && AccessibilityTree.first(PasswordsCodeText.help, in: host.view.window) != nil
                }
            } else { _ = try await element(note, in: host) }
            unmount?(); unmount = nil
        }
    }

    private func page(_ name: String, in session: BrowserSession, isPrivate: Bool) async throws -> BrowserTab {
        let tab = session.addTab(isPrivate: isPrivate, select: true, load: false), url = try XCTUnwrap(URL(string: "https://\(name)/"))
        try await waitForWebFixture(tab, at: url, timeout: 40) {
            tab.webView.loadHTMLString("<html lang=de><title>\(name)</title><p>\(String(repeating: "Harbour news from the old pier. ", count: 40))", baseURL: url)
        }
        return tab
    }
    /// What window.close() leads to.
    private func closeItself(_ tab: BrowserTab) {
        (tab.webView.uiDelegate as? MobileWebDelegate)?.webViewDidClose(tab.webView)
    }

    /// The largest text on a short screen, such as an iPhone on its side.
    func testAFailedImportCanAlwaysBeClosed() async throws {
        let exchange = PasswordsExchange(), closes = Counter()
        // Without a token there is nothing to read, only something to say.
        exchange.receive(NSUserActivity(activityType: ASCredentialExchangeActivity))
        let request = try XCTUnwrap(exchange.next())
        let state = UIHostingController(rootView: NavigationStack {
            MobilePasswordsExchangeImport(passwords: OrivPasswords(.testing(presence: NoPresence())), exchange: exchange, request: request) { closes.value += 1 }
        })
        let root = UIViewController()
        root.addChild(state); root.view.addSubview(state.view); state.didMove(toParent: root)
        unmount = try mountFixtureController(root)
        let window = try XCTUnwrap(root.view.window)
        func room() -> CGRect? {
            func find(_ controller: UIViewController) -> UINavigationController? {
                (controller as? UINavigationController) ?? controller.children.lazy.compactMap(find).first
            }
            guard let view = find(state)?.topViewController?.view else { return nil }
            return view.convert(view.safeAreaLayoutGuide.layoutFrame, to: nil)
        }
        func frame(_ name: String) -> CGRect? { AccessibilityTree.first(name, in: window)?.accessibilityFrame }
        func lay(out height: CGFloat) { state.view.frame = CGRect(x: 0, y: 120, width: root.view.bounds.width, height: height); root.view.layoutIfNeeded() }

        // With room to spare it stays in the middle, as it always was.
        lay(out: 560)
        var middle = CGFloat.nan, expected = CGFloat.nan
        try await eventually("the failure is laid out") {
            guard AccessibilityTree.isStill(root), let title = frame("Couldn’t import passwords"), let done = frame("Done"), let room = room() else { return false }
            // The emblem and the padding around the column aren't spoken.
            let top = title.minY - OrivSpacing.large - 48 - OrivSpacing.xl, bottom = done.maxY + OrivSpacing.xl
            let new = (top + bottom) / 2
            defer { middle = new; expected = room.midY }
            return new == middle && expected == room.midY
        }
        XCTAssertEqual(middle, expected, accuracy: 2, "It belongs in the middle")

        let usual = try XCTUnwrap(frame("Done")).height
        window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        lay(out: 320)
        try await eventually("the largest text doesn't fit") {
            guard AccessibilityTree.isStill(root), let title = frame("Couldn’t import passwords"), let done = frame("Done"), let room = room() else { return false }
            return done.height > usual && done.maxY - title.minY > room.height
        }
        try await eventually("Done can be scrolled into view") {
            func scrolls(in view: UIView) -> [UIScrollView] { ((view as? UIScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrolls) }
            for scroll in scrolls(in: state.view) where scroll.contentSize.height > scroll.bounds.height {
                scroll.contentOffset.y = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
            }
            guard let done = frame("Done"), let room = room(), done.height > 0 else { return false }
            return room.insetBy(dx: -1, dy: -1).contains(done)
        }
        try await press("Done", in: root)
        XCTAssertEqual(closes.value, 1)
    }

    func testOnlyInsecurePagesAndCaptureMarkTheAddressCapsule() {
        func cue(_ scheme: String, secure: Bool = false, recording: Bool = false) -> ConnectionCue {
            ConnectionCue(scheme: scheme, secure: secure, onlySecureContent: secure, loading: false, recording: recording)
        }
        XCTAssertTrue(cue("http").showsInCapsule)
        XCTAssertTrue(cue("https", secure: true, recording: true).showsInCapsule)
        XCTAssertFalse(cue("https", secure: true).showsInCapsule)
        XCTAssertFalse(cue("https").showsInCapsule)
    }

    func testOpenOnMacSaysWhyItCanNot() {
        let profiles = MobileProfiles(forceEphemeral: true)
        defer { profiles.current.shutdown(); profiles.continuity.shutdown() }
        let menu = MobileSendDestinations(url: URL(string: "https://example.com"), title: "Example", isPrivate: true,
                                          controller: profiles.current, profiles: profiles)
            .menu(controller: profiles.current, profiles: profiles)
        XCTAssertEqual(menu.children.map(\.title), ["Not available in private browsing"])
        XCTAssertEqual((menu.children.first as? UIAction)?.attributes, .disabled)
        let early = MobileSendDestinations(url: URL(string: "https://example.com"), title: "Example", isPrivate: false,
                                           controller: profiles.current, profiles: nil)
            .menu(controller: profiles.current, profiles: nil)
        XCTAssertEqual(early.children.map(\.title), ["Sync isn’t ready"])
    }
}

/// A local download that stays under way until the test finishes it, however fast the machine is.
private struct HeldDownload {
    static let name = "held-download.bin"
    /// Doesn't answer at all before `finish`.
    let holdsStart: Bool
    private let id = UUID().uuidString
    init(holdsStart: Bool = false) { self.holdsStart = holdsStart }
    private func address(_ path: String) -> URL { URL(string: "http://127.0.0.1:8768/\(path)?id=\(id)\(holdsStart ? "&hold=start" : "")")! }
    var request: URLRequest { URLRequest(url: address("held-download")) }
    func isRequested() async throws -> Bool {
        try await URLSession.shared.data(from: address("held-download-requested")).0 == Data("yes".utf8)
    }
    func finish() async throws { _ = try await URLSession.shared.data(from: address("finish-held-download")) }
}

@MainActor private final class Counter { var value = 0 }
/// Closes, as far as its editor can tell, right after its picture was taken.
@MainActor private final class PageThatGoesWhileItIsRead: WKWebView {
    private(set) var hasGone = false, wasRead = false
    private let goes: Bool
    init(goes: Bool) { self.goes = goes; super.init(frame: .zero, configuration: WKWebViewConfiguration()) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func takeSnapshot(with configuration: WKSnapshotConfiguration?, completionHandler: @escaping @MainActor (UIImage?, (any Error)?) -> Void) {
        super.takeSnapshot(with: configuration) { [weak self] image, error in
            self?.hasGone = self?.goes == true
            completionHandler(image, error)
            self?.wasRead = true
        }
    }
}
@MainActor @Observable private final class OpenTabs { var ids: Set<UUID> = [] }

private struct ForgetFixture: View {
    @State var site: BrowserSite?
    let session: BrowserSession
    var body: some View { Color.clear.forgetSiteAlert($site, session: session) { _ in } }
}

/// As in the app: another profile gets a new screen.
private struct ProfileRoot: View {
    let profiles: MobileProfiles
    var body: some View {
        MobileBrowserView(controller: profiles.current, profiles: profiles).id(profiles.current.profileID)
            .browserAppearance(profiles.current.appearance, followsPage: true).environment(\.scenePhase, .active)
    }
}

@MainActor private final class NoPresence: PasswordPresence {
    func verify(reason: String) async -> PresenceProof? { nil }
}

@MainActor private final class AlwaysPresent: PasswordPresence {
    func verify(reason: String) async -> PresenceProof? { PresenceProof(verifiedAt: .now) }
}

/// Walks what VoiceOver would, in this process only.
@MainActor private enum AccessibilityTree {
    /// SwiftUI builds its accessibility elements only while something is there to read them. The simulator
    /// remembers this setting, and it slows the first page of every web process, so each test turns it off again.
    static func setReading(_ on: Bool) throws {
        let path = "/usr/lib/libAccessibility.dylib"
        let root = ProcessInfo.processInfo.environment["IPHONE_SIMULATOR_ROOT"] ?? ""
        let library = try XCTUnwrap(dlopen(root + path, RTLD_NOW) ?? dlopen(path, RTLD_NOW), "No accessibility library to turn on")
        let symbol = try XCTUnwrap(dlsym(library, "_AXSSetAutomationEnabled"), "Accessibility can't be turned on")
        unsafeBitCast(symbol, to: (@convention(c) (Int32) -> Void).self)(on ? 1 : 0)
    }

    /// By identifier, or by what VoiceOver says for a button that has none.
    static func first(_ name: String, in window: UIWindow?) -> NSObject? {
        guard let window else { return nil }
        var seen: Set<ObjectIdentifier> = []
        if let found = search(window, &seen, { Self.identifier(of: $0) == name }) { return found }
        seen = []
        return search(window, &seen) { $0.accessibilityLabel == name }
    }

    /// A list builds only the rows on screen.
    static func scrollToEnd(in view: UIView?) {
        guard let view else { return }
        if let list = view as? UICollectionView, list.numberOfSections > 0 {
            let section = list.numberOfSections - 1, items = list.numberOfItems(inSection: section)
            if items > 0 { list.scrollToItem(at: IndexPath(item: items - 1, section: section), at: .bottom, animated: false) }
        }
        view.subviews.forEach { scrollToEnd(in: $0) }
    }

    /// UIKit has no public way to answer a question from code, so this runs the button's own action.
    static func choose(_ title: String, in question: UIAlertController) throws {
        let action = try XCTUnwrap(question.actions.first { $0.title == title }, "No \(title) in \(question.actions.map(\.title))")
        let handler = try XCTUnwrap(action.value(forKey: "handler"), "\(title) does nothing")
        question.dismiss(animated: false)
        unsafeBitCast(handler as AnyObject, to: (@convention(block) (UIAlertAction) -> Void).self)(action)
    }

    /// The buttons on screen that open a menu.
    static func menuButtons(in view: UIView) -> [UIButton] {
        ((view as? UIButton).flatMap { $0.menu == nil ? nil : [$0] } ?? []) + view.subviews.flatMap(menuButtons)
    }
    /// SwiftUI fills a menu when it opens, so this opens it, reads it and closes it again.
    static func choices(in button: UIButton) async throws -> [UIAction] {
        func actions(in menu: UIMenu) -> [UIAction] {
            menu.children.flatMap { item -> [UIAction] in (item as? UIMenu).map(actions) ?? (item as? UIAction).map { [$0] } ?? [] }
        }
        let interaction = try XCTUnwrap(button.contextMenuInteraction)
        var found: [UIAction] = [], children: [String] = []
        button.performPrimaryAction()
        for _ in 0..<40 where found.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
            interaction.updateVisibleMenu { menu in found = actions(in: menu); children = menu.children.map { "\(type(of: $0))" }; return menu }
        }
        if found.isEmpty { print("The menu of \(button) holds \(children)") }
        interaction.dismissMenu()
        try await Task.sleep(for: .milliseconds(400))
        return found
    }

    static func popToRoot(of host: UIViewController) {
        func find(_ controller: UIViewController) -> UINavigationController? {
            (controller as? UINavigationController) ?? controller.children.lazy.compactMap(find).first
        }
        find(host)?.popToRootViewController(animated: false)
    }

    /// The list on screen. It keeps the views of removed rows, so only the list itself knows which are left.
    static func list(in view: UIView?) -> UICollectionView? {
        (view as? UICollectionView) ?? view?.subviews.lazy.compactMap { list(in: $0) }.first
    }

    /// Only what the list still has: removed rows and headers stay behind as views.
    static func listShows(_ name: String, in view: UIView) -> Bool {
        guard let list = list(in: view) else { return false }
        let shown: [UIView] = list.visibleCells + list.visibleSupplementaryViews(ofKind: UICollectionView.elementKindSectionHeader)
        var seen: Set<ObjectIdentifier> = []
        return shown.contains { search($0, &seen) { $0.accessibilityLabel == name } != nil }
    }

    /// What swiping the rows on screen from the trailing edge offers. A finger's swipe asks a list's layout the
    /// same question. UIKit has no public way to ask it; both iOS 26 and iOS 27 have this one.
    static func swipes(in window: UIWindow?) throws -> [UIContextualAction] {
        let ask = NSSelectorFromString("_trailingSwipeActionsConfigurationForIndexPath:")
        let list = try XCTUnwrap(Self.list(in: window), "No list on screen"), layout = list.collectionViewLayout
        XCTAssertTrue(layout.responds(to: ask), "This version of iOS answers another question about swipes")
        guard layout.responds(to: ask) else { return [] }
        return list.indexPathsForVisibleItems.sorted().flatMap { row in
            (layout.perform(ask, with: row)?.takeUnretainedValue() as? UISwipeActionsConfiguration)?.actions ?? []
        }
    }

    /// No screen is being pushed, popped, presented or dismissed.
    static func isStill(_ host: UIViewController) -> Bool {
        func moves(_ controller: UIViewController) -> Bool {
            controller.transitionCoordinator != nil || controller.isBeingPresented || controller.isBeingDismissed || controller.children.contains(where: moves)
        }
        return !([host] + presented(over: host)).contains(where: moves)
    }

    /// For a failed search: everything that could have been found.
    static func identifiers(in window: UIWindow?) -> [String] {
        guard let window else { return ["no window"] }
        var seen: Set<ObjectIdentifier> = [], list: [String] = []
        _ = search(window, &seen) { item in
            if let name = Self.identifier(of: item) ?? item.accessibilityLabel, !name.isEmpty { list.append("\(type(of: item)) \(name)") }
            return false
        }
        return list
    }

    /// The button itself answers VoiceOver, or one inside what carries its name: iOS 26 builds a navigation bar
    /// with UIKit and iOS 27 with SwiftUI. UIKit's own buttons don't answer. VoiceOver then taps the middle of
    /// them, so whatever a finger reaches there has to be a working control.
    static func press(_ item: NSObject, in window: UIWindow?) -> Bool {
        let item = (item as? UIBarButtonItem)?.value(forKey: "view") as? NSObject ?? item
        var seen: Set<ObjectIdentifier> = []
        if search(item, &seen, { $0.accessibilityActivate() }) != nil { return true }
        guard let control = control(under: item, in: window), control.isEnabled else { return false }
        control.sendActions(for: control.allControlEvents.contains(.primaryActionTriggered) ? .primaryActionTriggered : .touchUpInside)
        return true
    }
    private static func touched(_ item: NSObject, in window: UIWindow?) -> [UIView] {
        guard let window else { return [] }
        let point = window.convert(item.accessibilityActivationPoint, from: window.screen.coordinateSpace)
        return window.hitTest(point, with: nil).map { Array(sequence(first: $0, next: \.superview)) } ?? []
    }
    /// The nearest control there that does something. A bar can put its own button inside another one.
    private static func control(under item: NSObject, in window: UIWindow?) -> UIControl? {
        touched(item, in: window).lazy.compactMap { $0 as? UIControl }.first { !$0.allControlEvents.isDisjoint(with: [.primaryActionTriggered, .touchUpInside]) }
    }
    /// For a press nothing answered: what was found, and what a finger would have reached.
    static func describe(_ item: NSObject, in window: UIWindow?) -> String {
        let reached = touched(item, in: window).map { view in
            "\(type(of: view))" + ((view as? UIControl).map { " enabled=\($0.isEnabled) events=\($0.allControlEvents.rawValue)" } ?? "")
        }
        return "\(type(of: item)) at \(item.accessibilityActivationPoint), a finger reaches \(reached)"
    }

    private static func identifier(of item: NSObject) -> String? {
        let name = #selector(getter: UIAccessibilityIdentification.accessibilityIdentifier)
        guard item.responds(to: name) else { return nil }
        return item.perform(name)?.takeUnretainedValue() as? String
    }

    private static func search(_ item: NSObject, _ seen: inout Set<ObjectIdentifier>, _ matches: (NSObject) -> Bool) -> NSObject? {
        guard seen.insert(ObjectIdentifier(item)).inserted else { return nil }
        if matches(item) { return item }
        var children: [NSObject] = (item.accessibilityElements ?? []).compactMap { $0 as? NSObject }
        let count = item.accessibilityElementCount()
        if children.isEmpty, count > 0, count != NSNotFound {
            children = (0..<count).compactMap { item.accessibilityElement(at: $0) as? NSObject }
        }
        if let view = item as? UIView { children += view.subviews }
        for child in children { if let found = search(child, &seen, matches) { return found } }
        return nil
    }

    static func presented(over host: UIViewController) -> [UIViewController] {
        var list: [UIViewController] = [], next = host.presentedViewController
        while let controller = next { list.append(controller); next = controller.presentedViewController }
        return list
    }
}
