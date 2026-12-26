import BrowserCore
import BrowserEngine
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
        let button = try await element(identifier, in: host, file: file, line: line)
        XCTAssertTrue(AccessibilityTree.press(button), "\(identifier) didn't answer a press", file: file, line: line)
    }
    /// The question on screen, from `confirmationDialog`.
    private func question(over host: UIViewController,
                          file: StaticString = #filePath, line: UInt = #line) async throws -> UIAlertController {
        var found: UIAlertController?
        try await eventually("a question", file: file, line: line) {
            found = AccessibilityTree.presented(over: host).compactMap { $0 as? UIAlertController }.last
            return found != nil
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
        XCTAssertEqual(profiles.lastRegularProfileID, BrowserProfile.personalID, "Its button must not switch to the profile")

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
        // On the list itself, where every version offers it.
        AccessibilityTree.popToRoot(of: host)
        _ = try await element("undoRemoval", in: host)
        try passwords.vault.restore(entry.id)
        try await Task.sleep(for: .milliseconds(1_100))
        try passwords.vault.moveToRecentlyDeleted(entry.id)
        // Well within the offer's own six seconds.
        try await eventually("the offer leaves", timeout: 2) { AccessibilityTree.first("undoRemoval", in: host.view.window) == nil }
        XCTAssertEqual(passwords.vault.recentlyDeleted.map(\.id), [entry.id])
    }

    /// Swiping the row is quicker than aiming at its button. VoiceOver lists swipes as actions.
    func testANeverSavedSiteCanBeAllowedFromItsRow() async throws {
        let passwords = OrivPasswords(.testing(presence: NoPresence()))
        passwords.isEnabled = true
        try await eventually("the vault opens") { passwords.isReady }
        let tab = UUID()
        passwords.submitted(PasswordFormSubmission(kind: .login, username: "me@example.com", password: "sample",
                                                   origin: try XCTUnwrap(URL(string: "https://example.com"))), tabID: tab)
        passwords.neverSave(for: try XCTUnwrap(passwords.prompt(for: tab)))
        XCTAssertEqual(passwords.neverSave.count, 1)
        let host = try show(NavigationStack { MobileNeverSavedView(passwords: passwords) })
        _ = try await element("Allow saving passwords on example.com", in: host)
        let swipe = try XCTUnwrap(AccessibilityTree.action("Allow", in: host.view.window), "The row has no swipe action")
        XCTAssertTrue(AccessibilityTree.run(swipe))
        try await eventually("the site is allowed again") { passwords.neverSave.isEmpty }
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
            try await eventually("\(hint) is there") { find(UISearchTextField.self, in: window) != nil }
            // The bar takes its size and fades in one of the next layouts.
            try await Task.sleep(for: .milliseconds(800))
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
        _ = try await element("undoRemoval", in: host)
        try await Task.sleep(for: .seconds(4))
        session.removeBookmark(order[1])
        // Past the end of the first six seconds, and well inside the second.
        try await Task.sleep(for: .seconds(3))
        XCTAssertNotNil(AccessibilityTree.first("undoRemoval", in: host.view.window), "A second removal starts the time again")
        try await press("undoRemoval", in: host)
        try await eventually("the second one is back") { session.bookmarks.map(\.id) == [order[1], order[2]] }
        try await eventually("the banner goes with it") { AccessibilityTree.first("undoRemoval", in: host.view.window) == nil }

        session.removeBookmark(order[2])
        _ = try await element("undoRemoval", in: host)
        try await eventually("the banner leaves by itself", timeout: 12) { AccessibilityTree.first("undoRemoval", in: host.view.window) == nil }
        XCTAssertNil(session.bookmarkUndoOffer)
        XCTAssertEqual(session.bookmarks.map(\.id), [order[1]])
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
        let controller = MobileController(forceEphemeral: true)
        defer { controller.shutdown() }
        let view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        view.startDownload(using: URLRequest(url: URL(string: "http://127.0.0.1:8768/large-download")!)) { controller.begin($0) }
        try await waitForFixtureCondition("the download says it started", timeout: 20) { controller.notice != nil }
        let notice = try XCTUnwrap(controller.notice)
        XCTAssertEqual(notice.message, "Downloading quality-download.bin…")
        XCTAssertEqual(controller.activeDownloads, 1)
        controller.notice = nil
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
        let controller = MobileController(forceEphemeral: true)
        defer { controller.shutdown() }
        let view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration()), downloads = controller.downloads
        func start() { view.startDownload(using: URLRequest(url: URL(string: "http://127.0.0.1:8768/large-download")!)) { controller.begin($0) } }
        start()
        try await waitForFixtureCondition("the first download is finished", timeout: 30) { controller.finishedDownloads == 1 }
        let seen = try XCTUnwrap(downloads.entries.first?.id)
        start()
        try await waitForFixtureCondition("the second download runs", timeout: 20) { controller.activeDownloads == 1 }
        let host = try show(NavigationStack { MobileDownloadsView(downloads: downloads) })
        try await press("clearFinishedDownloads", in: host)
        let ask = try await question(over: host)
        XCTAssertEqual(controller.activeDownloads, 1, "The second one must still be running when the question opens")
        try await waitForFixtureCondition("the second download is finished", timeout: 30) { controller.finishedDownloads == 2 }
        let late = try XCTUnwrap(downloads.entries.first { $0.id != seen }), file = try XCTUnwrap(late.url)
        try AccessibilityTree.choose("Clear Finished", in: ask)
        try await eventually("the first one goes") { !downloads.entries.contains { $0.id == seen } }
        XCTAssertEqual(downloads.entries.map(\.id), [late.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "Its file was never asked about")
    }

    /// The name of a file says what a private page was about.
    func testAPrivateDownloadIsNamedOnlyOverItsOwnPage() async throws {
        let profiles = MobileProfiles(forceEphemeral: true)
        defer { profiles.current.shutdown(); profiles.continuity.shutdown() }
        let controller = profiles.current, session = controller.session
        let regular = session.addTab(select: true, load: false)
        let tab = session.addTab(isPrivate: true, select: true, load: false)
        tab.webView.startDownload(using: URLRequest(url: URL(string: "http://127.0.0.1:8768/large-download")!)) { controller.begin($0) }
        try await waitForFixtureCondition("the download says it started", timeout: 20) { controller.notice != nil }
        let notice = try XCTUnwrap(controller.notice), named = "Downloading quality-download.bin…", unnamed = "Downloading a file…"

        let library = try show(NavigationStack { MobileSavedPages(controller: controller, history: true) })
        controller.notice = notice
        _ = try await element(unnamed, in: library)
        XCTAssertNil(AccessibilityTree.first(named, in: library.view.window), "The Library must not name it")
        unmount?(); unmount = nil

        let browser = try show(MobileBrowserView(controller: controller, profiles: profiles)
            .browserAppearance(controller.appearance, followsPage: true).environment(\.scenePhase, .active))
        controller.notice = notice
        _ = try await element(named, in: browser)
        session.selectTab(regular.id)
        controller.notice = notice
        _ = try await element(unnamed, in: browser)
        XCTAssertNil(AccessibilityTree.first(named, in: browser.view.window), "A regular page must not name it")
        session.selectTab(tab.id)
        controller.sheet = .tabs
        controller.notice = notice
        _ = try await element(unnamed, in: browser)

        controller.notice = notice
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
        try await eventually("the cover leaves", timeout: 3) { shown.isHidden }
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
            try await eventually("the images are listed") { controller.sheet == .images }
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
    }
}

