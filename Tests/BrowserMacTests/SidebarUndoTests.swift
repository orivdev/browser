import AppKit
import BrowserEngine
import SwiftUI
import XCTest
@testable import PersonalBrowser

/// ⌘Z in a real browser window.
@MainActor final class SidebarUndoTests: BackgroundUITestCase {
    private func host(_ c: BrowserController) -> NSWindow {
        let w = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentViewController = NSHostingController(rootView: BrowserWindow(controller: c).browserAppearance(.light))
        BackgroundUIMode.show(w, key: true)
        return w
    }
    /// Makes one undo step, as AppKit does for each click or key. Tests run without the app's event
    /// loop, so with `groupsByEvent` nothing would end a step and every change would undo at once.
    private func step(_ undo: UndoManager, _ change: () -> Void) {
        undo.beginUndoGrouping(); change(); undo.endUndoGrouping()
    }

    func testSidebarChangesJoinTheWindowsUndoListInOrder() async throws {
        let c = BrowserController(testing: true); defer { c.shutdown() }
        let s = c.session
        let a = s.addTab(url: URL(string: "https://example.com/a"), load: false)
        let b = s.addTab(url: URL(string: "https://example.com/b"), load: false)
        let w = host(c); defer { w.close() }
        try await eventually("window attached") { c.sidebarWindow === w }
        let undo = try XCTUnwrap(w.undoManager)
        undo.removeAllActions(); undo.groupsByEvent = false

        step(undo) { SidebarTabs.perform(.pin, tab: a, controller: c) }
        XCTAssertEqual(undo.undoActionName, "Pin Tab")
        let drag = SidebarTabTransfer(id: a.id, owner: c.sidebarDragID)
        step(undo) { XCTAssertTrue(SidebarTabs.drop([drag], on: .between(b.id, after: true), controller: c)) }
        XCTAssertEqual(undo.undoActionName, "Unpin Tab")
        step(undo) { c.requestCloseTab(b.id) }
        XCTAssertEqual(undo.undoActionName, "Close Tab")
        XCTAssertFalse(s.tabs.contains { $0.url == b.url })

        undo.undo()
        XCTAssertTrue(s.tabs.contains { $0.url?.path == "/b" })
        XCTAssertEqual(undo.redoActionName, "Close Tab")
        undo.undo()
        XCTAssertTrue(a.isPinned)
        undo.undo()
        XCTAssertFalse(a.isPinned); XCTAssertFalse(undo.canUndo)
        undo.redo()
        XCTAssertTrue(a.isPinned)

        let others = s.otherTabIDs(a.id).count
        XCTAssertGreaterThan(others, 1)
        step(undo) { c.closeOtherTabs(a.id, toRight: false) }
        XCTAssertEqual(undo.undoActionName, "Close \(others) Tabs")
        XCTAssertEqual(s.tabs.count, 1)
        undo.undo()
        XCTAssertTrue(s.tabs.contains { $0.url?.path == "/b" })
    }

    func testConfirmationOnlyClosesThePrivateTabsOriginallyOffered() throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let session = controller.session
        let keep = session.addTab(isPrivate: true)
        let pin = session.addTab(isPrivate: true)
        let close = session.addTab(isPrivate: true)
        controller.requestCloseOtherTabs(keep.id, toRight: true)
        XCTAssertEqual(controller.profileUI.closeOthersRisk, .privatePages(2))
        session.togglePinned(pin.id)
        let incoming = session.addTab(isPrivate: true)
        controller.confirmCloseOtherTabs()
        XCTAssertEqual(Set(session.tabs.filter(\.isPrivate).map(\.id)), [keep.id, pin.id, incoming.id])
        XCTAssertFalse(session.tabs.contains { $0 === close })
        XCTAssertNil(controller.profileUI.closeOthers)
    }

    func testLeavingAProfileForgetsItsChangesOnly() async throws {
        let c = BrowserController(testing: true); defer { c.shutdown() }
        let tab = c.session.addTab(url: URL(string: "https://example.com/a"), load: false)
        let w = host(c); defer { w.close() }
        try await eventually("window attached") { c.sidebarWindow === w }
        let undo = try XCTUnwrap(w.undoManager)
        undo.removeAllActions(); undo.groupsByEvent = false
        let typing = NSObject()
        step(undo) { undo.registerUndo(withTarget: typing) { _ in }; undo.setActionName("Typing") }
        step(undo) { c.togglePinned(tab.id) }
        XCTAssertEqual(undo.undoActionName, "Pin Tab")
        c.leaveProfile()
        XCTAssertEqual(undo.undoActionName, "Typing")
        XCTAssertTrue(undo.canUndo)
    }

    /// Undo remembers a closed tab's address, so clearing history must clear undo too.
    func testClearingHistoryForgetsClosedTabs() async throws {
        let c = BrowserController(testing: true); defer { c.shutdown() }
        let url = URL(string: "https://example.com/a")!
        let tab = c.session.addTab(url: url, load: false)
        let w = host(c); defer { w.close() }
        try await eventually("window attached") { c.sidebarWindow === w }
        let undo = try XCTUnwrap(w.undoManager)
        undo.removeAllActions(); undo.groupsByEvent = false
        step(undo) { c.requestCloseTab(tab.id) }
        XCTAssertTrue(undo.canUndo)
        c.session.clearHistory()
        XCTAssertFalse(undo.canUndo)
        XCTAssertFalse(c.session.tabs.contains { $0.url == url })
    }
}
