import XCTest
import BrowserCore
@testable import BrowserEngine
import WebKit
#if os(macOS)
import AppKit
#endif

@MainActor final class TabPlacementTests: XCTestCase {
    private func session() -> BrowserSession {
        #if os(macOS)
        _ = NSApplication.shared
        #endif
        return BrowserSession(store: nil, dataStore: .nonPersistent(), adBlocker: AdBlocker(defaults: nil),
                              settings: BrowserSettings(defaults: nil))
    }
    private func url(_ name: String) -> URL { URL(string: "https://example.test/\(name)")! }
    private func order(_ s: BrowserSession, isPrivate: Bool = false) -> [UUID] {
        s.orderedTabs.filter { $0.isPrivate == isPrivate && !$0.isPinned }.map(\.id)
    }

    func testLinksOpenNextToTheirPageInTheOrderTheyWereOpened() throws {
        let s = session(); defer { s.shutdown() }
        let a = try XCTUnwrap(s.selectedTab)
        let b = s.addTab(url: url("b"), load: false)
        let c = s.addTab(url: url("c"), load: false)
        XCTAssertEqual(order(s), [a.id, b.id, c.id], "New Tab still goes at the end")

        let one = s.addTab(url: url("1"), select: false, load: false, from: a)
        let two = s.addTab(url: url("2"), select: false, load: false, from: a)
        XCTAssertEqual(order(s), [a.id, one.id, two.id, b.id, c.id])
        // A link from one of those tabs goes right after it, and stays with A's run.
        let grandchild = s.addTab(url: url("1a"), select: false, load: false, from: one)
        let three = s.addTab(url: url("3"), select: false, load: false, from: a)
        XCTAssertEqual(order(s), [a.id, one.id, grandchild.id, two.id, three.id, b.id, c.id])
        // Another page's links start their own run.
        let fromB = s.addTab(url: url("b1"), load: false, from: b)
        XCTAssertEqual(order(s), [a.id, one.id, grandchild.id, two.id, three.id, b.id, fromB.id, c.id])
        XCTAssertEqual(s.selectedTabID, fromB.id)

        // Moving a tab away ends its place in the run.
        s.moveTab(two.id, to: c.id)
        let four = s.addTab(url: url("4"), select: false, load: false, from: a)
        XCTAssertEqual(order(s), [a.id, one.id, grandchild.id, three.id, four.id, b.id, fromB.id, c.id, two.id])
        s.closeTab(one.id)
        let five = s.addTab(url: url("5"), select: false, load: false, from: a)
        XCTAssertEqual(order(s), [a.id, five.id, grandchild.id, three.id, four.id, b.id, fromB.id, c.id, two.id],
                       "A closed tab's own links are no longer part of the run")
    }

    func testDuplicateAndPageOpenedLinksUseThePlacement() throws {
        let s = session(); defer { s.shutdown() }
        let a = try XCTUnwrap(s.selectedTab)
        let b = s.addTab(url: url("b"), load: false)
        s.duplicateTab(a.id)
        let copy = try XCTUnwrap(s.selectedTab)
        XCTAssertEqual(order(s), [a.id, copy.id, b.id])
        // ⌘-click and target=_blank links reach the session through the tab.
        a.onOpenLink?(url("linked"), false)
        let linked = try XCTUnwrap(s.tabs.first { $0.url == url("linked") })
        XCTAssertEqual(order(s), [a.id, copy.id, linked.id, b.id])
    }

    func testPinnedPagesAndPrivacyChangesStillOpenAtTheEnd() throws {
        let s = session(); defer { s.shutdown() }
        let a = try XCTUnwrap(s.selectedTab)
        let pin = s.addTab(url: url("pin"), load: false)
        s.togglePinned(pin.id)
        let b = s.addTab(url: url("b"), load: false)
        let fromPin = s.addTab(url: url("from-pin"), load: false, from: pin)
        XCTAssertEqual(order(s), [a.id, b.id, fromPin.id])
        let privateLink = s.addTab(url: url("private"), isPrivate: true, load: false, from: a)
        XCTAssertEqual(order(s), [a.id, b.id, fromPin.id])
        XCTAssertEqual(order(s, isPrivate: true), [privateLink.id])
        let privateLater = s.addTab(url: url("private-2"), isPrivate: true, load: false)
        let privateChild = s.addTab(url: url("private-child"), isPrivate: true, load: false, from: privateLink)
        XCTAssertEqual(order(s, isPrivate: true), [privateLink.id, privateChild.id, privateLater.id])
    }
}
