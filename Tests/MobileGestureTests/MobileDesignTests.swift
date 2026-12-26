import BrowserCore
import BrowserEngine
import SwiftUI
import WebKit
import XCTest
@testable import OrivMobile

/// The shared rows, questions, Undo and notices on iPhone. Buttons are found and pressed the way
/// VoiceOver does it, so a button that can't be reached fails here too.
@MainActor final class MobileDesignTests: XCTestCase {
    private var unmount: (() -> Void)?

    override func setUp() async throws { AccessibilityTree.enable() }
    override func tearDown() async throws { unmount?(); unmount = nil }

    /// Shows a view on its own and returns what holds it.
    private func show<V: View>(_ view: V) throws -> UIViewController {
        let host = UIHostingController(rootView: view)
        unmount = try mountFixtureController(host)
        return host
    }
    private func element(_ identifier: String, in host: UIViewController,
                         file: StaticString = #filePath, line: UInt = #line) async throws -> NSObject {
        var found: NSObject?
        try await eventually("the element \(identifier)", file: file, line: line) {
            found = AccessibilityTree.first(identifier, in: host.view.window)
            return found != nil
        }
        return try XCTUnwrap(found, file: file, line: line)
    }
    private func press(_ identifier: String, in host: UIViewController,
                       file: StaticString = #filePath, line: UInt = #line) async throws {
        let button = try await element(identifier, in: host, file: file, line: line)
        XCTAssertTrue(button.accessibilityActivate(), "\(identifier) didn't answer a press", file: file, line: line)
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

    func testClearingHistoryAsksFirstAndSaysWhatGoes() async throws {
        let controller = MobileController(forceEphemeral: true)
        defer { controller.shutdown() }
        try await seedHistory(controller)
        let host = try show(NavigationStack { MobileSavedPages(controller: controller, history: true) })
        try await press("clearHistory", in: host)
        let ask = try await question(over: host)
        XCTAssertEqual(ask.title, "Clear all browsing history?")
        for word in ["Recently Closed", "Earlier tabs", "Sync"] { XCTAssertTrue(ask.message?.contains(word) == true, "It must name \(word)") }
        XCTAssertGreaterThan(controller.session.historyCount, 0)
    }

    private func seedHistory(_ controller: MobileController) async throws {
        let tab = controller.session.addTab(url: URL(string: "http://127.0.0.1:8768/two")!)
        try await waitForFixtureCondition("the page is in History", timeout: 20) { controller.session.historyCount > 0 }
        XCTAssertFalse(tab.isPrivate)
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

    func testAFailureNamesWhatDidNotWork() {
        let controller = MobileController(forceEphemeral: true)
        defer { controller.shutdown() }
        controller.perform("open this address") { throw URLError(.badURL) }
        XCTAssertEqual(controller.failure?.title, "Couldn’t open this address")
        XCTAssertFalse(controller.failure?.message.isEmpty ?? true)
    }

    // MARK: Page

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

/// Walks what VoiceOver would, in this process only.
@MainActor private enum AccessibilityTree {
    /// SwiftUI builds its accessibility elements only while something is there to read them.
    static func enable() {
        guard let library = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW),
              let symbol = dlsym(library, "_AXSSetAutomationEnabled") else { return }
        unsafeBitCast(symbol, to: (@convention(c) (Bool) -> Void).self)(true)
    }

    static func first(_ identifier: String, in window: UIWindow?) -> NSObject? {
        guard let window else { return nil }
        var seen: Set<ObjectIdentifier> = []
        return search(window, identifier, &seen)
    }

    private static func search(_ item: NSObject, _ identifier: String, _ seen: inout Set<ObjectIdentifier>) -> NSObject? {
        guard seen.insert(ObjectIdentifier(item)).inserted else { return nil }
        if (item as? UIAccessibilityIdentification)?.accessibilityIdentifier == identifier || (item as? UIAccessibilityElement)?.accessibilityIdentifier == identifier {
            return item
        }
        var children: [NSObject] = (item.accessibilityElements ?? []).compactMap { $0 as? NSObject }
        let count = item.accessibilityElementCount()
        if children.isEmpty, count > 0, count != NSNotFound {
            children = (0..<count).compactMap { item.accessibilityElement(at: $0) as? NSObject }
        }
        if let view = item as? UIView { children += view.subviews }
        for child in children { if let found = search(child, identifier, &seen) { return found } }
        return nil
    }

    static func presented(over host: UIViewController) -> [UIViewController] {
        var list: [UIViewController] = [], next = host.presentedViewController
        while let controller = next { list.append(controller); next = controller.presentedViewController }
        return list
    }
}
