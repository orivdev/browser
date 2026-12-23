import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import WebKit

/// One picture of a whole page, from top to bottom, including what is scrolled out of view.
public struct PagePicture: Sendable {
    public let png: Data
    /// The page was longer than a picture can be, so this holds its top part.
    public let isCutShort: Bool

    public enum Failure: LocalizedError {
        case unreadable
        public var errorDescription: String? { "Oriv couldn’t make a picture of this page." }
    }

    #if os(macOS)
    private static let pixelLimit: CGFloat = 60_000_000
    #else
    private static let pixelLimit: CGFloat = 30_000_000
    #endif
    /// Longer pictures don't open in many apps.
    private static let heightLimit: CGFloat = 30_000

    @MainActor public static func of(_ webView: WKWebView) async throws -> PagePicture {
        // Images further down often wait to be scrolled to. Ask for them now, and give them a moment.
        _ = try? await webView.callAsyncJavaScript("""
            const waiting = [...document.images].filter(i => { if (i.loading === 'lazy') i.loading = 'eager'; return !i.complete; });
            const loaded = Promise.allSettled(waiting.map(i => new Promise(done => {
                i.addEventListener('load', done, { once: true }); i.addEventListener('error', done, { once: true });
            })));
            await Promise.race([loaded, new Promise(done => setTimeout(done, 4000))]);
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        let background = webView.underPageBackgroundColor?.cgColor
        let pages = try await webView.pdf(configuration: WKPDFConfiguration())
        return try await Task.detached(priority: .userInitiated) { try draw(pages, background: background) }.value
    }

    static func draw(_ data: Data, background: CGColor?) throws -> PagePicture {
        guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider), document.numberOfPages > 0 else { throw Failure.unreadable }
        let pages = (1...document.numberOfPages).compactMap(document.page(at:))
        let boxes = pages.map { $0.getBoxRect(.mediaBox) }
        let width = boxes.map(\.width).max() ?? 0, height = boxes.map(\.height).reduce(0, +)
        guard width >= 1, height >= 1 else { throw Failure.unreadable }
        // Twice the size keeps text sharp. A long page gets less, but never less than its own size.
        let scale = min(2, max(1, min(sqrt(pixelLimit / (width * height)), heightLimit / height)))
        let shown = min(height, heightLimit / scale, pixelLimit / (width * scale * scale))
        let size = CGSize(width: (width * scale).rounded(), height: (shown * scale).rounded(.down))
        guard let context = CGContext(data: nil, width: Int(size.width), height: max(1, Int(size.height)), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Failure.unreadable }
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); context.fill(CGRect(origin: .zero, size: size))
        if let background { context.setFillColor(background); context.fill(CGRect(origin: .zero, size: size)) }
        context.interpolationQuality = .high
        context.scaleBy(x: scale, y: scale)
        var top = shown
        for (page, box) in zip(pages, boxes) where top > 0 {
            context.saveGState()
            context.translateBy(x: -box.minX, y: top - box.height - box.minY)
            context.drawPDFPage(page)
            context.restoreGState()
            top -= box.height
        }
        let png = NSMutableData()
        guard let image = context.makeImage(),
              let file = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil) else { throw Failure.unreadable }
        let density = 72 * scale
        CGImageDestinationAddImage(file, image, [kCGImagePropertyDPIWidth: density, kCGImagePropertyDPIHeight: density] as CFDictionary)
        guard CGImageDestinationFinalize(file) else { throw Failure.unreadable }
        return PagePicture(png: png as Data, isCutShort: height - shown > 1)
    }
}
