import BrowserEngine
import SwiftUI
import UIKit
import XCTest
@testable import OrivMobile

/// A tab's card in the grid, drawn without a page.
@MainActor final class MobileGridCardTests: XCTestCase {
    private let url = URL(string: "https://www.example.com/page")!

    private func render(_ tab: BrowserTab, icons: SiteIconStore?, controller: MobileController) throws -> UIImage {
        let renderer = ImageRenderer(content: MobileGridCard(tab: tab, presentation: controller.tabPresentation, selected: true,
                                                             largeText: false, close: {})
            .frame(width: 180, height: 300).browserAppearance(.light).environment(\.siteIcons, icons))
        renderer.scale = 2
        return try XCTUnwrap(renderer.uiImage)
    }
    /// Pixels close to `color`, to tell what was drawn.
    private func count(_ color: (Int, Int, Int), in image: UIImage) throws -> Int {
        let source = try XCTUnwrap(image.cgImage)
        var pixels = [UInt8](repeating: 0, count: source.width * source.height * 4)
        let context = try XCTUnwrap(CGContext(data: &pixels, width: source.width, height: source.height, bitsPerComponent: 8,
            bytesPerRow: source.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
        func near(_ value: UInt8, _ wanted: Int) -> Bool { abs(Int(value) - wanted) < 12 }
        var matches = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            guard near(pixels[i], color.0), near(pixels[i + 1], color.1), near(pixels[i + 2], color.2) else { continue }
            matches += 1
        }
        return matches
    }

    func testCardShowsTheSitesOwnIconOnceItIsKnown() async throws {
        let controller = MobileController(); defer { controller.session.shutdown() }
        let tab = controller.session.addTab(url: url, load: false)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let png = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64), format: format).pngData { context in
            UIColor(red: 0, green: 0.8, blue: 0, alpha: 1).setFill(); context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }
        let disk = SiteIconDiskCache(directory: root)
        let decoded = await disk.decode(png)
        await disk.write(try XCTUnwrap(decoded), key: try XCTUnwrap(SiteIconStore.key(url, isPrivate: false)))
        let icons = SiteIconStore(directory: root); defer { icons.shutdown() }

        let green = (0, 204, 0)
        XCTAssertEqual(try count(green, in: render(tab, icons: icons, controller: controller)), 0, "A letter until the icon is known")
        await icons.loadCached(url)
        XCTAssertGreaterThan(try count(green, in: render(tab, icons: icons, controller: controller)), 200)
    }

    func testSelectedPrivateCardHasThePrivateBorder() throws {
        let controller = MobileController(); defer { controller.session.shutdown() }
        let regular = controller.session.addTab(url: url, load: false)
        let secret = controller.session.addTab(url: url, isPrivate: true, load: false)
        // Theme's `private` in Light. The glasses beside the title use it too, but cover far less.
        let purple = (0x71, 0x36, 0x92)
        XCTAssertEqual(try count(purple, in: render(regular, icons: nil, controller: controller)), 0)
        XCTAssertGreaterThan(try count(purple, in: render(secret, icons: nil, controller: controller)), 1_500)
    }

    func testCloseOtherTabsFromRemovedCardKeepsSurvivors() {
        let controller = MobileController(forceEphemeral: true)
        defer { controller.shutdown() }
        let removed = controller.session.addTab(select: false, load: false)
        controller.session.addTab(select: false, load: false)
        controller.session.closeTab(removed.id)
        let survivors = controller.session.tabs.map(\.id)
        controller.closeOtherTabs(removed)
        XCTAssertEqual(controller.session.tabs.map(\.id), survivors)
    }

    func testSeededGridUpdates() throws {
        let seed: UInt64 = 0x7ab_2026
        var state = seed
        func pick(_ count: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int(state >> 32) % count
        }
        let profiles = MobileProfiles(forceEphemeral: true), controller = profiles.current
        defer { controller.shutdown(); profiles.continuity.shutdown() }
        let session = controller.session
        var model = MobileTabGrid(controller: controller, profiles: profiles, tabs: session.orderedTabs,
                                  largeText: false, reduceMotion: true, open: { _ in }, onPull: { _, _ in })
        let grid = MobileTabGridController(model: model)
        grid.loadViewIfNeeded()
        grid.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        for step in 0..<320 {
            let context = "seed \(seed), step \(step)"
            let before = session.orderedTabs
            XCTAssertFalse(before.isEmpty, context)
            guard !before.isEmpty else { return }
            let tab = before[pick(before.count)]
            switch before.count >= 16 ? 2 : pick(9) {
            case 0, 1:
                session.addTab(isPrivate: pick(2) == 0, select: false, load: false)
            case 2, 3: controller.close([tab.id])
            case 4: session.reopenClosedTab()
            case 5: session.togglePinned(tab.id)
            case 6: session.moveTab(tab.id, offset: pick(2) == 0 ? -1 : 1)
            case 7: session.selectTab(tab.id)
            default: grid.cancelGestures()
            }
            let mode = pick(3)
            let tabs = session.orderedTabs
            model.tabs = tabs.filter { mode == 2 || $0.isPrivate == (mode == 1) }
            grid.update(model)
            let expected = [model.tabs.filter { !$0.isPrivate }, model.tabs.filter(\.isPrivate)].filter { !$0.isEmpty }
            XCTAssertEqual(grid.collectionView.numberOfSections, expected.count, context)
            for (section, cards) in expected.enumerated() {
                XCTAssertEqual(grid.collectionView.numberOfItems(inSection: section), cards.count, context)
            }
            XCTAssertEqual(Set(tabs.map(\.id)).count, tabs.count, context)
            XCTAssertTrue(tabs.contains { $0.id == session.selectedTabID }, context)
            XCTAssertTrue(Set(session.snapshot().tabs.map(\.id)).isDisjoint(with: tabs.filter(\.isPrivate).map(\.id)), context)
        }
    }

    func testDropRejectsAChangedGridAndStaleSourcePath() throws {
        let profiles = MobileProfiles(forceEphemeral: true), controller = profiles.current
        defer { controller.shutdown(); profiles.continuity.shutdown() }
        let session = controller.session
        let first = try XCTUnwrap(session.selectedTab)
        let second = session.addTab(select: false, load: false)
        let third = session.addTab(select: false, load: false)
        var model = MobileTabGrid(controller: controller, profiles: profiles, tabs: session.orderedTabs,
                                  largeText: false, reduceMotion: true, open: { _ in }, onPull: { _, _ in })
        let grid = MobileTabGridController(model: model)
        grid.loadViewIfNeeded()
        let source = IndexPath(item: 0, section: 0), destination = IndexPath(item: 1, section: 0)
        XCTAssertTrue(grid.dropTarget(for: first.id, from: source, to: destination) === second)
        // The session closes a different tab before SwiftUI publishes the new array.
        session.closeTab(third.id)
        XCTAssertNil(grid.dropTarget(for: first.id, from: source, to: destination))
        model.tabs = session.orderedTabs
        grid.update(model)
        XCTAssertNil(grid.dropTarget(for: second.id, from: source, to: destination))
        XCTAssertNil(grid.collectionView(grid.collectionView, contextMenuConfigurationForItemAt: IndexPath(item: 2, section: 0), point: .zero))
        XCTAssertTrue(grid.dropTarget(for: first.id, from: source, to: destination) === second)
    }
}
