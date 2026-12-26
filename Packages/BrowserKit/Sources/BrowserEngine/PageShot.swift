import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers
import WebKit

/// A picture of a page as it looks on screen: all of it, what's showing, or one area. It can be saved as a
/// picture, or laid out as a PDF whose words can still be searched and links followed.
public struct PageShot: Sendable {
    /// One screen of the page, in page coordinates from the top left.
    struct Tile: Sendable { let frame: CGRect; let png: Data }
    struct Box: Decodable, Sendable {
        let x, y, width, height: Double
        var frame: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    }
    struct Line: Sendable { let text: String; let frame: CGRect }
    struct Link: Sendable { let url: URL; let frame: CGRect }
    struct Words: Sendable { var lines: [Line] = [], links: [Link] = [], images: [CGRect] = [] }

    public let size: CGSize
    /// The page was longer or wider than Oriv captures, so this holds its top or left part.
    public let isCutShort: Bool
    let tiles: [Tile]
    let words: Words
    public var isTooWide = false

    public enum Failure: LocalizedError {
        case unreadable
        public var errorDescription: String? { "Oriv couldn’t capture this page." }
    }

    /// The most of a page that's captured, in its own points. About eighty sheets of paper.
    private static let longest: CGFloat = 120_000
    private static let widest: CGFloat = 6_000
    /// Twice the size keeps text sharp, whatever the display.
    static let sharpness: CGFloat = 2

    // MARK: Taking one

    /// The whole page, including what is scrolled out of view.
    @MainActor public static func whole(_ webView: WKWebView, progress: (Double) -> Void = { _ in }) async throws -> PageShot {
        // Twice the memory of the largest picture. The longest page of text fits; only a very long page
        // full of photos reaches it, and is then cut short instead of using up the memory.
        try await whole(webView, tileByteLimit: Int(pixelLimit) * 8, progress: progress)
    }

    @MainActor static func whole(_ webView: WKWebView, tileByteLimit: Int, progress: (Double) -> Void = { _ in }) async throws -> PageShot {
        let staging = try await PageStaging.prepare(webView) { progress($0 * 0.4) }
        do {
            let shot = try await whole(webView, staging, tileByteLimit: tileByteLimit) { progress(0.4 + $0 * 0.6) }
            await staging.finish()
            return shot
        } catch { await staging.finish(); throw error }
    }

    @MainActor private static func whole(_ webView: WKWebView, _ staging: PageStaging, tileByteLimit: Int, progress: (Double) -> Void) async throws -> PageShot {
        guard let measured = try await staging.run("return orivStage.size()") as? [Double], measured.count == 4,
              measured.allSatisfy({ $0 >= 1 }) else { throw Failure.unreadable }
        let view = CGSize(width: measured[2], height: measured[3])
        var full = CGSize(width: min(max(measured[0], measured[2]), widest), height: min(max(measured[1], measured[3]), longest))
        // A pixel of leftover width is rounding, not something to scroll to.
        let columns = full.width - view.width < 2 ? 1 : Int((full.width / view.width).rounded(.up))
        let rows = max(1, Int(((full.height - 1) / view.height).rounded(.up)))
        var tiles: [Tile] = []
        var remaining = tileByteLimit
        capture: for row in 0..<rows {
            let start = tiles.count
            for column in 0..<columns {
                try Task.checkCancellation()
                let wanted: [String: Any] = ["x": CGFloat(column) * view.width, "y": CGFloat(row) * view.height, "first": row == 0, "last": row == rows - 1]
                guard let place = try await staging.run("return orivStage.place(x, y, first, last)", wanted) as? [Double], place.count == 2 else { throw Failure.unreadable }
                try await staging.arrive()
                let image = try await picture(of: webView, in: showing(place, view, webView))
                let png = try await encoded(image)
                guard png.count <= remaining else {
                    // Don't show a blank strip where the rest of a wide row should be.
                    guard row > 0 else { throw Failure.unreadable }
                    tiles.removeSubrange(start...)
                    full.height = CGFloat(row) * view.height
                    break capture
                }
                remaining -= png.count
                tiles.append(Tile(frame: CGRect(origin: CGPoint(x: place[0], y: place[1]), size: view), png: png))
            }
            progress(Double(row + 1) / Double(rows))
        }
        try Task.checkCancellation()
        let words = await words(staging, within: CGRect(origin: .zero, size: full))
        let isTooWide = measured[0] - full.width > 1
        return PageShot(size: full, isCutShort: isTooWide || measured[1] - full.height > 1, tiles: tiles, words: words, isTooWide: isTooWide)
    }

    /// Where a screen of the page is in the web view.
    @MainActor private static func showing(_ place: [Double], _ view: CGSize, _ webView: WKWebView) -> CGRect {
        #if os(macOS)
        CGRect(x: 0, y: 0, width: view.width * webView.pageZoom, height: view.height * webView.pageZoom)
        #else
        // The page goes on behind the bars, so its place comes from the scroll view.
        let scroll = webView.scrollView, scale = scroll.zoomScale * webView.pageZoom
        return CGRect(x: place[0] * scale - scroll.contentOffset.x, y: place[1] * scale - scroll.contentOffset.y, width: view.width * scale, height: view.height * scale)
        #endif
    }

