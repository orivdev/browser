import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import BrowserEngine

@MainActor final class SiteIconDeferralTests: XCTestCase {
    private func makeTinyPNG() throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var pixels: [UInt8] = [0x33, 0x66, 0x99, 0xFF]
        let context = try XCTUnwrap(CGContext(
            data: &pixels, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return data as Data
    }

    func testStartupHydrationDefersUntilEndedAndPublishesAfterward() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oriv-icon-defer-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = URL(string: "https://example.test/")!
        let key = try XCTUnwrap(SiteIconStore.key(url, isPrivate: false))
        let disk = SiteIconDiskCache(directory: dir)
        let png = try makeTinyPNG()
        let decodedIcon = await disk.decode(png)
        let decoded = try XCTUnwrap(decodedIcon)
        await disk.write(decoded, key: key)

        let store = SiteIconStore(directory: dir)
        defer { store.shutdown() }
        store.deferStartupHydration(for: .seconds(5))

        let hydration = Task { await store.loadCached(url) }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertNil(store.icon(for: url, isPrivate: false), "Cached hydration should wait while startup deferral is active")

        store.endStartupHydrationDeferral()
        await hydration.value
        XCTAssertNotNil(store.icon(for: url, isPrivate: false), "Cached hydration should publish once deferral ends")
    }

    func testStartupHydrationRespectsTaskCancellation() async throws {
        let store = SiteIconStore(directory: nil)
        defer { store.shutdown() }
        store.deferStartupHydration(for: .seconds(10))

        let url = URL(string: "https://cancelled.example.test/")!
        let hydration = Task { await store.loadCached(url) }
        try await Task.sleep(for: .milliseconds(20))
        hydration.cancel()
        await hydration.value
        XCTAssertNil(store.icon(for: url, isPrivate: false))
    }
}
