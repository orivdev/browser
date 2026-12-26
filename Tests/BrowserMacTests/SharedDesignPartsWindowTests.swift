import AppKit
import SwiftUI
import XCTest
@testable import PersonalBrowser

@MainActor @Observable private final class PartsModel {
    var text = ""
    var notice: OrivNotice?
}

private struct SearchPage: View {
    @Bindable var model: PartsModel
    @FocusState private var focused: Bool

    var body: some View {
        OrivSearchField(text: $model.text, focused: focused, focus: $focused) {
            TextField("Search bookmarks", text: $model.text).focused($focused)
        }
        .frame(width: 300, height: 100)
    }
}

private struct NoticePage: View {
    @Bindable var model: PartsModel

    var body: some View { Color.clear.frame(width: 400, height: 200).orivNotice($model.notice) }
}

/// A sheet with something that uses Return itself, and a Done button that also answers to it.
private struct SheetPage: View {
    @Bindable var model: PartsModel
    let hasList: Bool
    let done: () -> Void

    var body: some View {
        VStack {
            if hasList {
                List(["Atlas", "Garden"], id: \.self, selection: .constant(Set(["Atlas"]))) { Text($0) }
            } else {
                TextField("Name", text: $model.text)
            }
            OrivSheetDone(action: done)
        }
        .frame(width: 300, height: 200)
    }
}

