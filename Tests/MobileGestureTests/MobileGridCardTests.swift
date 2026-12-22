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
}
