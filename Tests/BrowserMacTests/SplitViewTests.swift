import AppKit
import BrowserCore
@testable import BrowserEngine
import XCTest
@testable import PersonalBrowser

@MainActor final class SplitViewTests: XCTestCase {
    private func page(_ session: BrowserSession, _ host: String, isPrivate: Bool = false) -> BrowserTab {
        session.addTab(url: URL(string: "https://\(host).example/"), isPrivate: isPrivate, select: false, load: false)
    }

    func testSplittingPairsTabsSideBySideAndSelectingEitherShowsThePair() throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let session = controller.session
        let first = try XCTUnwrap(session.selectedTab)
        let elsewhere = page(session, "elsewhere")
        let second = page(session, "second")

        controller.openInSplit(second.id)
        let split = try XCTUnwrap(session.visibleSplit)
        XCTAssertEqual(split.leading, first.id)
        XCTAssertEqual(split.trailing, second.id)
        XCTAssertEqual(session.selectedTabID, second.id, "Opening in split view moves to the new side")
        XCTAssertEqual(session.splitPartner?.id, first.id)
        XCTAssertEqual(session.orderedTabs.map(\.id), [first.id, second.id, elsewhere.id], "The partner moves beside the tab")

        controller.focusSplitPartner()
        XCTAssertEqual(session.selectedTabID, first.id)
        XCTAssertEqual(session.visibleSplit?.id, split.id)