    /// Part of what's showing now, in the web view's own points from the top left of the page's visible part.
    /// Nothing on the page moves.
    @MainActor public static func showing(_ webView: WKWebView, area: CGRect? = nil) async throws -> PageShot {
        var whole = webView.bounds
        #if os(macOS)
        whole.size.height -= webView.obscuredContentInsets.top + webView.obscuredContentInsets.bottom
        #endif
        // A scroll bar that takes room of its own isn't part of the page.
        if let width = try? await webView.callAsyncJavaScript("return document.documentElement.clientWidth", arguments: [:], in: nil, contentWorld: .defaultClient) as? Double, width > 1 {
            whole.size.width = min(whole.width, width * webView.pageZoom)
        }
        let area = (area ?? whole).intersection(whole).integral.intersection(whole)
        guard area.width >= 1, area.height >= 1 else { throw Failure.unreadable }
        let image = try await picture(of: webView, in: area)
        return PageShot(size: area.size, isCutShort: false, tiles: [Tile(frame: CGRect(origin: .zero, size: area.size), png: try await encoded(image))], words: Words())
    }

    @MainActor private static func picture(of webView: WKWebView, in rect: CGRect) async throws -> CGImage {
        let configuration = WKSnapshotConfiguration()
        configuration.rect = rect
        #if os(macOS)
        let scale = webView.window?.backingScaleFactor ?? 2
        #else
        let scale = webView.traitCollection.displayScale
        #endif
        configuration.snapshotWidth = NSNumber(value: Double(rect.width * sharpness / max(1, scale)))
        let image = try await webView.takeSnapshot(configuration: configuration)
        #if os(macOS)
        let picture = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
        let picture = image.cgImage
        #endif
        guard let picture else { throw Failure.unreadable }
        return picture
    }