@MainActor private final class Counter { var value = 0 }

private struct ForgetFixture: View {
    @State var site: BrowserSite?
    let session: BrowserSession
    var body: some View { Color.clear.forgetSiteAlert($site, session: session) { _ in } }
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

    static func popToRoot(of host: UIViewController) {
        func find(_ controller: UIViewController) -> UINavigationController? {
            (controller as? UINavigationController) ?? controller.children.lazy.compactMap(find).first
        }
        find(host)?.popToRootViewController(animated: false)
    }

    /// An action VoiceOver offers on something, such as a swipe on a row.
    static func action(_ name: String, in window: UIWindow?) -> UIAccessibilityCustomAction? {
        guard let window else { return nil }
        var seen: Set<ObjectIdentifier> = [], found: UIAccessibilityCustomAction?
        _ = search(window, &seen) { item in
            found = item.accessibilityCustomActions?.first { $0.name == name }
            return found != nil
        }
        return found
    }
    static func run(_ action: UIAccessibilityCustomAction) -> Bool {
        if let handler = action.actionHandler { return handler(action) }
        guard let target = action.target as? NSObject, target.responds(to: action.selector) else { return false }
        _ = target.perform(action.selector, with: action)
        return true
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

    /// UIKit's own buttons, in a navigation bar, take a press as an action.
    static func press(_ item: NSObject) -> Bool {
        if item.accessibilityActivate() { return true }
        guard let control = item as? UIControl, control.isEnabled else { return false }
        control.sendActions(for: .primaryActionTriggered)
        return true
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
