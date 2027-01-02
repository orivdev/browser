import AppKit
import BrowserCore
@testable import BrowserEngine
import WebKit
import XCTest
import SwiftUI
@testable import PersonalBrowser

@MainActor final class ProfileIntegrationTests: BackgroundUITestCase {
    func testSwitchingSeparatesBookmarksHistoryPrivateStoresAndOpenForms() async throws {
        let profiles = BrowserProfiles(testing: true)
        defer { profiles.shutdown() }
        let personal = profiles.controller
        let saved = Bookmark(title: "Personal only", url: URL(string: "https://personal.test")!)
        personal.session.importBookmarks([saved])
        let regular = try XCTUnwrap(personal.session.selectedTab)
        regular.webView.loadHTMLString("<html><body><input id='draft' value='kept'><p>Personal document</p></body></html>", baseURL: URL(string: "https://profile.test"))
        for _ in 0..<200 { if !regular.webView.isLoading { break }; try await Task.sleep(for: .milliseconds(10)) }
        let privateTab = personal.session.addTab(isPrivate: true)
        let privateStore = privateTab.webView.configuration.websiteDataStore
        let work = try profiles.create(name: "Work", color: .ocean, symbol: .work)
        try profiles.select(work.id)
        let workController = profiles.controller
        XCTAssertFalse(personal.session.isProfileActive)
        XCTAssertTrue(workController.session.isProfileActive)
        XCTAssertTrue(workController.session.bookmarks.isEmpty)
        XCTAssertTrue(workController.session.history.isEmpty)
        let workPrivate = workController.session.addTab(isPrivate: true)
        XCTAssertFalse(privateStore === workPrivate.webView.configuration.websiteDataStore)
        try profiles.select(BrowserProfile.personalID)
        XCTAssertTrue(profiles.controller === personal)
        XCTAssertEqual(personal.session.bookmarks, [saved])
        let retainedDraft = try await regular.webView.evaluateJavaScript("document.querySelector('#draft').value") as? String
        XCTAssertEqual(retainedDraft, "kept")
        XCTAssertTrue(regular.isProfileActive)
        XCTAssertFalse(workPrivate.isProfileActive)
    }
    func testPageSourceAndCacheResultsStayOffAProfileOrPageThatMovedOn() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let session = controller.session
        let tab = try XCTUnwrap(session.selectedTab)
        func open(_ body: String) async throws {
            let title = UUID().uuidString
            tab.webView.loadHTMLString("<title>\(title)</title>\(body)", baseURL: URL(string: "https://source.example.test/"))
            try await eventually("page loads", timeout: 15) { tab.title == title && !tab.isLoading }
        }

        // The error path: an empty tab has no source.
        let failing = try XCTUnwrap(controller.showPageSource())
        session.setProfileActive(false)
        await failing.value
        XCTAssertNil(controller.browserError, "A hidden profile must not hold an error for later")
        session.setProfileActive(true)
        await controller.showPageSource()?.value
        XCTAssertNotNil(controller.browserError, "The page still in front is told")
        controller.browserError = nil

        try await open("<p>One")
        let late = try XCTUnwrap(controller.showPageSource())
        session.setProfileActive(false)
        await late.value
        XCTAssertNil(controller.pageSource); XCTAssertNil(controller.browserError)
        XCTAssertFalse(controller.isPreparingSource)
        session.setProfileActive(true)

        // Leaving the page while its source is read.
        let leaving = try XCTUnwrap(controller.showPageSource())
        tab.navigate(to: try XCTUnwrap(URL(string: "http://127.0.0.1:9/unreachable")))
        await leaving.value
        XCTAssertNil(controller.pageSource); XCTAssertNil(controller.browserError)
        try await open("<p>Two")
        await controller.showPageSource()?.value
        XCTAssertEqual(controller.pageSource?.markup.contains("<p>Two"), true)

