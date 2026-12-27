import AppKit
import CoreImage
import OrivVault
import WebKit
import XCTest
@testable import PersonalBrowser

/// Setting up verification codes from the QR code on the page open in Oriv.
@MainActor final class PasswordsCodeScanTests: XCTestCase {
    private static let link = "otpauth://totp/Example:ann?secret=JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP&issuer=Example"

    private func qr(_ text: String) throws -> CGImage {
        let filter = try XCTUnwrap(CIFilter(name: "CIQRCodeGenerator"))
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        let output = try XCTUnwrap(filter.outputImage).transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        return try XCTUnwrap(CIContext().createCGImage(output, from: output.extent))
    }

    private func png(_ image: CGImage) throws -> String {
        let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        return data.base64EncodedString()
    }

    func testOnlyTOTPSetupLinksComeOutOfAPicture() throws {
        let links = PasswordsCodeScan.links(in: try qr(Self.link))
        XCTAssertEqual(links, [try XCTUnwrap(OneTimeCodeSetup(Self.link)).link])
        XCTAssertEqual(PasswordsCodeScan.coreImageTexts(in: try qr(Self.link)), [Self.link], "the fallback reads the same")
        XCTAssertEqual(PasswordsCodeScan.links(in: try qr("https://example.com/JBSWY3DPEHPK3PXP")), [])
        XCTAssertEqual(PasswordsCodeScan.links(in: try qr("JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP")), [], "a bare key in a QR code isn't a setup code")
        XCTAssertEqual(PasswordsCodeScan.links(in: try qr("otpauth://hotp/Example?secret=JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP&counter=1")), [])
    }

    func testTheCurrentPagesQRCodeSetsUpCodes() async throws {
        let previous = PasswordsCodeScan.currentPage
        defer { PasswordsCodeScan.currentPage = previous }
        PasswordsCodeScan.currentPage = { nil }
        let none = await PasswordsCodeScan.fromCurrentPage()
        XCTAssertEqual(none, .noPage)

        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 500)) // oriv:raw-metric
        let window = BackgroundUIMode.Window(contentRect: webView.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = webView
        defer { window.close() }
        PasswordsCodeScan.currentPage = { webView }

        func show(_ body: String) async throws {
            let delegate = LoadWaiter()
            webView.navigationDelegate = delegate
            webView.loadHTMLString("<html><body style='background:white'>\(body)</body></html>", baseURL: URL(string: "https://www.example.com/2fa")!)
            try await delegate.wait()
        }

        try await show("<p>Scan this code</p><img width=264 height=264 src='data:image/png;base64,\(try png(try qr(Self.link)))'>")
        let found = await PasswordsCodeScan.fromCurrentPage()
        XCTAssertEqual(found, .found(link: try XCTUnwrap(OneTimeCodeSetup(Self.link)).link, site: "example.com"))

        try await show("<p>No code here</p>")
        let missing = await PasswordsCodeScan.fromCurrentPage()
        XCTAssertEqual(missing, .notFound(site: "example.com"))
    }

    /// The next page can show another account's code, so neither a page nor a tab that comes later is read.
    func testAScanStaysWithThePageItStartedOn() async throws {
        let previous = PasswordsCodeScan.currentPage
        defer { PasswordsCodeScan.currentPage = previous }
        let next = Self.link.replacingOccurrences(of: "JBSWY3DPEHPK3PXP", with: "GEZDGNBVGY3TQOJQ")
        let started = LatePage(frame: NSRect(x: 0, y: 0, width: 600, height: 500)), other = LatePage(frame: started.frame) // oriv:raw-metric
        let window = BackgroundUIMode.Window(contentRect: started.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSView(frame: started.frame)
        window.contentView?.addSubview(other); window.contentView?.addSubview(started)
        defer { window.close() }
        func show(_ link: String, at address: String, in page: WKWebView) async throws {
            let delegate = LoadWaiter()
            page.navigationDelegate = delegate
            page.loadHTMLString("<body style='background:white'><img width=264 height=264 src='data:image/png;base64,\(try png(try qr(link)))'>",
                                baseURL: URL(string: address))
            try await delegate.wait()
        }
        try await show(Self.link, at: "https://started.example/2fa", in: started)
        try await show(next, at: "https://other.example/2fa", in: other)

        var front = started
        PasswordsCodeScan.currentPage = { front }
        started.beforePicture = { front = other }
        let stayed = await PasswordsCodeScan.fromCurrentPage()
        XCTAssertEqual(stayed, .found(link: try XCTUnwrap(OneTimeCodeSetup(Self.link)).link, site: "started.example"), "Another tab came to the front")

        // Add Codes was asked about that page, whatever is in front by now.
        let collector = PasswordsCodeCollector()
        await collector.read(page: started)
        XCTAssertTrue(front === other)
        XCTAssertEqual(collector.page?.host(), "started.example")
        XCTAssertEqual(collector.collection.setups.map(\.link), [try XCTUnwrap(OneTimeCodeSetup(Self.link)).link])

        front = started
        started.beforePicture = { try? await show(next, at: "https://started.example/another-account", in: started) }
        let moved = await PasswordsCodeScan.fromCurrentPage()
        XCTAssertEqual(moved, .noPage, "The tab went on to another page")
    }
}

/// Lets something happen between the press and the page's picture.
private final class LatePage: WKWebView {
    var beforePicture: (() async -> Void)?
    override func takeSnapshot(with configuration: WKSnapshotConfiguration?, completionHandler: @escaping @MainActor @Sendable (NSImage?, (any Error)?) -> Void) {
        Task {
            await beforePicture?()
            super.takeSnapshot(with: configuration, completionHandler: completionHandler)
        }
    }
}

@MainActor private final class LoadWaiter: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var done = false

    func wait() async throws {
        if !done { await withCheckedContinuation { continuation = $0 } }
        try await Task.sleep(for: .milliseconds(300))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        done = true
        continuation?.resume()
        continuation = nil
    }
}
