import AppKit
import SwiftUI
import XCTest
@testable import PersonalBrowser

@MainActor final class LoadingLayerTests: XCTestCase {
    private func window(_ view: NSView, size: CGSize) -> NSWindow {
        let window = BackgroundUIMode.Window(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        view.frame = NSRect(origin: .zero, size: size)
        window.contentView?.addSubview(view)
        view.layoutSubtreeIfNeeded()
        return window
    }

    func testArcTurnsOnlyWhileOnScreenAndStandsStillWithReduceMotion() throws {
        let view = TurningArc.ArcView()
        let key = TurningArc.ArcView.animationKey
        view.update(color: .red, lineWidth: 2, turning: true)
        XCTAssertNil(view.arc.animation(forKey: key))
        let w = window(view, size: CGSize(width: 16, height: 16)); defer { w.close() }
        let turn = try XCTUnwrap(view.arc.animation(forKey: key))
        XCTAssertEqual(turn.duration, OrivMacV3.Motion.tabLoadingDuration)
        XCTAssertEqual(turn.repeatCount, .infinity)
        // A quarter from the top to the right, on the ring's own radius.
        let box = try XCTUnwrap(view.arc.path).boundingBoxOfPath
        XCTAssertEqual(box.minX, 8, accuracy: 0.01); XCTAssertEqual(box.maxX, 16, accuracy: 0.01)
        XCTAssertEqual(box.minY, 8, accuracy: 0.01); XCTAssertEqual(box.maxY, 16, accuracy: 0.01)
        view.update(color: .red, lineWidth: 2, turning: false)
        XCTAssertNil(view.arc.animation(forKey: key))
        view.update(color: .red, lineWidth: 2, turning: true)
        view.removeFromSuperview()
        XCTAssertNil(view.arc.animation(forKey: key))
    }

    func testProgressLineFollowsOneLoadAndSnapsToAnotherTab() {
        let view = ProgressLine.LineView()
        let w = window(view, size: CGSize(width: 232, height: 32)); defer { w.close() }
        let page = UUID(), track = 232 - 2 * OrivMacV3.ToolbarLayout.progressHorizontalInset
        view.show(page: page, loading: false, progress: 0, reduceMotion: false)
        XCTAssertEqual(view.line.opacity, 0)

        view.show(page: page, loading: true, progress: 0, reduceMotion: false)
        XCTAssertEqual(view.line.opacity, 1)
        XCTAssertEqual(view.line.bounds.width, track * 0.03, accuracy: 0.01, "A load that has just begun still shows")
        view.show(page: page, loading: true, progress: 0.5, reduceMotion: false)
        XCTAssertEqual(view.line.bounds.width, track * 0.5, accuracy: 0.01)
        XCTAssertEqual(view.line.frame.minX, OrivMacV3.ToolbarLayout.progressHorizontalInset, accuracy: 0.01)
        XCTAssertEqual(view.line.frame.height, OrivMacV3.ToolbarLayout.progressHeight, accuracy: 0.01)

        view.setFrameSize(NSSize(width: 332, height: 32)); view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.line.bounds.width, (track + 100) * 0.5, accuracy: 0.01, "It keeps its share of a resized field")

        view.show(page: page, loading: false, progress: 1, reduceMotion: false)
        XCTAssertEqual(view.fraction, 1); XCTAssertEqual(view.line.opacity, 0)

        view.show(page: page, loading: true, progress: 0.2, reduceMotion: false)
        XCTAssertEqual(view.fraction, 0.2)
        CATransaction.flush()
        view.show(page: UUID(), loading: false, progress: 1, reduceMotion: false)
        XCTAssertEqual(view.line.opacity, 0)
        XCTAssertNil(view.line.animation(forKey: "opacity"), "Leaving a loading tab doesn't play its finish")
    }

    func testProgressLineDoesNotAnimateWithReduceMotion() {
        let view = ProgressLine.LineView()
        let w = window(view, size: CGSize(width: 232, height: 32)); defer { w.close() }
        let page = UUID()
        for (loading, progress) in [(false, 0.0), (true, 0.1), (true, 0.7), (false, 1.0)] {
            view.show(page: page, loading: loading, progress: progress, reduceMotion: true)
            XCTAssertEqual(view.line.animationKeys() ?? [], [])
            CATransaction.flush()
        }
    }
}