        let emptied = controller.emptyCaches()
        session.setProfileActive(false)
        await emptied.value
        XCTAssertNil(controller.browserNotice)
        session.setProfileActive(true)
        await controller.emptyCaches().value
        XCTAssertNotNil(controller.browserNotice)
    }

    // MARK: Unsaved profile edits

    private func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    private func nameField(in window: NSWindow) -> NSTextField? {
        window.contentView.flatMap { views($0).compactMap { $0 as? NSTextField }.first(where: \.isEditable) }
    }
    private func type(_ name: String, in window: NSWindow) throws {
        let field = try XCTUnwrap(nameField(in: window))
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.insertText(name, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
    }
    private func press(_ marker: String, in window: NSWindow) throws {
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        let target = try XCTUnwrap(views(content).first { $0.identifier?.rawValue == marker }, marker)
        let point = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApp.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)))
        }
    }
    private func answerDiscard(_ title: String, in window: NSWindow) async throws {
        func button() -> NSButton? {
            window.attachedSheet?.contentView.flatMap { views($0).compactMap { $0 as? NSButton }.first { $0.title == title } }
        }
        try await eventually("the question offers \(title)") { button() != nil }
        XCTAssertTrue(views(try XCTUnwrap(window.attachedSheet?.contentView)).contains { ($0 as? NSTextField)?.stringValue == "Discard your changes?" })
        try XCTUnwrap(button()).performClick(nil)
        try await eventually("the question goes") { window.attachedSheet == nil }
    }

    func testUnsavedProfileEditsAskBeforeTheyAreDiscarded() async throws {
        let profiles = BrowserProfiles(testing: true); defer { profiles.shutdown() }
        let work = try profiles.create(name: "Work", color: .ocean, symbol: .work)
        let window = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 900, height: 760),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; defer { window.close() }
        window.contentViewController = NSHostingController(rootView: ProfilesSheet(profiles: profiles).browserAppearance(.light))
        BackgroundUIMode.show(window, key: true)
        try await eventually("the editor opens") { self.nameField(in: window)?.stringValue == "Personal" }

        // Nothing typed: choosing another profile doesn't ask.
        try press("profileRow-\(work.id)", in: window)
        try await eventually("Work is shown") { self.nameField(in: window)?.stringValue == "Work" }
        XCTAssertNil(window.attachedSheet)

        try type("Studio", in: window)
        try press("profileRow-\(BrowserProfile.personalID)", in: window)
        try await answerDiscard("Keep Editing", in: window)
        XCTAssertEqual(nameField(in: window)?.stringValue, "Studio")
        try press("addProfileButton", in: window)
        try await answerDiscard("Keep Editing", in: window)
        XCTAssertEqual(nameField(in: window)?.stringValue, "Studio")
        try press("profileRow-\(BrowserProfile.personalID)", in: window)
        try await answerDiscard("Discard", in: window)
        try await eventually("Personal is shown") { self.nameField(in: window)?.stringValue == "Personal" }
        XCTAssertEqual(profiles.available.map(\.name), ["Personal", "Work"])

        // An untouched new profile has nothing to lose; a typed name has.
        try press("addProfileButton", in: window)
        try await eventually("a new profile") { self.nameField(in: window)?.stringValue == "" }
        try press("profileRow-\(work.id)", in: window)
        try await eventually("Work is shown again") { self.nameField(in: window)?.stringValue == "Work" }
        XCTAssertNil(window.attachedSheet)
        try press("addProfileButton", in: window)
        try await eventually("another new profile") { self.nameField(in: window)?.stringValue == "" }
        try type("Travel", in: window)
        try press("profilesDoneButton", in: window)
        try await answerDiscard("Keep Editing", in: window)
        XCTAssertEqual(nameField(in: window)?.stringValue, "Travel")
    }

    func testABookmarkImportEndsWithItsProfile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let profiles = BrowserProfiles(rootDirectory: root, testing: true)
        defer { profiles.shutdown() }
        let work = try profiles.create(name: "Work", color: .fern, symbol: .work)
        try profiles.select(work.id)
        let file = root.appendingPathComponent("bookmarks.html")
        try Data("<DL><p><DT><A HREF=\"https://example.com/a\">A</A></DL>".utf8).write(to: file)
        let controller = profiles.controller
        await controller.importBookmarks(from: file) { _ in
            do { try profiles.select(BrowserProfile.personalID); try profiles.archive(work.id) }
            catch { XCTFail("It can't be archived: \(error)") }
            return true
        }
        XCTAssertNil(controller.browserNotice, "It said the bookmarks were added")
        XCTAssertNotNil(controller.browserError)
        XCTAssertEqual(controller.session.bookmarks, [])
        // Left before the file was read: nothing to answer.
        await controller.importBookmarks(from: file) { _ in XCTFail("It asked about a profile that's gone"); return true }

        await profiles.controller.importBookmarks(from: file) { _ in true }
        XCTAssertEqual(profiles.controller.session.bookmarks.map(\.title), ["A"])
        XCTAssertNotNil(profiles.controller.browserNotice)
    }

    private func bookmarkFile(in root: URL, _ names: String...) throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("bookmarks.html")
        try Data(("<DL><p>" + names.map { "<DT><A HREF=\"https://example.com/\($0)\">\($0)</A>" }.joined() + "</DL>").utf8).write(to: file)
        return file
    }

    /// A private window forgets everything when it closes, so it can't claim to have imported anything.
    func testAPrivateWindowNeverSaysItImportedBookmarks() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = try bookmarkFile(in: root, "a", "b")
        let profiles = BrowserProfiles(rootDirectory: root, testing: true)
        defer { profiles.shutdown() }
        let id = profiles.createPrivateWindow()
        let window = try XCTUnwrap(profiles.privateWindows[id])
        await window.importBookmarks(from: file) { _ in true }
        XCTAssertNil(window.browserNotice)
        XCTAssertNotNil(window.browserError)
        XCTAssertEqual(window.session.bookmarks, [])

        // So the menu imports into the profile behind it, and the question says which one.
        let importer = BrowserCommands.bookmarkImporter(front: window, regular: profiles.controller)
        XCTAssertTrue(importer === profiles.controller)
        let work = BrowserController(testing: true); defer { work.shutdown() }
        XCTAssertTrue(BrowserCommands.bookmarkImporter(front: work, regular: profiles.controller) === work)
        var question = ""
        await importer.importBookmarks(from: file) { question = $0.messageText; return true }
        XCTAssertEqual(question, "Import 2 bookmark links into Personal?")
        XCTAssertEqual(importer.session.bookmarks.map(\.title), ["a", "b"])
        XCTAssertEqual(importer.browserNotice?.contains("into Personal"), true)
        // It's on disk by the time Oriv says so.
        let saved = try SessionFileStore(fileURL: root.appendingPathComponent("session.json")).load().snapshot
        XCTAssertEqual(saved?.bookmarks.map(\.title), ["a", "b"])
    }

    func testOneUndoTakesBackAWholeBookmarkImport() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = try bookmarkFile(in: root, "a", "b", "mine")
        let profiles = BrowserProfiles(rootDirectory: root, testing: true)
        defer { profiles.shutdown() }
        let controller = profiles.controller, session = controller.session
        let mine = Bookmark(title: "Mine", url: URL(string: "https://example.com/mine")!)
        session.importBookmarks([mine])
        XCTAssertFalse(session.canUndoBookmarkImport)
        await controller.importBookmarks(from: file) { _ in true }
        XCTAssertEqual(session.bookmarks.count, 3)
        XCTAssertTrue(session.canUndoBookmarkImport); XCTAssertTrue(controller.noticeOffersImportUndo)
        let later = Bookmark(title: "Later", url: URL(string: "https://example.com/later")!)
        session.importBookmarks([later])
        controller.undoBookmarkImport()
        XCTAssertEqual(session.bookmarks, [mine, later], "Only what was imported goes")
        XCTAssertFalse(session.canUndoBookmarkImport); XCTAssertNil(controller.browserNotice)
        session.flushPersistence()
        XCTAssertEqual(try SessionFileStore(fileURL: root.appendingPathComponent("session.json")).load().snapshot?.bookmarks.count, 2)

        // Nothing new needs no Undo, and another notice never gets the import's.
        await controller.importBookmarks(from: file) { _ in true }
        controller.browserNotice = "Something else"
        XCTAssertFalse(controller.noticeOffersImportUndo)
        XCTAssertTrue(session.canUndoBookmarkImport, "The Edit menu still has it")
        session.removeBookmark(mine.id)
        XCTAssertFalse(session.canUndoBookmarkImport, "A later removal takes its place")
        XCTAssertTrue(session.canUndoBookmarkRemoval)
        await controller.importBookmarks(from: try bookmarkFile(in: root, "a")) { _ in true }
        XCTAssertFalse(controller.noticeOffersImportUndo)
        XCTAssertTrue(session.canUndoBookmarkRemoval, "Importing nothing new leaves it alone")
    }

    func testBookmarksThatCannotBeSavedAreNotReportedAsImported() async throws {
        for isPaused in [false, true] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let file = try bookmarkFile(in: root, "a", "b"), saved = root.appendingPathComponent("session.json")
            if isPaused { try Data("damaged".utf8).write(to: saved) }
            let profiles = BrowserProfiles(rootDirectory: root, testing: true)
            defer { profiles.shutdown() }
            let controller = profiles.controller, session = controller.session
            XCTAssertEqual(session.canPersist, !isPaused)
            if !isPaused {
                session.importBookmarks([Bookmark(title: "Mine", url: URL(string: "https://example.com/mine")!)])
                session.flushPersistence()
                try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: saved.path)
            }
            defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: saved.path) }
            await controller.importBookmarks(from: file) { _ in true }
            XCTAssertNil(controller.browserNotice, "paused: \(isPaused)")
            XCTAssertNotNil(controller.browserError, "paused: \(isPaused)")
            XCTAssertEqual(session.bookmarks.map(\.title), isPaused ? [] : ["Mine"], "What was there stays, and nothing else")
        }
    }

    func testProfilePersistenceMigrationAndRecoverableArchive() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let legacyTab = TabRecord(title: "Legacy", url: URL(string: "https://legacy.test"))
        try SessionFileStore(fileURL: root.appendingPathComponent("session.json")).save(BrowserSnapshot(tabs: [legacyTab], selectedTabID: legacyTab.id))
        let profiles = BrowserProfiles(rootDirectory: root, testing: true)
        XCTAssertEqual(profiles.controller.session.selectedTab?.id, legacyTab.id)
        let work = try profiles.create(name: "Work", color: .fern, symbol: .work)
        try profiles.select(work.id)
        let item = Bookmark(title: "Work saved link", url: URL(string: "https://work.test/saved")!)
        profiles.controller.session.importBookmarks([item])
        profiles.controller.session.addTab(url: URL(string: "https://work.test"), load: false)
        profiles.saveAll(); profiles.shutdown()
        let reopened = BrowserProfiles(rootDirectory: root, testing: true)
        defer { reopened.shutdown() }
        XCTAssertEqual(reopened.active.id, work.id)
        XCTAssertEqual(reopened.controller.session.bookmarks.first?.id, item.id)
        XCTAssertEqual(reopened.controller.session.selectedTab?.url?.host, "work.test")
        try reopened.select(BrowserProfile.personalID)
        try reopened.archive(work.id)
        XCTAssertThrowsError(try reopened.select(work.id))
        try reopened.restore(work.id); try reopened.select(work.id)
        XCTAssertEqual(reopened.controller.session.bookmarks.first?.id, item.id)
        XCTAssertEqual(reopened.controller.session.selectedTab?.url?.host, "work.test")
        XCTAssertThrowsError(try reopened.archive(BrowserProfile.personalID))
        XCTAssertThrowsError(try reopened.create(name: " work ", color: .ocean, symbol: .work))
    }
    func testProfileIconsPersistAndKeepAnOriginalSymbol() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let profiles = BrowserProfiles(rootDirectory: root, testing: true)
        let fox = try XCTUnwrap(ProfileIcon.emoji("🦊")), house = try XCTUnwrap(ProfileIcon(rawValue: "house"))
        let travel = try profiles.create(name: "Travel", color: .amber, icon: fox)
        XCTAssertEqual(travel.symbol, .person, "Older versions see an original symbol")
        let work = try profiles.create(name: "Work", color: .ocean, symbol: .work)
        try profiles.update(work.id, name: "Work", color: .ocean, icon: house)
        profiles.saveAll(); profiles.shutdown()
        let reopened = BrowserProfiles(rootDirectory: root, testing: true)
        defer { reopened.shutdown() }
        XCTAssertEqual(reopened.available.first { $0.id == travel.id }?.displayIcon, fox)
        let reopenedWork = try XCTUnwrap(reopened.available.first { $0.id == work.id })
        XCTAssertEqual(reopenedWork.displayIcon, house)
        XCTAssertEqual(reopenedWork.symbol, .work)
        XCTAssertEqual(ProfileIcon.emojiImage("🦊", pointSize: 14).size.width, ProfileIcon.emojiImage("🦊", pointSize: 14).size.height)
    }
    func testSelectionSaveOrdersOutgoingSessionAndProfileMetadata() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let profiles = BrowserProfiles(rootDirectory: root, testing: true)
        defer { profiles.shutdown() }
        let work = try profiles.create(name: "Work", color: .fern, symbol: .work)
        let personal = profiles.controller
        let tab = personal.session.addTab(url: URL(string: "https://retained.test"), load: false)
        try profiles.select(work.id, deferSelectionSave: true)
        let store = ProfileRegistryStore(fileURL: root.appendingPathComponent("profiles.json"))
        try await eventually("deferred active ID reaches disk") {
            (try? store.load().registry.activeID) == work.id
        }
        let savedSession = try XCTUnwrap(SessionFileStore(fileURL: root.appendingPathComponent("session.json")).load().snapshot)
        XCTAssertTrue(savedSession.tabs.contains { $0.id == tab.id })

        try profiles.select(BrowserProfile.personalID, deferSelectionSave: true)
        try profiles.update(work.id, name: "Renamed", color: .ocean, symbol: .work)
        try await Task.sleep(for: .milliseconds(600))
        let latest = try store.load().registry
        XCTAssertEqual(latest.activeID, BrowserProfile.personalID)
        XCTAssertEqual(latest.profiles.first { $0.id == work.id }?.name, "Renamed")
    }

    func testWebsiteCookiesAndDataClearingStayInTheirNamedPersistentStore() async throws {
        let a = UUID(), b = UUID()
        let cookie = try XCTUnwrap(HTTPCookie(properties: [
            .domain: "profiles.example.test", .path: "/", .name: "login", .value: "synthetic-A",
            .expires: Date.now.addingTimeInterval(3600)
        ]))
        do {
            let first = WKWebsiteDataStore(forIdentifier: a), second = WKWebsiteDataStore(forIdentifier: b)
            XCTAssertEqual(first.identifier, a); XCTAssertEqual(second.identifier, b)
            XCTAssertTrue(first.isPersistent && second.isPersistent)
            await first.httpCookieStore.setCookie(cookie)
            let isolated = await second.httpCookieStore.allCookies()
            XCTAssertTrue(isolated.isEmpty)
            let reopened = WKWebsiteDataStore(forIdentifier: a)
            let retained = await reopened.httpCookieStore.allCookies()
            XCTAssertEqual(retained.first?.value, "synthetic-A")
            await second.httpCookieStore.setCookie(cookie)
            let beforeClearing = await second.httpCookieStore.allCookies()
            XCTAssertEqual(beforeClearing.count, 1)
            await WebsiteDataManager(store: second).clear(since: .distantPast, cacheOnly: false)
            let cleared = await second.httpCookieStore.allCookies()
            XCTAssertTrue(cleared.isEmpty)
            let untouched = await first.httpCookieStore.allCookies()
            XCTAssertEqual(untouched.map(\.value), ["synthetic-A"])
        }
        // No WebViews use these stores, and the test's store references have
        // gone out of scope before removing the named directories.
        for id in [a, b] {
            do { try await SessionFactory.removeNamedWebsiteDataStore(id) }
            catch { XCTFail("Could not remove test website data store \(id): \(error)") }
        }
        let remaining = await WKWebsiteDataStore.allDataStoreIdentifiers
        XCTAssertFalse(remaining.contains(a) || remaining.contains(b))
    }
    func testPreferencesAndPermissionsDoNotInheritAnotherProfile() throws {
        let bundle = "OrivProfileTest-\(UUID())"
        let a = BrowserProfile(name: "A"), b = BrowserProfile(name: "B")
        let an = try XCTUnwrap(a.defaultsName(bundleID: bundle)), bn = try XCTUnwrap(b.defaultsName(bundleID: bundle))
        let ad = try XCTUnwrap(UserDefaults(suiteName: an)), bd = try XCTUnwrap(UserDefaults(suiteName: bn))
        defer { ad.removePersistentDomain(forName: an); bd.removePersistentDomain(forName: bn) }
        let first = BrowserSettings(defaults: ad), second = BrowserSettings(defaults: bd)
        first.searchEngine = .google; first.defaultZoom = 1.5
        var rule = SiteRule(); rule.camera = .block
        first.setRule(rule, for: URL(string: "https://profile.test")!, isPrivate: false)
        XCTAssertEqual(second.searchEngine, .duckDuckGo); XCTAssertEqual(second.defaultZoom, 1)
        XCTAssertTrue(second.rules.isEmpty)
        XCTAssertEqual(BrowserSettings(defaults: ad).searchEngine, .google)
        XCTAssertEqual(BrowserSettings(defaults: ad).defaultZoom, 1.5)
    }

    func testDeleteProfileRemovesLocalDataAndKeepsPersonal() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let profiles = BrowserProfiles(rootDirectory: root, testing: true)
        defer { profiles.shutdown() }
        let work = try profiles.create(name: "Work", color: .ocean, symbol: .work)
        try profiles.select(work.id)
        let tab = try XCTUnwrap(profiles.controller.session.selectedTab)
        _ = tab.webView
        profiles.controller.session.importBookmarks([Bookmark(title: "Work", url: URL(string: "https://work.example")!)])
        try profiles.select(BrowserProfile.personalID)
        let directory = work.directory(in: root)
        let icons = directory.appendingPathComponent("Favicons")
        try FileManager.default.createDirectory(at: icons, withIntermediateDirectories: true)
        try Data("synthetic".utf8).write(to: icons.appendingPathComponent("cached-icon"))
        try await profiles.delete(work)
        XCTAssertFalse(tab.isInstantiated)
        XCTAssertNil(profiles.loadedController(work.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertTrue(profiles.continuity.state.isProfileDeleted(work.id))
        let registry = try ProfileRegistryStore(fileURL: root.appendingPathComponent("profiles.json")).load().registry
        XCTAssertEqual(registry.profiles.map(\.id), [BrowserProfile.personalID])
        do { try await profiles.delete(.personal); XCTFail("Deleted Personal") }
        catch ProfileError.protectedProfile {}
    }

    func testDeleteRemovesNamedWebKitStoreAndDefaults() async throws {
        let profile = BrowserProfile(name: "Disposable")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let bundleID = "local.oriv.profile-test"
        let suite = try XCTUnwrap(profile.defaultsName(bundleID: bundleID))
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let cookie = try XCTUnwrap(HTTPCookie(properties: [.domain: "profiles.example.test", .path: "/", .name: "login", .value: "synthetic"]))
        do {
            let store = WKWebsiteDataStore(forIdentifier: profile.id)
            await store.httpCookieStore.setCookie(cookie)
        }
        defaults.set("fixture", forKey: "example")
        try await SessionFactory.removeProfileData(profile, rootOverride: root, bundleID: bundleID, testing: false)
        try await SessionFactory.removeProfileData(profile, rootOverride: root, bundleID: bundleID, testing: false)
        let identifiers = await WKWebsiteDataStore.allDataStoreIdentifiers
        XCTAssertFalse(identifiers.contains(profile.id))
        XCTAssertNil(defaults.object(forKey: "example"))
    }

    func testPrivateContextsCopyPreferencesWithoutSiteState() throws {
        let profiles = BrowserProfiles(testing: true)
        defer { profiles.shutdown() }
        let source = profiles.controller.session
        let url = URL(string: "https://fixture.example")!
        source.adBlocker.setMode(.strict)
        source.adBlocker.setException(true, for: url, isPrivate: false)
        source.settings.searchEngine = .brave
        source.settings.privacy.setEnabled(true, .cookieBanners)
        source.importBookmarks([Bookmark(title: "Fixture", url: url)])
        profiles.controller.appearance = .light
        let id = profiles.createPrivateWindow()
        let context = try XCTUnwrap(profiles.privateWindows[id])
        profiles.handleIncomingURL(url)
        let link = try XCTUnwrap(source.selectedTab)
        XCTAssertTrue(link.isPrivate)
        XCTAssertFalse(source.adBlocker.isException(url, isPrivate: link.isPrivate))
        XCTAssertFalse(link.webView.configuration.websiteDataStore.isPersistent)
        source.settings.searchEngine = .google
        XCTAssertEqual(context.session.settings.searchEngine, .brave)
        XCTAssertEqual(context.session.adBlocker.mode, .strict)
        XCTAssertTrue(context.session.adBlocker.cookieBannersEnabled)
        XCTAssertTrue(context.session.adBlocker.regularExceptions.isEmpty)
        XCTAssertTrue(context.session.bookmarks.isEmpty)
        XCTAssertTrue(context.session.history.isEmpty)
        XCTAssertFalse(context.session.selectedTab!.webView.configuration.websiteDataStore.isPersistent)
        XCTAssertEqual(context.appearance, .light)
    }

    func testBasicAuthenticationChallengesAgainInAnotherProfile() async throws {
        let profiles = BrowserProfiles(testing: true)
        defer { profiles.shutdown() }
        let work = try profiles.create(name: "Work", color: .ocean, symbol: .work)
        let url = URL(string: "http://127.0.0.1:8768/basic-auth")!
        for profile in [BrowserProfile.personal, work] {
            try profiles.select(profile.id)
            let tab = try XCTUnwrap(profiles.controller.session.selectedTab)
            _ = tab.webView
            var challenges = 0
            tab.onAuthentication = { challenge, completion in
                XCTAssertEqual(challenge.protectionSpace.authenticationMethod, NSURLAuthenticationMethodHTTPBasic)
                challenges += 1
                completion(.useCredential, URLCredential(user: "test", password: "pass", persistence: .forSession))
            }
            tab.navigate(to: url)
            try await waitForFixtureCondition("authenticated fixture", timeout: 20) { tab.title == "Authenticated fixture" && !tab.isLoading }
            XCTAssertEqual(challenges, 1)
        }
    }

    func testSwitchSuspendsMediaUntilReturningToProfile() async throws {
        let profiles = BrowserProfiles(testing: true)
        defer { profiles.shutdown() }
        let work = try profiles.create(name: "Work", color: .ocean, symbol: .work)
        let config = WKWebViewConfiguration()
        config.mediaTypesRequiringUserActionForPlayback = []
        let tab = profiles.controller.session.addTab(configuration: config, load: false)
        let view = tab.webView
        let window = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
                                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        BackgroundUIMode.show(window, key: false)
        defer { window.contentView = nil; window.close() }
        tab.navigate(to: URL(string: "http://127.0.0.1:8768/one")!)
        try await waitForFixtureCondition("profile media fixture page", timeout: 20) { tab.title == "Browser foundation" && !tab.isLoading }
        _ = try await view.evaluateJavaScript("""
            window.fixtureAudio = new Audio('/media-files/tone.wav');
            fixtureAudio.loop = true;
            fixtureAudio.volume = 0;
            document.body.append(fixtureAudio);
            fixtureAudio.play().catch(error => window.fixtureMediaError = String(error));
            true;
            """)
        func playback() async -> WKMediaPlaybackState {
            await withCheckedContinuation { reply in view.requestMediaPlaybackState { reply.resume(returning: $0) } }
        }
        try await waitForFixtureCondition("media playing in Personal", timeout: 15) { await playback() == .playing }
        try profiles.select(work.id)
        try await waitForFixtureCondition("media suspended in inactive Personal", timeout: 15) { await playback() == .suspended }
        try profiles.select(BrowserProfile.personalID)
        try await waitForFixtureCondition("media resumes on returning to Personal", timeout: 15) { await playback() == .playing }
    }

    func testInactiveProfileKeepsItsPageLiveUntilMemoryPressure() async throws {
        let profiles = BrowserProfiles(testing: true)
        defer { profiles.shutdown() }
        let personal = profiles.controller
        let tab = try XCTUnwrap(personal.session.selectedTab)
        let view = tab.webView
        view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        tab.navigate(to: URL(string: "http://127.0.0.1:8768/one")!)
        try await waitForFixtureCondition("discardable profile fixture", timeout: 20) { tab.title == "Browser foundation" && !tab.isLoading }
        let work = try profiles.create(name: "Work", color: .ocean, symbol: .work)
        try profiles.select(work.id)
        var now = 1000.0
        tab.recoveryClock = { now }
        tab.lastSelectedTime = now - 3600
        let idle = await personal.session.reclaimBackgroundTabs()
        XCTAssertEqual(idle, 0, "Returning to the profile after an hour finds the page as it was left")
        XCTAssertTrue(tab.isInstantiated)
        now += 2
        let after = await personal.session.reclaimBackgroundTabs(underMemoryPressure: true)
        XCTAssertEqual(after, 1)
        XCTAssertFalse(tab.isInstantiated)
        XCTAssertEqual(personal.session.selectedTabID, tab.id)
    }

    func testDeleteProfileConfirmationCapture() throws {
        let renderer = ImageRenderer(content: DeleteProfileConfirmation(profile: BrowserProfile(name: "Work"), confirm: {})
            .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .light))
        renderer.proposedSize = ProposedViewSize(width: 420, height: nil)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.cgImage)
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = "mac-delete-profile-confirmation"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testNamedProfileDoesNotReadPersonalDefaults() throws {
        let suite = "OrivProfileTest-\(UUID())"
        let key = "OrivTestPersonalOnly-\(UUID())"
        let named = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { UserDefaults.standard.removeObject(forKey: key); named.removePersistentDomain(forName: suite) }
        UserDefaults.standard.set("personal", forKey: key)
        XCTAssertEqual(UserDefaults.standard.string(forKey: key), "personal")
        XCTAssertNil(named.object(forKey: key))
    }

    func testSwitchIsBlockedDuringPageExportAndDoesNotChangeCurrentProfile() throws {
        let profiles = BrowserProfiles(testing: true)
        defer { profiles.shutdown() }
        let work = try profiles.create(name: "Work", color: .ocean, symbol: .work)
        let original = profiles.controller
        original.isExportingPage = true
        XCTAssertThrowsError(try profiles.select(work.id))
        XCTAssertTrue(profiles.controller === original)
        XCTAssertEqual(profiles.active.id, BrowserProfile.personalID)
        original.isExportingPage = false
        try profiles.select(work.id)
        XCTAssertEqual(profiles.active.id, work.id)
    }
    func testMovingAnEditedPrivatePageCanBeCancelledWithoutLosingTheDraft() async throws {
        let profiles = BrowserProfiles(testing: true); defer { profiles.shutdown() }
        let original = profiles.controller.session.tabs.count
        let url = try XCTUnwrap(URL(string: "https://example.test/article"))
        profiles.handleIncomingURL(url)
        let context = profiles.controller
        let tab = try XCTUnwrap(context.session.selectedTab)
        tab.webView.loadHTMLString("<title>Example</title><textarea></textarea>", baseURL: url)
        try await eventually("private form loaded") { tab.title == "Example" && !tab.isLoading }
        _ = try await tab.webView.evaluateJavaScript("document.querySelector('textarea').focus(); document.execCommand('insertText', false, 'draft')")
        try await eventually("private draft detected") { tab.hasEditedFields }
        var asked = 0
        context.askBeforeClosing = { _ in asked += 1; return .alertFirstButtonReturn }
        try profiles.movePrivateTab(tab, from: context, to: profiles.active.id)
        XCTAssertEqual(asked, 1)
        XCTAssertTrue(context.session.selectedTab === tab)
        XCTAssertEqual(context.session.tabs.count, original + 1)
        XCTAssertTrue(tab.hasEditedFields)
        context.askBeforeClosing = { _ in context.session.selectTab(context.session.tabs[0].id); return .alertSecondButtonReturn }
        try profiles.movePrivateTab(tab, from: context, to: profiles.active.id)
        XCTAssertTrue(context.session.tabs.contains { $0 === tab })
        XCTAssertEqual(context.session.tabs.count, original + 1)
    }

    func testExternalLinksStayInTheActiveProfileAndMoveOnlyTheCurrentURL() throws {
        let profiles = BrowserProfiles(testing: true)
        defer { profiles.shutdown() }
        let personal = profiles.controller
        let originalPersonalTabs = personal.session.tabs.map(\.id)
        let work = try profiles.create(name: "Work", color: .ocean, symbol: .work)
        try profiles.select(work.id)
        let context = profiles.controller, session = context.session
        let start = try XCTUnwrap(session.selectedTab)
        let bookmark = Bookmark(title: "Work only", url: URL(string: "https://example.test/saved")!)
        session.importBookmarks([bookmark])
        var opened = 0
        profiles.showRegularWindow = { opened += 1 }
        context.focusAddress()
        profiles.handleIncomingURL(URL(string: "https://example.test/original")!, sourceName: "Test App")
        let first = try XCTUnwrap(session.selectedTab)
        XCTAssertEqual(context.activeAddressFocusRequest, 0)
        XCTAssertEqual(first.privateLink?.destination, work.id)
        XCTAssertTrue(first.isPrivate)
        XCTAssertFalse(context.canAsk)
        XCTAssertNil(start.url)
        XCTAssertNil(first.recordHistoryVisit)
        profiles.handleIncomingURL(URL(string: "https://example.test/second")!)
        let second = try XCTUnwrap(session.selectedTab)
        XCTAssertTrue(second.isPrivate)
        XCTAssertEqual(session.tabs.map(\.id), [start.id, first.id, second.id])
        XCTAssertEqual(opened, 2)
        XCTAssertEqual(first.privateLink?.sourceName, "Test App")
        XCTAssertNil(second.privateLink?.sourceName)
        XCTAssertFalse(second.websiteDataStore === first.websiteDataStore)
        XCTAssertEqual(session.snapshot().tabs.map(\.id), [start.id])
        XCTAssertEqual(session.continuitySnapshot().tabs.map(\.id), [start.id])
        XCTAssertFalse(session.canArchive(first))
        XCTAssertNil(second.recordHistoryVisit)
        XCTAssertFalse(second.webView.isInspectable)
        XCTAssertEqual(session.otherTabIDs(first.id), [second.id])
        let current = URL(string: "https://example.test/after-navigation")!
        second.navigate(to: current)
        second.privateLink?.destination = BrowserProfile.personalID
        context.isExportingPage = true
        XCTAssertThrowsError(try profiles.movePrivateTab(second, from: context, to: BrowserProfile.personalID))
        XCTAssertTrue(session.selectedTab === second)
        XCTAssertEqual(personal.session.tabs.map(\.id), originalPersonalTabs)
        context.isExportingPage = false
        try profiles.movePrivateTab(second, from: context, to: BrowserProfile.personalID)
        XCTAssertTrue(profiles.controller === personal)
        XCTAssertEqual(personal.session.tabs.dropLast().map(\.id), originalPersonalTabs)
        XCTAssertTrue(personal.session.tabs.allSatisfy { !$0.isPrivate })
        XCTAssertEqual(personal.session.selectedTab?.url, current)
        try XCTUnwrap(personal.session.selectedTab?.recordHistoryVisit)(HistoryEntry(title: "After move", url: current), true)
        XCTAssertEqual(personal.session.history.map(\.url), [current])
        XCTAssertEqual(session.tabs.map(\.id), [start.id, first.id])
        XCTAssertEqual(session.bookmarks, [bookmark])
        XCTAssertTrue(session.history.isEmpty)
        XCTAssertTrue(session.recentlyClosedTabs.isEmpty)
        try profiles.select(work.id)
        first.privateLink = nil
        try profiles.movePrivateTab(first, from: context, to: work.id)
        XCTAssertEqual(session.tabs.count, 2)
        XCTAssertEqual(session.selectedTab?.url?.path, "/original")
        XCTAssertEqual(session.selectedTab?.isPrivate, false)
        XCTAssertEqual(opened, 4)
    }

    func testExternalSettingOffPreservesRegularRouteAndBadSchemesNeverMove() throws {
        let profiles = BrowserProfiles(testing: true)
        defer { profiles.shutdown() }
        profiles.openExternalLinksPrivately = false
        let initialID = try XCTUnwrap(profiles.controller.session.selectedTabID)
        profiles.controller.focusAddress()
        XCTAssertGreaterThan(profiles.controller.activeAddressFocusRequest, 0)
        let url = URL(string: "https://example.test/regular")!
        profiles.handleIncomingURL(url)
        XCTAssertNil(profiles.controller.session.selectedTab?.privateLink)
        XCTAssertEqual(profiles.controller.session.tabs.count, 1, "Launching or reopening with a URL must reuse the initial empty tab")
        XCTAssertEqual(profiles.controller.session.selectedTabID, initialID)
        XCTAssertEqual(profiles.controller.session.selectedTab?.url, url)
        XCTAssertFalse(profiles.controller.session.selectedTab?.isPrivate ?? true)
        XCTAssertEqual(profiles.controller.activeAddressFocusRequest, 0, "Incoming URL must suppress any pending address focus request")
        XCTAssertGreaterThan(profiles.controller.addressFocusDismissRequest, 0)
        profiles.controller.focusAddress()
        XCTAssertGreaterThan(profiles.controller.activeAddressFocusRequest, 0, "Subsequent manual focus requests must still work")
        profiles.openExternalLinksPrivately = true
        profiles.handleIncomingURL(URL(string: "file:///tmp/synthetic")!)
        XCTAssertNil(profiles.controller.session.selectedTab?.privateLink)
        profiles.handleIncomingURL(URL(string: "https://example.test/private")!)
        let context = profiles.controller
        let blank = context.session.addTab(isPrivate: true, load: false)
        let file = context.session.addTab(url: URL(string: "file:///tmp/fixture"), isPrivate: true, load: false)
        let count = context.session.tabs.count
        for tab in [blank, file] { try profiles.movePrivateTab(tab, from: context, to: profiles.active.id) }
        XCTAssertEqual(context.session.tabs.count, count)
        XCTAssertEqual(context.session.snapshot().tabs.map(\.id), [initialID])
    }

}
