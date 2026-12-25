import XCTest
import BrowserCore
@testable import BrowserEngine
#if os(macOS)
import AppKit
#endif

/// Undo for changes to the tab list. Letters are page names; the order is the sidebar's.
@MainActor final class TabUndoTests: XCTestCase {
    private func session(_ names: String = "") -> BrowserSession {
        #if os(macOS)
        _ = NSApplication.shared
        #endif
        let s = BrowserSession(store: nil, dataStore: .nonPersistent(), adBlocker: AdBlocker(defaults: nil),
                               settings: BrowserSettings(defaults: nil))
        let start = s.selectedTabID!
        for name in names { s.addTab(url: url(name), load: false) }
        if !names.isEmpty { s.closeTab(start) }
        return s
    }
    private func url(_ name: Character) -> URL { URL(string: "https://example.test/\(name)")! }
    private func tab(_ name: Character, in s: BrowserSession) -> BrowserTab { s.tabs.first { $0.url == url(name) }! }
    /// "a*" is pinned, "(b)" is selected and "_" is a start page.
    private func list(_ s: BrowserSession) -> String {
        s.orderedTabs.map { tab in
            let name = (tab.url?.lastPathComponent ?? "_") + (tab.isPinned ? "*" : "")
            return tab.id == s.selectedTabID ? "(\(name))" : name
        }.joined(separator: " ")
    }

    func testReentrantCloseDoesNotRemoveTheNeighbour() throws {
        let s = session(); defer { s.shutdown() }
        let first = try XCTUnwrap(s.selectedTab)
        let other = s.addTab(load: false)
        _ = first.webView
        first.onWebViewDiscarded = { s.closeTab(first.id) }
        s.closeTab(first.id)
        XCTAssertEqual(s.tabs.map(\.id), [other.id])
        XCTAssertEqual(s.selectedTabID, other.id)
    }

    func testSeededTabEditsKeepSelectionAndPrivateStateConsistent() throws {
        let s = session(); defer { s.shutdown() }
        let seed: UInt64 = 0x5eed_197
        var state = seed
        func draw(_ count: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1
            return Int(state >> 32) % count
        }
        for step in 0..<400 {
            let context = "Seed \(seed), step \(step)"
            let tab = s.tabs[draw(s.tabs.count)]
            let other = s.tabs[draw(s.tabs.count)]
            switch draw(10) {
            case 0, 1: s.addTab(isPrivate: draw(2) == 0, load: false, from: tab)
            case 2: s.closeTab(tab.id)
            case 3: s.selectTab(tab.id)
            case 4: s.reopenClosedTab()
            case 5: s.moveTab(tab.id, to: other.id)
            case 6: s.splitTab(tab.id, with: other.id)
            case 7: s.sortTabs(by: .site, isPrivate: tab.isPrivate)
            case 8: s.separateSplit(containing: tab.id)
            default:
                if let change = s.recordingChange("Pin", { s.togglePinned(tab.id) }) { s.revert(change) }
            }
            let ids = Set(s.tabs.map(\.id))
            XCTAssertEqual(ids.count, s.tabs.count, context)
            XCTAssertTrue(ids.contains(try XCTUnwrap(s.selectedTabID, context)), context)
            let pairs = s.splits.flatMap(\.tabIDs)
            XCTAssertTrue(Set(pairs).isSubset(of: ids), context)
            XCTAssertEqual(Set(pairs).count, pairs.count, context)
            XCTAssertEqual(s.snapshot().tabs.map(\.id), s.tabs.filter { !$0.isPrivate }.map(\.id), context)
        }
    }

    func testClosedTabReturnsToItsPlaceAndRedoClosesItAgain() throws {
        let s = session("abcd"); defer { s.shutdown() }
        s.selectTab(tab("b", in: s).id)
        let change = try XCTUnwrap(s.recordingChange("Close Tab") { s.closeTab(tab("b", in: s).id) })
        XCTAssertEqual(list(s), "a (c) d")
        let redo = try XCTUnwrap(s.revert(change))
        XCTAssertEqual(list(s), "a (b) c d")
        XCTAssertFalse(s.recentlyClosedTabs.contains { $0.url == url("b") }, "It's open again, so it's not recently closed")
        let undo = try XCTUnwrap(s.revert(redo))
        XCTAssertEqual(list(s), "a (c) d")
        s.revert(undo)
        XCTAssertEqual(list(s), "a (b) c d")
    }

    func testClosingABackgroundTabKeepsThePersonWhereTheyAre() throws {
        let s = session("abc"); defer { s.shutdown() }
        let change = try XCTUnwrap(s.recordingChange("Close Tab") { s.closeTab(tab("a", in: s).id) })
        s.selectTab(tab("b", in: s).id)
        s.revert(change)
        XCTAssertEqual(list(s), "a (b) c")
        XCTAssertFalse(tab("a", in: s).isInstantiated, "A tab that comes back in the background doesn't load")
    }

