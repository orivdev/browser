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

    func testClosingAPageGoesBackToTheOneThatOpenedIt() throws {
        let s = session(); defer { s.shutdown() }
        let a = try XCTUnwrap(s.selectedTab)
        let b = s.addTab(url: url("b"), load: false)
        s.selectTab(a.id)
        let child = s.addTab(url: url("child"), load: false, from: a)
        let grandchild = s.addTab(url: url("grandchild"), load: false, from: child)
        XCTAssertEqual(order(s), [a.id, child.id, grandchild.id, b.id])
        s.closeTab(grandchild.id)
        XCTAssertEqual(s.selectedTabID, child.id, "Back to the page that opened it, not the next tab")
        s.closeTab(child.id)
        XCTAssertEqual(s.selectedTabID, a.id, "And on back up the chain")

        // A background tab the person switched to straight from its page goes back there too.
        let background = s.addTab(url: url("background"), select: false, load: false, from: a)
        let other = s.addTab(url: url("other"), select: false, load: false, from: a)
        s.selectTab(background.id)
        s.closeTab(background.id)
        XCTAssertEqual(s.selectedTabID, a.id)

        // Visiting another tab first means the person has moved on: the usual neighbour is selected.
        let linked = s.addTab(url: url("linked"), load: false, from: a)
        s.selectTab(b.id); s.selectTab(linked.id)
        s.closeTab(linked.id)
        XCTAssertNotEqual(s.selectedTabID, a.id)
        XCTAssertTrue(s.tabs.contains { $0.id == s.selectedTabID })

        // The opener closed in the meantime.
        s.selectTab(other.id)
        let orphan = s.addTab(url: url("orphan"), load: false, from: other)
        s.closeTab(other.id)
        s.closeTab(orphan.id)
        XCTAssertTrue(s.tabs.contains { $0.id == s.selectedTabID })
    }

    func testCloseAsksOnlyWhenSomethingCantBeReopened() throws {
        let s = session(); defer { s.shutdown() }
        let a = try XCTUnwrap(s.selectedTab)
        let regular = (0..<3).map { s.addTab(url: url("r\($0)"), load: false) }
        XCTAssertNil(s.closeRisk(s.otherTabIDs(a.id)), "Regular tabs reopen from Recently Closed")
        XCTAssertEqual(s.otherTabIDs(a.id, toRight: true), regular.map(\.id))
        XCTAssertEqual(s.otherTabIDs(regular[2].id, toRight: true), [], "Nothing to the right of the last tab")

        let p1 = s.addTab(url: url("p1"), isPrivate: true, load: false)
        XCTAssertNil(s.closeRisk([p1.id]), "One private tab closes like a regular one")
        let p2 = s.addTab(url: url("p2"), isPrivate: true, load: false)
        XCTAssertEqual(s.closeRisk(s.otherTabIDs(p1.id)), nil)
        let p3 = s.addTab(url: url("p3"), isPrivate: true, load: false)
        XCTAssertEqual(s.closeRisk(s.otherTabIDs(p1.id)), .privatePages(2))
        XCTAssertEqual(s.otherTabIDs(p1.id), [p2.id, p3.id])

        regular[1].recordFieldEdit()
        XCTAssertEqual(s.closeRisk(s.otherTabIDs(a.id)), .unsentText(pages: [regular[1].displayTitle]))
        XCTAssertTrue(s.requiresCloseConfirmation(regular[1].id))
        regular[1].recordFieldEdit(false)

        let many = (0..<BrowserSession.recentlyClosedLimit).map { s.addTab(url: url("m\($0)"), select: false, load: false) }
        XCTAssertEqual(s.closeRisk(s.otherTabIDs(a.id)), .beyondRecentlyClosed(many.count + regular.count))
        XCTAssertNil(s.closeRisk(many.map(\.id)), "Exactly as many as Recently Closed keeps")
    }

    func testTheLastPrivateTabsStopPrivateDownloads() throws {
        let s = session(); defer { s.shutdown() }
        var isDownloading = true, ended = 0
        s.hasPrivateDownloads = { isDownloading }
        s.privateBrowsingEnded = { ended += 1 }
        let regular = try XCTUnwrap(s.selectedTab)
        let p1 = s.addTab(url: url("p1"), isPrivate: true, load: false), p2 = s.addTab(url: url("p2"), isPrivate: true, load: false)
        XCTAssertNil(s.closeRisk([p1.id]), "The other private tab keeps the download")
        XCTAssertNil(s.closeRisk([regular.id]))
        let both = try XCTUnwrap(s.closeRisk([p1.id, p2.id]))
        XCTAssertEqual(both, .privateDownloads(and: .privatePages(2)))
        XCTAssertEqual(both.title, "Close 2 private tabs?")
        XCTAssertEqual(both.message, "Private tabs can’t be reopened from History or Recently Closed. Private downloads that haven’t finished will stop.")
        s.closeTab(p1.id)
        XCTAssertEqual(ended, 0)
        XCTAssertEqual(s.closeRisk([p2.id]), .privateDownloads(and: nil))
        p2.recordFieldEdit()
        XCTAssertEqual(s.closeRisk([p2.id]), .privateDownloads(and: .unsentText(pages: [p2.displayTitle])))
        p2.recordFieldEdit(false)
        isDownloading = false
        XCTAssertNil(s.closeRisk([p2.id]))
        s.closeTab(regular.id)
        XCTAssertEqual(ended, 0)
        s.closeTab(p2.id)
        XCTAssertEqual(ended, 1)
        isDownloading = true
        XCTAssertNil(s.closeRisk(s.tabs.map(\.id)), "No private tab is left to close")

        // Undo closes the empty tabs it opened without asking, but not one that keeps a download going.
        var opened: BrowserTab?
        let change = try XCTUnwrap(s.recordingChange("Open Tabs") {
            s.addTab(url: url("r"), load: false)
            opened = s.addTab(isPrivate: true, load: false)
        })
        s.revert(change)
        XCTAssertTrue(s.tabs.contains { $0 === opened }); XCTAssertEqual(ended, 1)
    }

    #if os(macOS)
    func testClosingManyTabsWakesOnlyTheOneThatStays() throws {
        for kept in [3, 27] {
            let s = session(); defer { s.shutdown() }
            for number in 0..<40 { s.addTab(url: url("\(number)"), select: false, load: false) }
            let tabs = s.orderedTabs, stays = tabs[kept]
            // Tab 21 is beside the selected tab, tab 35 beside the one that stays.
            XCTAssertNotNil(s.splitTab(tabs[20].id, with: tabs[21].id, focus: tabs[20].id))
            XCTAssertNotNil(s.splitTab(stays.id, with: tabs[35].id, focus: stays.id))
            s.selectTab(tabs[20].id)
            var selected: [UUID] = [], woken: [UUID] = []
            s.didSelectTab = { selected.append($0.id) }
            s.configureWebView = { woken.append($1.id) }
            let change = try XCTUnwrap(s.recordingChange("Close Tabs") { s.closeOtherTabs(stays.id) })
            XCTAssertEqual(s.tabs.map(\.id), [stays.id])
            XCTAssertEqual(selected, [stays.id], "Nothing in between is selected")
            XCTAssertTrue(Set(woken).isSubset(of: [stays.id]), "Nothing in between loads")
            XCTAssertEqual(s.recentlyClosedTabs.count, BrowserSession.recentlyClosedLimit)
            // One change puts it all back, but for the blank tab the session started with.
            s.revert(change)
            XCTAssertEqual(s.tabs.count, 40)
            XCTAssertEqual(s.selectedTab?.url, url("19"))
            XCTAssertEqual(s.splits.count, 2)
        }
    }
    #endif
}