    @MainActor private static func words(_ staging: PageStaging, within bounds: CGRect) async -> Words {
        struct Raw: Decodable {
            struct Line: Decodable { let text: String; let x, y, width, height: Double }
            struct Link: Decodable { let url: String; let x, y, width, height: Double }
            let lines: [Line], links: [Link], images: [Box]
        }
        guard let json = try? await staging.run("return orivStage.words()") as? String else { return Words() }
        return await Task.detached(priority: .userInitiated) {
            guard let raw = try? JSONDecoder().decode(Raw.self, from: Data(json.utf8)) else { return Words() }
            // Slides waiting beside a carousel aren't in the picture.
            func shows(_ frame: CGRect) -> Bool { bounds.contains(CGPoint(x: frame.midX, y: frame.midY)) }
            return Words(lines: raw.lines.map { Line(text: $0.text, frame: CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)) }.filter { shows($0.frame) },
                         links: raw.links.compactMap { link in URL(string: link.url).map { Link(url: $0, frame: CGRect(x: link.x, y: link.y, width: link.width, height: link.height)) } }.filter { shows($0.frame) },
                         images: raw.images.map(\.frame).filter(shows))
        }.value
    }

    private static func encoded(_ image: CGImage) async throws -> Data {
        try await Task.detached(priority: .userInitiated) { try data(image, type: .png) }.value
    }
    private static func data(_ image: CGImage, type: UTType, properties: [CFString: Any] = [:]) throws -> Data {
        let data = NSMutableData()
        guard let file = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { throw Failure.unreadable }
        CGImageDestinationAddImage(file, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(file) else { throw Failure.unreadable }
        return data as Data
    }
    private static func image(_ data: Data) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw Failure.unreadable }
        return image
    }

    // MARK: As one picture

    public struct Picture: Sendable {
        public let png: Data
        /// Longer pictures don't open in many apps, so this holds the page's top part.
        public let isCutShort: Bool
    }

    #if os(macOS)
    private static let pixelLimit: CGFloat = 60_000_000
    #else
    private static let pixelLimit: CGFloat = 30_000_000
    #endif
    private static let heightLimit: CGFloat = 30_000

    /// Drawing a long page takes a while, so call this off the main thread.
    public func picture() throws -> Picture {
        try Task.checkCancellation()
        // A long page gets less than twice its size, but never less than its own.
        let scale = min(Self.sharpness, max(1, min(sqrt(Self.pixelLimit / (size.width * size.height)), Self.heightLimit / size.height)))
        let shown = min(size.height, Self.heightLimit / scale, Self.pixelLimit / (size.width * scale * scale))
        let pixels = CGSize(width: (size.width * scale).rounded(), height: max(1, (shown * scale).rounded(.down)))
        guard let context = CGContext(data: nil, width: Int(pixels.width), height: Int(pixels.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Failure.unreadable }
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); context.fill(CGRect(origin: .zero, size: pixels))
        context.interpolationQuality = .high
        for tile in tiles where tile.frame.minY < shown {
            try Task.checkCancellation()
            // Whole pixels leave no seam between one screen and the next.
            let left = (tile.frame.minX * scale).rounded(), right = (tile.frame.maxX * scale).rounded()
            let top = (tile.frame.minY * scale).rounded(), bottom = (tile.frame.maxY * scale).rounded()
            context.draw(try Self.image(tile.png), in: CGRect(x: left, y: pixels.height - bottom, width: right - left, height: bottom - top))
        }
        guard let image = context.makeImage() else { throw Failure.unreadable }
        let density = 72 * scale
        return Picture(png: try Self.data(image, type: .png, properties: [kCGImagePropertyDPIWidth: density, kCGImagePropertyDPIHeight: density]),
                       isCutShort: isCutShort || size.height - shown > 1)
    }

    // MARK: As a PDF

    /// Readers such as Acrobat don't open a longer page than this.
    private static let longestSheet: CGFloat = 14_400

    /// - Parameter paper: The sheet's size, or nil for the whole capture on one long sheet.
    public func pdf(paper: CGSize?, margin: CGFloat, title: String) throws -> Data {
        try Task.checkCancellation()
        let data = NSMutableData()
        var sheet = CGRect(origin: .zero, size: paper ?? .zero)
        let scale: CGFloat, slices: [ClosedRange<CGFloat>], inset: CGFloat
        if let paper {
            let room = CGSize(width: paper.width - margin * 2, height: paper.height - margin * 2)
            guard room.width > 20, room.height > 20 else { throw Failure.unreadable }
            scale = min(1, room.width / size.width); inset = margin
            slices = Self.slices(of: size.height, each: room.height / scale, avoiding: words.lines.map(\.frame) + words.images)
        } else {
            scale = min(1, Self.longestSheet / max(size.height, size.width)); inset = 0
            sheet.size = CGSize(width: size.width * scale, height: size.height * scale)
            slices = [0...size.height]
        }
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &sheet, [kCGPDFContextTitle: title, kCGPDFContextCreator: "Oriv"] as CFDictionary) else { throw Failure.unreadable }
        // A screen can end on one sheet and go on to the next. Its picture is stored once.
        var pictures: [Int: CGImage] = [:]
        let left = paper == nil ? 0 : (sheet.width - size.width * scale) / 2
        for slice in slices {
            try Task.checkCancellation()
            context.beginPDFPage(nil)
            func placed(_ frame: CGRect) -> CGRect {
                CGRect(x: left + frame.minX * scale, y: sheet.height - inset - (frame.maxY - slice.lowerBound) * scale, width: frame.width * scale, height: frame.height * scale)
            }
            func isOn(_ frame: CGRect) -> Bool { frame.maxY > slice.lowerBound && frame.minY < slice.upperBound }
            context.saveGState()
            context.clip(to: placed(CGRect(x: 0, y: slice.lowerBound, width: size.width, height: slice.upperBound - slice.lowerBound)))
            for (index, tile) in tiles.enumerated() where isOn(tile.frame) {
                try Task.checkCancellation()
                let picture = try pictures[index] ?? {
                    let small = try Self.data(Self.image(tile.png), type: .jpeg, properties: [kCGImageDestinationLossyCompressionQuality: 0.9])
                    return try Self.image(small)
                }()
                pictures[index] = tile.frame.maxY > slice.upperBound ? picture : nil
                context.draw(picture, in: placed(tile.frame))
            }
            context.restoreGState()
            context.setTextDrawingMode(.invisible)
            for line in words.lines where slice.contains(line.frame.midY) { Self.write(line.text, in: placed(line.frame), context) }
            for link in words.links where slice.contains(link.frame.midY) { context.setURL(link.url as CFURL, for: placed(link.frame)) }
            context.endPDFPage()
        }
        context.closePDF()
        guard data.length > 0 else { throw Failure.unreadable }
        return data as Data
    }

    private static func write(_ text: String, in frame: CGRect, _ context: CGContext) {
        let font = CTFontCreateWithName("Helvetica" as CFString, max(1, frame.height * 0.8), nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        guard width > 0 else { return }
        context.textMatrix = CGAffineTransform(scaleX: frame.width / width, y: 1)
        context.textPosition = CGPoint(x: frame.minX, y: frame.minY + frame.height * 0.22)
        CTLineDraw(line, context)
    }

    /// Where one sheet ends and the next begins: between lines and pictures if that's near the end of the sheet.
    static func slices(of height: CGFloat, each room: CGFloat, avoiding frames: [CGRect]) -> [ClosedRange<CGFloat>] {
        let kept = frames.filter { $0.height < room * 0.5 }
        var slices: [ClosedRange<CGFloat>] = [], top: CGFloat = 0
        while height - top > room {
            var cut = top + room
            let near = kept.filter { $0.maxY > top + room * 0.7 && $0.minY < cut }
            while let hit = near.filter({ $0.minY < cut - 0.5 && $0.maxY > cut + 0.5 }).map(\.minY).min() { cut = hit }
            if cut < top + room * 0.7 { cut = top + room }
            slices.append(top...cut); top = cut
        }
        slices.append(top...max(height, top))
        return slices
    }
}