    func testCloseOtherTabsReturnsThemAllInOrder() throws {
        let s = session("abcde"); defer { s.shutdown() }
        s.togglePinned(tab("d", in: s).id)
        s.selectTab(tab("c", in: s).id)
        let change = try XCTUnwrap(s.recordingChange("Close 3 Tabs") { s.closeOtherTabs(tab("c", in: s).id) })
        XCTAssertEqual(list(s), "d* (c)")
        // A tab opened since stays, after the tab it follows.
        s.addTab(url: url("n"), select: false, load: false)
        s.revert(change)
        XCTAssertEqual(list(s), "d* a b (c) n e")
    }

    func testClosingTheLastTabReplacesTheEmptyTabUnlessItWasUsed() throws {
        let s = session("a"); defer { s.shutdown() }
        let change = try XCTUnwrap(s.recordingChange("Close Tab") { s.closeTab(tab("a", in: s).id) })
        XCTAssertEqual(list(s), "(_)")
        s.revert(change)
        XCTAssertEqual(list(s), "(a)")

        let again = try XCTUnwrap(s.recordingChange("Close Tab") { s.closeTab(tab("a", in: s).id) })
        s.addTab(url: url("b"), load: false)
        s.closeTab(try XCTUnwrap(s.tabs.first { $0.url == nil }).id)
        s.revert(again)
        XCTAssertEqual(Set(s.tabs.compactMap(\.url)), [url("a"), url("b")])
    }

    func testPinAndMoveGoBack() throws {
        let s = session("abcd"); defer { s.shutdown() }
        let pin = try XCTUnwrap(s.recordingChange("Pin Tab") { s.togglePinned(tab("c", in: s).id) })
        XCTAssertEqual(list(s), "c* a b (d)")
        let move = try XCTUnwrap(s.recordingChange("Move Tab") { s.moveTab(tab("a", in: s).id, to: tab("d", in: s).id) })
        XCTAssertEqual(list(s), "c* b (d) a")
        s.revert(move)
        XCTAssertEqual(list(s), "c* a b (d)")
        s.revert(pin)
        XCTAssertEqual(list(s), "a b c (d)")
        XCTAssertNil(s.recordingChange("Move Tab") { s.moveTab(tab("a", in: s).id, offset: -1) }, "Nothing moved, so nothing to undo")
    }

    /// An earlier change must still find a tab that was closed and brought back since, by undo or ⇧⌘T.
    func testEarlierChangesFollowAReopenedTab() throws {
        for reopensWithUndo in [true, false] {
            let s = session("abc"); defer { s.shutdown() }
            let pin = try XCTUnwrap(s.recordingChange("Pin Tab") { s.togglePinned(tab("a", in: s).id) })
            let close = try XCTUnwrap(s.recordingChange("Close Tab") { s.closeTab(tab("a", in: s).id) })
            if reopensWithUndo { s.revert(close) } else { s.reopenClosedTab(); s.revert(close) }
            XCTAssertEqual(s.tabs.filter { $0.url == url("a") }.count, 1, "Undo never opens a second copy")
            s.revert(pin)
            XCTAssertEqual(s.orderedTabs.compactMap { $0.url?.lastPathComponent }, ["a", "b", "c"])
            XCTAssertFalse(tab("a", in: s).isPinned)
        }
    }

    func testSplitsReturnWithTheirTabsAndSize() throws {
        let s = session("abc"); defer { s.shutdown() }
        let a = tab("a", in: s).id, c = tab("c", in: s).id
        let open = try XCTUnwrap(s.recordingChange("Open in Split View") { s.splitTab(a, with: c) })
        XCTAssertEqual(list(s), "(a) c b")
        s.setSplitFraction(0.7, containing: a)
        let close = try XCTUnwrap(s.recordingChange("Close Tab") { s.closeTab(c) })
        XCTAssertNil(s.visibleSplit)
        s.revert(close)
        let split = try XCTUnwrap(s.visibleSplit)
        XCTAssertEqual(split.tabIDs, [a, tab("c", in: s).id])
        XCTAssertEqual(split.fraction, 0.7, accuracy: 0.001)

        let separate = try XCTUnwrap(s.recordingChange("Separate Split View") { s.separateSplit(containing: a) })
        s.revert(separate)
        XCTAssertNotNil(s.visibleSplit)
        s.revert(open)
        XCTAssertTrue(s.splits.isEmpty)
        XCTAssertEqual(list(s), "a b (c)")
    }

    func testPrivateAndEmptyTabsAreNeverBroughtBack() {
        let s = session("a"); defer { s.shutdown() }
        let secret = s.addTab(url: url("s"), isPrivate: true, load: false)
        XCTAssertNil(s.recordingChange("Close Tab") { s.closeTab(secret.id) })
        let empty = s.addTab(load: false)
        XCTAssertNil(s.recordingChange("Close Tab") { s.closeTab(empty.id) })
        XCTAssertEqual(s.tabs.compactMap(\.url), [url("a")])
    }
}