        session.selectTab(elsewhere.id)
        XCTAssertNil(session.visibleSplit, "A tab outside the pair shows alone")
        XCTAssertEqual(session.splits.count, 1, "The pair waits until one of its tabs is selected again")
        session.selectTab(second.id)
        XCTAssertEqual(session.visibleSplit?.id, split.id)
    }

    func testDeferredDropCannotReplaceADifferentPage() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let session = controller.session
        let dragged = session.addTab(select: false, load: false)
        let other = session.addTab(select: false, load: false)
        let drop = SplitDropHover(tab: dragged.id, leading: true)
        controller.scheduleSplitDrop(drop)
        session.selectTab(other.id)
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        XCTAssertTrue(session.splits.isEmpty)
        XCTAssertEqual(session.selectedTabID, other.id)
        controller.scheduleSplitDrop(drop)
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        XCTAssertEqual(session.visibleSplit?.tabIDs, [dragged.id, other.id])
    }

    func testDroppingASidebarTabOnEitherHalfOfThePageSplitsBesideIt() throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let session = controller.session
        let current = try XCTUnwrap(session.selectedTabID)
        let left = page(session, "left")
        let right = page(session, "right")
        let privateTab = page(session, "private", isPrivate: true)

        XCTAssertNil(session.splitDropPartner(for: current, leading: true), "A tab can't split beside itself")
        XCTAssertNil(session.splitDropPartner(for: privateTab.id, leading: false), "Private and regular tabs don't pair")
        XCTAssertNil(session.dropTabInSplit(privateTab.id, leading: false))
        XCTAssertTrue(session.splits.isEmpty)

        XCTAssertEqual(session.splitDropPartner(for: left.id, leading: true), current)
        session.dropTabInSplit(left.id, leading: true)
        XCTAssertEqual(session.visibleSplit?.tabIDs, [left.id, current], "Dropped on the left half, the tab shows on the left")
        XCTAssertEqual(session.selectedTabID, left.id, "The dropped tab takes focus")

        XCTAssertNil(session.splitDropPartner(for: left.id, leading: true), "A pane dropped on its own side changes nothing")
        session.dropTabInSplit(right.id, leading: true)
        XCTAssertEqual(session.visibleSplit?.tabIDs, [right.id, current], "A drop on a shown split replaces that side's pane")
        XCTAssertNil(session.split(containing: left.id))

        session.dropTabInSplit(current, leading: true)
        XCTAssertEqual(session.visibleSplit?.tabIDs, [current, right.id], "Dragging the other pane across swaps them")
        XCTAssertEqual(session.selectedTabID, current)
        XCTAssertEqual(session.splits.count, 1)
    }

    func testTheDropZoneReadsOnlyThisWindowsSidebarDragAndSplitsAtTheBoundary() throws {
        let owner = UUID(), tab = UUID()
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("oriv.split-drop.\(UUID())"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setData(try JSONEncoder().encode(SidebarTabTransfer(id: tab, owner: owner)),
                           forType: SidebarCollectionData.pasteboardType)

        let zone = SplitDropZone.Zone(frame: NSRect(x: 0, y: 0, width: 1000, height: 600))
        zone.owner = owner
        zone.topInset = 52
        zone.boundary = 0.3
        XCTAssertEqual(zone.hover(for: pasteboard, at: NSPoint(x: 250, y: 300)), SplitDropHover(tab: tab, leading: true))
        XCTAssertEqual(zone.hover(for: pasteboard, at: NSPoint(x: 350, y: 300)), SplitDropHover(tab: tab, leading: false),
                       "The halves split where the panes already do")
        XCTAssertNil(zone.hover(for: pasteboard, at: NSPoint(x: 250, y: 20)), "The toolbar band isn't a drop target")
        zone.owner = UUID()
        XCTAssertNil(zone.hover(for: pasteboard, at: NSPoint(x: 250, y: 300)), "Another window's sidebar drag doesn't split here")
    }

    func testProfileTilesSpreadWithRoomAndScrollWhenTheyDontFit() {
        let slot = OrivMacV3.SidebarLayout.profileDotItemWidth
        let single = ProfileTileLayout(count: 1, width: 240)
        XCTAssertFalse(single.overflows)
        XCTAssertEqual(single.center(of: 0), 120, accuracy: 1, "One profile sits in the middle")

        let three = ProfileTileLayout(count: 3, width: 240)
        XCTAssertFalse(three.overflows)
        XCTAssertEqual(three.gap, OrivMacV3.SidebarLayout.profileTileMaxGap, "A few profiles stay a spaced, centred group")
        XCTAssertEqual(three.center(of: 1), 120, accuracy: 1)

        let six = ProfileTileLayout(count: 6, width: 240)
        XCTAssertFalse(six.overflows)
        XCTAssertLessThan(six.gap, three.gap, "More profiles share the room with tighter gaps")
        XCTAssertGreaterThanOrEqual(six.gap, OrivMacV3.SidebarLayout.profileTileMinGap)
        XCTAssertGreaterThanOrEqual(six.center(of: 0) - slot / 2, six.gap, "Margins at the ends are at least the gap")

        let many = ProfileTileLayout(count: 12, width: 240)
        XCTAssertTrue(many.overflows)
        XCTAssertEqual(many.gap, OrivMacV3.SidebarLayout.profileTileMinGap)
        XCTAssertGreaterThan(many.contentWidth, 240, "Profiles that don't fit scroll")
        XCTAssertGreaterThanOrEqual(slot, 24, "Each profile keeps a 24-point target")
    }

    func testTheTabBesideTheSelectedOneCountsAsOnScreen() throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let session = controller.session
        let partner = page(session, "partner")
        partner.lastActiveAt = Date().addingTimeInterval(-9 * 24 * 3600)
        controller.openInSplit(partner.id)
        controller.focusSplitPartner()
        XCTAssertFalse(session.canArchive(partner), "Auto-archive never closes a visible pane")
        XCTAssertTrue(session.archiveIdleTabs(unusedFor: 3600).isEmpty)
    }

    func testOnlyTabsOfTheSamePrivacyPair() throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let session = controller.session
        let privateTab = page(session, "private", isPrivate: true)
        let current = try XCTUnwrap(session.selectedTabID)
        XCTAssertFalse(session.canSplit(current, with: privateTab.id))
        XCTAssertFalse(session.canSplit(current, with: current))
        controller.openInSplit(privateTab.id)
        XCTAssertTrue(session.splits.isEmpty)
    }

    func testSplitWithNewTabOpensAStartPageBesideTheCurrentTab() throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let session = controller.session
        let current = try XCTUnwrap(session.selectedTab)
        let requests = controller.addressFocusRequest
        controller.splitWithNewTab()
        let opened = try XCTUnwrap(session.selectedTab)
        XCTAssertNotEqual(opened.id, current.id)
        XCTAssertNil(opened.url)
        XCTAssertEqual(session.visibleSplit?.tabIDs, [current.id, opened.id])
        XCTAssertEqual(controller.addressFocusRequest, requests + 1, "Typing goes to the new pane's address")
    }

    func testSeparatingSwappingAndResizing() throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let session = controller.session
        let current = try XCTUnwrap(session.selectedTabID)
        let other = page(session, "other")
        controller.openInSplit(other.id)
        controller.swapSplit()
        XCTAssertEqual(session.visibleSplit?.tabIDs, [other.id, current])
        session.setSplitFraction(0.7, containing: other.id)
        XCTAssertEqual(try XCTUnwrap(session.visibleSplit?.fraction), 0.7, accuracy: 0.0001)
        session.setSplitFraction(0.99, containing: other.id)
        XCTAssertEqual(try XCTUnwrap(session.visibleSplit?.fraction), 1 - TabSplit.minimumFraction, accuracy: 0.0001)
        controller.swapSplit()
        XCTAssertEqual(try XCTUnwrap(session.visibleSplit?.fraction), TabSplit.minimumFraction, accuracy: 0.0001,
                       "Each tab keeps its width when the sides swap")
        controller.separateSplit()
        XCTAssertTrue(session.splits.isEmpty)
        XCTAssertEqual(session.selectedTabID, other.id)
        XCTAssertTrue(session.tabs.contains { $0.id == current }, "Separating keeps both tabs")
    }

    func testClosingOneSideLeavesTheOtherSelected() throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let session = controller.session
        let current = try XCTUnwrap(session.selectedTabID)
        _ = page(session, "unrelated")
        let other = page(session, "other")
        controller.openInSplit(other.id)
        session.closeTab(other.id)
        XCTAssertTrue(session.splits.isEmpty)
        XCTAssertEqual(session.selectedTabID, current, "The tab beside it takes over")
    }

    func testPairingATabThatIsAlreadySplitMovesItToTheNewPair() throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let session = controller.session
        let a = try XCTUnwrap(session.selectedTabID)
        let b = page(session, "b"), c = page(session, "c")
        session.splitTab(a, with: b.id)
        session.splitTab(c.id, with: b.id)
        XCTAssertEqual(session.splits.map(\.tabIDs), [[c.id, b.id]])
        XCTAssertNil(session.split(containing: a))
    }

    func testRegularPairsAreSavedLocallyButNeverSynced() throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let session = controller.session
        let current = try XCTUnwrap(session.selectedTabID)
        let other = page(session, "other")
        session.splitTab(current, with: other.id)
        session.setSplitFraction(0.35, containing: current)
        let privateA = page(session, "a", isPrivate: true), privateB = page(session, "b", isPrivate: true)
        session.splitTab(privateA.id, with: privateB.id)

        let snapshot = session.snapshot()
        XCTAssertEqual(snapshot.splits?.map(\.tabIDs), [[current, other.id]], "Private pairs are never saved")
        XCTAssertEqual(try XCTUnwrap(snapshot.splits?.first?.fraction), 0.35, accuracy: 0.0001)
        XCTAssertNil(session.continuitySnapshot().splits)

        var broken = snapshot
        broken.splits?.append(TabSplit(leading: current, trailing: UUID()))
        broken.splits?.append(TabSplit(leading: other.id, trailing: current))
        broken.splits?[0].fraction = .infinity
        let clean = broken.sanitized()
        XCTAssertEqual(clean.splits?.map(\.tabIDs), [[current, other.id]], "Unknown tabs and reused tabs are dropped")
        XCTAssertEqual(clean.splits?.first?.fraction, TabSplit.defaultFraction)
    }

    func testRestoringASavedPairShowsItAgain() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("split-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let left = TabRecord(title: "Left", url: URL(string: "https://left.example"))
        let right = TabRecord(title: "Right", url: URL(string: "https://right.example"))
        var snapshot = BrowserSnapshot(tabs: [left, right], selectedTabID: right.id)
        snapshot.splits = [TabSplit(leading: left.id, trailing: right.id, fraction: 0.6)]
        try SessionFileStore(fileURL: BrowserProfile.personal.directory(in: root).appendingPathComponent("session.json"))
            .save(snapshot, discardPrevious: true)
        let controller = BrowserController(rootDirectory: root, testing: true); defer { controller.shutdown() }
        let session = controller.session
        XCTAssertEqual(session.visibleSplit?.tabIDs, [left.id, right.id])
        XCTAssertEqual(session.splitPartner?.id, left.id)
    }
}