/// The shared parts in a real window, off screen.
@MainActor final class SharedDesignPartsWindowTests: BackgroundUITestCase {
    private func show(_ size: NSSize, _ view: some View) -> NSWindow {
        let window = BackgroundUIMode.Window(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled],
                                             backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: view.browserAppearance(.light))
        window.setContentSize(size)
        BackgroundUIMode.show(window, key: true)
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    /// `point` is measured from the top left of the content.
    private func click(_ point: CGPoint, in window: NSWindow) throws {
        let height = try XCTUnwrap(window.contentView).bounds.height
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: point.x, y: height - point.y),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)))
        }
    }

    func testASmallQuietButtonAnswersToTwentyEightPointsWithoutGrowing() async throws {
        XCTAssertEqual(OrivTarget.macMinimum, CGSize(width: 28, height: 28))

        final class Presses { var count = 0; var size = CGSize.zero }
        let presses = Presses()
        let window = show(NSSize(width: 200, height: 100), Button { presses.count += 1 } label: {
            Color.clear.frame(width: 16, height: 16)
        }
        .orivButton(.quiet)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { presses.size = $0 }
        .frame(width: 200, height: 100))
        defer { window.close() }
        try await eventually("the button is laid out") { presses.size != .zero }
        XCTAssertEqual(presses.size, CGSize(width: 16, height: 16))
        // 12 pt from the middle: outside what's drawn, inside the target.
        try click(CGPoint(x: 112, y: 50), in: window)
        try await eventually("the press outside the drawing counts") { presses.count == 1 }
        try click(CGPoint(x: 100, y: 38), in: window)
        try await eventually("the press above the drawing counts") { presses.count == 2 }
        try click(CGPoint(x: 118, y: 50), in: window)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(presses.count, 2)
    }

    func testSmallToolbarAndPlainButtonsAnswerNearEachEdgeWithoutGrowing() async throws {
        final class Presses { var count = 0; var size = CGSize.zero }
        for (name, style) in [("toolbar", { AnyView($0.toolbarTarget()) }), ("plain", { AnyView($0.plainTarget()) })]
            as [(String, (Button<AnyView>) -> AnyView)] {
            let presses = Presses()
            let button = Button { presses.count += 1 } label: { AnyView(Color.clear.frame(width: 16, height: 16)) }
            let window = show(NSSize(width: 200, height: 100), style(button)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { presses.size = $0 }
                .frame(width: 200, height: 100))
            defer { window.close() }
            try await eventually("the \(name) button is laid out") { presses.size != .zero }
            XCTAssertEqual(presses.size, CGSize(width: 16, height: 16), name)
            for (index, offset) in [(-13, 0), (13, 0), (0, -13), (0, 13)].enumerated() {
                try click(CGPoint(x: 100 + offset.0, y: 50 + offset.1), in: window)
                try await eventually("the \(name) button answers at \(offset)") { presses.count == index + 1 }
            }
            for offset in [(-16, 0), (16, 0), (0, -16), (0, 16)] {
                try click(CGPoint(x: 100 + offset.0, y: 50 + offset.1), in: window)
            }
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(presses.count, 4, "\(name): only within its target")
        }
    }

    /// A page row in the Library is a wide quiet button with a time and a small button after it.
    func testAWideQuietButtonFillsItsRow() async throws {
        final class Row { var button = CGRect.zero; var time = CGRect.zero }
        let row = Row()
        let window = show(NSSize(width: 500, height: 60), HStack(spacing: 12) {
            Button {} label: { Text("Example").frame(maxWidth: .infinity, alignment: .leading) }
                .orivButton(.quiet)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { row.button = $0 }
            Color.clear.frame(width: 40, height: 10)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { row.time = $0 }
        }
        .frame(width: 500, height: 60))
        defer { window.close() }
        try await eventually("the row is laid out") { row.button != .zero && row.time != .zero }
        XCTAssertEqual(row.button.width, 448, accuracy: 0.5)
        XCTAssertEqual(row.time.maxX, 500, accuracy: 0.5)
    }

    func testClearingASearchPutsTheCursorBackInTheField() async throws {
        let model = PartsModel()
        model.text = "atlas"
        let window = show(NSSize(width: 300, height: 100), SearchPage(model: model))
        defer { window.close() }
        window.makeFirstResponder(nil)
        XCTAssertFalse(window.firstResponder is NSText)
        // The × is 8 pt from the edge and 24 pt wide.
        try click(CGPoint(x: 280, y: 50), in: window)
        try await eventually("the text is cleared and the field has the keyboard") {
            model.text.isEmpty && window.firstResponder is NSText
        }
    }

    func testDoneAnswersToEscAndReturnButNotWhileSomethingUsesReturn() async throws {
        for role in [OrivButtonRole.secondary, .primary] {
            var closed = 0
            let window = show(NSSize(width: 300, height: 100), OrivSheetDone(role: role) { closed += 1 })
            defer { window.close() }
            func press(_ characters: String, _ code: UInt16) throws -> Bool {
                window.performKeyEquivalent(with: try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)))
            }
            try await eventually("Esc closes") { _ = try press("\u{1b}", 53); return closed > 0 }
            let before = closed
            try await eventually("Return closes") { _ = try press("\r", 36); return closed > before }
        }
        XCTAssertTrue(OrivSheetDone.usesReturn(NSTextView()))
        XCTAssertTrue(OrivSheetDone.usesReturn(NSTextField()))
        XCTAssertTrue(OrivSheetDone.usesReturn(NSTableView()))
        XCTAssertFalse(OrivSheetDone.usesReturn(NSView()))
        XCTAssertFalse(OrivSheetDone.usesReturn(nil))
    }

    /// With the keyboard really in a field or a list, Return belongs to it and Esc still closes.
    func testReturnStaysWithTheFocusedFieldOrList() async throws {
        for hasList in [false, true] {
            var closed = 0
            let model = PartsModel()
            model.text = "Atlas"
            let window = show(NSSize(width: 300, height: 200), SheetPage(model: model, hasList: hasList) { closed += 1 })
            defer { window.close() }
            func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
            func control() -> NSView? {
                window.contentView.flatMap { views($0).first { hasList ? $0 is NSTableView : ($0 as? NSTextField)?.isEditable == true } }
            }
            func event(_ characters: String, _ code: UInt16) throws -> NSEvent {
                try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            }
            let what = hasList ? "list" : "field"
            try await eventually("the \(what) is drawn") { control() != nil }
            XCTAssertTrue(window.makeFirstResponder(try XCTUnwrap(control())))
            XCTAssertTrue(OrivSheetDone.usesReturn(window.firstResponder), what)
            try await Task.sleep(for: .milliseconds(200))
            _ = window.performKeyEquivalent(with: try event("\r", 36))
            window.sendEvent(try event("\r", 36))
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(closed, 0, "Return in the \(what) closed the sheet")

            _ = window.performKeyEquivalent(with: try event("\u{1b}", 53))
            try await eventually("Esc closes from the \(what)") { closed == 1 }
            window.makeFirstResponder(nil)
            _ = window.performKeyEquivalent(with: try event("\r", 36))
            try await eventually("Return closes once the \(what) has let go") { closed == 2 }
        }
    }

    func testAConfirmationLeavesByItselfAndANewOneReplacesIt() async throws {
        let model = PartsModel()
        let window = show(NSSize(width: 400, height: 200), NoticePage(model: model))
        defer { window.close() }
        model.notice = OrivNotice(message: "Downloading example.pdf…", tone: .info, action: .init(title: "Open") {})
        try await Task.sleep(for: .milliseconds(300))
        let second = OrivNotice(message: "Link copied")
        model.notice = second
        try await Task.sleep(for: .milliseconds(1000))
        XCTAssertEqual(model.notice?.id, second.id)
        try await eventually("the confirmation leaves") { model.notice == nil }
    }

    /// The same words again are a new confirmation, with its whole time.
    func testTheSameConfirmationAgainStartsItsTimeOver() async throws {
        let model = PartsModel()
        let window = show(NSSize(width: 400, height: 200), NoticePage(model: model))
        defer { window.close() }
        model.notice = OrivNotice(message: "Link copied")
        let started = ContinuousClock.now
        try await Task.sleep(for: .milliseconds(1200))
        let second = OrivNotice(message: "Link copied")
        model.notice = second
        try await Task.sleep(until: started + OrivNoticeLifetime.confirmation + .milliseconds(500), clock: .continuous)
        XCTAssertEqual(model.notice?.id, second.id, "The first one's time ended the second")
        try await eventually("the second leaves too") { model.notice == nil }
    }

    func testCopyingToAnOrdinaryClipboardSaysWhetherItWorked() {
        let board = NSPasteboard(name: .init("oriv-shared-parts-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        XCTAssertTrue(PrivacyPasteboard.copy("Two points", to: board))
        XCTAssertEqual(board.string(forType: .string), "Two points")
        XCTAssertTrue(PrivacyPasteboard.copy(URL(string: "https://example.com/page?utm_source=x")!, to: board))
        XCTAssertEqual(board.string(forType: .string), "https://example.com/page")
        XCTAssertTrue(SecretPasteboard.copy("sample", secret: true, pasteboard: board))
        XCTAssertNotNil(board.data(forType: .init("org.nspasteboard.ConcealedType")))
        SecretPasteboard.clearOnQuit()
        XCTAssertNil(board.string(forType: .string))
    }
}
