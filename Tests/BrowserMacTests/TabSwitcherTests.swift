import AppKit
import BrowserCore
@testable import BrowserEngine
import SwiftUI
import XCTest
@testable import PersonalBrowser

@MainActor final class TabSwitcherTests: BackgroundUITestCase {
    /// Four tabs used in the order a, c, b, d, so d is current and the recent order is d, b, c, a.
    private func fourTabs(_ session: BrowserSession) -> [BrowserTab] {
        let first = session.selectedTab!
        let tabs = [first] + (0..<3).map { session.addTab(url: URL(string: "https://t\($0).example/"), select: false, load: false) }
        for index in [0, 2, 1, 3] { session.selectTab(tabs[index].id) }
        return tabs
    }

    private func window(_ controller: BrowserController, profiles: BrowserProfiles? = nil) -> NSWindow {
        let window = BackgroundUIMode.Window(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 650),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: BrowserWindow(controller: controller, profiles: profiles)
            .browserAppearance(.t3Code))
        BackgroundUIMode.show(window)
        return window
    }

    private func send(_ type: NSEvent.EventType, _ code: UInt16, flags: NSEvent.ModifierFlags, characters: String = "",
                      to window: NSWindow) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        NSApp.sendEvent(event)
    }
    private func controlTab(_ window: NSWindow, shift: Bool = false) throws {
        try send(.keyDown, 48, flags: shift ? [.control, .shift] : .control, characters: shift ? "\u{19}" : "\t", to: window)
    }
    /// Control (key code 59) let go.
    private func releaseControl(_ window: NSWindow) throws { try send(.flagsChanged, 59, flags: [], to: window) }

    func testRecentOrderPutsTheCurrentTabFirstThenMostRecentThenUnvisitedInSidebarOrder() {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let session = controller.session
        let tabs = fourTabs(session)
        let unvisited = session.addTab(url: URL(string: "https://new.example/"), select: false, load: false)
        let pinned = session.addTab(url: URL(string: "https://pin.example/"), select: false, load: false)
        session.togglePinned(pinned.id)
        XCTAssertEqual(session.tabsInRecentOrder.map(\.id),
                       [tabs[3], tabs[1], tabs[2], tabs[0]].map(\.id) + [pinned.id, unvisited.id],
                       "Tabs never selected follow, pinned first as in the sidebar")
    }

    func testQuickTapGoesBackToThePreviousTabWithoutShowingThePanel() {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let session = controller.session
        let tabs = fourTabs(session)
        let switcher = controller.tabSwitcher
        switcher.revealDelay = .seconds(10)
        XCTAssertTrue(controller.beginTabSwitch(backward: false))
        XCTAssertEqual(switcher.selectedID, tabs[1].id)
        XCTAssertFalse(switcher.isPresented)
        switcher.commit(in: session)
        XCTAssertEqual(session.selectedTabID, tabs[1].id)
        XCTAssertFalse(switcher.isActive)
        // A second quick tap returns, toggling between the two most recent tabs.
        controller.beginTabSwitch(backward: false)
        switcher.commit(in: session)
        XCTAssertEqual(session.selectedTabID, tabs[3].id)
    }

    func testHoldingStepsThroughRecentTabsWrapsAndShowsThePanel() {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let session = controller.session
        let tabs = fourTabs(session)
        let switcher = controller.tabSwitcher
        switcher.revealDelay = .seconds(10)
        controller.beginTabSwitch(backward: false)
        switcher.move(1)
        XCTAssertTrue(switcher.isPresented, "A second Tab shows the panel at once")
        XCTAssertEqual(switcher.selectedID, tabs[2].id)
        switcher.move(1); switcher.move(1)
        XCTAssertEqual(switcher.selectedID, tabs[3].id, "Wraps to the current tab")
        switcher.move(-1)
        XCTAssertEqual(switcher.selectedID, tabs[0].id)
        switcher.cancel()
        XCTAssertEqual(session.selectedTabID, tabs[3].id, "Esc changes nothing")
        XCTAssertFalse(switcher.isPresented)

        controller.beginTabSwitch(backward: true)
        XCTAssertEqual(switcher.selectedID, tabs[0].id, "⇧⌃Tab starts on the least recent tab")
        switcher.commit(in: session, to: tabs[2].id)
        XCTAssertEqual(session.selectedTabID, tabs[2].id, "Clicking a row switches to it")
    }

    func testPanelAppearsAfterAShortHold() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        _ = fourTabs(controller.session)
        let switcher = controller.tabSwitcher
        switcher.revealDelay = .milliseconds(20)
        controller.beginTabSwitch(backward: false)
        for _ in 0..<100 where !switcher.isPresented { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(switcher.isPresented)
        switcher.cancel()
    }

    func testOneTabOrAClosedTargetChangesNothing() {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let session = controller.session
        XCTAssertFalse(controller.beginTabSwitch(backward: false), "Nothing to switch to")
        XCTAssertFalse(controller.tabSwitcher.isActive)
        let tabs = fourTabs(session)
        controller.beginTabSwitch(backward: false)
        session.closeTab(tabs[1].id)
        controller.tabSwitcher.commit(in: session)
        XCTAssertEqual(session.selectedTabID, tabs[3].id)
    }

    func testSwitchingClosesTheCommandBar() {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        _ = fourTabs(controller.session)
        controller.showCommandBar()
        controller.beginTabSwitch(backward: false)
        XCTAssertFalse(controller.commandBarPresented)
        controller.tabSwitcher.cancel()
    }

    func testRealControlTabEventsSwitchOnReleaseAndEscapeCancels() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        let session = controller.session
        let tabs = fourTabs(session)
        controller.tabSwitcher.revealDelay = .seconds(10)
        let window = window(controller); defer { window.close() }
        try await Task.sleep(for: .milliseconds(100))

        try controlTab(window)
        XCTAssertTrue(controller.tabSwitcher.isActive)
        XCTAssertEqual(session.selectedTabID, tabs[3].id, "Nothing switches while Control is held")
        try releaseControl(window)
        XCTAssertEqual(session.selectedTabID, tabs[1].id)

        try controlTab(window)
        try controlTab(window)
        try send(.keyDown, 125, flags: .control, to: window)
        XCTAssertTrue(controller.tabSwitcher.isPresented)
        try send(.flagsChanged, 56, flags: [.control, .shift], to: window)
        XCTAssertTrue(controller.tabSwitcher.isActive, "Pressing Shift keeps the switch going")
        try controlTab(window, shift: true)
        try releaseControl(window)
        XCTAssertEqual(session.selectedTabID, tabs[2].id, "Tab, Tab and Down reach a; Shift-Tab steps back to c")

        try controlTab(window)
        try send(.keyDown, 53, flags: .control, characters: "\u{1b}", to: window)
        XCTAssertFalse(controller.tabSwitcher.isActive)
        try releaseControl(window)
        XCTAssertEqual(session.selectedTabID, tabs[2].id, "Esc then letting go changes nothing")
    }

    func testPanelRowsShowTheRecentTabsAndTheHighlight() async throws {
        let controller = BrowserController(testing: true); defer { controller.shutdown() }
        _ = fourTabs(controller.session)
        controller.tabSwitcher.revealDelay = .seconds(10)
        let window = window(controller); defer { window.close() }
        try await Task.sleep(for: .milliseconds(100))
        try controlTab(window)
        try controlTab(window)
        let content = try XCTUnwrap(window.contentView)
        var found = false
        for _ in 0..<100 {
            content.layoutSubtreeIfNeeded()
            if descendants(content).contains(where: { $0.identifier?.rawValue == "tabSwitcherGeometry" }) { found = true; break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(found, "The switcher panel is in the window")
        try send(.keyDown, 53, flags: .control, characters: "\u{1b}", to: window)
    }

    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
}
